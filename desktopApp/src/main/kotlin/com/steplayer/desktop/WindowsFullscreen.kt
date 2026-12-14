package com.steplayer.desktop

import com.sun.jna.Native
import com.sun.jna.Pointer
import com.sun.jna.platform.win32.User32
import com.sun.jna.platform.win32.WinDef
import com.sun.jna.platform.win32.WinUser
import com.sun.jna.ptr.IntByReference
import com.sun.jna.win32.StdCallLibrary
import java.awt.Color
import java.awt.Window
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicLong
import javax.swing.SwingUtilities

/**
 * Full screen on Windows: the window itself without title bar and borders, exactly over its monitor (taskbar
 * included), as browsers and video players do it.
 *
 * Not AWT's "full-screen exclusive mode" (what Compose's `WindowPlacement.Fullscreen` uses): with a normal, decorated
 * window that mode keeps the title bar on screen, puts the window above all the others and minimises it as soon as
 * another window is activated (no second monitor during a film).
 *
 * On Windows 10/11 with Direct3D 12 (`DXGI_SWAP_EFFECT_FLIP_DISCARD`), a borderless window matching `rcMonitor`
 * gets promoted by DWM into single-plane DirectFlip / Independent Flip, which triggers VRR/FreeSync/MPO oscillation
 * every ~2 s when an event-driven Compose/video app presents at 0 or 24-30 fps (looking like repeated focus loss and
 * heavy stutter on AMD Radeon / high-refresh gaming PCs). Keeping a 1×1 owned, invisible, non-focusable, click-through
 * layered guard window above our window while in full screen keeps DWM in stable Composed Flip (matching windowed mode)
 * without ever stealing focus or covering other apps.
 *
 * The calls run on their own thread, in order, so the interface never waits for the window manager.
 */
object WindowsFullscreen {
    val available: Boolean = System.getProperty("os.name").orEmpty().startsWith("Windows")

    /** Window state before full screen: frame styles and placement (normal position, maximised or not). */
    private class Saved(val style: Int, val exStyle: Int, val placement: WinUser.WINDOWPLACEMENT)

    private interface Dwmapi : StdCallLibrary {
        fun DwmSetWindowAttribute(hwnd: WinDef.HWND, dwAttribute: Int, pvAttribute: IntByReference, cbAttribute: Int): Int
    }

    private val dwmapi: Dwmapi? by lazy { runCatching { Native.load("dwmapi", Dwmapi::class.java) }.getOrNull() }

    /** Strip full WS_OVERLAPPEDWINDOW (caption, thick frame, sysmenu, min/max boxes) to avoid Windows 11 DWM frame/focus glitches. */
    private const val FRAME = WinUser.WS_OVERLAPPEDWINDOW
    private const val EX_FRAME = 0x00000001 or 0x00000100 or 0x00000200 or 0x00020000 // DLGMODALFRAME, WINDOWEDGE, CLIENTEDGE, STATICEDGE
    private const val WS_EX_TOOLWINDOW = 0x00000080
    private const val WS_EX_NOACTIVATE = 0x08000000
    private const val DWMWA_TRANSITIONS_FORCEDISABLED = 3
    private const val GA_ROOT = 2

    private val worker = Executors.newSingleThreadExecutor { r -> Thread(r, "window-fullscreen").apply { isDaemon = true } }
    private val generation = AtomicLong(0L)
    private var saved: Saved? = null
    /** EDT-only owned 1×1 invisible layered guard window that keeps DWM in Composed Flip during full screen. */
    private var dwmGuard: Window? = null

    /** True while the window is in full screen (after the window manager has done it). */
    @Volatile var active = false
        private set

    /** True while the DWM Composed-Flip guard window is currently shown (for diagnostics/tests). */
    @Volatile var hasGuard = false
        private set

    /**
     * Enters or leaves full screen for the window with [handle] (any handle inside it). [owner] is the AWT window
     * used to own the invisible DWM composition guard while full screen is active. [onFailure] runs when Windows
     * refuses, so the caller can fall back to the standard way.
     */
    fun set(handle: Long, on: Boolean, owner: Window? = null, onFailure: (Throwable) -> Unit = {}) {
        val gen = generation.incrementAndGet()
        worker.execute {
            try {
                val u = User32.INSTANCE
                val hwnd = WinDef.HWND(Pointer(handle)).let { u.GetAncestor(it, GA_ROOT) ?: it }
                if (on) enter(u, hwnd, owner, gen) else leave(u, hwnd)
            } catch (t: Throwable) {
                onFailure(t)
            }
        }
    }

    /** Cleans up the DWM guard window when the main window is disposed. */
    fun disposeGuard() {
        generation.incrementAndGet()
        SwingUtilities.invokeLater(::hideGuardOnEdt)
    }

    private fun setTransitionsDisabled(hwnd: WinDef.HWND, disabled: Boolean) {
        runCatching {
            dwmapi?.DwmSetWindowAttribute(hwnd, DWMWA_TRANSITIONS_FORCEDISABLED, IntByReference(if (disabled) 1 else 0), 4)
        }
    }

    private fun enter(u: User32, hwnd: WinDef.HWND, owner: Window?, gen: Long) {
        if (saved != null) {
            if (owner != null && !hasGuard) {
                val monitor = WinUser.MONITORINFO()
                if (u.GetMonitorInfo(u.MonitorFromWindow(hwnd, WinUser.MONITOR_DEFAULTTONEAREST), monitor).booleanValue()) {
                    val left = monitor.rcMonitor.left
                    val top = monitor.rcMonitor.top
                    SwingUtilities.invokeLater { showGuardOnEdt(owner, left, top, gen) }
                }
            }
            return
        }
        val placement = WinUser.WINDOWPLACEMENT()
        check(u.GetWindowPlacement(hwnd, placement).booleanValue()) { "GetWindowPlacement" }
        setTransitionsDisabled(hwnd, true)
        // A maximised window keeps the taskbar in front even when it covers the monitor: back to normal first
        // (the placement saved above brings it back maximised).
        if (u.GetWindowLong(hwnd, WinUser.GWL_STYLE) and WinUser.WS_MAXIMIZE != 0) u.ShowWindow(hwnd, WinUser.SW_RESTORE)
        val style = u.GetWindowLong(hwnd, WinUser.GWL_STYLE)
        val exStyle = u.GetWindowLong(hwnd, WinUser.GWL_EXSTYLE)
        val monitor = WinUser.MONITORINFO()
        check(u.GetMonitorInfo(u.MonitorFromWindow(hwnd, WinUser.MONITOR_DEFAULTTONEAREST), monitor).booleanValue()) { "GetMonitorInfo" }
        saved = Saved(style, exStyle, placement)
        u.SetWindowLong(hwnd, WinUser.GWL_STYLE, style and FRAME.inv())
        u.SetWindowLong(hwnd, WinUser.GWL_EXSTYLE, exStyle and EX_FRAME.inv())
        val r = monitor.rcMonitor
        u.SetWindowPos(hwnd, null, r.left, r.top, r.right - r.left, r.bottom - r.top, WinUser.SWP_NOOWNERZORDER or WinUser.SWP_FRAMECHANGED)
        active = true
        if (owner != null) {
            val left = r.left
            val top = r.top
            SwingUtilities.invokeLater { showGuardOnEdt(owner, left, top, gen) }
        }
    }

    private fun leave(u: User32, hwnd: WinDef.HWND) {
        SwingUtilities.invokeLater(::hideGuardOnEdt)
        val s = saved ?: return
        saved = null
        // Only the frame bits go back: whatever else changed meanwhile (visible, minimised…) stays as it is.
        u.SetWindowLong(hwnd, WinUser.GWL_STYLE, (u.GetWindowLong(hwnd, WinUser.GWL_STYLE) and FRAME.inv()) or (s.style and FRAME))
        u.SetWindowLong(hwnd, WinUser.GWL_EXSTYLE, (u.GetWindowLong(hwnd, WinUser.GWL_EXSTYLE) and EX_FRAME.inv()) or (s.exStyle and EX_FRAME))
        u.SetWindowPlacement(hwnd, s.placement)
        u.SetWindowPos(
            hwnd, null, 0, 0, 0, 0,
            WinUser.SWP_NOMOVE or WinUser.SWP_NOSIZE or WinUser.SWP_NOZORDER or WinUser.SWP_NOOWNERZORDER or WinUser.SWP_FRAMECHANGED,
        )
        setTransitionsDisabled(hwnd, false)
        active = false
    }

    private fun showGuardOnEdt(owner: Window, left: Int, top: Int, gen: Long) {
        if (generation.get() != gen || !active || !owner.isDisplayable) return
        hideGuardOnEdt()
        runCatching {
            val guard = Window(owner).apply {
                focusableWindowState = false
                isAutoRequestFocus = false
                type = Window.Type.UTILITY
                background = Color.BLACK
                setBounds(0, 0, 1, 1)
                runCatching { opacity = 1f / 255f }
                isVisible = true
            }
            val ptr = Native.getWindowPointer(guard)
            val guardHwnd = WinDef.HWND(ptr)
            val u = User32.INSTANCE
            val ex = u.GetWindowLong(guardHwnd, WinUser.GWL_EXSTYLE)
            u.SetWindowLong(
                guardHwnd,
                WinUser.GWL_EXSTYLE,
                ex or WinUser.WS_EX_LAYERED or WinUser.WS_EX_TRANSPARENT or WS_EX_NOACTIVATE or WS_EX_TOOLWINDOW,
            )
            u.SetLayeredWindowAttributes(guardHwnd, 0, 1.toByte(), WinUser.LWA_ALPHA)
            u.SetWindowPos(
                guardHwnd, null, left, top, 1, 1,
                WinUser.SWP_NOACTIVATE or WinUser.SWP_NOOWNERZORDER or WinUser.SWP_FRAMECHANGED or WinUser.SWP_SHOWWINDOW,
            )
            dwmGuard = guard
            hasGuard = true
        }
    }

    private fun hideGuardOnEdt() {
        val g = dwmGuard ?: return
        dwmGuard = null
        hasGuard = false
        runCatching {
            g.isVisible = false
            g.dispose()
        }
    }
}
