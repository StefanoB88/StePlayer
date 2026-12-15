package com.steplayer.shared.playback

/**
 * End of an episode: when the player offers "Prossimo episodio" before the episode is over.
 *
 * Lists and servers carry no marker for the end credits, so the button appears in the last part of the episode:
 * 5% of its length, never less than 30 seconds and never more than 3 minutes (45 minutes → the last 2 min 15 s).
 * It only offers the choice: nothing is skipped until the user taps it or the episode really ends (then the
 * countdown to the next episode starts, as before).
 */
object EpisodeEnding {
    /** Shorter clips have no credits worth skipping. */
    const val MIN_DURATION_MS = 120_000L
    const val MIN_WINDOW_MS = 30_000L
    const val MAX_WINDOW_MS = 180_000L

    /** Length of the final window for an episode [durationMs] long; 0 when the button is never offered. */
    fun windowMs(durationMs: Long): Long =
        if (durationMs < MIN_DURATION_MS) 0 else (durationMs / 20).coerceIn(MIN_WINDOW_MS, MAX_WINDOW_MS)

    /** True while [positionMs] is inside the final window (and the episode is not over yet). */
    fun offersNext(positionMs: Long, durationMs: Long): Boolean {
        val window = windowMs(durationMs)
        return window > 0 && positionMs in (durationMs - window) until durationMs
    }
}

/**
 * App in background with the player open (no Picture-in-Picture, no casting): playback is only paused, the stream
 * stays loaded and coming back continues from the same frame with no reload. After [keepLoadedMs] away the stream
 * is closed instead and coming back reopens it at the same position.
 *
 * Films and episodes: minutes (the provider connection is not held for hours). Live channels: only a glance away
 * (notification shade, app switcher). After a few seconds in the background the system closes the app's connections
 * (Android does it after about 5 s): a film continues with a range request from the same byte, a live stream cannot,
 * and resuming it in place showed the stale buffer, then a stall of many seconds, before it reopened by itself.
 * Reopening at once takes a few seconds and is at the live edge.
 */
object BackgroundPause {
    /**
     * Kept under 60 s so single-connection IPTV accounts aren't held open when switching devices
     * and the provider's idle-socket timeout (commonly 60 s on nginx) doesn't leave a half-open stream.
     */
    const val VOD_KEEP_MS = 45_000L
    const val LIVE_KEEP_MS = 4_000L

    fun keepLoadedMs(isLive: Boolean): Long = if (isLive) LIVE_KEEP_MS else VOD_KEEP_MS

    /** Back after [awayMs]: true = just resume, false = reopen the stream. */
    fun resumesInPlace(isLive: Boolean, awayMs: Long): Boolean = awayMs in 0..keepLoadedMs(isLive)
}
