package com.dshmobile.app.dshplug

import com.dshmobile.app.model.StatsDeviceInfo
import com.dshmobile.app.model.StatsLogic
import com.dshmobile.app.settings.SettingsStore
import com.dshmobile.core.json.MiniJson
import java.security.SecureRandom

/**
 * 统计所需的最小存储面（Android = SettingsStore；测试 = 内存替身）。
 */
interface StatsAccess {
    suspend fun enabled(): Boolean
    suspend fun lastAttemptAtMs(): Long
    suspend fun lastAttemptVersion(): String
    suspend fun markAttempt(atMs: Long, version: String)
    suspend fun anonIdOrCreate(): String
    suspend fun apiBaseUrl(): String
}

class SettingsStatsAccess(
    private val store: SettingsStore,
    private val random: SecureRandom = SecureRandom(),
) : StatsAccess {
    override suspend fun enabled(): Boolean = store.statsEnabled()
    override suspend fun lastAttemptAtMs(): Long = store.statsLastAttemptAtMs()
    override suspend fun lastAttemptVersion(): String = store.statsLastAttemptVersion()
    override suspend fun markAttempt(atMs: Long, version: String) { store.markStatsAttempt(atMs, version) }
    override suspend fun anonIdOrCreate(): String = store.getOrCreateAnonId(random)
    override suspend fun apiBaseUrl(): String = store.statsApiBaseUrl()
}

/**
 * 匿名访问统计上报器（opt-in 默认关；24h 去抖；版本变化立即上报一次；失败静默不阻塞启动）。
 *  - 关闭时绝不读取 anonId、绝不发请求；
 *  - 每次尝试先落 lastAttempt（含失败/去重），避免失败重试风暴；
 *  - 所有异常在内部吞掉（返回 FAILED），调用方 fire-and-forget。
 */
class StatsReporter(
    private val api: DshPlugApi,
    private val access: StatsAccess,
    private val device: () -> StatsDeviceInfo,
    private val now: () -> Long = { System.currentTimeMillis() },
) {
    suspend fun onAppStart(): StatsLogic.ReportOutcome {
        return try {
            if (!access.enabled()) return StatsLogic.ReportOutcome.SKIPPED
            val info = device()
            val nowMs = now()
            if (!StatsLogic.shouldReport(true, nowMs, access.lastAttemptAtMs(), access.lastAttemptVersion(), info.version)) {
                return StatsLogic.ReportOutcome.SKIPPED
            }
            val anonId = access.anonIdOrCreate()
            val payload = StatsLogic.buildStatsPayload(anonId, info, nowMs) ?: return StatsLogic.ReportOutcome.SKIPPED
            // 先记尝试时间（失败/去重也算本次），再发送；保证每天最多一次尝试。
            access.markAttempt(nowMs, info.version)
            val base = StatsLogic.effectiveApiBase(access.apiBaseUrl())
            when (val out = api.reportStats(base, MiniJson.stringify(payload))) {
                is ApiOutcome.Ok -> if (out.value.dedup) StatsLogic.ReportOutcome.DEDUP else StatsLogic.ReportOutcome.REPORTED
                is ApiOutcome.Error -> StatsLogic.ReportOutcome.FAILED
            }
        } catch (_: Exception) {
            StatsLogic.ReportOutcome.FAILED
        }
    }
}
