package com.steplayer.app.platform

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.painter.Painter
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.path
import androidx.compose.ui.graphics.vector.rememberVectorPainter
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.unit.dp
import com.steplayer.app.R
import kotlinx.coroutines.delay
import java.util.Locale

// Small stand-ins for the Android APIs used by the screens ported from androidApp (same names, so the shared
// screen code stays almost identical): Context + getString, stringResource, toasts, BackHandler, the window size
// as LocalConfiguration and the brand drawable.

/** The app container doubles as the "Context" the Android screens pass around (StePlayerApp extends it). */
abstract class Context {
    fun getString(id: Int, vararg args: Any?): String = text(id, args)

    fun toast(text: String) = Toasts.show(text)
}

val LocalContext = staticCompositionLocalOf<Context> { error("LocalContext not provided") }

private val TEXT_LOCALE: Locale = Locale.ITALY

private fun text(id: Int, args: Array<out Any?>): String {
    val s = R.texts[id]
    return if (args.isEmpty()) s else String.format(TEXT_LOCALE, s, *args)
}

/** Android's stringResource: the text of a string id from androidApp's strings.xml, formatted with [args]. */
@Composable
fun stringResource(id: Int, vararg args: Any?): String = text(id, args)

/** Window size in dp (Android Configuration.screenWidthDp / screenHeightDp). */
data class Configuration(val screenWidthDp: Int, val screenHeightDp: Int)

val LocalConfiguration = compositionLocalOf { Configuration(1280, 800) }

// ----------------------------------------------------------------------------------------------- brand mark

/** The StePlayer mark (androidApp res/drawable/ic_brand.xml): three folded facets on a navy squircle. */
val BrandMark: ImageVector by lazy {
    ImageVector.Builder("ic_brand", 100.dp, 100.dp, 100f, 100f).apply {
        path(fill = Brush.radialGradient(listOf(Color(0xFF1C2550), Color(0xFF0A0F26)), center = Offset(30f, 20f), radius = 100f)) {
            moveTo(23f, 0f); lineTo(77f, 0f); arcTo(23f, 23f, 0f, false, true, 100f, 23f); lineTo(100f, 77f)
            arcTo(23f, 23f, 0f, false, true, 77f, 100f); lineTo(23f, 100f); arcTo(23f, 23f, 0f, false, true, 0f, 77f)
            lineTo(0f, 23f); arcTo(23f, 23f, 0f, false, true, 23f, 0f); close()
        }
        fun facet(color: Long, vararg pts: Float) = path(
            fill = SolidColor(Color(color)), stroke = SolidColor(Color(color)), strokeLineWidth = 3f, strokeLineJoin = StrokeJoin.Round,
        ) {
            moveTo(pts[0], pts[1]); lineTo(pts[2], pts[3]); lineTo(pts[4], pts[5]); close()
        }
        facet(0xFFFFD25C, 33f, 23f, 77f, 50f, 46f, 50f)
        facet(0xFFFFA21F, 33f, 77f, 77f, 50f, 46f, 50f)
        facet(0xFFD1650A, 33f, 23f, 46f, 50f, 33f, 77f)
    }.build()
}

@Composable
fun painterResource(@Suppress("UNUSED_PARAMETER") id: Int): Painter = rememberVectorPainter(BrandMark)

// ----------------------------------------------------------------------------------------------- toasts

/** Android Toast: a short message at the bottom of the window. */
object Toasts {
    internal var current by mutableStateOf<Pair<Long, String>?>(null)

    fun show(text: String) { current = System.nanoTime() to text }
}

@Composable
fun BoxScope.ToastHost() {
    val msg = Toasts.current
    LaunchedEffect(msg) {
        if (msg != null) { delay(2600); if (Toasts.current == msg) Toasts.current = null }
    }
    AnimatedVisibility(msg != null, Modifier.align(Alignment.BottomCenter).padding(bottom = 48.dp), enter = fadeIn(), exit = fadeOut()) {
        val text = remember(msg) { msg?.second.orEmpty() }
        Box(
            Modifier.widthIn(max = 640.dp).clip(RoundedCornerShape(24.dp)).background(Color(0xF0232B4D)).padding(horizontal = 24.dp, vertical = 14.dp),
        ) { Text(text, color = Color.White, style = MaterialTheme.typography.bodyLarge) }
    }
}

// ----------------------------------------------------------------------------------------------- back

/**
 * Back on desktop: Esc, Backspace (outside text fields) and the mouse "back" button. The innermost enabled
 * [BackHandler] wins; without one the navigator pops the current screen.
 */
class BackDispatcher {
    private class Entry(val enabled: () -> Boolean, val onBack: () -> Unit)

    private val entries = ArrayList<Entry>()

    internal fun add(enabled: () -> Boolean, onBack: () -> Unit): Any = Entry(enabled, onBack).also { entries += it }
    internal fun remove(token: Any) { entries.remove(token) }

    /** True when a handler took the event. */
    fun dispatch(): Boolean {
        val e = entries.lastOrNull { it.enabled() } ?: return false
        e.onBack()
        return true
    }
}

val LocalBackDispatcher = staticCompositionLocalOf { BackDispatcher() }

@Composable
fun BackHandler(enabled: Boolean = true, onBack: () -> Unit) {
    val dispatcher = LocalBackDispatcher.current
    val isEnabled by rememberUpdatedState(enabled)
    val action by rememberUpdatedState(onBack)
    DisposableEffect(dispatcher) {
        val token = dispatcher.add({ isEnabled }, { action() })
        onDispose { dispatcher.remove(token) }
    }
}
