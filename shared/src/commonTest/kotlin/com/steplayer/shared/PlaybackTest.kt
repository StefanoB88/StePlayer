package com.steplayer.shared

import com.steplayer.shared.playback.AcquireResult
import com.steplayer.shared.playback.ConnectionGuard
import com.steplayer.shared.playback.LeaseKind
import com.steplayer.shared.playback.PlaybackErrorKind
import com.steplayer.shared.playback.PlaybackErrors
import com.steplayer.shared.playback.RetryPolicy
import com.steplayer.shared.playback.StallWatchdog
import com.steplayer.shared.playback.VideoFreezeWatchdog
import kotlinx.coroutines.test.runTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class ConnectionGuardTest {
    private fun guard(max: Int) = ConnectionGuard { max }

    @Test fun zappingRevokesPreviousPlaybackFirst() = runTest {
        val g = guard(1)
        val events = mutableListOf<String>()
        val first = assertIs<AcquireResult.Granted>(g.acquirePlayback(1, "Canale 1") { events += "stop ch1" }).lease
        val second = assertIs<AcquireResult.Granted>(g.acquirePlayback(1, "Canale 2") { events += "stop ch2" }).lease
        assertEquals(listOf("stop ch1"), events, "old channel must be closed when zapping")
        assertTrue(first.isReleased)
        assertFalse(second.isReleased)
        assertEquals(listOf("Canale 2"), g.active.value().map { it.label })
    }

    @Test fun releaseIsIdempotentAndFreesSlot() = runTest {
        val g = guard(1)
        val lease = assertIs<AcquireResult.Granted>(g.acquirePlayback(1, "Film") {}).lease
        lease.release(); lease.release()
        assertTrue(g.active.value().isEmpty())
        assertNotNull(g.acquireDownload(1, "Download"))
    }

    @Test fun downloadsNeverStarvePlaybackWhenBudgetAllows() = runTest {
        val g = guard(2)
        assertNotNull(g.acquireDownload(1, "D1"))
        assertNull(g.acquireDownload(1, "D2"), "one slot always reserved for playback")
        assertIs<AcquireResult.Granted>(g.acquirePlayback(1, "Live") {})
    }

    @Test fun singleConnectionBusyWithDownloadIsReported() = runTest {
        val g = guard(1)
        val d = assertNotNull(g.acquireDownload(1, "Film X"))
        val denied = assertIs<AcquireResult.Denied>(g.acquirePlayback(1, "Live") {})
        assertTrue(denied.canPauseDownloads)
        assertEquals(LeaseKind.DOWNLOAD, denied.busyWith.single().kind)
        d.release()
        assertIs<AcquireResult.Granted>(g.acquirePlayback(1, "Live") {})
        assertNull(g.acquireDownload(1, "Film Y"), "playback holds the only connection")
    }

    private fun <T : Any> com.steplayer.shared.util.CFlow<T>.value(): T =
        (this as kotlinx.coroutines.flow.Flow<T>).let { flow ->
            var v: T? = null
            runCatching { kotlinx.coroutines.runBlocking { flow.collect { v = it; throw StopCollect } } }
            v!!
        }

    private object StopCollect : RuntimeException()
}

class RetryAndStallTest {
    @Test fun maxConnectionsWaitsLongerAndGivesUp() {
        val p = RetryPolicy(isLive = true)
        val e = PlaybackErrors.fromHttpStatus(458, maxConnections = 1)
        assertEquals(PlaybackErrorKind.MAX_CONNECTIONS, e.kind)
        assertTrue(e.message.contains("1 connessione"))
        assertEquals(listOf(5_000L, 10_000L, 20_000L, 30_000L, null), List(5) { p.nextDelayMs(e) })
    }

    @Test fun vodGivesSingleConnectionTimeToFreeSlot() {
        val p = RetryPolicy(isLive = false)
        val e = PlaybackErrors.stalled()
        assertEquals(listOf(3_000L, 6_000L, 12_000L, 20_000L, null), List(5) { p.nextDelayMs(e) })
    }

    @Test fun liveWaitsBeforeFirstRetry() {
        val p = RetryPolicy(isLive = true)
        val e = PlaybackErrors.stalled()
        assertEquals(listOf(3_000L, 5_000L, 10_000L, 15_000L, 25_000L, null), List(6) { p.nextDelayMs(e) })
    }

    @Test fun nonRetryableStopsImmediately() {
        assertNull(RetryPolicy(true).nextDelayMs(PlaybackErrors.fromHttpStatus(404)))
        assertNull(RetryPolicy(false).nextDelayMs(PlaybackErrors.unsupported("avi")))
    }

    @Test fun watchdogDetectsFrozenLive() {
        val w = StallWatchdog(isLive = true)
        assertFalse(w.tick(0, 1_000, true))
        assertFalse(w.tick(5_000, 6_000, true))     // advancing
        assertFalse(w.tick(10_000, 6_000, true))    // stuck 5s
        assertFalse(w.tick(10_000, 6_000, false))   // user paused → never stalled
        assertFalse(w.tick(24_000, 6_000, true))    // resumed: timer restarted at 10s (14s < 15s)
        assertTrue(w.tick(25_000, 6_000, true))     // stuck 15s
    }

    @Test fun videoFreezeWatchdogDetectsAudioOnlyFreeze() {
        val w = VideoFreezeWatchdog(isLive = true)
        // Normal playback: both clock and frames advance
        assertFalse(w.tick(0, 1_000, 10, active = true))
        assertFalse(w.tick(2_000, 3_000, 60, active = true))
        // Video freezes at frame 60 while audio clock keeps advancing
        assertFalse(w.tick(5_000, 6_000, 60, active = true))  // 3s frozen (< 7s)
        assertFalse(w.tick(8_000, 9_000, 60, active = true))  // 6s frozen (< 7s)
        assertTrue(w.tick(9_000, 10_000, 60, active = true))  // 7s frozen AND audio advanced 7s >= 3s
    }

    @Test fun videoFreezeWatchdogIgnoresNormalBufferingAndPause() {
        val w = VideoFreezeWatchdog(isLive = false)
        assertFalse(w.tick(0, 10_000, 100, active = true))
        // Both audio clock AND video frames stopped (normal buffer stall): must NOT trigger video freeze
        assertFalse(w.tick(15_000, 10_000, 100, active = true))
        // Audio advances only 1s over 10s (heavy rebuffering, not audio-only playback): must NOT trigger
        assertFalse(w.tick(20_000, 11_000, 100, active = true))
        // Inactive (paused/background/audio-only) resets cleanly
        assertFalse(w.tick(21_000, 12_000, 100, active = false))
        assertFalse(w.tick(28_000, 19_000, 100, active = true)) // baseline restarted at 28s
        assertFalse(w.tick(35_000, 26_000, 100, active = true)) // 7s < 8s VOD threshold
        assertTrue(w.tick(36_000, 27_000, 100, active = true))  // 8s frozen on VOD
    }

    @Test fun videoFreezeWatchdogResetsOnNewFrameOrSeekBack() {
        val w = VideoFreezeWatchdog(isLive = false)
        assertFalse(w.tick(0, 50_000, 200, active = true))
        assertFalse(w.tick(6_000, 56_000, 200, active = true))
        // Seek backwards resets baseline
        assertFalse(w.tick(9_000, 20_000, 200, active = true))
        assertFalse(w.tick(16_000, 27_000, 200, active = true))
        // One new frame arrives right before threshold → resets cleanly
        assertFalse(w.tick(16_500, 27_500, 201, active = true))
        assertFalse(w.tick(20_000, 31_000, 201, active = true))
    }
}
