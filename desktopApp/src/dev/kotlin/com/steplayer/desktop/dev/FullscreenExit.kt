package com.steplayer.desktop.dev

import com.steplayer.app.R
import com.steplayer.app.StePlayerApp
import com.steplayer.app.ui.nav.Navigator
import com.steplayer.app.ui.nav.Route
import com.steplayer.desktop.WindowControl
import com.steplayer.desktop.WindowsFullscreen
import com.steplayer.desktop.runApp
import com.sun.jna.Native
import com.sun.jna.Pointer
import com.sun.jna.platform.win32.User32
import com.sun.jna.platform.win32.WinDef
import com.sun.jna.platform.win32.WinUser
import com.sun.jna.win32.StdCallLibrary
import java.awt.Frame
import java.awt.Point
import java.awt.Rectangle
import java.awt.Robot
import java.awt.Toolkit
import java.awt.event.KeyEvent
import java.awt.event.WindowEvent
import java.io.File
import kotlin.concurrent.thread

/**
 * Development check: full screen must never be a trap. On the real window ([runApp], as the user starts it) every way
 * in and every way out is tried from every kind of screen and from the player, and after each one the window itself
 * is measured: in full screen it covers the whole monitor with no title bar and nothing in front of it; outside it
 * is exactly where and as it was before, and still answers the mouse.
 *   (tizenApp) NO_EXPIRY=1 node dev/server.mjs 8080 ;  ./gradlew :desktopApp:fullscreenExit -Pout=<dir> [-Pinput=robot|awt]
 * input=robot (default on Windows): the system's own mouse and keyboard; input=awt (elsewhere): the same events
 * posted to the window. Screenshots of the whole screen (robot) are saved in <dir> as `intero-*.png`.
 */
fun main(args: Array<String>) {
    val out = File(args.getOrNull(0) ?: "clicks").apply { mkdirs() }
    val server = args.getOrNull(1) ?: "http://127.0.0.1:8080"
    val windows = System.getProperty("os.name").startsWith("Windows")
    val useRobot = (System.getProperty("input") ?: if (windows) "robot" else "awt") == "robot"
    val app = StePlayerApp()
    seedDemo(app, server, progress = true)
    // As on a new installation (these preferences are per user, not in the data folder).
    app.prefs.uiScale = 1f
    app.prefs.windowBounds = null
    app.prefs.playerFullscreen = true
    // The last check closes the window: the process must stay until the result is printed.
    runApp(app, exitProcessOnClose = false) { window, nav ->
        thread(name = "fullscreen-exit") {
            val robot = if (useRobot) Robot().apply { autoDelay = 60; isAutoWaitForIdle = false } else null
            val code = try { FullscreenCheck(app, RealWindow(window, robot, out), nav, windows).run() } catch (e: Throwable) { e.printStackTrace(System.out); 1 }
            System.exit(code)
        }
    }
}

/** user32 functions JNA's own interface lacks. */
private interface User32Extra : StdCallLibrary {
    /** [point]: x in the low 32 bits, y in the high ones (a POINT passed by value). */
    fun WindowFromPoint(point: Long): WinDef.HWND?
    fun IsIconic(hwnd: WinDef.HWND): Boolean
}

private class FullscreenCheck(val app: StePlayerApp, val w: RealWindow, val nav: Navigator, val windows: Boolean) {
    class Failed(msg: String) : Exception(msg)
    fun fail(msg: String): Nothing = throw Failed(msg)
    fun t(id: Int) = R.texts[id]

    val hint = "Premi Esc o F11"
    val exitButton = "Esci da schermo intero"
    val playerEnter = "Schermo intero (F11)"
    val playerExit = "Esci da schermo intero (F11)"
    val film = "Nebbia su Borgo Asterio"

    var failures = 0
    var n = 0
    /** The window outside full screen, as placed at the start. */
    lateinit var home: Rectangle

    fun route() = w.edt { nav.current.route }
    val inRail: (TestScene.Found) -> Boolean get() = { it.bounds.right <= 92f * w.scale }

    fun step(name: String, block: () -> Unit) {
        n++
        try { block(); println("OK    $n. $name") } catch (e: Throwable) {
            failures++
            println("ERRORE $n. $name: ${e.message ?: e}")
            if (e !is Failed) e.printStackTrace(System.out)
            w.shot("intero-errore-$n")
            println("      schermo intero: ${WindowControl.fullscreen}  finestra: ${w.edt { w.window.bounds }}  schermata: ${route()}")
            println("      sullo schermo: " + runCatching { w.visible().map { it.label.take(40) }.distinct().take(40).joinToString(" | ") }.getOrElse { it.toString() })
            // The next step starts from a known state whatever went wrong here.
            runCatching { reset() }
        }
    }

    // ------------------------------------------------------------------------------------ the window itself

    private val u32: User32? = if (windows) User32.INSTANCE else null
    private val extra: User32Extra? = if (windows) Native.load("user32", User32Extra::class.java) else null
    private val hwnd: WinDef.HWND? by lazy { u32?.let { u -> WinDef.HWND(Pointer(w.edt { w.window.windowHandle })).let { u.GetAncestor(it, 2) ?: it } } }

    private fun rect(r: WinDef.RECT) = "${r.left},${r.top} ${r.right - r.left}x${r.bottom - r.top}"

    /** Why the window is not a proper full screen now; null when it is. */
    fun notFull(): String? {
        if (!WindowControl.fullscreen) return "l'app non si considera a schermo intero"
        val scr = w.screen
        val (loc, size, insets) = w.edt { Triple(w.pane.locationOnScreen, w.pane.size, w.window.insets) }
        if (!windows) {
            // macOS full screen is the system's own (its own space): the content takes the screen.
            return if (size.width >= scr.width && size.height >= scr.height - 80) null else "il contenuto è ${size.width}x${size.height}, lo schermo ${scr.width}x${scr.height}"
        }
        if (loc != scr.location || size != scr.size) return "il contenuto è a ${loc.x},${loc.y} ${size.width}x${size.height}, lo schermo è a ${scr.x},${scr.y} ${scr.width}x${scr.height}"
        if (insets.top != 0 || insets.left != 0 || insets.bottom != 0 || insets.right != 0) return "la finestra ha ancora la cornice (barra del titolo alta ${insets.top})"
        val u = u32!!; val h = hwnd!!
        if (u.GetWindowLong(h, WinUser.GWL_STYLE) and WinUser.WS_CAPTION == WinUser.WS_CAPTION) return "la finestra ha ancora la barra del titolo"
        if (extra!!.IsIconic(h)) return "la finestra è ridotta a icona"
        val monitor = WinUser.MONITORINFO().also { u.GetMonitorInfo(u.MonitorFromWindow(h, WinUser.MONITOR_DEFAULTTONEAREST), it) }.rcMonitor
        val outer = WinDef.RECT().also { u.GetWindowRect(h, it) }
        if (rect(outer) != rect(monitor)) return "la finestra è ${rect(outer)}, il monitor ${rect(monitor)}"
        // Nothing in front of it: the corners, the middle and the bottom edge (where the taskbar is) belong to the window.
        val mw = monitor.right - monitor.left; val mh = monitor.bottom - monitor.top
        for ((fx, fy) in listOf(0.002f to 0.002f, 0.998f to 0.002f, 0.002f to 0.998f, 0.998f to 0.998f, 0.5f to 0.5f, 0.5f to 0.998f, 0.25f to 0.985f, 0.75f to 0.985f)) {
            val x = monitor.left + (mw * fx).toInt().coerceAtMost(mw - 1); val y = monitor.top + (mh * fy).toInt().coerceAtMost(mh - 1)
            val top = extra.WindowFromPoint((y.toLong() shl 32) or (x.toLong() and 0xffffffffL))
            val root = top?.let { u.GetAncestor(it, 2) ?: it }
            if (root?.pointer != h.pointer) return "nel punto $x,$y dello schermo c'è un'altra finestra davanti (barra delle applicazioni?)"
        }
        return null
    }

    /** Why the window is not back as [expected] (outside full screen); null when it is. */
    fun notWindowed(expected: Rectangle, maximized: Boolean = false): String? {
        if (WindowControl.fullscreen) return "l'app si considera ancora a schermo intero"
        val (bounds, insets, state) = w.edt { Triple(w.window.bounds, w.window.insets, w.window.extendedState) }
        if (bounds != expected) return "la finestra è a ${bounds.x},${bounds.y} ${bounds.width}x${bounds.height}, prima era a ${expected.x},${expected.y} ${expected.width}x${expected.height}"
        if (insets.top <= 0) return "la finestra è rimasta senza barra del titolo"
        if ((state and Frame.MAXIMIZED_BOTH == Frame.MAXIMIZED_BOTH) != maximized) return if (maximized) "la finestra non è tornata ingrandita" else "la finestra risulta ingrandita"
        if (state and Frame.ICONIFIED != 0) return "la finestra è ridotta a icona"
        if (windows) {
            val u = u32!!; val h = hwnd!!
            if (u.GetWindowLong(h, WinUser.GWL_STYLE) and WinUser.WS_CAPTION != WinUser.WS_CAPTION) return "la finestra è rimasta senza barra del titolo (stile)"
            if (u.GetWindowLong(h, WinUser.GWL_STYLE) and WinUser.WS_THICKFRAME == 0) return "la finestra non si può più ridimensionare"
        }
        return null
    }

    private fun settle(what: () -> String?, timeoutMs: Long): String? {
        val end = System.currentTimeMillis() + timeoutMs
        var why = what()
        while (why != null && System.currentTimeMillis() < end) { Thread.sleep(60); why = what() }
        if (why != null) return why
        // And it stays so. macOS animates its own full screen for about a second and ignores a new request meanwhile.
        Thread.sleep(if (windows) 350 else 1_400)
        return what()
    }

    fun expectFull(after: String) { settle(::notFull, 8_000)?.let { fail("$after: schermo intero non corretto: $it") } }
    fun expectWindowed(after: String, bounds: Rectangle = home, maximized: Boolean = false) {
        settle({ notWindowed(bounds, maximized) }, 8_000)?.let { fail("$after: non è tornata la finestra di prima: $it") }
    }
    fun expect(what: String, timeoutMs: Long = 8_000, condition: () -> Boolean) { if (!w.until(timeoutMs, condition)) fail(what) }

    // --------------------------------------------------------------------------------------------- actions

    fun click(label: String, contains: Boolean = false, where: (TestScene.Found) -> Boolean = { true }) {
        val f = w.waitFor(label, contains, where = where) ?: fail("«$label» non è sullo schermo")
        w.click(w.onScreen(f.center))
    }
    fun wiggle(fx: Float = 0.5f, fy: Float = 0.42f) { w.move(w.at(fx, fy)); Thread.sleep(80); w.move(w.at(fx + 0.02f, fy + 0.02f)) }

    /** Back to Home in the window, whatever a step left behind. */
    fun reset() {
        w.edt { WindowControl.fullscreen = false; nav.reset(Route.Main); w.window.extendedState = Frame.NORMAL }
        settle({ notWindowed(home) }, 6_000)
        if (w.edt { w.window.bounds } != home) { w.edt { w.window.bounds = home }; Thread.sleep(600) }
        // On purpose the focus is asked for the window itself, not for its content: the keys must work all the same.
        w.edt { w.window.toFront(); w.window.requestFocus() }
        w.waitFor("Continua a guardare", timeoutMs = 10_000)
    }

    class Way(val name: String, val act: () -> Unit)
    val f11 = Way("F11") { w.key(KeyEvent.VK_F11) }
    val altEnter = Way("Alt+Invio") { w.key(KeyEvent.VK_ENTER, alt = true) }
    val keyF = Way("tasto F") { w.key(KeyEvent.VK_F) }
    val doubleClick = Way("doppio clic sul video") { w.click(w.at(0.5f, 0.3f), times = 2) }
    val overlayButton = Way("pulsante «$exitButton»") {
        wiggle()
        val b = w.waitFor(exitButton, timeoutMs = 3_000) ?: fail("muovendo il mouse il pulsante «$exitButton» non compare")
        // It lies over the screen: it must not hide another command (small things with a name: buttons, icons).
        val small = 220f * w.scale
        val hidden = w.visible().filter { it.label != exitButton && it.bounds.width < small && it.bounds.height < small && it.bounds.overlaps(b.bounds) }
        if (hidden.isNotEmpty()) fail("il pulsante «$exitButton» copre: " + hidden.joinToString(" | ") { it.label.take(30) })
        w.click(w.onScreen(b.center))
    }
    fun playerButton(label: String) = Way("pulsante «$label» del player") {
        wiggle()
        val b = w.waitFor(label, timeoutMs = 4_000) ?: fail("muovendo il mouse il pulsante «$label» non compare")
        w.click(w.onScreen(b.center))
    }

    /** Presses Esc until full screen is off; how many times it took (at most [max], else it fails). */
    fun escOut(max: Int): Int {
        for (i in 1..max) {
            w.key(KeyEvent.VK_ESCAPE)
            if (w.until(1_500) { !WindowControl.fullscreen }) return i
        }
        fail("Esc premuto $max volte: lo schermo intero è rimasto")
    }

    fun enter(way: Way) { way.act(); expectFull("entrando con ${way.name}") }
    fun leave(way: Way) { way.act(); expectWindowed("uscendo con ${way.name}") }

    /** «Riproduci», or «Riprendi da …» once the film has been started before. */
    private fun playButton(): TestScene.Found? = w.find(t(R.string.play)) ?: w.find("Riprendi da", contains = true)

    /** The page of a film nobody has started (Film section). */
    fun openFilmPage() {
        reset()
        click(t(R.string.nav_movies), where = inRail)
        expect("la sezione Film non si è aperta") { !w.has("Continua a guardare") }
        click(film, where = { !inRail(it) })
        expect("la scheda del film non si è aperta") { route() is Route.MovieDetail }
        expect("la scheda non mostra il pulsante per riprodurre") { playButton() != null }
        Thread.sleep(500)
    }
    /** Starts the film from its page; with [pause] stops it at once, so it does not end during the check. */
    fun play(pause: Boolean = true) {
        expect("la scheda non mostra il pulsante per riprodurre") { playButton() != null }
        Thread.sleep(300)
        w.click(w.onScreen(playButton()!!.center))
        expect("il player non si è aperto") { route() is Route.Player }
        if (pause) { Thread.sleep(1_500); pauseFilm() }
    }
    fun pauseFilm() {
        repeat(3) {
            wiggle()
            w.waitFor(t(R.string.pause), timeoutMs = 3_000)?.let { w.click(w.onScreen(it.center)) }
            if (w.waitFor(t(R.string.play), timeoutMs = 2_500) != null) return
        }
        fail("il film non è andato in pausa")
    }
    /** The film's page with the player closed, or opens it. */
    fun filmPage() { if (route() !is Route.MovieDetail || WindowControl.fullscreen) openFilmPage() }

    // ----------------------------------------------------------------------------------------------- checks

    fun run(): Int {
        // The window on a known place of the screen (not at its origin, so "back where it was" means something).
        w.edt {
            val gc = w.window.graphicsConfiguration
            val i = Toolkit.getDefaultToolkit().getScreenInsets(gc); val b = gc.bounds
            val usable = Rectangle(b.x + i.left, b.y + i.top, b.width - i.left - i.right, b.height - i.top - i.bottom)
            w.window.bounds = Rectangle(usable.x + 40, usable.y + 30, minOf(1280, usable.width - 80), minOf(760, usable.height - 60))
            w.window.toFront(); w.window.requestFocus()
        }
        Thread.sleep(2_500)
        home = w.edt { w.window.bounds }
        val taskbar = u32?.FindWindow("Shell_TrayWnd", null)?.let { h -> if (u32.IsWindowVisible(h)) rect(WinDef.RECT().also { u32.GetWindowRect(h, it) }) else null }
        println("schermo intero: finestra ${home.x},${home.y} ${home.width}x${home.height}  schermo ${w.screen.width}x${w.screen.height}  scala ${w.scale}  input ${if (w.systemInput) "robot" else "awt"}" +
            (if (windows) "  barra delle applicazioni: ${taskbar ?: "assente"}" else "") + "  render ${runCatching { w.window.renderApi }.getOrNull()}")
        // A click inside: the window is the one the keyboard talks to.
        w.waitFor("Continua a guardare", timeoutMs = 15_000)
        w.click(w.at(0.5f, 0.5f).also { it.y = w.edt { w.pane.locationOnScreen.y } + 6 })
        Thread.sleep(400)
        w.shot("intero-0-finestra")

        step("fuoco della tastiera sulla cornice della finestra (non sul contenuto): F11, Alt+Invio ed Esc funzionano lo stesso") {
            reset()
            for (way in listOf(f11, altEnter)) {
                w.edt { w.window.requestFocus() }
                Thread.sleep(400)
                enter(way)
                w.edt { w.window.requestFocus() }
                Thread.sleep(400)
                if (escOut(1) != 1) fail("Esc")
                expectWindowed("uscendo con Esc")
            }
        }
        step("F11 entra: tutto il monitor, senza barra del titolo, niente davanti; l'avviso dice come uscire") {
            reset()
            enter(f11)
            w.waitFor(hint, contains = true, timeoutMs = 2_000) ?: fail("entrando non compare l'avviso «$hint… per uscire»")
            w.shot("intero-1-home")
            expect("l'avviso non sparisce da solo", 7_000) { !w.has(hint, contains = true) }
            leave(f11)
            w.shot("intero-2-di-nuovo-finestra")
        }
        step("il pulsante «$exitButton» compare muovendo il mouse e sparisce quando il mouse sta fermo") {
            reset()
            enter(f11)
            expect("il pulsante è visibile senza muovere il mouse", 5_000) { !w.has(exitButton) }
            wiggle()
            w.waitFor(exitButton, timeoutMs = 3_000) ?: fail("muovendo il mouse il pulsante non compare")
            w.shot("intero-3-pulsante")
            expect("il pulsante non sparisce con il mouse fermo", 6_000) { !w.has(exitButton) }
            wiggle(0.3f, 0.6f)
            w.waitFor(exitButton, timeoutMs = 3_000) ?: fail("muovendo di nuovo il mouse il pulsante non ricompare")
            leave(overlayButton)
        }
        step("a schermo intero l'app si usa normalmente con il mouse (i clic arrivano dove si vede)") {
            reset()
            enter(altEnter)
            click(t(R.string.nav_movies), where = inRail)
            expect("il clic su Film non è arrivato") { !w.has("Continua a guardare") }
            click(t(R.string.nav_home), where = inRail)
            expect("il clic su Home non è arrivato") { w.has("Continua a guardare") }
            click(t(R.string.nav_settings), where = inRail)
            expect("il clic su Impostazioni non è arrivato") { route() == Route.Settings }
            expectFull("navigando")
            if (escOut(1) != 1) fail("Esc")
            expectWindowed("uscendo con Esc")
            if (route() != Route.Settings) fail("Esc ha anche chiuso le Impostazioni")
        }

        // Every way out from every kind of screen; the screen must stay the same and the window come back as it was.
        class Screen(val name: String, val open: () -> Unit)
        val screens = listOf(
            Screen("Home") { reset() },
            Screen("Impostazioni") { reset(); click(t(R.string.nav_settings), where = inRail); expect("Impostazioni non aperte") { route() == Route.Settings } },
            Screen("Cerca, con testo scritto") {
                reset(); click(t(R.string.nav_search), where = inRail); expect("ricerca non aperta") { route() == Route.Search }
                Thread.sleep(700); w.type("va")
                expect("il testo scritto non compare nel campo di ricerca", 4_000) { w.visible().any { it.label == "va" } }
            },
            Screen("scheda di un film") { openFilmPage() },
            Screen("sezione Live") { reset(); click(t(R.string.nav_live), where = inRail); expect("Live non aperta") { !w.has("Continua a guardare") } },
            Screen("sezione Film") { reset(); click(t(R.string.nav_movies), where = inRail); expect("Film non aperta") { !w.has("Continua a guardare") } },
            Screen("sezione Download") { reset(); click(t(R.string.nav_downloads), where = inRail); expect("Download non aperta") { !w.has("Continua a guardare") } },
        )
        val waysIn = listOf(f11, altEnter)
        var k = 0
        for (screen in screens) {
            step("${screen.name}: si esce con Esc, F11, Alt+Invio e con il pulsante; resta la stessa schermata") {
                screen.open()
                val entry = w.edt { nav.current }
                fun same(after: String) { if (w.edt { nav.current } !== entry) fail("$after la schermata è cambiata (${route()})") }
                for (out in listOf("Esc", "F11", "Alt+Invio", "pulsante")) {
                    val way = waysIn[k++ % 2]
                    enter(way)
                    same("entrando con ${way.name}")
                    when (out) {
                        "Esc" -> { val presses = escOut(1); expectWindowed("uscendo con Esc ($presses)") }
                        "F11" -> leave(f11)
                        "Alt+Invio" -> leave(altEnter)
                        else -> leave(overlayButton)
                    }
                    same("uscendo con $out")
                }
            }
        }
        step("menu «⋮» aperto a schermo intero: Esc chiude prima il menu, poi esce; F11 esce subito") {
            reset()
            enter(f11)
            click(t(R.string.player_menu))
            w.waitFor(t(R.string.remove_continue), timeoutMs = 4_000) ?: fail("il menu non si è aperto")
            w.key(KeyEvent.VK_ESCAPE)
            expect("il primo Esc non ha chiuso il menu", 3_000) { !w.has(t(R.string.remove_continue)) }
            if (!WindowControl.fullscreen) fail("il primo Esc ha chiuso il menu e anche lo schermo intero insieme")
            if (escOut(1) != 1) fail("Esc")
            expectWindowed("uscendo con Esc dopo il menu")
            if (route() != Route.Main) fail("Esc ha cambiato schermata")
            enter(altEnter)
            click(t(R.string.player_menu))
            w.waitFor(t(R.string.remove_continue), timeoutMs = 4_000) ?: fail("il menu non si è aperto")
            leave(f11)
        }

        // ------------------------------------------------------------------------------------------ player
        step("player (nuova installazione): si apre a schermo intero con l'avviso; focus stabile durante la riproduzione; Esc esce") {
            openFilmPage()
            play(pause = false)
            expectFull("aprendo il player")
            w.waitFor(hint, contains = true, timeoutMs = 2_500) ?: fail("aprendo il player a schermo intero non compare l'avviso per uscire")
            w.shot("intero-4-player")
            // Let the video play in full screen for 4 seconds and check focus + full-screen stability continuously
            // (guards against Windows DWM/DirectFlip focus loss or taskbar/frame drift every ~2 s).
            if (windows) expect("la guardia DWM per schermo intero non è attiva", 3_000) { WindowsFullscreen.hasGuard }
            repeat(16) { tick ->
                Thread.sleep(250)
                if (!w.edt { w.window.isActive }) fail("la finestra ha perso il focus attivo al campione ${tick + 1}/16")
                if (windows) {
                    val fg = u32!!.GetForegroundWindow()
                    if (fg?.pointer != hwnd!!.pointer) fail("finestra in primo piano cambiata durante la riproduzione (campione ${tick + 1}/16)")
                }
                notFull()?.let { fail("schermo intero degradato al campione ${tick + 1}/16: $it") }
            }
            pauseFilm()
            if (escOut(1) != 1) fail("Esc")
            expectWindowed("uscendo dal player a schermo intero con Esc")
            if (windows) expect("la guardia DWM è rimasta attiva dopo l'uscita", 3_000) { !WindowsFullscreen.hasGuard }
            if (route() !is Route.Player) fail("Esc ha chiuso anche il player")
        }
        step("player: doppio clic, tasto F, F11, Alt+Invio entrano ed escono (ogni coppia)") {
            if (route() !is Route.Player) { filmPage(); play(); if (WindowControl.fullscreen) leave(f11) }
            val ways = listOf(doubleClick, keyF, f11, altEnter)
            for (a in ways) for (b in ways) {
                a.act(); expectFull("player: entrando con ${a.name}")
                b.act(); expectWindowed("player: entrato con ${a.name}, uscendo con ${b.name}")
                if (route() !is Route.Player) fail("uscendo con ${b.name} si è chiuso il player")
            }
        }
        step("player: il pulsante nei controlli entra ed esce; a schermo intero i controlli compaiono muovendo il mouse") {
            if (route() !is Route.Player) { filmPage(); play(); if (WindowControl.fullscreen) leave(f11) }
            playerButton(playerEnter).act(); expectFull("player: pulsante «$playerEnter»")
            w.shot("intero-5-player-controlli")
            playerButton(playerExit).act(); expectWindowed("player: pulsante «$playerExit»")
            enter(keyF)
            leave(playerButton(playerExit))
            if (route() !is Route.Player) fail("il player si è chiuso")
        }
        step("player con il pannello dei sottotitoli aperto: Esc chiude il pannello, poi esce, poi chiude il player") {
            if (route() !is Route.Player) { filmPage(); play(); if (WindowControl.fullscreen) leave(f11) }
            enter(f11)
            wiggle()
            val before = w.visible().size
            click(t(R.string.audio_and_subtitles))
            expect("il pannello dei sottotitoli non si è aperto", 4_000) { w.visible().size > before + 2 }
            Thread.sleep(500)
            val open = w.visible().size
            w.key(KeyEvent.VK_ESCAPE)
            expect("il primo Esc non ha chiuso il pannello", 3_000) { w.visible().size < open - 2 }
            if (!WindowControl.fullscreen) fail("il primo Esc ha chiuso il pannello e lo schermo intero insieme")
            if (route() !is Route.Player) fail("il primo Esc ha chiuso il player")
            if (escOut(1) != 1) fail("Esc")
            expectWindowed("secondo Esc")
            if (route() !is Route.Player) fail("il secondo Esc ha chiuso anche il player")
            w.key(KeyEvent.VK_ESCAPE)
            expect("il terzo Esc non ha chiuso il player", 4_000) { route() !is Route.Player }
            expectWindowed("chiuso il player")
        }
        step("player chiuso in finestra: si riapre in finestra; freccia Indietro a schermo intero riporta la finestra") {
            filmPage()
            play()
            if (WindowControl.fullscreen) leave(f11)
            w.key(KeyEvent.VK_ESCAPE)
            expect("Esc non ha chiuso il player in finestra") { route() !is Route.Player }
            play()
            expectWindowed("riaprendo il player chiuso in finestra")
            enter(keyF)
            wiggle()
            click(t(R.string.back))
            expect("la freccia Indietro non ha chiuso il player") { route() !is Route.Player }
            expectWindowed("chiudendo con la freccia il player a schermo intero")
        }
        step("player chiuso a schermo intero: si riapre a schermo intero; il tasto laterale del mouse esce, poi chiude") {
            filmPage()
            play()
            if (!WindowControl.fullscreen) enter(keyF)
            wiggle()
            click(t(R.string.back))
            expect("la freccia Indietro non ha chiuso il player") { route() !is Route.Player }
            expectWindowed("chiuso il player")
            play()
            expectFull("riaprendo il player chiuso a schermo intero")
            if (w.backButton(w.at(0.5f, 0.3f))) {
                expectWindowed("tasto Indietro del mouse")
                if (route() !is Route.Player) fail("il tasto Indietro del mouse ha chiuso subito il player")
                w.backButton(w.at(0.5f, 0.3f))
                expect("il secondo tasto Indietro non ha chiuso il player") { route() !is Route.Player }
            } else {
                println("      (questo mouse non ha il tasto laterale: uscita con Esc)")
                if (escOut(1) != 1) fail("Esc")
                expectWindowed("Esc")
                w.key(KeyEvent.VK_ESCAPE)
                expect("Esc non ha chiuso il player") { route() !is Route.Player }
            }
            expectWindowed("chiuso il player")
        }
        step("app già a schermo intero: aprire e chiudere il player non la fa uscire; poi Esc esce") {
            filmPage()
            enter(f11)
            play()
            expectFull("aprendo il player da schermo intero")
            wiggle()
            click(t(R.string.back))
            expect("la freccia Indietro non ha chiuso il player") { route() !is Route.Player }
            expectFull("chiudendo il player (l'app era già a schermo intero)")
            if (escOut(1) != 1) fail("Esc")
            expectWindowed("Esc sulla scheda")
            if (route() !is Route.MovieDetail) fail("Esc ha chiuso anche la scheda")
        }
        step("film arrivato alla fine a schermo intero: Esc esce lo stesso, poi chiude il player") {
            filmPage()
            play(pause = false)
            if (!WindowControl.fullscreen) enter(keyF) else expectFull("aprendo il player")
            // To the end: forward a minute at a time (the test film is short), until the player shows it has stopped.
            val end = System.currentTimeMillis() + 60_000
            var stopped = false
            while (!stopped && System.currentTimeMillis() < end) {
                w.key(KeyEvent.VK_RIGHT, shift = true)
                Thread.sleep(2_500)
                wiggle()
                Thread.sleep(500)
                stopped = w.has(t(R.string.play)) && !w.has(t(R.string.pause))
            }
            if (!stopped) fail("il film non è arrivato alla fine")
            w.shot("intero-5b-film-finito")
            expectFull("a film finito")
            if (escOut(1) != 1) fail("Esc")
            expectWindowed("Esc a film finito")
            w.key(KeyEvent.VK_ESCAPE)
            expect("Esc non ha chiuso il player a film finito") { route() !is Route.Player }
        }
        step("canale live a schermo intero con l'elenco canali aperto: Esc chiude l'elenco, poi esce, poi chiude") {
            reset()
            click(t(R.string.nav_live), where = inRail)
            expect("Live non aperta") { !w.has("Continua a guardare") }
            click("Zefiro", where = { !inRail(it) })
            expect("il canale non si è aperto") { route() is Route.Player }
            Thread.sleep(2_000)
            if (!WindowControl.fullscreen) enter(f11) else expectFull("aprendo il canale")
            wiggle()
            click(t(R.string.channel_list))
            w.waitFor("Ninfea", timeoutMs = 4_000) ?: fail("l'elenco dei canali non si è aperto")
            w.shot("intero-6-live-elenco")
            w.key(KeyEvent.VK_ESCAPE)
            expect("il primo Esc non ha chiuso l'elenco dei canali", 3_000) { !w.has("Ninfea") }
            if (!WindowControl.fullscreen || route() !is Route.Player) fail("il primo Esc ha fatto più che chiudere l'elenco")
            if (escOut(1) != 1) fail("Esc")
            expectWindowed("secondo Esc")
            if (route() !is Route.Player) fail("il secondo Esc ha chiuso anche il canale")
            w.key(KeyEvent.VK_ESCAPE)
            expect("il terzo Esc non ha chiuso il canale", 4_000) { route() !is Route.Player }
        }

        // ------------------------------------------------------------------------------------ window states
        // (Windows only: macOS has its own idea of an enlarged window after its full screen.)
        if (windows) step("finestra ingrandita: schermo intero e ritorno alla finestra ingrandita, con ogni uscita") {
            reset()
            w.edt { w.window.extendedState = Frame.MAXIMIZED_BOTH }
            expect("la finestra non si è ingrandita", 5_000) { w.window.extendedState and Frame.MAXIMIZED_BOTH == Frame.MAXIMIZED_BOTH }
            Thread.sleep(800)
            val big = w.edt { w.window.bounds }
            for (out in listOf(f11, altEnter, overlayButton)) {
                enter(f11)
                out.act(); expectWindowed("ingrandita: uscendo con ${out.name}", big, maximized = true)
            }
            enter(altEnter)
            escOut(1); expectWindowed("ingrandita: uscendo con Esc", big, maximized = true)
            w.edt { w.window.extendedState = Frame.NORMAL }
            expectWindowed("tornando alla finestra normale")
        }
        step("F11 premuto 15 volte di fila e poi Esc: finestra e app restano d'accordo") {
            reset()
            repeat(15) { w.key(KeyEvent.VK_F11) }
            expectFull("dopo 15 F11")
            if (escOut(1) != 1) fail("Esc")
            expectWindowed("dopo Esc")
            repeat(8) { w.key(KeyEvent.VK_F11); Thread.sleep(25) }
            expectWindowed("dopo 8 F11")
            w.edt { WindowControl.toggleFullscreen(); WindowControl.toggleFullscreen() }
            expectWindowed("dopo due cambi nello stesso istante")
        }
        if (windows) step("un'altra finestra prende il posto davanti: StePlayer resta a schermo intero (non si riduce a icona)") {
            reset()
            enter(f11)
            val other = w.edt { Frame("altra finestra").apply { setBounds(home.x + 100, home.y + 100, 320, 200); isVisible = true; toFront(); requestFocus() } }
            Thread.sleep(1_500)
            w.shot("intero-7-altra-finestra")
            val state = w.edt { w.window.extendedState }
            w.edt { other.dispose() }
            if (state and Frame.ICONIFIED != 0) fail("la finestra si è ridotta a icona quando un'altra finestra è passata davanti")
            Thread.sleep(600)
            w.edt { w.window.toFront(); w.window.requestFocus() }
            w.click(w.at(0.6f, 0.9f))
            expectFull("tornando su StePlayer")
            if (escOut(1) != 1) fail("Esc")
            expectWindowed("Esc dopo il cambio di finestra")
        }
        step("dopo tutte le prove l'app risponde ancora a mouse e tastiera") {
            reset()
            click(t(R.string.nav_settings), where = inRail)
            expect("il clic su Impostazioni non è arrivato") { route() == Route.Settings }
            w.key(KeyEvent.VK_ESCAPE)
            expect("Esc non ha chiuso le Impostazioni") { route() == Route.Main }
            expectWindowed("alla fine")
        }
        step("chiusa a schermo intero: al prossimo avvio la finestra è quella di prima, non grande come lo schermo") {
            reset()
            Thread.sleep(800)
            enter(f11)
            // The window is gone after this: nothing below may ask it anything.
            javax.swing.SwingUtilities.invokeAndWait { w.window.dispatchEvent(WindowEvent(w.window, WindowEvent.WINDOW_CLOSING)) }
            Thread.sleep(800)
            val saved = app.prefs.windowBounds ?: fail("la posizione della finestra non è stata salvata")
            val p = saved.split(',').map { it.toFloat() } // saved in dp = AWT units
            if (Math.abs(p[2] - home.width) > 2 || Math.abs(p[3] - home.height) > 2) fail("salvata una finestra di ${p[2].toInt()}x${p[3].toInt()} invece di ${home.width}x${home.height}")
        }
        println(if (failures == 0) "SCHERMO INTERO: tutte le $n prove superate" else "SCHERMO INTERO: $failures prove fallite su $n")
        return if (failures == 0) 0 else 1
    }
}
