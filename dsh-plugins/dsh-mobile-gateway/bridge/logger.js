/** Allowlist-only logger: no frames, tokens, pairing ids, method names or full paths. */
export function createBridgeLogger(sink) {
    return (entry) => {
        const clean = {
            ts: new Date().toISOString(),
            component: 'bridge',
            event: entry.event.slice(0, 64),
            result: entry.result.slice(0, 64),
        };
        const view = clean;
        if (typeof entry.bytes === 'number' && Number.isFinite(entry.bytes) && entry.bytes >= 0)
            view.bytes = Math.floor(entry.bytes);
        if (typeof entry.connectionId === 'string' && entry.connectionId.length <= 128)
            view.connectionId = entry.connectionId;
        if (typeof entry.routeId === 'string' && entry.routeId.length <= 160)
            view.routeId = entry.routeId;
        // B 热修（2026-12-22）：归因字段白名单放行（unknown_device/token_mismatch/
        // invalid_hello 等枚举值，不含凭据/帧内容）。
        if (typeof entry.reason === 'string' && entry.reason.length <= 64)
            view.reason = entry.reason;
        sink(view);
    };
}
export function stdoutLogSink(entry) {
    process.stdout.write(`${JSON.stringify(entry)}\n`);
}
