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
         * Starts in 1.5 s (fast zapping) and keeps up to 50 s / 32 MB buffered ahead: absorbs short drops while
         * keeping the TCP stream active so IPTV servers don't close idle connections (common nginx 60 s timeout).
         */
        val NORMAL = BufferProfile("Normale", 15_000, 50_000, 1_500, 3_000, 10_000, 30.0, readAheadMb = 32)
        /** Up to 75 s / 64 MB ahead, live 16 s behind the edge, 5 s of data after a stall; still starts in 2 s. */
        val LARGE = BufferProfile("Grande", 25_000, 75_000, 2_000, 5_000, 16_000, 45.0, readAheadMb = 64)
    }
}
