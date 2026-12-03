package com.steplayer.desktop.dev

import androidx.compose.ui.awt.ComposeWindow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.semantics.SemanticsOwner
import java.awt.Container
import java.awt.Point
import java.awt.Rectangle
import java.awt.Robot
import java.awt.event.InputEvent
import java.awt.event.KeyEvent
import java.awt.event.MouseEvent
import java.io.File
import javax.imageio.ImageIO
import javax.swing.SwingUtilities

/**
 * The app's real window used like a person does: what is on screen is read from the window itself (its own semantics
 * tree: texts and icon descriptions with their place), the mouse and the keyboard are the operating system's
 * ([robot], Windows) or, where that needs a permission (macOS), the same events posted to the window.
 */
class RealWindow(val window: ComposeWindow, private val robot: Robot?, private val out: File) {
    val systemInput: Boolean get() = robot != null

    fun <T> edt(block: () -> T): T {
        if (SwingUtilities.isEventDispatchThread()) return block()
        var r: Result<T>? = null
        SwingUtilities.invokeAndWait { r = runCatching(block) }
        return r!!.getOrThrow()
    }

    val pane: Container get() = edt { window.contentPane }
    val scale: Float get() = edt { window.graphicsConfiguration.defaultTransform.scaleX.toFloat() }
    /** The screen the window is on, in AWT units. */
    val screen: Rectangle get() = edt { window.graphicsConfiguration.bounds }

    // ------------------------------------------------------------------------------------- what is on screen

    private fun field(o: Any, name: String): Any {
        var c: Class<*>? = o.javaClass
        while (c != null) {
            runCatching { c!!.getDeclaredField(name) }.getOrNull()?.let { it.isAccessible = true; return it.get(o) }
            c = c.superclass
        }
        error("campo $name non trovato in ${o.javaClass.name} (versione di Compose diversa?)")
    }

    /** Compose keeps one semantics tree per layer of the window (screen, menus, dialogs) for accessibility. */
    private val semanticsHolder: Any by lazy {
        edt { field(field(field(field(window, "composePanel"), "_composeContainer"), "mediator"), "semanticsOwnerListener") }
    }

    /** Every text / icon description in the window now, topmost layer (menu, dialog) first; bounds in window pixels. */
    fun visible(): List<TestScene.Found> = edt {
        semanticsLabels((field(semanticsHolder, "_accessibilityControllers") as Map<*, *>).keys.filterIsInstance<SemanticsOwner>())
    }

    fun find(label: String, contains: Boolean = false, where: (TestScene.Found) -> Boolean = { true }): TestScene.Found? =
        visible().firstOrNull { (if (contains) it.label.contains(label, ignoreCase = true) else it.label == label) && where(it) }

    fun has(label: String, contains: Boolean = false) = find(label, contains) != null

    /** Waits until [label] is on screen and has stopped moving (transitions); null when [timeoutMs] passes. */
    fun waitFor(label: String, contains: Boolean = false, timeoutMs: Long = 8_000, where: (TestScene.Found) -> Boolean = { true }): TestScene.Found? {
        val end = System.currentTimeMillis() + timeoutMs
        var last: TestScene.Found? = null
        while (System.currentTimeMillis() < end) {
            val f = find(label, contains, where)
            if (f != null && last != null && f.bounds == last.bounds) return f
            last = f
            Thread.sleep(120)
        }
        return null
    }

    fun until(timeoutMs: Long = 8_000, condition: () -> Boolean): Boolean {
        val end = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < end) { if (edt(condition)) return true; Thread.sleep(50) }
        return edt(condition)
    }

    // ------------------------------------------------------------------------------------------------ mouse

    /** Screen position (AWT units) of a point of the window's content (pixels). */
    fun onScreen(p: Offset): Point {
        val s = scale
        return edt { pane.locationOnScreen.let { Point(it.x + (p.x / s).toInt(), it.y + (p.y / s).toInt()) } }
    }

    /** Screen position of a point given as fractions of the window's content. */
    fun at(fx: Float, fy: Float): Point = edt { pane.locationOnScreen.let { Point(it.x + (pane.width * fx).toInt(), it.y + (pane.height * fy).toInt()) } }

    private fun post(p: Point, id: Int, modifiers: Int, clicks: Int, button: Int) = edt {
        val local = Point(p); SwingUtilities.convertPointFromScreen(local, window)
        val target = SwingUtilities.getDeepestComponentAt(window, local.x, local.y) ?: window
        val q = SwingUtilities.convertPoint(window, local, target)
        target.dispatchEvent(MouseEvent(target, id, System.currentTimeMillis(), modifiers, q.x, q.y, p.x, p.y, clicks, false, button))
    }

    fun move(p: Point) {
        if (robot != null) { robot.mouseMove(p.x - 9, p.y - 7); robot.mouseMove(p.x, p.y) } else {
            post(Point(p.x - 9, p.y - 7), MouseEvent.MOUSE_MOVED, 0, 0, MouseEvent.NOBUTTON)
            post(p, MouseEvent.MOUSE_MOVED, 0, 0, MouseEvent.NOBUTTON)
        }
    }

    fun click(p: Point, times: Int = 1) {
        move(p)
        if (robot != null) {
            repeat(times) { robot.mousePress(InputEvent.BUTTON1_DOWN_MASK); robot.mouseRelease(InputEvent.BUTTON1_DOWN_MASK) }
        } else {
            for (i in 1..times) {
                post(p, MouseEvent.MOUSE_PRESSED, InputEvent.BUTTON1_DOWN_MASK, i, MouseEvent.BUTTON1)
                post(p, MouseEvent.MOUSE_RELEASED, 0, i, MouseEvent.BUTTON1)
                post(p, MouseEvent.MOUSE_CLICKED, 0, i, MouseEvent.BUTTON1)
                Thread.sleep(50)
            }
        }
    }

    /** The mouse's side "back" button at [p]; false when this machine's mouse has none (nothing was sent). */
    fun backButton(p: Point): Boolean = runCatching {
        move(p)
        if (robot != null) {
            val mask = InputEvent.getMaskForButton(4)
            robot.mousePress(mask); robot.mouseRelease(mask)
        } else {
            post(p, MouseEvent.MOUSE_PRESSED, InputEvent.getMaskForButton(4), 1, 4)
            post(p, MouseEvent.MOUSE_RELEASED, 0, 1, 4)
        }
        true
    }.getOrDefault(false)

    // --------------------------------------------------------------------------------------------- keyboard

    /** Posted keys go where the system would send them: to the component with the keyboard focus, when the window has it. */
    private fun postKey(id: Int, code: Int, modifiers: Int, ch: Char) = edt {
        val owner = java.awt.KeyboardFocusManager.getCurrentKeyboardFocusManager().focusOwner
        val target = owner?.takeIf { it === window || SwingUtilities.isDescendingFrom(it, window) }
            ?: SwingUtilities.getDeepestComponentAt(window, window.width / 2, window.height / 2) ?: window
        target.dispatchEvent(KeyEvent(target, id, System.currentTimeMillis(), modifiers, code, ch))
    }

    /** Presses and releases a key ([code]: `KeyEvent.VK_…`), with Alt / Shift held when asked. */
    fun key(code: Int, alt: Boolean = false, shift: Boolean = false) {
        if (robot != null) {
            if (alt) robot.keyPress(KeyEvent.VK_ALT)
            if (shift) robot.keyPress(KeyEvent.VK_SHIFT)
            robot.keyPress(code); robot.keyRelease(code)
            if (shift) robot.keyRelease(KeyEvent.VK_SHIFT)
            if (alt) robot.keyRelease(KeyEvent.VK_ALT)
        } else {
            val mods = (if (alt) InputEvent.ALT_DOWN_MASK else 0) or (if (shift) InputEvent.SHIFT_DOWN_MASK else 0)
            postKey(KeyEvent.KEY_PRESSED, code, mods, KeyEvent.CHAR_UNDEFINED)
            postKey(KeyEvent.KEY_RELEASED, code, mods, KeyEvent.CHAR_UNDEFINED)
        }
        Thread.sleep(40)
    }

    /** Types lower-case letters and digits. */
    fun type(text: String) {
        for (c in text) {
            val code = KeyEvent.getExtendedKeyCodeForChar(c.code)
            if (robot != null) { robot.keyPress(code); robot.keyRelease(code) } else {
                postKey(KeyEvent.KEY_PRESSED, code, 0, c)
                postKey(KeyEvent.KEY_TYPED, KeyEvent.VK_UNDEFINED, 0, c)
                postKey(KeyEvent.KEY_RELEASED, code, 0, c)
            }
            Thread.sleep(60)
        }
    }

    // ------------------------------------------------------------------------------------------ screenshots

    /** The whole screen the window is on, as the user sees it (system input only). */
    fun shot(name: String) {
        val r = robot ?: return
        runCatching { ImageIO.write(r.createScreenCapture(screen), "png", File(out, "$name.png")) }
    }
}
