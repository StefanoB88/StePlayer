package com.steplayer.shared.playback

import com.steplayer.shared.settings.BufferMode

/** Concrete buffer sizes for the platform players (ExoPlayer LoadControl / AVPlayer forward buffer). */
data class BufferProfile(
    val name: String,
    val minBufferMs: Int,
    val maxBufferMs: Int,
    val bufferForPlaybackMs: Int,
    val bufferForPlaybackAfterRebufferMs: Int,
    /** Target distance from the live edge for HLS live. */
    val liveTargetOffsetMs: Int,
    /** AVPlayer preferredForwardBufferDuration in seconds (0 = system automatic). */
    val appleForwardBufferSec: Double,
    /**
     * Memory the player may use to read ahead, in MB. Platforms cap it to what the device can spare (Android: a third
     * of the app heap): low-memory TV boxes keep a safe buffer, phones and PCs fill the whole [maxBufferMs].
     */
    val readAheadMb: Int = 64,
)

/**
 * Picks the buffer profile. In AUTO mode it starts small (fast zapping) and switches to the
 * large profile after repeated stalls, until the app restarts. Read [profile] at every stream start.
 */
class BufferAdvisor(private val mode: BufferMode) {
    private val stalls = ArrayList<Long>()
    private var escalated = false

    fun profile(): BufferProfile = when {
        mode == BufferMode.LARGE || (mode == BufferMode.AUTO && escalated) -> LARGE
        else -> NORMAL
    }

    /** Report every stall / rebuffer > 1 s. Returns true if the profile just changed (restart the stream to apply). */
    fun onStall(nowMs: Long): Boolean {
        if (mode != BufferMode.AUTO || escalated) return false
        stalls += nowMs
        stalls.removeAll { nowMs - it > WINDOW_MS }
        if (stalls.size >= STALLS_TO_ESCALATE) {
            escalated = true
            return true
        }
        return false
    }

    val isEscalated: Boolean get() = escalated

    companion object {
        private const val WINDOW_MS = 10 * 60_000L
        private const val STALLS_TO_ESCALATE = 2

        /**
         * Starts in 1.5 s (fast zapping) and then reads up to 2.5 minutes ahead on demand content: on a fast
         * connection the reserve fills in seconds and survives most network drops. Live HLS stays 12 s behind the
         * edge; after a stall it waits for 4 s of data so it doesn't stall again right away.
         */
        val NORMAL = BufferProfile("Normale", 30_000, 150_000, 1_500, 4_000, 12_000, 120.0, readAheadMb = 200)
        /** Up to 5 minutes ahead, live 25 s behind the edge, 8 s of data after a stall; still starts in 2 s. */
        val LARGE = BufferProfile("Grande", 60_000, 300_000, 2_000, 8_000, 25_000, 300.0, readAheadMb = 400)
    }
}
