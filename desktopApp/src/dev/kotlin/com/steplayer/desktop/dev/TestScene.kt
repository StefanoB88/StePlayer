@file:OptIn(InternalComposeUiApi::class, ExperimentalComposeUiApi::class)

package com.steplayer.desktop.dev

import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.InternalComposeUiApi
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.asComposeCanvas
import androidx.compose.ui.input.pointer.PointerButton
import androidx.compose.ui.input.pointer.PointerButtons
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.platform.PlatformContext
import androidx.compose.ui.platform.WindowInfo
import androidx.compose.ui.scene.CanvasLayersComposeScene
import androidx.compose.ui.scene.ComposeScene
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsOwner
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.IntSize
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.LifecycleRegistry
import androidx.lifecycle.compose.LocalLifecycleOwner
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import org.jetbrains.skia.EncodedImageFormat
import org.jetbrains.skia.Surface
import java.io.File

/**
 * The app's UI without a window, driven like a user with a mouse: the same Compose scene a window hosts (popups and
 * menus included), drawn off screen in real time, plus its semantics tree, so a check can say "click on «Film»" and
 * the click goes through Compose's real hit testing at the place where that text is drawn.
 */
class TestScene(width: Int, height: Int, density: Float = 1f, content: @Composable () -> Unit) {
    var width = width; private set
    var height = height; private set
    var density = density; private set
    private val owners = ArrayList<SemanticsOwner>()
    private var surface = Surface.makeRasterN32Premul(width, height)
    private val lifecycle = object : LifecycleOwner {
        val registry = LifecycleRegistry.createUnsafe(this).apply { currentState = Lifecycle.State.RESUMED }
        override val lifecycle: Lifecycle get() = registry
    }
    private val platform = object : PlatformContext by PlatformContext.Empty {
        override val windowInfo = object : WindowInfo {
            override val isWindowFocused get() = true
            override val containerSize get() = IntSize(this@TestScene.width, this@TestScene.height)
        }
        override val semanticsOwnerListener = object : PlatformContext.SemanticsOwnerListener {
            override fun onSemanticsOwnerAppended(semanticsOwner: SemanticsOwner) { owners += semanticsOwner }
            override fun onSemanticsOwnerRemoved(semanticsOwner: SemanticsOwner) { owners -= semanticsOwner }
            override fun onSemanticsChange(semanticsOwner: SemanticsOwner) {}
            override fun onLayoutChange(semanticsOwner: SemanticsOwner, semanticsNodeId: Int) {}
        }
    }
    private val scene: ComposeScene = ui {
        CanvasLayersComposeScene(
            density = Density(density), size = IntSize(width, height), coroutineContext = Dispatchers.Main,
            platformContext = platform, invalidate = {},
        ).also { s -> s.setContent { CompositionLocalProvider(LocalLifecycleOwner provides lifecycle) { content() } } }
    }
    private var mouse = Offset.Unspecified

    /** Runs [block] on the UI thread (state the UI reads must change there). */
    fun <T> ui(block: () -> T): T =
        if (javax.swing.SwingUtilities.isEventDispatchThread()) block() else runBlocking(Dispatchers.Main) { block() }
    private var frames = 0L
    private var frameNanos = 0L
    /** Average time to draw a frame, in milliseconds (how fast this machine draws the UI off screen). */
    val averageFrameMs: Double get() = if (frames == 0L) 0.0 else frameNanos / frames / 1e6
    private fun frame() {
        val t = System.nanoTime()
        ui { surface.canvas.clear(0xFF000000.toInt()); scene.render(surface.canvas.asComposeCanvas(), System.nanoTime()) }
        frames++; frameNanos += System.nanoTime() - t
    }

    /** Same content at another size (pixels) and density: to mirror a real window. */
    fun resize(width: Int, height: Int, density: Float) {
        ui {
            this.width = width; this.height = height; this.density = density
            surface.close()
            surface = Surface.makeRasterN32Premul(width, height)
            scene.density = Density(density)
            scene.size = IntSize(width, height)
        }
        frame()
    }

    /** Draws frames for [ms] of real time (animations, loading, video). */
    fun pump(ms: Long) {
        val end = System.nanoTime() + ms * 1_000_000
        do { frame(); Thread.sleep(16) } while (System.nanoTime() < end)
    }

    /** Draws frames until [condition] holds; false when [timeoutMs] passes first. */
    fun waitFor(timeoutMs: Long = 8_000, condition: () -> Boolean): Boolean {
        val end = System.nanoTime() + timeoutMs * 1_000_000
        while (true) {
            frame()
            if (ui(condition)) return true
            if (System.nanoTime() > end) return false
            Thread.sleep(16)
        }
    }

    // ------------------------------------------------------------------------------------------ what is on screen

    class Found(val label: String, val bounds: Rect) { val center: Offset get() = bounds.center }

    /** Every text / icon description currently visible, topmost layer (menu, dialog) first. */
    fun visible(): List<Found> = ui { semanticsLabels(owners) }

    fun find(label: String, contains: Boolean = false, nth: Int = 0): Found? =
        visible().filter { if (contains) it.label.contains(label, ignoreCase = true) else it.label == label }.getOrNull(nth)

    fun has(label: String, contains: Boolean = false) = find(label, contains) != null

    // ------------------------------------------------------------------------------------------------- mouse

    fun moveTo(p: Offset) {
        ui {
            if (mouse == Offset.Unspecified) scene.sendPointerEvent(PointerEventType.Enter, p)
            scene.sendPointerEvent(PointerEventType.Move, p)
        }
        mouse = p
        frame()
    }

    /** A mouse click at [p]: move there, press, release (as the window sends them). */
    fun click(p: Offset, button: PointerButton = PointerButton.Primary) {
        moveTo(p)
        val down = when (button) {
            PointerButton.Back -> PointerButtons(isBackPressed = true)
            PointerButton.Secondary -> PointerButtons(isSecondaryPressed = true)
            else -> PointerButtons(isPrimaryPressed = true)
        }
        ui { scene.sendPointerEvent(PointerEventType.Press, p, buttons = down, button = button) }
        frame()
        ui { scene.sendPointerEvent(PointerEventType.Release, p, buttons = PointerButtons(), button = button) }
        frame()
    }

    /**
     * A double click at [p]: the four events one after the other with the times a hand gives them (the second press
     * 110 ms after the first), without drawing in between, so it does not depend on how fast the machine draws.
     */
    fun doubleClick(p: Offset) {
        moveTo(p)
        val t = System.currentTimeMillis()
        val down = PointerButtons(isPrimaryPressed = true)
        ui {
            scene.sendPointerEvent(PointerEventType.Press, p, timeMillis = t, buttons = down, button = PointerButton.Primary)
            scene.sendPointerEvent(PointerEventType.Release, p, timeMillis = t + 30, buttons = PointerButtons(), button = PointerButton.Primary)
            scene.sendPointerEvent(PointerEventType.Press, p, timeMillis = t + 110, buttons = down, button = PointerButton.Primary)
            scene.sendPointerEvent(PointerEventType.Release, p, timeMillis = t + 140, buttons = PointerButtons(), button = PointerButton.Primary)
        }
        frame()
    }

    /** Mouse wheel at [p]: positive [lines] scrolls down. */
    fun wheel(p: Offset, lines: Float) {
        moveTo(p)
        ui { scene.sendPointerEvent(PointerEventType.Scroll, p, scrollDelta = Offset(0f, lines)) }
        frame()
    }

    fun screenshot(file: File) {
        frame()
        file.parentFile?.mkdirs()
        file.writeBytes(ui { surface.makeImageSnapshot().encodeToData(EncodedImageFormat.PNG)!!.bytes })
    }

    fun close() = ui { scene.close() }
}

private fun labels(n: SemanticsNode): List<String> =
    n.config.getOrNull(SemanticsProperties.Text).orEmpty().map { it.text } +
        n.config.getOrNull(SemanticsProperties.ContentDescription).orEmpty() +
        listOfNotNull(n.config.getOrNull(SemanticsProperties.EditableText)?.text)

private fun walk(n: SemanticsNode, out: MutableList<TestScene.Found>) {
    val b = n.boundsInWindow
    if (b.width > 1f && b.height > 1f) labels(n).forEach { out += TestScene.Found(it, b) }
    n.children.forEach { walk(it, out) }
}

/** Texts and icon descriptions of [owners] (in the order they were added) with their bounds, topmost layer first. */
internal fun semanticsLabels(owners: List<SemanticsOwner>): List<TestScene.Found> {
    val out = ArrayList<TestScene.Found>()
    owners.asReversed().forEach { walk(it.unmergedRootSemanticsNode, out) }
    return out
}
