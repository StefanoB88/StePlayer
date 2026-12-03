package com.steplayer.desktop

import com.sun.jna.Pointer
import com.sun.jna.platform.win32.User32
import com.sun.jna.platform.win32.WinDef
import com.sun.jna.platform.win32.WinUser
import java.util.concurrent.Executors

/**
 * Full screen on Windows: the window itself without title bar and borders, exactly over its monitor (taskbar
 * included), as browsers and video players do it.
 *
 * Not AWT's "full-screen exclusive mode" (what Compose's `WindowPlacement.Fullscreen` uses): with a normal, decorated
 * window that mode keeps the title bar on screen, puts the window above all the others and minimises it as soon as
 * another window is activated (no second monitor during a film).
 *
 * The calls run on their own thread, in order, so the interface never waits for the window manager.
 */
internal object WindowsFullscreen {
    val available: Boolean = System.getProperty("os.name").orEmpty().startsWith("Windows")

    /** Window state before full screen: frame styles and placement (normal position, maximised or not). */
    private class Saved(val style: Int, val exStyle: Int, val placement: WinUser.WINDOWPLACEMENT)

    private const val FRAME = WinUser.WS_CAPTION or WinUser.WS_THICKFRAME
    private const val EX_FRAME = 0x00000001 or 0x00000100 or 0x00000200 or 0x00020000 // DLGMODALFRAME, WINDOWEDGE, CLIENTEDGE, STATICEDGE
    private const val GA_ROOT = 2

    private val worker = Executors.newSingleThreadExecutor { r -> Thread(r, "window-fullscreen").apply { isDaemon = true } }
    private var saved: Saved? = null

    /** True while the window is in full screen (after the window manager has done it). */
    @Volatile var active = false
        private set

    /**
     * Enters or leaves full screen for the window with [handle] (any handle inside it). [onFailure] runs when Windows
     * refuses, so the caller can fall back to the standard way.
     */
    fun set(handle: Long, on: Boolean, onFailure: (Throwable) -> Unit = {}) {
        worker.execute {
            try {
                val u = User32.INSTANCE
                val hwnd = WinDef.HWND(Pointer(handle)).let { u.GetAncestor(it, GA_ROOT) ?: it }
                if (on) enter(u, hwnd) else leave(u, hwnd)
            } catch (t: Throwable) {
                onFailure(t)
            }
        }
    }

    private fun enter(u: User32, hwnd: WinDef.HWND) {
        if (saved != null) return
        val placement = WinUser.WINDOWPLACEMENT()
        check(u.GetWindowPlacement(hwnd, placement).booleanValue()) { "GetWindowPlacement" }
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
    }

    private fun leave(u: User32, hwnd: WinDef.HWND) {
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
        active = false
    }
}
