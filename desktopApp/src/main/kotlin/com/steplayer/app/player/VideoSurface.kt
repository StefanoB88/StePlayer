package com.steplayer.app.player

import androidx.compose.foundation.Canvas
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.nativeCanvas
import com.steplayer.app.player.vlc.VideoFrames
import org.jetbrains.skia.Image
import org.jetbrains.skia.Rect
import org.jetbrains.skia.SamplingMode

/**
 * The video picture: libVLC's newest frame drawn by Skia on the GPU (Direct3D on Windows) once per display refresh,
 * scaled with a bicubic filter. [aspectMode]: 0 = fit (black bars), 1 = fill (stretch), 2 = zoom (crop).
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
    var tick by remember { mutableLongStateOf(0L) }
    LaunchedEffect(frames) {
        if (frames == null) return@LaunchedEffect
        var last = -1L
        while (true) {
            withFrameNanos {
                val c = frames.counter.get()
                if (c != last) { last = c; tick = c }
            }
        }
    }
    val holder = remember { arrayOfNulls<Image>(1) }
    Canvas(modifier) {
        @Suppress("UNUSED_EXPRESSION") tick // redraw (draw phase only) on every new frame
        val f = frames ?: return@Canvas
        val img = f.snapshot() ?: return@Canvas
        val bw = f.width.toFloat()
        val bh = f.height.toFloat()
        val vw = (visibleWidth.takeIf { it in 1..f.width } ?: f.width).toFloat()
        val vh = (visibleHeight.takeIf { it in 1..f.height } ?: f.height).toFloat()
        if (bw <= 0 || bh <= 0) { img.close(); return@Canvas }
        val aspect = displayAspect.takeIf { it > 0.1f } ?: (vw / vh)
        val cw = size.width
        val ch = size.height
        val (w, h) = when (aspectMode) {
            1 -> cw to ch
            2 -> if (cw / ch > aspect) cw to cw / aspect else ch * aspect to ch
            else -> if (cw / ch > aspect) ch * aspect to ch else cw to cw / aspect
        }
        val left = (cw - w) / 2f
        val top = (ch - h) / 2f
        drawIntoCanvas { c ->
            c.nativeCanvas.save()
            c.nativeCanvas.clipRect(Rect.makeWH(cw, ch))
            c.nativeCanvas.drawImageRect(img, Rect.makeWH(vw, vh), Rect.makeXYWH(left, top, w, h), SamplingMode.MITCHELL, null, true)
            c.nativeCanvas.restore()
        }
        holder[0]?.close()
        holder[0] = img
    }
}
