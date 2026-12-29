package com.dshmobile.app.net

import com.dshmobile.core.json.JsonObject

/**
 * P2 session-event transport over the active encrypted device connection.
 * One connection holds one channel; sealing consumes its sequence number.
 */
interface SessionEventsTransport {
    /** Seal one P2 inner message (session.subscribe / session.event.ack / session.unsubscribe). */
    fun sealSessionInner(inner: JsonObject): JsonObject?

    /** Send an already sealed outer frame over the active transport (relay or direct). */
    fun sendOuterFrame(frame: JsonObject): Boolean

    fun isReady(): Boolean
}
