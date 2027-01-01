/**
 * mock/gateway-source-map.mjs — 本地 mock：gateway source-map 查询接口（联调前用）。
 *
 * 接口约定（以 gateway 0.2.7 实装为权威；管理面路由，鉴权/可达性按现状核对）：
 *
 *   GET {gateway-base}/dsh-mobile/v1/manage/source-map?sessionId=<id>
 *   → 200 application/json
 *     {
 *       v: 1,                    // 协议版本
 *       sessionId?: string,      // 回显请求的会话 id（可选）
 *       entries: [               // 该会话"手机端发出"的条目全集（可为空数组）
 *         { requestId: string, deviceId: string, ts: number }
 *       ]
 *     }
 *
 *   失败语义：任何非 200 / 非 JSON / v !== 1 / entries 缺失，
 *   消费方（dsh-source-indicator host 半区）一律降级为空集 + gateway:'unavailable'，
 *   UI 静默无图标 —— 兼容性红线：source 是可选数据，缺失即静默。
 *
 * 0.1.1 起消费方在请求上携带 `Authorization: Bearer <token>`（token 来自
 * gateway adminTokenFile，本 mock 不关心其来源与值）；本 mock 可选地强制
 * 鉴权（`new MockGateway({ requiredToken })`）：头不匹配 → 401
 * `{ ok:false, reason:'unauthorized' }`（管理面 401 分支），匹配 → 200。
 * 测试里的 token 值一律是 MOCK 值（如 TESTTOKEN123），绝不使用真实凭据。
 *
 * 本文件仅用于本地自测（node --test），不依赖真实 DSH / 真实 gateway；
 * 标注：MOCK 数据。联调时以 gateway 0.2.7 实际实现为权威，形状一致则零改动。
 */

/** 接口路径常量（host 半区同值，测试断言用）。 */
export const GATEWAY_SOURCE_MAP_PATH = '/dsh-mobile/v1/manage/source-map'

/**
 * MOCK 存储库：sessionId → 手机端条目全集（{requestId, deviceId, ts}）。
 */
export class MockGateway {
  /**
   * @param {{ requiredToken?: string | null }} [options] `requiredToken` 给出时
   *   强制 `Authorization: Bearer <requiredToken>`（401/200 两分支可测）。
   */
  constructor(options) {
    const opts = options === undefined || options === null ? {} : options
    /** null = 不强制鉴权（旧用法兼容）；字符串 = 强制 Bearer 匹配。 */
    this.requiredToken = typeof opts.requiredToken === 'string' ? opts.requiredToken : null
    /** @type {Map<string, Array<{ requestId: string, deviceId: string, ts: number }>>} */
    this.store = new Map()
    /** 统计调用，测试断言用。 */
    this.calls = []
    /** fetch 层看到的 Authorization 头原值；未携带记 'none'（测试断言用）。 */
    this.authSeen = []
  }

  /** 登记一个会话的 mobile 条目集（也接受纯 requestId 字符串的便捷写法）。 */
  register(sessionId, entries) {
    const normalized = entries.map((entry) =>
      typeof entry === 'string'
        ? { requestId: entry, deviceId: 'MOCK-DEVICE', ts: 0 }
        : entry,
    )
    this.store.set(sessionId, normalized)
    return this
  }

  /**
   * 接口实现：与真实 gateway 相同的响应形状。
   * @param {string} sessionId
   * @returns {{ v: number, sessionId: string, entries: Array<{ requestId: string, deviceId: string, ts: number }> }}
   */
  handleQuery(sessionId) {
    this.calls.push({ sessionId, at: Date.now() })
    const entries = this.store.get(String(sessionId))
    return {
      v: 1,
      sessionId: String(sessionId),
      entries: entries === undefined ? [] : entries,
    }
  }

  /**
   * 适配为 fetchImpl —— 直接喂给 host 半区的
   * queryGatewaySourceMap / resolveSourceMap（`fetchImpl` 注入点）。
   * @returns {Function}
   */
  fetchImpl() {
    const self = this
    return async function mockFetch(url, init) {
      const headers = init === undefined || init === null ? undefined : init.headers
      let auth = 'none'
      if (headers !== undefined && headers !== null) {
        const raw = typeof headers.get === 'function'
          ? (headers.get('authorization') || '')
          : (headers.Authorization !== undefined ? headers.Authorization : (headers.authorization || ''))
        if (typeof raw === 'string' && raw !== '') auth = raw
      }
      self.authSeen.push(auth)
      const parsed = new URL(String(url), 'http://mock.local')
      if (parsed.pathname !== GATEWAY_SOURCE_MAP_PATH) {
        return { ok: false, status: 404, json: async () => ({ ok: false, reason: 'unknown-route' }) }
      }
      if (self.requiredToken !== null && auth !== 'Bearer ' + self.requiredToken) {
        return { ok: false, status: 401, json: async () => ({ ok: false, reason: 'unauthorized' }) }
      }
      const sessionId = parsed.searchParams.get('sessionId') || ''
      return { ok: true, status: 200, json: async () => self.handleQuery(sessionId) }
    }
  }
}

/** 便捷实例：默认空库（gateway 不可达时的"空映射"等价物）。 */
export function makeEmptyGateway() {
  return new MockGateway()
}
