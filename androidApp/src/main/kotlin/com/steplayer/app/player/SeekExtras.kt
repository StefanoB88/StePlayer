package com.steplayer.app.player

import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import android.os.Build
import android.os.SystemClock
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.FastForward
import androidx.compose.material.icons.rounded.FastRewind
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.steplayer.app.R
import com.steplayer.app.util.Format
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.isActive
import kotlinx.coroutines.flow.conflate
import kotlinx.coroutines.withContext

// ---------------------------------------------------------------------------------------------------------------
// Seek preview above the seek bar ("YouTube style"), for downloaded files only.
//
// Streaming providers offer no thumbnail track, and reading frames from the network would need a second
// connection (many accounts allow one): there the big picture already follows the finger (scrubbing mode) and
// the bubble shows only the time. A downloaded file is on the device, so frames are decoded from it directly.
// ---------------------------------------------------------------------------------------------------------------

/** MediaMetadataRetriever is not thread safe: every call (open, frame, release) runs on this one thread. */
@OptIn(ExperimentalCoroutinesApi::class)
private val frameThread = Dispatchers.IO.limitedParallelism(1)

internal class LocalFrames(private val retriever: MediaMetadataRetriever) {
    /** Nearest key frame: fast enough to follow a drag, and close enough for a preview. */
    fun frame(ms: Long, widthPx: Int, heightPx: Int): Bitmap? = runCatching {
        val us = ms * 1000
        if (Build.VERSION.SDK_INT >= 27) {
            retriever.getScaledFrameAtTime(us, MediaMetadataRetriever.OPTION_CLOSEST_SYNC, widthPx, heightPx)
        } else {
            retriever.getFrameAtTime(us, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                ?.let { Bitmap.createScaledBitmap(it, widthPx, heightPx, true) }
        }
    }.getOrNull()

    fun release() { runCatching { retriever.release() } }

    companion object {
        /** null when the file can't be read by the system decoder (the bubble then shows only the time). */
        fun open(path: String): LocalFrames? = runCatching {
            LocalFrames(MediaMetadataRetriever().apply { setDataSource(path) })
        }.getOrNull()
    }
}

@Stable
class ScrubPreview internal constructor() {
    internal var frames: LocalFrames? by mutableStateOf(null)
    var image: ImageBitmap? by mutableStateOf(null)
        internal set
}

/**
 * Frames of the downloaded file at [path] (null = streaming: no frames) for the position the user is dragging to
 * ([target], a fraction of the duration, null while not dragging). Requests are conflated: while one frame is being
 * decoded only the newest target waits, so a fast drag never queues a backlog.
 */
@Composable
fun rememberScrubPreview(path: String?, durationMs: Long, target: () -> Float?): ScrubPreview {
    val preview = remember { ScrubPreview() }
    val density = LocalDensity.current
    val widthPx = with(density) { BUBBLE_WIDTH.roundToPx() }
    val heightPx = widthPx * 9 / 16
    DisposableEffect(path) {
        onDispose {
            val old = preview.frames
            preview.frames = null
            preview.image = null
            // Released on the decoder thread, after any frame still being decoded: never under a running call.
            if (old != null) releaseScope.launch { old.release() }
        }
    }
    LaunchedEffect(path) {
        if (path == null) return@LaunchedEffect
        // Not cancellable: a retriever opened while the user leaves the item must still be released.
        // The first frame also sets up the decoder (the slow part): done here, so the first drag shows a frame at once.
        val opened = withContext(NonCancellable + frameThread) { LocalFrames.open(path)?.also { it.frame(0, widthPx, heightPx) } }
        if (isActive) preview.frames = opened else if (opened != null) releaseScope.launch { opened.release() }
    }
    val currentTarget by rememberUpdatedState(target)
    LaunchedEffect(preview.frames, durationMs) {
        val frames = preview.frames ?: return@LaunchedEffect
        if (durationMs <= 0) return@LaunchedEffect
        snapshotFlow { currentTarget() }.conflate().collect { fraction ->
            // Drag ended: forget the frame, so the next drag doesn't flash the old one.
            if (fraction == null) { preview.image = null; return@collect }
            val ms = (fraction.coerceIn(0f, 1f) * durationMs).toLong()
            val bitmap = withContext(frameThread) { frames.frame(ms, widthPx, heightPx) }
            if (bitmap != null) preview.image = bitmap.asImageBitmap()
        }
    }
    return preview
}

private val releaseScope = CoroutineScope(SupervisorJob() + frameThread)

internal val BUBBLE_WIDTH = 168.dp

/** The bubble above the seek bar thumb: the frame (downloads) and the time under the finger. */
@Composable
fun ScrubBubble(image: ImageBitmap?, timeMs: Long, modifier: Modifier = Modifier) {
    Column(modifier, horizontalAlignment = Alignment.CenterHorizontally) {
        if (image != null) {
            Image(
                image, contentDescription = null, contentScale = ContentScale.Crop,
                modifier = Modifier.width(BUBBLE_WIDTH).aspectRatio(16f / 9f)
                    .clip(RoundedCornerShape(10.dp)).border(2.dp, Color.White, RoundedCornerShape(10.dp)),
            )
            Spacer(Modifier.size(6.dp))
        }
        Text(
            Format.duration(timeMs),
            style = MaterialTheme.typography.labelLarge, color = Color.White,
            modifier = Modifier.clip(RoundedCornerShape(8.dp)).background(Color.Black.copy(alpha = 0.7f))
                .padding(horizontal = 10.dp, vertical = 4.dp),
        )
    }
}

// ---------------------------------------------------------------------------------------------------------------
// Double tap on the left / right of the video: back / forward 10 s ("YouTube style"), phones and tablets.
// ---------------------------------------------------------------------------------------------------------------

/** One run of seek taps on the same side; taps that follow within [BURST_MS] add 10 s each. */
data class SeekBurst(val forward: Boolean, val seconds: Int, val at: Long)

private const val BURST_MS = 800L
private const val STEP_MS = 10_000L

/**
 * Single tap: [onTap] (controls / drawer), as before. Double tap on the left 40 % or right 40 %: seek ∓10 s;
 * further single taps on the same side while the indicator is up keep adding 10 s. The middle keeps the plain
 * tap behaviour. The single tap waits for the double-tap timeout (~300 ms): only used where seeking is possible.
 */
fun Modifier.doubleTapToSeek(
    controller: PlayerController,
    burst: () -> SeekBurst?,
    onBurst: (SeekBurst) -> Unit,
    onTap: () -> Unit,
): Modifier = pointerInput(controller) {
    fun side(x: Float): Boolean? = when {
        x < size.width * 0.4f -> false
        x > size.width * 0.6f -> true
        else -> null
    }
    fun seek(forward: Boolean) {
        val now = SystemClock.uptimeMillis()
        val last = burst()
        val seconds = if (last != null && last.forward == forward && now - last.at < BURST_MS) last.seconds + 10 else 10
        controller.seekBy(if (forward) STEP_MS else -STEP_MS)
        onBurst(SeekBurst(forward, seconds, now))
    }
    detectTapGestures(
        onDoubleTap = { o -> side(o.x)?.let(::seek) ?: onTap() },
        onTap = { o ->
            val last = burst()
            val s = side(o.x)
            if (last != null && s == last.forward && SystemClock.uptimeMillis() - last.at < BURST_MS) seek(s) else onTap()
        },
    )
}

/** "« 20 s" on the left half / "20 s »" on the right half, fading out after the last tap. */
@Composable
fun SeekBurstIndicator(burst: SeekBurst?, onDone: () -> Unit) {
    val done by rememberUpdatedState(onDone)
    LaunchedEffect(burst) {
        if (burst != null) { delay(BURST_MS + 200); done() }
    }
    Box(Modifier.fillMaxWidth().fillMaxHeight()) {
        for (forward in listOf(false, true)) {
            AnimatedVisibility(
                visible = burst?.forward == forward,
                enter = fadeIn(tween(120)), exit = fadeOut(tween(250)),
                modifier = Modifier.align(if (forward) Alignment.CenterEnd else Alignment.CenterStart).fillMaxHeight().fillMaxWidth(0.4f),
            ) {
                val shape = if (forward) RoundedCornerShape(topStartPercent = 50, bottomStartPercent = 50)
                else RoundedCornerShape(topEndPercent = 50, bottomEndPercent = 50)
                Column(
                    Modifier.fillMaxSize().clip(shape).background(
                        Brush.horizontalGradient(
                            if (forward) listOf(Color.Transparent, Color.White.copy(alpha = 0.16f))
                            else listOf(Color.White.copy(alpha = 0.16f), Color.Transparent),
                        ),
                    ),
                    verticalArrangement = Arrangement.Center,
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    Icon(if (forward) Icons.Rounded.FastForward else Icons.Rounded.FastRewind, null, tint = Color.White, modifier = Modifier.size(40.dp))
                    val seconds = burst?.seconds ?: 10
                    Text(
                        stringResource(if (forward) R.string.seek_forward_seconds else R.string.seek_back_seconds, seconds),
                        style = MaterialTheme.typography.titleMedium, color = Color.White,
                    )
                }
            }
        }
    }
}
