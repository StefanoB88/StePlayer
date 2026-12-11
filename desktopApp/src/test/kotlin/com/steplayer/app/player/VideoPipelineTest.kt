package com.steplayer.app.player

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.ImageComposeScene
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import com.steplayer.app.player.vlc.VideoFrame
import com.steplayer.app.player.vlc.VideoFrames
import com.steplayer.app.player.vlc.YuvShader
import org.jetbrains.skia.Bitmap
import org.jetbrains.skia.ColorAlphaType
import org.jetbrains.skia.ColorType
import org.jetbrains.skia.Image
import org.jetbrains.skia.ImageInfo
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import kotlin.math.abs
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNotSame
import kotlin.test.assertNull
import kotlin.test.assertSame
import kotlin.test.assertTrue

class VideoPipelineTest {

    private fun fillSolidI420(frames: VideoFrames, y: Int, u: Int, v: Int) {
        val slot = frames.lockBuffer()!!
        val ySize = frames.height.toLong() * ((frames.width + 63) and 63.inv())
        val uvH = (frames.height + 1) / 2
        val uvW = (frames.width + 1) / 2
        val uvSize = uvH.toLong() * ((uvW + 63) and 63.inv())
        slot.yPtr.setMemory(0L, ySize, y.toByte())
        slot.uPtr.setMemory(0L, uvSize, u.toByte())
        slot.vPtr.setMemory(0L, uvSize, v.toByte())
        frames.displayed(slot.index)
    }

    private fun readRgb(img: Image, x: Int, y: Int): Triple<Int, Int, Int> {
        val bmp = Bitmap().apply { allocN32Pixels(img.width, img.height) }
        return try {
            assertTrue(img.readPixels(bmp), "readPixels failed")
            val c = bmp.getColor(x, y)
            Triple((c ushr 16) and 0xFF, (c ushr 8) and 0xFF, c and 0xFF)
        } finally {
            bmp.close()
        }
    }

    private fun assertRgbNear(expected: Triple<Int, Int, Int>, actual: Triple<Int, Int, Int>, tol: Int = 6, label: String = "") {
        assertTrue(
            abs(expected.first - actual.first) <= tol &&
                abs(expected.second - actual.second) <= tol &&
                abs(expected.third - actual.third) <= tol,
            "$label: expected RGB$expected (±$tol), got RGB$actual",
        )
    }

    @Test
    fun i420ShaderConvertsBt709AndBt601Accurately() {
        // HD (BT.709): 1280x720
        val hd = VideoFrames()
        hd.setup(1280, 720)
        // Black (16, 128, 128)
        fillSolidI420(hd, 16, 128, 128)
        hd.snapshot()!!.use { assertRgbNear(Triple(0, 0, 0), readRgb(it, 640, 360), tol = 2, label = "HD black") }
        // White (235, 128, 128)
        fillSolidI420(hd, 235, 128, 128)
        hd.snapshot()!!.use { assertRgbNear(Triple(255, 255, 255), readRgb(it, 640, 360), tol = 2, label = "HD white") }
        // BT.709 Pure Red (Y=63, U=102, V=240)
        fillSolidI420(hd, 63, 102, 240)
        hd.snapshot()!!.use { assertRgbNear(Triple(255, 0, 0), readRgb(it, 640, 360), tol = 5, label = "HD red") }
        // BT.709 Pure Green (Y=173, U=42, V=26)
        fillSolidI420(hd, 173, 42, 26)
        hd.snapshot()!!.use { assertRgbNear(Triple(0, 255, 0), readRgb(it, 640, 360), tol = 5, label = "HD green") }
        // BT.709 Pure Blue (Y=32, U=240, V=118)
        fillSolidI420(hd, 32, 240, 118)
        hd.snapshot()!!.use { assertRgbNear(Triple(0, 0, 255), readRgb(it, 640, 360), tol = 5, label = "HD blue") }
        hd.free()

        // SD (BT.601): 640x480
        val sd = VideoFrames()
        sd.setup(640, 480)
        // BT.601 Pure Red (Y=81, U=90, V=240)
        fillSolidI420(sd, 81, 90, 240)
        sd.snapshot()!!.use { assertRgbNear(Triple(255, 0, 0), readRgb(it, 320, 240), tol = 5, label = "SD red") }
        sd.free()
    }

    @Test
    fun paddingRowsDoNotBleedIntoVisibleHeight() {
        val frames = VideoFrames()
        val pool = frames.setup(1920, 1088)
        val slot = frames.lockBuffer()!!
        // Fill visible 1920x1080 with black (Y=16, U=128, V=128)
        slot.yPtr.setMemory(0L, pool.yPitch.toLong() * 1080, 16.toByte())
        slot.uPtr.setMemory(0L, pool.uvPitch.toLong() * 540, 128.toByte())
        slot.vPtr.setMemory(0L, pool.uvPitch.toLong() * 540, 128.toByte())
        // Fill bottom 8 padding rows (1080..1087) with bright green/white garbage (Y=235, U=16, V=16)
        slot.yPtr.setMemory(pool.yPitch.toLong() * 1080, pool.yPitch.toLong() * 8, 235.toByte())
        slot.uPtr.setMemory(pool.uvPitch.toLong() * 540, pool.uvPitch.toLong() * 4, 16.toByte())
        slot.vPtr.setMemory(pool.uvPitch.toLong() * 540, pool.uvPitch.toLong() * 4, 16.toByte())
        frames.displayed(slot.index)

        val f = frames.acquireLatest(null)!!
        try {
            YuvShader.renderToImage(f, visibleWidth = 1920, visibleHeight = 1080).use { img ->
                assertEquals(1920, img.width)
                assertEquals(1080, img.height)
                assertRgbNear(Triple(0, 0, 0), readRgb(img, 960, 1079), tol = 2, label = "bottom visible row")
            }
        } finally {
            f.close()
            frames.free()
        }
    }

    @Test
    fun acquireLatestCachesUnchangedFrameAndReleasesOnClear() {
        val frames = VideoFrames()
        frames.setup(640, 360)
        assertNull(frames.acquireLatest(null))

        fillSolidI420(frames, 235, 128, 128)
        val f1 = frames.acquireLatest(null)
        assertNotNull(f1)
        // Re-acquiring with unchanged counter must return the exact same instance (zero allocations / zero uploads).
        val f1Again = frames.acquireLatest(f1)
        assertSame(f1, f1Again)

        // New frame advances counter and returns a new handle.
        fillSolidI420(frames, 16, 128, 128)
        val f2 = frames.acquireLatest(f1)
        assertNotNull(f2)
        assertNotSame(f1, f2)
        f1.close()

        // Clear invalidates latest frame.
        frames.clear()
        assertNull(frames.acquireLatest(f2))
        f2.close()
        frames.free()
    }

    @Test
    fun concurrentRingAndResolutionSwitchesAreSafe() {
        val frames = VideoFrames()
        frames.setup(1280, 720)
        val err = AtomicReference<Throwable?>()
        val done = CountDownLatch(1)

        val writer = Thread {
            try {
                val resolutions = listOf(1280 to 720, 1920 to 1080, 3840 to 2160, 1920 to 1080)
                for ((w, h) in resolutions) {
                    frames.setup(w, h)
                    repeat(60) { i ->
                        val v = if (i % 2 == 0) 235 else 16
                        fillSolidI420(frames, v, 128, 128)
                    }
                }
                frames.clear()
                frames.free()
            } catch (t: Throwable) {
                err.compareAndSet(null, t)
            } finally {
                done.countDown()
            }
        }
        writer.start()

        var held: VideoFrame? = null
        var rendered = 0
        try {
            while (done.count > 0 || rendered < 10) {
                val next = frames.acquireLatest(held)
                if (next !== held) {
                    held?.close()
                    held = next
                    if (next != null) {
                        // Touching plane images while writer continues must never crash or tear.
                        assertTrue(next.width > 0 && next.height > 0)
                        rendered++
                    }
                }
                if (done.await(1, TimeUnit.MILLISECONDS)) break
            }
        } finally {
            held?.close()
        }
        writer.join(10_000)
        err.get()?.let { throw it }
        assertTrue(rendered > 0, "Expected at least one acquired frame during stress test")
    }

    @OptIn(ExperimentalComposeUiApi::class)
    @Test
    fun videoSurfaceRendersAtAnyDensityAndOffset() {
        val frames = VideoFrames()
        frames.setup(1280, 720)
        // BT.709 pure blue
        fillSolidI420(frames, 32, 240, 118)

        for (density in listOf(1f, 2.5f)) {
            val scene = ImageComposeScene(width = 640, height = 360, density = Density(density)) {
                Box(Modifier.fillMaxSize().padding(16.dp)) {
                    VideoSurface(frames, aspectMode = 1, displayAspect = 16f / 9f, visibleWidth = 1280, visibleHeight = 720, modifier = Modifier.fillMaxSize())
                }
            }
            try {
                scene.render(1L)
                scene.render(20_000_000L).use { img ->
                    assertRgbNear(Triple(0, 0, 255), readRgb(img, 320, 180), tol = 6, label = "VideoSurface center density=$density")
                }
            } finally {
                scene.close()
            }
        }
        frames.free()
    }

    @Test
    fun benchmarkZeroCopyVsOldBitmapCopy() {
        val w = 3840
        val h = 2160
        // Old path: mutable 4K BGRA Bitmap + Image.makeFromBitmap() full-frame CPU copy
        val bmp = Bitmap().apply { allocPixels(ImageInfo(w, h, ColorType.BGRA_8888, ColorAlphaType.OPAQUE), w * 4); erase(0xFF102030.toInt()) }
        repeat(5) { bmp.notifyPixelsChanged(); Image.makeFromBitmap(bmp).close() }
        val tOld0 = System.nanoTime()
        repeat(30) {
            bmp.notifyPixelsChanged()
            Image.makeFromBitmap(bmp).close()
        }
        val oldMs = (System.nanoTime() - tOld0) / 30.0 / 1_000_000.0
        bmp.close()

        // New path: 4K I420 zero-copy acquireLatest + plane shader setup
        val frames = VideoFrames()
        frames.setup(w, h)
        fillSolidI420(frames, 128, 128, 128)
        var held: VideoFrame? = null
        val tNew0 = System.nanoTime()
        repeat(60) {
            val slot = frames.lockBuffer()!!
            frames.displayed(slot.index)
            val next = frames.acquireLatest(held)!!
            if (next !== held) { held?.close(); held = next }
            val yS = YuvShader.planeShader(next.y)
            val uS = YuvShader.planeShader(next.u)
            val vS = YuvShader.planeShader(next.v)
            val s = YuvShader.makeShader(yS, uS, vS, 0f, 0f, 1920f, 1080f, w.toFloat(), h.toFloat())
            s.close(); yS.close(); uS.close(); vS.close()
        }
        val newMs = (System.nanoTime() - tNew0) / 60.0 / 1_000_000.0
        held?.close()
        frames.free()

        println(String.format("4K frame handoff: old makeFromBitmap=%.2f ms/frame, new zero-copy I420=%.3f ms/frame (%.1fx faster)", oldMs, newMs, oldMs / newMs.coerceAtLeast(0.001)))
        assertTrue(newMs < oldMs, "Expected zero-copy I420 ($newMs ms) to be faster than 4K Bitmap copy ($oldMs ms)")
        assertTrue(newMs < 2.0, "Expected zero-copy 4K frame handoff < 2 ms, was $newMs ms")
    }
}
