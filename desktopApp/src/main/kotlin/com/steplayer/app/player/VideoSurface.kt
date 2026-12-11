package com.steplayer.app.player

import androidx.compose.foundation.Canvas
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.nativeCanvas
import com.steplayer.app.player.vlc.VideoFrame
import com.steplayer.app.player.vlc.VideoFrames
import com.steplayer.app.player.vlc.YuvShader
import org.jetbrains.skia.Paint
import org.jetbrains.skia.Rect
import org.jetbrains.skia.Shader

/**
 * Holds the pinned zero-copy I420 [VideoFrame] and its cached GPU shaders across Compose draws.
 *
 * When the UI redraws without a new video frame (controls fade, volume flash, hover, high-refresh monitor),
 * the cached [Paint] and its GPU textures are reused directly with zero CPU copies and zero GPU uploads.
 */
private class VideoRenderer : AutoCloseable {
    private var frame: VideoFrame? = null
    private var yShader: Shader? = null
    private var uShader: Shader? = null
    private var vShader: Shader? = null
    private var combined: Shader? = null
    private val paint = Paint()

    private var lastLeft = Float.NaN
    private var lastTop = Float.NaN
    private var lastW = Float.NaN
    private var lastH = Float.NaN
    private var lastVw = Float.NaN
    private var lastVh = Float.NaN

    fun prepare(
        frames: VideoFrames,
        left: Float,
        top: Float,
        w: Float,
        h: Float,
        vw: Float,
        vh: Float,
    ): Paint? {
        val prev = frame
        val next = frames.acquireLatest(prev)
        if (next == null) {
            if (prev != null) clearFrame()
            return null
        }
        val frameChanged = next !== prev
        if (frameChanged) {
            clearShaders()
            prev?.close()
            frame = next
            yShader = YuvShader.planeShader(next.y)
            uShader = YuvShader.planeShader(next.u)
            vShader = YuvShader.planeShader(next.v)
        }
        val geomChanged = left != lastLeft || top != lastTop || w != lastW || h != lastH || vw != lastVw || vh != lastVh
        if (frameChanged || geomChanged || combined == null) {
            combined?.close()
            val s = YuvShader.makeShader(yShader!!, uShader!!, vShader!!, left, top, w, h, vw, vh)
            combined = s
            paint.shader = s
            lastLeft = left; lastTop = top; lastW = w; lastH = h; lastVw = vw; lastVh = vh
        }
        return paint
    }

    private fun clearShaders() {
        paint.shader = null
        combined?.close(); combined = null
        yShader?.close(); yShader = null
        uShader?.close(); uShader = null
        vShader?.close(); vShader = null
    }

    private fun clearFrame() {
        clearShaders()
        frame?.close()
        frame = null
        lastLeft = Float.NaN
    }

    override fun close() {
        clearFrame()
        paint.close()
    }
}

/**
 * The video picture: libVLC's newest I420 frame converted to RGB and scaled on the GPU (Direct3D 12 on Windows)
 * in a single shader pass, redrawing only when a new frame arrives (never spinning at monitor refresh rate).
 * [aspectMode]: 0 = fit (black bars), 1 = fill (stretch), 2 = zoom (crop).
 * [visibleWidth]/[visibleHeight] crop the decoder's padding (1920×1088 buffers for 1080p H.264); [displayAspect]
 * applies non-square pixels (anamorphic SD channels).
 */
@Composable
fun VideoSurface(
    frames: VideoFrames?,
    aspectMode: Int,
    displayAspect: Float,
    visibleWidth: Int,
    visibleHeight: Int,
    modifier: Modifier = Modifier,
) {
    val tick = frames?.frameTick?.collectAsState()
    val renderer = remember(frames) { VideoRenderer() }
    DisposableEffect(renderer) { onDispose { renderer.close() } }
    Canvas(modifier) {
        @Suppress("UNUSED_EXPRESSION") tick?.value // redraw (draw phase only) on every new frame
        val f = frames ?: return@Canvas
        val bw = f.width
        val bh = f.height
        if (bw <= 0 || bh <= 0) return@Canvas
        val vw = (visibleWidth.takeIf { it in 1..bw } ?: bw).toFloat()
        val vh = (visibleHeight.takeIf { it in 1..bh } ?: bh).toFloat()
        val aspect = displayAspect.takeIf { it > 0.1f } ?: (vw / vh)
        val cw = size.width
        val ch = size.height
        if (cw <= 0f || ch <= 0f) return@Canvas
        val (w, h) = when (aspectMode) {
            1 -> cw to ch
            2 -> if (cw / ch > aspect) cw to cw / aspect else ch * aspect to ch
            else -> if (cw / ch > aspect) ch * aspect to ch else cw to cw / aspect
        }
        val left = (cw - w) / 2f
        val top = (ch - h) / 2f
        val paint = renderer.prepare(f, left, top, w, h, vw, vh) ?: return@Canvas
        drawIntoCanvas { c ->
            c.nativeCanvas.save()
            c.nativeCanvas.clipRect(Rect.makeWH(cw, ch))
            c.nativeCanvas.drawRect(Rect.makeXYWH(left, top, w, h), paint)
            c.nativeCanvas.restore()
        }
    }
}
