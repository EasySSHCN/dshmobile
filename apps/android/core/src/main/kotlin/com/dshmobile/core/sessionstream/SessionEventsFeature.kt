// P2 0.4.0 feature gate: session events are DEFAULT OFF. Product P0/P1 behavior stays on the
// existing polling path until the caller explicitly enables the flag (or remote capability is absent).
package com.dshmobile.core.sessionstream

/** `/health` capabilities.sessionEvents shape (gateway contract: v=1, maxBatchEvents=64, maxBatchBytes=65536). */
data class SessionEventsCapability(
    val v: Int = 1,
    val maxBatchEvents: Int = 64,
    val maxBatchBytes: Int = 65536,
)

object SessionEventsFeature {
    /** Default OFF: no existing product path enables the event stream implicitly. */
    const val FLAG_DEFAULT_ENABLED: Boolean = false
    const val SUPPORTED_VERSION: Int = 1
    const val MAX_BATCH_EVENTS: Int = 64
    const val MAX_BATCH_BYTES: Int = 65536

    /**
     * Capability gate (strict, fail-closed): flag on AND server capability explicitly compliant:
     * v == 1, maxBatchEvents in 1..64, maxBatchBytes in 1024..65536. Missing/invalid -> unsupported.
     */
    fun shouldEnable(
        capability: SessionEventsCapability?,
        flagEnabled: Boolean = FLAG_DEFAULT_ENABLED,
    ): Boolean {
        if (!flagEnabled || capability == null) return false
        if (capability.v != SUPPORTED_VERSION) return false
        if (capability.maxBatchEvents !in 1..MAX_BATCH_EVENTS) return false
        if (capability.maxBatchBytes !in 1_024..MAX_BATCH_BYTES) return false
        return true
    }

    /** Returns null when the feature is off; callers then keep the existing polling behavior. */
    fun open(
        deviceId: String,
        capability: SessionEventsCapability?,
        flagEnabled: Boolean = FLAG_DEFAULT_ENABLED,
        config: StreamConfig = StreamConfig(),
    ): ClientSessionStream? =
        if (shouldEnable(capability, flagEnabled)) ClientSessionStream(deviceId, config) else null
}
