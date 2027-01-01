import { createHash, randomBytes } from 'node:crypto';
import { WebSocket } from 'ws';
import { resolveBridgeConfig } from './config.js';
import { createBridgeLogger, stdoutLogSink } from './logger.js';
import { discoverGateway } from './discovery.js';
import { GatewayHttpClient } from './gateway.js';
import { loadOrGenerateLanCertificate } from './lan-cert.js';
import { buildLanOfferFrame, buildObservedSrflxCandidate, buildSrflxLanCandidate, enumerateLanCandidates, normalizeLanCertFp, parseObservedPublicIp, } from './lan-offer.js';
import { IceCredentialAuthority } from './holepunch.js';
import { HolepunchProbeServer } from './holepunch-probe.js';
import {} from './stun-client.js';
import { LanListener } from './lan-listener.js';
import { RegistryPersistence } from './registry-store.js';
import { buildDeviceSessionErrorFrame, firstMappedSessionError, } from './session-errors.js';
import { BoundedFrameQueue } from './queue.js';
import { NativeSystemProbe } from './system.js';
import { parseJsonObject, safeId, safeToken, } from './types.js';
function rawDataToBuffer(data) {
    if (Buffer.isBuffer(data))
        return data;
    if (Array.isArray(data))
        return Buffer.concat(data);
    if (data instanceof ArrayBuffer)
        return Buffer.from(data);
    return Buffer.from(data);
}
export function shortHash(value) {
    return createHash('sha256').update(value, 'utf8').digest('hex').slice(0, 12);
}
/** Relay URL from config plus the fixed bridge WSS route. */
export function bridgeWsUrl(relayUrl) {
    const url = new URL(relayUrl);
    const suffix = '/v1/ws/bridge';
    const trimmed = url.pathname.replace(/\/+$/, '');
    url.pathname = trimmed.endsWith(suffix) ? trimmed : `${trimmed}${suffix}`;
    return url.toString();
}
export function computeBackoffDelay(attempt, baseMs, maxMs, jitterRatio, rng = Math.random) {
    const safeAttempt = Math.max(0, Math.min(30, Math.floor(attempt)));
    const raw = Math.min(maxMs, baseMs * 2 ** safeAttempt);
    const jitter = raw * Math.max(0, jitterRatio) * (rng() * 2 - 1);
    return Math.max(0, Math.min(maxMs, Math.round(raw + jitter)));
}
/** Returns the opaque log-safe route and optional pairing id from an outer frame. */
function routeInfoFromObject(obj) {
    if (obj.t === 'e2e' && typeof obj.to === 'string') {
        if (obj.to.startsWith('d:') && safeId(obj.to.slice(2))) {
            return { routingId: obj.to };
        }
        if (obj.to.startsWith('pair:')) {
            const pairingId = obj.to.slice('pair:'.length);
            if (safeId(pairingId))
                return { routingId: `pair:${shortHash(pairingId)}`, pairingId };
        }
    }
    if (obj.t === 'pair' && safeId(obj.pairingId)) {
        return { routingId: `pair:${shortHash(obj.pairingId)}`, pairingId: obj.pairingId };
    }
    if ((obj.t === 'ctrl' || obj.t === 'hs') && safeId(obj.deviceId)) {
        return { routingId: `d:${obj.deviceId}` };
    }
    return {};
}
function commandRef(command) {
    if (command.type === 'pair.offer')
        return command.pairingId ?? '';
    return command.deviceId ?? '';
}
function commandRoute(command) {
    if (command.type === 'pair.offer')
        return `pair:${shortHash(command.pairingId ?? '')}`;
    return `d:${command.deviceId ?? ''}`;
}
function isSafeErrorCode(value) {
    return typeof value === 'string' && /^[a-z_]{1,32}$/.test(value);
}
/**
 * Local Windows bridge skeleton:
 *  - discovers and four-way validates the gateway instance file;
 *  - keeps an outbound WSS connection to the relay;
 *  - forwards outer ciphertext frames byte-for-byte to the loopback gateway;
 *  - retries pairing offers and device register/revoke commands until acked.
 */
export class Bridge {
    config;
    log;
    probe;
    now;
    random;
    holepunchProbe;
    pendingControls = new Map();
    completedCommands = new Set();
    wakeResolvers = new Set();
    running = false;
    stopping = false;
    loopPromise;
    activeSession;
    attempts = 0;
    lastGatewayIdentity;
    // --- LAN direct connection (0.2.5 M2) ---
    lanListener;
    lanAdvertiseTimer;
    lanGeneration = 0;
    /**
     * lan-flap 根修（2027-01-01）：当前已广播 lan_offer 材料签名（排序后的候选集 +
     * 证书指纹）。gen 只在签名变化或无已认证直连时轮换；签名稳定期间重复广播同代
     * offer 对手机幂等（同 gen 非更新、不触发直连重建），把「每 30s 一次重建」收敛
     * 为「仅广播材料变化/直连丢失时重建」。
     */
    lanAdvertiseSignature = '';
    iceAuthority;
    // --- A 根修（2026-12-23 裁定）：前期裁定 注册表落盘持久化 ---
    registryPersistence;
    /** 已按当前 gateway 实例回载过快照（同实例不重复水合；实例变更重置）。 */
    registryHydratedFor = '';
    /** I-01：本 gateway 变更周期是否已向已认证 LAN 连接发过 gateway_restarted（401 与 identity change 并发时幂等）。 */
    gatewayRestartNotified = false;
    /** I-01 M-1：gateway_restarted 通知周期号；连接按 epoch 去重，新认证连接在下一周期/当前周期补发。 */
    gatewayRestartEpoch = 0;
    constructor(config = {}, deps = {}) {
        this.config = resolveBridgeConfig(config);
        this.log = createBridgeLogger(deps.log ?? stdoutLogSink);
        this.probe = deps.probe ?? new NativeSystemProbe();
        this.now = deps.now ?? Date.now;
        this.random = deps.random ?? Math.random;
        this.iceAuthority = deps.iceAuthority ?? new IceCredentialAuthority(this.random);
        // 0.3.0 M3-bridge 集成：打洞探测面（常驻 UDP socket，探测取映射 + M-I 校验收包同源）。
        // stunHost 为空或 holepunch 关闭时不创建（零行为变化）。
        this.holepunchProbe = deps.holepunchProbe ?? (this.config.holepunchEnable && this.config.stunHost !== ''
            ? new HolepunchProbeServer({
                stunHost: this.config.stunHost,
                stunPort: this.config.stunPort,
                timeoutMs: this.config.stunProbeTimeoutMs,
                authority: this.iceAuthority,
                log: (entry) => this.log(entry),
            })
            : undefined);
        // A 根修：注册表落盘持久化（lanEnable 开启才需要——注册表只服务 LAN 直连）。
        this.registryPersistence = deps.registryPersistence ?? (this.config.lanEnable ? new RegistryPersistence(this.config.registryStatePath) : undefined);
    }
    get online() {
        return this.activeSession?.authenticated === true && !this.activeSession.ended;
    }
    /** LAN direct listener port (0 = not listening). */
    get lanPort() {
        return this.lanListener?.port ?? 0;
    }
    /** Serving certificate SHA-256 fingerprint (hostFp pin input for the phone). */
    get lanCertificateFingerprint() {
        return this.lanListener?.certificateFingerprint;
    }
    get connectionAttempts() {
        return this.attempts;
    }
    async start() {
        if (this.running)
            return;
        if (!safeId(this.config.bridgeId))
            throw new Error('bridge config: bridgeId is required');
        if (!safeToken(this.config.bridgeToken))
            throw new Error('bridge config: bridgeToken is required');
        this.running = true;
        this.stopping = false;
        if (this.config.lanEnable)
            await this.startLanListener();
        this.loopPromise = this.runLoop();
    }
    async stop() {
        if (!this.running)
            return;
        this.stopping = true;
        this.wakeAll();
        if (this.activeSession !== undefined)
            this.endSession(this.activeSession, 'stopped');
        await this.loopPromise;
        this.loopPromise = undefined;
        this.running = false;
        this.pendingControls.clear();
        this.completedCommands.clear();
        if (this.lanAdvertiseTimer !== undefined) {
            clearInterval(this.lanAdvertiseTimer);
            this.lanAdvertiseTimer = undefined;
        }
        const lan = this.lanListener;
        this.lanAdvertiseSignature = '';
        this.lanListener = undefined;
        await lan?.stop();
        if (this.holepunchProbe !== undefined)
            await this.holepunchProbe.stop();
    }
    /**
     * Start the LAN direct-connection listener (design doc §5). The design-approved device
     * registry copy is fed from gateway device.register/revoke commands; the
     * gateway client provider rides the current authenticated relay session so
     * loopback forwarding is only possible while a gateway session exists.
     */
    async startLanListener() {
        const cert = loadOrGenerateLanCertificate(this.config.lanCertDir);
        const listener = new LanListener({
            cert,
            bindPort: this.config.lanListenPort,
            maxFrameBytes: this.config.maxFrameBytes,
            idleTimeoutMs: this.config.lanIdleTimeoutMs,
            log: (entry) => this.log(entry),
            now: this.now,
            sessionErrorCodesEnable: this.config.sessionErrorCodesEnable,
        }, {
            gatewayProvider: () => (this.activeSession?.authenticated === true && !this.activeSession.ended
                ? this.activeSession.gateway
                : undefined),
            onGatewayUnauthorized: () => {
                const session = this.activeSession;
                if (session !== undefined && !session.ended) {
                    void this.handleGatewayUnauthorized(session);
                }
                else if (this.lastGatewayIdentity !== undefined) {
                    this.notifyGatewayRestarted();
                }
            },
            currentGatewayRestartEpoch: () => this.gatewayRestartEpoch,
        });
        await listener.start();
        this.lanListener = listener;
        this.lanAdvertiseTimer = setInterval(() => this.advertiseLanCandidates(), this.config.lanAdvertiseIntervalMs);
        this.lanAdvertiseTimer.unref();
        this.log({ event: 'lan', result: 'listener_started' });
    }
    /**
     * Broadcast one `t:"lan"` lan_offer frame per candidate IP over the relay
     * signalling channel (design-approved: relay whitelist +1; relay does not parse the
     * payload). Phone accepts only the newest gen.
     *
     * lan-flap 根修（2027-01-01）：gen 不再随 tick 无条件递增。旧实现每 30s ++gen，
     * 手机按「只认最新 gen」逐 tick 重建直连：任何一次 offer 未送达/手机侧刷新即出现
     * ≤60s 无直连空窗（设备侧表现为「电脑端离线」），且 ICE 凭据随 gen 30s 轮换、
     * 打洞映射面频繁作废。现仅当 ①广播材料变化（候选集/端口/证书指纹）或 ②当前无
     * 已认证直连（连接丢失后的重拨触发）时轮换 gen；稳定期间重复广播同代 offer
     * （同 gen/同 tokenHint/同凭据）对手机幂等。
     */
    advertiseLanCandidates() {
        const session = this.activeSession;
        const lan = this.lanListener;
        if (!this.online || session === undefined || lan === undefined || session.ended)
            return;
        // B 热修（2026-12-22 协调方裁决）：前期裁定 注册表为空（bridge 重启后 gateway 未
        // 下发 device.register）时不下发 lan_offer——手机收到 offer 去连一个注定
        // 1008 拒绝的监听器，直连反而劣化 RELAY 态。空表期间手机自然走 RELAY；
        // registry 一旦水合（device.register 命令同步），下一个 tick 恢复广播。
        if (lan.deviceRegistrySize === 0) {
            this.log({ event: 'lan', result: 'registry_empty', reason: 'lan_offer_skipped' });
            return;
        }
        const candidates = enumerateLanCandidates(lan.port, { advertiseIps: this.config.lanAdvertiseIps });
        if (candidates.length === 0) {
            this.log({ event: 'lan', result: 'no_candidates' });
            return;
        }
        // P1 LAN-PIN：lan_offer 必须携带 LAN 证书指纹；缺失/非法时不下发候选（手机侧无法 pin → fail-closed）。
        const lanCertFp = normalizeLanCertFp(lan.certificateFingerprint);
        if (lanCertFp.length === 0) {
            this.log({ event: 'lan', result: 'lan_cert_fp_invalid', reason: 'lan_offer_skipped' });
            return;
        }
        // 广播材料签名：候选集排序拼接 + 证书指纹。gen 只随材料变化轮换。
        // lan-flap 二轮根修（2027-01-01 live 反证）：一轮曾把 authenticatedDeviceCount===0
        // 作为重拨兜底轮换条件，但手机侧把直连生命期绑定 offer TTL（~30s 拆链，恰在
        // tick 边界 ±300ms 竞速窗），tick 时刻 count 几乎恒 0 → gen 每 tick +1
        // （bridge-20270101120637-8492 实测 gen21→gen68）。同 gen offer 触发无链路手机
        // 重拨已在 live 验证（gen68 连续 6 tick 稳定期间每 tick 仍有拨号）：每 30s 重播
        // 本身就是重拨信号，count 条件只会制造 churn，移除。
        const signature = `${candidates
            .map((candidate) => `${candidate.type}:${candidate.addr}:${String(candidate.port)}`)
            .sort()
            .join(',')}|${lanCertFp}`;
        if (signature !== this.lanAdvertiseSignature) {
            this.lanGeneration += 1;
            this.lanAdvertiseSignature = signature;
        }
        const gen = this.lanGeneration;
        const tokenHint = shortHash(`${this.config.bridgeId}|${gen}`);
        // 同 gen 幂等（IceCredentialAuthority.issue 对同 gen 返回同一对凭据）；gen 轮换
        // 时新凭据签发、旧 gen 即作废（单槽语义不变）。
        const iceCredentials = this.iceAuthority.issue(gen);
        for (const base of candidates) {
            const frame = JSON.stringify(buildLanOfferFrame(base, gen, tokenHint, lanCertFp));
            this.sendRawRelayFrame(session, frame, `lan:${base.addr}`);
        }
        this.log({ event: 'lan', result: 'advertised', routeId: `lan:gen${String(gen)}:n${String(candidates.length)}` });
        // R9-04 方案 D 主线：relay 观测到的公网 IP + 显式端口映射 62308 → srflx 候选
        // 并行广播（host 候选并存，LAN 直连零回归）。缺 observedPublicIp / 未开映射开关
        // → 不广告 srflx，静默回退 RELAY 如实呈现。
        if (this.config.portMappingEnable) {
            this.advertiseObservedSrflxCandidate(session, gen, tokenHint, iceCredentials, candidates[0].addr, lanCertFp);
        }
        else if (this.config.holepunchEnable && this.config.stunHost !== '') {
            // 旧 UDP STUN 探测面（方案 D 未启用映射开关时保留原行为；测试/兼容用）。
            // 探测异步且不阻塞 host 广播；失败静默落 relay（仅诊断日志）。
            void this.advertiseSrflxCandidate(session, gen, tokenHint, iceCredentials, candidates[0].addr, lanCertFp);
        }
    }
    /**
     * R9-04 方案 D：用 relay 在 bridge.welcome 回传的 observedPublicIp 构造 srflx
     * 候选（公网 IP + 62308，priority 低于 host）并广播进 lan_offer。
     * 守卫：只在当前已认证会话/generation 上广告；缺观测值或未开端口映射开关时不广告。
     */
    advertiseObservedSrflxCandidate(session, gen, tokenHint, iceCredentials, baseAddr, lanCertFp) {
        const observed = session.observedPublicIp;
        if (observed === undefined) {
            this.log({ event: 'srflx', result: 'no_observed_public_ip', reason: 'srflx_skipped' });
            return;
        }
        if (this.activeSession !== session || session.ended || !this.online)
            return;
        if (this.iceAuthority.credentialsFor(gen) !== iceCredentials)
            return; // 已被新 gen 轮换
        const base = buildObservedSrflxCandidate(observed, baseAddr, iceCredentials);
        if (base === undefined) {
            this.log({ event: 'srflx', result: 'candidate_rejected' });
            return;
        }
        const frame = JSON.stringify(buildLanOfferFrame(base, gen, tokenHint, lanCertFp));
        this.sendRawRelayFrame(session, frame, `lan:srflx:gen${String(gen)}`);
        this.log({ event: 'srflx', result: 'srflx_advertised', routeId: `lan:gen${String(gen)}:srflx` });
    }
    async advertiseSrflxCandidate(session, gen, tokenHint, iceCredentials, baseAddr, lanCertFp) {
        if (this.holepunchProbe === undefined)
            return;
        // 探测面幂等启动；常驻 socket 每 tick 复探测 = NAT 映射 keepalive，
        // 广告出去的 (addr,port) 恒有本 socket 在收（M3 修复：临时 socket 探测后即关的断点）。
        await this.holepunchProbe.start();
        const probe = await this.holepunchProbe.probe();
        if (!probe.ok) {
            this.log({ event: 'stun', result: `probe_failed:${probe.reason}` });
            return;
        }
        // 会话在探测期间已换/已断 → 本代候选作废（不投递，防旧候选复活）。
        if (this.activeSession !== session || session.ended || !this.online)
            return;
        if (this.iceAuthority.credentialsFor(gen) !== iceCredentials)
            return; // 已被新 gen 轮换
        const base = buildSrflxLanCandidate(probe.mapped, baseAddr, iceCredentials);
        if (base === undefined) {
            this.log({ event: 'stun', result: 'candidate_rejected' });
            return;
        }
        const frame = JSON.stringify(buildLanOfferFrame(base, gen, tokenHint, lanCertFp));
        this.sendRawRelayFrame(session, frame, `lan:srflx:${probe.mapped.addr}`);
        this.log({ event: 'stun', result: 'srflx_advertised', routeId: `lan:gen${String(gen)}:srflx` });
    }
    wakeAll() {
        for (const wake of [...this.wakeResolvers])
            wake();
        this.wakeResolvers.clear();
    }
    wait(ms) {
        if (this.stopping || ms <= 0)
            return Promise.resolve();
        return new Promise((resolve) => {
            let done = false;
            const finish = () => {
                if (done)
                    return;
                done = true;
                clearTimeout(timer);
                this.wakeResolvers.delete(finish);
                resolve();
            };
            const timer = setTimeout(finish, ms);
            timer.unref();
            this.wakeResolvers.add(finish);
        });
    }
    async runLoop() {
        let backoffAttempt = 0;
        while (!this.stopping) {
            const discovered = await this.waitForDiscovery();
            if (discovered === undefined || this.stopping)
                break;
            this.applyGatewayIdentity(discovered.instance);
            const result = await this.runSession(discovered);
            if (this.stopping)
                break;
            if (result.authenticated)
                backoffAttempt = 0;
            const delay = computeBackoffDelay(backoffAttempt, this.config.backoffBaseMs, this.config.backoffMaxMs, this.config.backoffJitterRatio, this.random);
            backoffAttempt += 1;
            this.log({ event: 'reconnect', result: 'backoff' });
            await this.wait(delay);
        }
    }
    /**
     * The gateway's BridgeCommandQueue numbers commands per process and resets
     * `seq` to 1 on restart. Remember which gateway instance owns the current seq
     * space and drop all per-seq dedupe/pending state when that instance changes,
     * before any session is created for the new gateway. A relay reconnect to the
     * same gateway keeps both maps so completed commands are not replayed and
     * unacknowledged pending commands keep retrying.
     */
    applyGatewayIdentity(instance) {
        const next = {
            instanceId: instance.instanceId,
            pid: instance.pid,
            port: instance.port,
            bridgeToken: instance.bridgeToken,
        };
        const previous = this.lastGatewayIdentity;
        if (previous !== undefined
            && (previous.instanceId !== next.instanceId
                || previous.pid !== next.pid
                || previous.port !== next.port
                || previous.bridgeToken !== next.bridgeToken)) {
            this.pendingControls.clear();
            this.completedCommands.clear();
            // The design-approved LAN registry copy is per-gateway-instance state too.
            this.lanListener?.clearRegistry();
            // A 根修：gateway 实例变更 → 注册表快照作废（跨实例不回载——新实例的注册表
            // 语义不同源；gateway 重启本身即全量重配对场景）。
            this.registryPersistence?.clear();
            this.registryHydratedFor = '';
            this.log({ event: 'control', result: 'gateway_changed_reset' });
            this.notifyGatewayRestarted();
        }
        this.lastGatewayIdentity = next;
        // A 根修：同 gateway 实例首次发现时回载注册表快照（bridge 重启自动恢复——
        // device.register 已被 gateway ack 删除、无重发路径，落盘是唯一水合源）。
        if (this.registryPersistence !== undefined && this.registryHydratedFor !== next.instanceId) {
            const entries = this.registryPersistence.load(next.instanceId);
            const hydrated = this.lanListener?.loadRegistryEntries(entries) ?? 0;
            this.registryHydratedFor = next.instanceId;
            if (hydrated > 0) {
                this.log({ event: 'control', result: 'registry_hydrated', routeId: `gw:${shortHash(next.instanceId)}` });
            }
        }
    }
    /**
     * I-01：同一次 gateway 变更周期只向已认证 LAN 连接通知一次 gateway_restarted。
     * 401/403 与 discovery identity change 并发到达时共享该布尔闸门；新会话
     * online 后清零，供下一次真实重建再通知。通知之后新认证的 LAN 连接不补发
     * （其首次设备域帧由 gateway 的 session_absent/rekey_required 显式码覆盖）。
     */
    notifyGatewayRestarted() {
        if (!this.config.sessionErrorCodesEnable)
            return;
        if (this.gatewayRestartNotified)
            return;
        this.gatewayRestartNotified = true;
        const epoch = ++this.gatewayRestartEpoch;
        const sent = this.lanListener?.notifyGatewayRestarted(epoch) ?? 0;
        if (sent > 0) {
            this.log({ event: 'lan', result: 'gateway_restarted_notified', routeId: `n${String(sent)}` });
        }
    }
    /** I-01：gateway HTTP unauthorized → 通知已认证 LAN 连接、显式处理在途/排队帧并发起会话重建。 */
    async handleGatewayUnauthorized(session, inFlight) {
        if (!this.config.sessionErrorCodesEnable) {
            // 开关关闭：保持旧行为（同步 endSession；不挂起等待写回调）。
            this.endSession(session, 'gateway_restarted');
            return;
        }
        this.notifyGatewayRestarted();
        await this.failQueuedFramesOnGatewayRestart(session, inFlight);
        this.endSession(session, 'gateway_restarted');
    }
    /**
     * I-01/F-2：401/403 时在途帧与队列中的设备域帧不静默丢失：逐设备一次性显式
     * 发送 gateway_restarted（仅 d: 且非 pairing），随后清空队列。旧 E2E 密文不
     * 跨 gateway 重启重放（重握手后由设备重新发起）；pair/无路由帧不获三码。
     */
    async failQueuedFramesOnGatewayRestart(session, inFlight) {
        if (!this.config.sessionErrorCodesEnable)
            return;
        const routes = new Set();
        const collect = (item) => {
            if (item.pairingId !== undefined)
                return;
            const routeId = item.routeId;
            if (routeId === undefined || !routeId.startsWith('d:'))
                return;
            if (!safeId(routeId.slice(2)))
                return;
            routes.add(routeId);
        };
        // F-2 并发：发送错误期间 session 尚未 ended，新 relay 帧可能到达；期间新 d: 帧
        // 被 onRelayMessage 记入 restartLateRoutes，且 loop 在每次 await 发送后继续排空
        // 队列/inFlight，直到稳定为空，避免“发错误期间新入队帧”被 endSession 后静默丢弃。
        session.gatewayRestartDraining = true;
        let pendingInFlight = inFlight;
        for (;;) {
            // ack/poll/discovery 先触发 unauthorized 时没有 queueWorker 的 item 参数，
            // 必须共享读取 session.inFlight，才能把在途设备帧一并显式失败。
            const live = session.inFlight;
            if (live !== undefined)
                collect(live);
            session.inFlight = undefined;
            if (pendingInFlight !== undefined) {
                collect(pendingInFlight);
                pendingInFlight = undefined;
            }
            for (const late of session.restartLateRoutes) {
                if (late.startsWith('d:') && safeId(late.slice(2)))
                    routes.add(late);
            }
            session.restartLateRoutes.clear();
            for (;;) {
                const next = session.queue.dequeue(this.now());
                if (next === undefined)
                    break;
                collect(next);
            }
            for (const routeId of routes) {
                if (session.restartErrorRoutes.has(routeId))
                    continue;
                session.restartErrorRoutes.add(routeId);
                await this.sendRelayDeviceSessionError(session, routeId, 'gateway_restarted');
            }
            if (session.queue.size === 0
                && session.restartLateRoutes.size === 0
                && session.inFlight === undefined) {
                break;
            }
        }
    }
    /**
     * I-01：发送 bridge.route(d:) 内层固定三码 error，并等待写回调后再终结会话。
     * 日志使用固定 routeId:'session_error'，不输出 deviceId/routeId 明文。
     */
    sendRelayDeviceSessionError(session, routeId, code) {
        const ws = session.ws;
        if (ws === undefined || ws.readyState !== WebSocket.OPEN)
            return Promise.resolve();
        const inner = JSON.stringify(buildDeviceSessionErrorFrame(code));
        const wrapper = JSON.stringify({ v: 1, t: 'bridge.route', to: routeId, frame: inner });
        const bytes = Buffer.byteLength(wrapper, 'utf8');
        if (bytes > this.config.maxFrameBytes)
            return Promise.resolve();
        return new Promise((resolve) => {
            let settled = false;
            const finish = () => {
                if (settled)
                    return;
                settled = true;
                resolve();
            };
            try {
                ws.send(wrapper, (error) => {
                    if (!error) {
                        this.log({ event: 'forward', result: 'error_frame', connectionId: session.connectionId, routeId: 'session_error', bytes });
                    }
                    finish();
                });
            }
            catch {
                finish();
                return;
            }
            const timer = setTimeout(finish, 100);
            timer.unref();
        });
    }
    /** I-01：把该排队帧对应的 gateway 三码错误通过 relay（bridge.route → 内层 t:"error"）发回设备。 */
    async sendQueuedSessionError(session, item, errors) {
        if (!this.config.sessionErrorCodesEnable)
            return;
        if (item.pairingId !== undefined)
            return;
        const routeId = item.routeId;
        if (routeId === undefined || !routeId.startsWith('d:'))
            return;
        if (!safeId(routeId.slice(2)))
            return;
        const code = firstMappedSessionError(errors);
        if (code === undefined)
            return;
        // 使用统一 error 发送器：日志固定 session_error，不把 deviceId 写入 forward 日志。
        await this.sendRelayDeviceSessionError(session, routeId, code);
    }
    /** A 根修：device.register/revoke 水合后原子落盘快照（失败仅日志，不影响信令主链）。 */
    persistRegistrySnapshot() {
        if (this.registryPersistence === undefined || this.lanListener === undefined)
            return;
        if (this.lastGatewayIdentity === undefined)
            return;
        const ok = this.registryPersistence.save(this.lastGatewayIdentity.instanceId, this.lanListener.registryEntries());
        if (!ok) {
            this.log({ event: 'control', result: 'registry_persist_failed' });
        }
    }
    async waitForDiscovery() {
        while (!this.stopping) {
            const result = await discoverGateway({
                instanceFile: this.config.instanceFile,
                profileId: this.config.profileId,
                probe: this.probe,
                httpTimeoutMs: this.config.httpTimeoutMs,
            });
            if (result.ok) {
                this.log({ event: 'discovery', result: 'ok' });
                return result;
            }
            this.log({ event: 'discovery', result: result.reason });
            await this.wait(this.config.discoveryRetryMs);
        }
        return undefined;
    }
    createSession(discovered) {
        const connectionId = `bc_${randomBytes(9).toString('base64url')}`;
        let resolveEnd = () => undefined;
        const endedPromise = new Promise((resolve) => { resolveEnd = resolve; });
        let resolveEstablish = () => undefined;
        const establish = new Promise((resolve) => { resolveEstablish = resolve; });
        return {
            connectionId,
            instance: discovered.instance,
            gateway: new GatewayHttpClient({
                port: discovered.instance.port,
                bridgeToken: discovered.instance.bridgeToken,
                httpTimeoutMs: this.config.httpTimeoutMs,
                transportTimeoutMs: this.config.transportTimeoutMs,
                maxFrameBytes: this.config.maxFrameBytes,
            }),
            queue: new BoundedFrameQueue(this.config.queue, this.now),
            endedPromise,
            resolveEnd,
            resolveEstablish,
            establish,
            authenticated: false,
            ended: false,
            awaitingPong: false,
            missedPongs: 0,
            unhealthyChecks: 0,
            watchdogBusy: false,
            polling: false,
            controlBusy: false,
            restartErrorRoutes: new Set(),
            inFlight: undefined,
            gatewayRestartDraining: false,
            restartLateRoutes: new Set(),
        };
    }
    async runSession(discovered) {
        const session = this.createSession(discovered);
        this.activeSession = session;
        const authenticated = await this.establishSession(session);
        if (!authenticated || session.ended) {
            this.endSession(session, 'auth_failed');
            await session.endedPromise;
            if (this.activeSession === session)
                this.activeSession = undefined;
            return { authenticated: false };
        }
        this.startSessionTimers(session);
        this.log({ event: 'session', result: 'online', connectionId: session.connectionId });
        this.gatewayRestartNotified = false;
        void this.queueWorker(session).catch(() => {
            this.log({ event: 'worker', result: 'error', connectionId: session.connectionId });
            this.endSession(session, 'worker_error');
        });
        void this.pollCommands(session).catch(() => {
            this.log({ event: 'commands', result: 'error', connectionId: session.connectionId });
        });
        void this.processPendingControls(session).catch(() => {
            this.log({ event: 'control', result: 'error', connectionId: session.connectionId });
        });
        await session.endedPromise;
        if (this.activeSession === session)
            this.activeSession = undefined;
        return { authenticated: true };
    }
    establishSession(session) {
        const wsUrl = bridgeWsUrl(this.config.relayUrl);
        const ws = new WebSocket(wsUrl, {
            handshakeTimeout: this.config.connectTimeoutMs,
            maxPayload: Math.min(64 * 1024 * 1024, this.config.maxFrameBytes + 1024 * 1024),
            perMessageDeflate: false,
        });
        session.ws = ws;
        this.attempts += 1;
        session.authTimer = setTimeout(() => {
            if (session.ended)
                return;
            this.log({ event: 'auth', result: 'timeout', connectionId: session.connectionId });
            this.endSession(session, 'auth_timeout');
        }, this.config.authTimeoutMs);
        session.authTimer.unref();
        ws.on('open', () => {
            this.log({ event: 'connection_open', result: 'ok', connectionId: session.connectionId });
            try {
                ws.send(JSON.stringify({
                    v: 1,
                    t: 'bridge.hello',
                    bridgeId: this.config.bridgeId,
                    token: this.config.bridgeToken,
                }));
            }
            catch {
                this.endSession(session, 'hello_send_failed');
            }
        });
        ws.on('message', (data, isBinary) => {
            this.onRelayMessage(session, data, isBinary);
        });
        ws.on('pong', () => {
            session.awaitingPong = false;
            session.missedPongs = 0;
        });
        ws.on('close', () => {
            if (!session.ended)
                this.endSession(session, 'relay_closed');
        });
        ws.on('error', () => {
            this.log({ event: 'socket_error', result: 'error', connectionId: session.connectionId });
        });
        return session.establish;
    }
    startSessionTimers(session) {
        if (this.config.heartbeatIntervalMs > 0) {
            session.heartbeatTimer = setInterval(() => this.heartbeat(session), this.config.heartbeatIntervalMs);
            session.heartbeatTimer.unref();
        }
        session.watchdogTimer = setInterval(() => { void this.checkDiscovery(session); }, this.config.discoveryWatchIntervalMs);
        session.watchdogTimer.unref();
        session.pollTimer = setInterval(() => { void this.pollCommands(session); }, this.config.commandPollMs);
        session.pollTimer.unref();
        session.controlTimer = setInterval(() => { void this.processPendingControls(session); }, this.config.controlRetryMs);
        session.controlTimer.unref();
    }
    endSession(session, reason) {
        if (session.ended)
            return;
        session.ended = true;
        if (session.authTimer !== undefined) {
            clearTimeout(session.authTimer);
            session.authTimer = undefined;
        }
        if (session.heartbeatTimer !== undefined) {
            clearInterval(session.heartbeatTimer);
            session.heartbeatTimer = undefined;
        }
        if (session.watchdogTimer !== undefined) {
            clearInterval(session.watchdogTimer);
            session.watchdogTimer = undefined;
        }
        if (session.pollTimer !== undefined) {
            clearInterval(session.pollTimer);
            session.pollTimer = undefined;
        }
        if (session.controlTimer !== undefined) {
            clearInterval(session.controlTimer);
            session.controlTimer = undefined;
        }
        const wake = session.queueWake;
        session.queueWake = undefined;
        wake?.();
        session.resolveEstablish(false);
        if (session.ws !== undefined) {
            try {
                session.ws.terminate();
            }
            catch {
                // Already closed or still connecting.
            }
        }
        // Any command not yet acknowledged by the gateway will be re-sent to the
        // next relay session after re-connect (relay state is memory-only).
        for (const pending of this.pendingControls.values()) {
            if (pending.ackDone)
                continue;
            pending.relayAcked = false;
            pending.nextSendAt = 0;
            pending.nextAckAttemptAt = 0;
        }
        this.log({ event: 'session', result: reason, connectionId: session.connectionId });
        session.resolveEnd({ authenticated: session.authenticated, reason });
    }
    heartbeat(session) {
        if (session.ended || session.ws === undefined || session.ws.readyState !== WebSocket.OPEN)
            return;
        if (session.awaitingPong) {
            session.missedPongs += 1;
            if (session.missedPongs >= this.config.heartbeatMissLimit) {
                this.log({ event: 'heartbeat', result: 'timeout', connectionId: session.connectionId });
                this.endSession(session, 'heartbeat_timeout');
                return;
            }
        }
        session.awaitingPong = true;
        try {
            session.ws.ping();
        }
        catch {
            this.endSession(session, 'heartbeat_failed');
        }
    }
    extractFrameMeta(raw) {
        const obj = parseJsonObject(raw.toString('utf8'));
        return obj === null ? {} : routeInfoFromObject(obj);
    }
    onRelayMessage(session, data, isBinary) {
        if (session.ended)
            return;
        const raw = rawDataToBuffer(data);
        if (raw.length > this.config.maxFrameBytes) {
            this.log({ event: 'relay_frame', result: 'too_large', connectionId: session.connectionId, bytes: raw.length });
            return;
        }
        if (isBinary) {
            this.log({ event: 'relay_frame', result: 'binary_ignored', connectionId: session.connectionId, bytes: raw.length });
            return;
        }
        const obj = parseJsonObject(raw.toString('utf8'));
        if (obj === null) {
            this.log({ event: 'relay_frame', result: 'invalid_json', connectionId: session.connectionId, bytes: raw.length });
            return;
        }
        if (!session.authenticated) {
            if (obj.t === 'bridge.welcome') {
                session.authenticated = true;
                // R9-04 方案 D：保存 relay 观测到的公网 IP（校验合法性；仅 IP，端口用 62308）。
                const observed = parseObservedPublicIp(obj.observedPublicIp);
                if (observed !== undefined) {
                    session.observedPublicIp = observed;
                    this.log({ event: 'srflx', result: 'observed_public_ip_saved', connectionId: session.connectionId });
                }
                if (session.authTimer !== undefined) {
                    clearTimeout(session.authTimer);
                    session.authTimer = undefined;
                }
                this.log({ event: 'auth', result: 'ok', connectionId: session.connectionId });
                session.resolveEstablish(true);
                return;
            }
            if (obj.t === 'error') {
                const code = isSafeErrorCode(obj.code) ? obj.code : 'error';
                this.log({ event: 'auth', result: code, connectionId: session.connectionId });
                this.endSession(session, 'auth_rejected');
                return;
            }
            this.log({ event: 'auth', result: 'unexpected_frame', connectionId: session.connectionId });
            this.endSession(session, 'auth_failed');
            return;
        }
        if (obj.t === 'bridge.welcome')
            return;
        if (obj.t === 'error') {
            this.handleRelayError(session, obj);
            return;
        }
        if (obj.t === 'pair.offered' || obj.t === 'device.registered' || obj.t === 'device.revoked') {
            this.handleRelayAck(session, obj);
            return;
        }
        if (obj.t === 'e2e' || obj.t === 'pair' || obj.t === 'hs' || obj.t === 'ctrl') {
            const meta = routeInfoFromObject(obj);
            if (session.gatewayRestartDraining) {
                // I-01 F-2 并发窗口：错误发送期间新到的设备域帧不直接进（可能随后被丢弃的）队列；
                // 记录路由交由 failQueuedFramesOnGatewayRestart 的排空循环统一补发一次 gateway_restarted。
                if (meta.routingId !== undefined && meta.routingId.startsWith('d:') && safeId(meta.routingId.slice(2))) {
                    session.restartLateRoutes.add(meta.routingId);
                }
                this.log({ event: 'relay_frame', result: 'gateway_restart_draining', connectionId: session.connectionId, bytes: raw.length });
                return;
            }
            const enqueued = session.queue.enqueue(raw, {
                ...(meta.pairingId === undefined ? {} : { pairingId: meta.pairingId }),
                ...(meta.routingId === undefined ? {} : { routeId: meta.routingId }),
            }, this.now());
            if (enqueued) {
                session.queueWake?.();
            }
            else {
                this.log({
                    event: 'queue',
                    result: 'full_or_expired',
                    connectionId: session.connectionId,
                    bytes: raw.length,
                    ...(meta.routingId === undefined ? {} : { routeId: meta.routingId }),
                });
            }
            return;
        }
        this.log({ event: 'relay_frame', result: 'ignored', connectionId: session.connectionId });
    }
    handleRelayError(session, obj) {
        const code = isSafeErrorCode(obj.code) ? obj.code : 'error';
        this.log({ event: 'relay_error', result: code, connectionId: session.connectionId });
        const ref = typeof obj.ref === 'string' && safeId(obj.ref) ? obj.ref : undefined;
        if (ref === undefined)
            return;
        for (const pending of this.pendingControls.values()) {
            if (pending.ref !== ref)
                continue;
            const retryable = obj.retryable === true;
            if (retryable) {
                const retryAfter = typeof obj.retryAfterMs === 'number' && Number.isFinite(obj.retryAfterMs)
                    ? Math.max(0, Math.floor(obj.retryAfterMs))
                    : this.config.controlRetryMs;
                pending.nextSendAt = this.now() + Math.max(this.config.controlRetryMs, retryAfter);
            }
            else {
                // The gateway's /bridge/ack has no failure status; leave the command unacked and stop
                // resending it locally so it expires naturally in the gateway queue.
                pending.failed = true;
                this.log({ event: 'control', result: code, connectionId: session.connectionId, routeId: pending.routeId });
            }
        }
    }
    handleRelayAck(session, obj) {
        const ref = obj.t === 'pair.offered'
            ? obj.pairingId
            : obj.t === 'device.registered' || obj.t === 'device.revoked'
                ? obj.deviceId
                : undefined;
        if (typeof ref !== 'string' || !safeId(ref))
            return;
        for (const pending of this.pendingControls.values()) {
            if (pending.ref !== ref)
                continue;
            pending.relayAcked = true;
            pending.nextAckAttemptAt = 0;
            void this.ackAndComplete(session, pending);
        }
    }
    addPending(command) {
        if (this.pendingControls.has(command.seq) || this.completedCommands.has(command.seq))
            return undefined;
        if (this.pendingControls.size >= 512) {
            this.log({ event: 'control', result: 'pending_full' });
            return undefined;
        }
        const ref = commandRef(command);
        if (!safeId(ref)) {
            this.log({ event: 'control', result: 'invalid_ref' });
            return undefined;
        }
        const now = this.now();
        let expiresAt = typeof command.expiresAt === 'number' && command.expiresAt > 0
            ? command.expiresAt
            : command.type === 'pair.offer' && typeof command.exp === 'number'
                ? command.exp * 1000
                : now + (command.type === 'pair.offer' ? 300_000 : this.config.commandTtlMs);
        if (expiresAt <= now)
            expiresAt = now + 1;
        const pending = {
            command,
            ref,
            routeId: commandRoute(command),
            expiresAt,
            nextSendAt: 0,
            nextAckAttemptAt: 0,
            relayAcked: false,
            ackDone: false,
            acking: false,
            failed: false,
        };
        this.pendingControls.set(command.seq, pending);
        return pending;
    }
    markCompleted(seq) {
        this.completedCommands.add(seq);
        if (this.completedCommands.size > 2048) {
            const oldest = this.completedCommands.values().next().value;
            if (typeof oldest === 'number')
                this.completedCommands.delete(oldest);
        }
        this.pendingControls.delete(seq);
    }
    sendControl(session, pending) {
        const ws = session.ws;
        if (ws === undefined || ws.readyState !== WebSocket.OPEN)
            return false;
        const command = pending.command;
        let frame;
        if (command.type === 'pair.offer') {
            const remainingMs = Math.max(0, pending.expiresAt - this.now());
            frame = {
                v: 1,
                t: 'pair.offer',
                pairingId: command.pairingId,
                ttlSeconds: Math.max(1, Math.ceil(remainingMs / 1000)),
            };
        }
        else if (command.type === 'device.register') {
            frame = {
                v: 1,
                t: 'device.register',
                deviceId: command.deviceId,
                tokenHash: command.relayTokenHash,
                ...(command.deviceName === undefined || command.deviceName === ''
                    ? {}
                    : { metadata: { deviceName: command.deviceName } }),
            };
        }
        else {
            frame = { v: 1, t: 'device.revoke', deviceId: command.deviceId };
        }
        try {
            ws.send(JSON.stringify(frame));
            this.log({
                event: 'control',
                result: command.type === 'pair.offer' ? 'offer' : command.type === 'device.register' ? 'register' : 'revoke',
                connectionId: session.connectionId,
                routeId: pending.routeId,
            });
            return true;
        }
        catch {
            return false;
        }
    }
    async processPendingControls(session) {
        if (session.ended || !session.authenticated || session.controlBusy)
            return;
        session.controlBusy = true;
        try {
            const now = this.now();
            for (const pending of [...this.pendingControls.values()]) {
                if (session.ended)
                    return;
                if (pending.ackDone)
                    continue;
                if (now >= pending.expiresAt) {
                    if (pending.relayAcked) {
                        // The relay accepted it; only the local ack is outstanding. Stop retrying after expiry.
                        this.log({ event: 'control', result: 'ack_expired', connectionId: session.connectionId, routeId: pending.routeId });
                    }
                    else {
                        this.log({ event: 'control', result: 'expired', connectionId: session.connectionId, routeId: pending.routeId });
                    }
                    this.markCompleted(pending.command.seq);
                    continue;
                }
                if (pending.failed)
                    continue;
                if (pending.relayAcked) {
                    if (now >= pending.nextAckAttemptAt) {
                        await this.ackAndComplete(session, pending);
                    }
                    continue;
                }
                if (now >= pending.nextSendAt) {
                    this.sendControl(session, pending);
                    pending.nextSendAt = now + this.config.controlRetryMs;
                }
            }
        }
        finally {
            session.controlBusy = false;
        }
    }
    async ackAndComplete(session, pending) {
        if (pending.acking || pending.ackDone || session.ended)
            return;
        pending.acking = true;
        try {
            const result = await session.gateway.ack([pending.command.seq]);
            if (result.ok) {
                // The session may have ended (and command state been reset for a new
                // gateway instance) while the ack was in flight. Do not let a stale
                // session re-add its seq to the replacement gateway's dedupe set.
                if (session.ended)
                    return;
                pending.ackDone = true;
                this.markCompleted(pending.command.seq);
                this.log({
                    event: 'command_ack',
                    result: 'ok',
                    connectionId: session.connectionId,
                    routeId: pending.routeId,
                });
            }
            else if (result.reason === 'unauthorized') {
                pending.nextAckAttemptAt = this.now() + this.config.controlRetryMs;
                await this.handleGatewayUnauthorized(session);
            }
            else {
                pending.nextAckAttemptAt = this.now() + this.config.controlRetryMs;
                this.log({
                    event: 'command_ack',
                    result: result.reason ?? 'error',
                    connectionId: session.connectionId,
                    routeId: pending.routeId,
                });
            }
        }
        finally {
            pending.acking = false;
        }
    }
    async pollCommands(session) {
        if (session.ended || !session.authenticated || session.polling)
            return;
        session.polling = true;
        try {
            const result = await session.gateway.fetchCommands();
            if (session.ended)
                return;
            if (!result.ok) {
                if (result.reason === 'unauthorized') {
                    await this.handleGatewayUnauthorized(session);
                }
                else {
                    this.log({ event: 'commands', result: result.reason ?? 'error', connectionId: session.connectionId });
                }
                return;
            }
            for (const command of result.commands) {
                if (this.completedCommands.has(command.seq) || this.pendingControls.has(command.seq))
                    continue;
                this.addPending(command);
                // design-approved: keep the LAN device registry hash copy in sync from the same
                // gateway-issued commands that drive relay device.register/revoke.
                const applied = this.lanListener?.applyCommand(command);
                // A 根修：注册表变化即落盘（bridge 重启后可回载；pair.offer 等命令不触发）。
                if (applied === 'registered' || applied === 'revoked') {
                    this.persistRegistrySnapshot();
                }
            }
            void this.processPendingControls(session);
        }
        finally {
            session.polling = false;
        }
    }
    async checkDiscovery(session) {
        if (session.ended || session.watchdogBusy)
            return;
        session.watchdogBusy = true;
        try {
            const result = await discoverGateway({
                instanceFile: this.config.instanceFile,
                profileId: this.config.profileId,
                probe: this.probe,
                httpTimeoutMs: this.config.httpTimeoutMs,
            });
            if (session.ended)
                return;
            if (!result.ok) {
                this.log({ event: 'discovery', result: result.reason, connectionId: session.connectionId });
                // `health_unreachable` alone is inconclusive: a live Host can miss the
                // probe while its event loop is stalled (e.g. first provider load). Only
                // `gatewayUnhealthyLimit` consecutive health failures invalidate the
                // session. Everything else (PID/port/command line gone, instance file
                // changed, health mismatch) is still a first-strike `gateway_invalid`.
                // lan-flap 根修（2027-01-01）：`probe_unavailable`（wmic/PowerShell/netstat
                // 探测手段失败）同样不具结论性——高负载下探测双败 ≠ Host 死亡。与
                // health_unreachable 同策略：连续 gatewayUnhealthyLimit 次才判定；
                // PID/端口/命令行的确定性失败仍首击。
                if (result.reason === 'health_unreachable' || result.reason === 'probe_unavailable') {
                    session.unhealthyChecks += 1;
                    if (session.unhealthyChecks < this.config.gatewayUnhealthyLimit)
                        return;
                }
                this.endSession(session, 'gateway_invalid');
                return;
            }
            session.unhealthyChecks = 0;
            const current = session.instance;
            if (result.instance.instanceId !== current.instanceId
                || result.instance.port !== current.port
                || result.instance.pid !== current.pid
                || result.instance.bridgeToken !== current.bridgeToken) {
                this.log({ event: 'discovery', result: 'changed', connectionId: session.connectionId });
                await this.handleGatewayUnauthorized(session);
            }
        }
        finally {
            session.watchdogBusy = false;
        }
    }
    waitForQueue(session, ms) {
        if (session.ended)
            return Promise.resolve();
        return new Promise((resolve) => {
            let done = false;
            const finish = () => {
                if (done)
                    return;
                done = true;
                clearTimeout(timer);
                if (session.queueWake === finish)
                    session.queueWake = undefined;
                resolve();
            };
            const timer = setTimeout(finish, ms);
            timer.unref();
            session.queueWake = finish;
        });
    }
    sendRawRelayFrame(session, frame, logRouteId) {
        const ws = session.ws;
        if (ws === undefined || ws.readyState !== WebSocket.OPEN || session.ended) {
            this.log({ event: 'forward', result: 'relay_offline', connectionId: session.connectionId, bytes: Buffer.byteLength(frame, 'utf8') });
            return;
        }
        const bytes = Buffer.byteLength(frame, 'utf8');
        if (bytes > this.config.maxFrameBytes) {
            this.log({ event: 'forward', result: 'too_large', connectionId: session.connectionId, bytes });
            return;
        }
        const meta = this.extractFrameMeta(Buffer.from(frame, 'utf8'));
        const routeId = meta.routingId ?? logRouteId;
        try {
            ws.send(frame);
            this.log({
                event: 'forward',
                result: 'ok',
                connectionId: session.connectionId,
                bytes,
                ...(routeId === undefined ? {} : { routeId }),
            });
        }
        catch {
            this.log({ event: 'forward', result: 'send_failed', connectionId: session.connectionId, bytes });
        }
    }
    /**
     * Send a gateway-produced frame to the relay. Outer frames with an explicit
     * `to`/pairingId are forwarded as-is; route-less reconnect frames (`hs`/`ctrl`)
     * are wrapped in a relay `bridge.route` envelope using the target of the
     * request that produced them, and the relay forwards `frame` unchanged.
     */
    sendGatewayFrame(session, frame, item) {
        const parsed = parseJsonObject(frame);
        if (parsed === null) {
            this.log({ event: 'forward', result: 'invalid_frame', connectionId: session.connectionId, bytes: Buffer.byteLength(frame, 'utf8') });
            return;
        }
        const meta = routeInfoFromObject(parsed);
        const hasExplicitRoute = (parsed.t === 'e2e' && typeof parsed.to === 'string'
            && (parsed.to.startsWith('d:') || parsed.to.startsWith('pair:')))
            || (parsed.t === 'pair' && safeId(parsed.pairingId));
        if (hasExplicitRoute) {
            this.sendRawRelayFrame(session, frame);
            return;
        }
        const target = item.routeId?.startsWith('d:')
            ? item.routeId
            : item.pairingId !== undefined
                ? `pair:${item.pairingId}`
                : undefined;
        if (target === undefined) {
            this.log({ event: 'forward', result: 'no_route', connectionId: session.connectionId, bytes: Buffer.byteLength(frame, 'utf8') });
            return;
        }
        const wrapper = JSON.stringify({ v: 1, t: 'bridge.route', to: target, frame });
        const wrapperBytes = Buffer.byteLength(wrapper, 'utf8');
        if (wrapperBytes > this.config.maxFrameBytes) {
            this.log({ event: 'forward', result: 'too_large', connectionId: session.connectionId, bytes: wrapperBytes });
            return;
        }
        const logRouteId = target.startsWith('pair:') ? `pair:${shortHash(target.slice(5))}` : target;
        this.sendRawRelayFrame(session, wrapper, logRouteId);
    }
    async queueWorker(session) {
        while (!session.ended && !session.gatewayRestartDraining) {
            const item = session.queue.dequeue(this.now());
            if (item === undefined) {
                await this.waitForQueue(session, 50);
                continue;
            }
            session.inFlight = item;
            let result;
            try {
                result = await session.gateway.transport(item.raw, {
                    connectionId: session.connectionId,
                });
            }
            finally {
                if (session.inFlight === item)
                    session.inFlight = undefined;
            }
            if (session.ended || session.gatewayRestartDraining)
                break;
            if (result.ok) {
                this.log({
                    event: 'transport',
                    result: result.errors > 0 ? 'partial' : 'ok',
                    connectionId: session.connectionId,
                    bytes: item.raw.length,
                    ...(item.routeId === undefined ? {} : { routeId: item.routeId }),
                });
                for (const frame of result.frames)
                    this.sendGatewayFrame(session, frame, item);
                await this.sendQueuedSessionError(session, item, result.errorDetails);
                continue;
            }
            if (result.reason === 'unauthorized') {
                this.log({ event: 'transport', result: 'unauthorized', connectionId: session.connectionId });
                await this.handleGatewayUnauthorized(session, item);
                break;
            }
            if (result.reason === 'unavailable' || result.reason === 'invalid_response') {
                this.log({
                    event: 'transport',
                    result: result.reason,
                    connectionId: session.connectionId,
                    bytes: item.raw.length,
                    ...(item.routeId === undefined ? {} : { routeId: item.routeId }),
                });
                continue;
            }
            if (session.queue.requeueFront(item, this.now())) {
                this.log({
                    event: 'transport',
                    result: result.reason ?? 'retry',
                    connectionId: session.connectionId,
                    bytes: item.raw.length,
                    ...(item.routeId === undefined ? {} : { routeId: item.routeId }),
                });
                await this.wait(this.config.gatewayRetryMs);
            }
            else {
                this.log({
                    event: 'transport',
                    result: 'expired',
                    connectionId: session.connectionId,
                    bytes: item.raw.length,
                    ...(item.routeId === undefined ? {} : { routeId: item.routeId }),
                });
            }
        }
    }
}
