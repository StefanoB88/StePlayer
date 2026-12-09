package com.steplayer.desktop.dev

import androidx.compose.ui.awt.ComposeWindow
import androidx.compose.ui.geometry.Offset
import com.steplayer.app.R
import com.steplayer.app.StePlayerApp
import com.steplayer.app.platform.BackDispatcher
import com.steplayer.app.ui.nav.Navigator
import com.steplayer.app.ui.nav.Route
import com.steplayer.desktop.AppRoot
import com.steplayer.desktop.WindowControl
import com.steplayer.desktop.runApp
import java.awt.GraphicsEnvironment
import java.awt.Point
import java.awt.Rectangle
import java.awt.Robot
import java.awt.Toolkit
import java.awt.event.InputEvent
import java.awt.event.KeyEvent
import java.awt.event.MouseEvent
import java.io.File
import javax.imageio.ImageIO
import javax.swing.SwingUtilities
import kotlin.concurrent.thread

/**
 * Development check on the real window: starts the app as the user does ([runApp]: the same window, the same
 * content) and uses it with the mouse, failing when a click does not arrive.
 *   (tizenApp) NO_EXPIRY=1 node dev/server.mjs 8080 ;  ./gradlew :desktopApp:windowClicks -Pout=<dir> [-Pinput=robot|awt]
 * - input=robot (default on Windows): the operating system's own mouse and keyboard events (java.awt.Robot), so the
 *   whole path is covered: Windows -> window -> Compose -> the button.
 * - input=awt (default elsewhere; macOS needs a permission for Robot): the same mouse events posted to the window.
 * Where things are on screen comes from a twin of the UI drawn off screen at the window's size ([TestScene]).
 * Screenshots of the real screen (robot) are saved in <dir>.
 */
fun main(args: Array<String>) {
    val out = File(args.getOrNull(0) ?: "clicks").apply { mkdirs() }
    val server = args.getOrNull(1) ?: "http://127.0.0.1:8080"
    val useRobot = (System.getProperty("input") ?: if (System.getProperty("os.name").startsWith("Windows")) "robot" else "awt") == "robot"
    val app = StePlayerApp()
    seedDemo(app, server, progress = false)
    app.prefs.uiScale = 1f
    app.prefs.windowBounds = null
    // The twin first: the window, composed later, keeps the player launcher.
    val twinNav = Navigator(Route.Main)
    val twinBack = BackDispatcher()
    val twin = TestScene(1440, 900) { AppRoot(app, twinNav, twinBack, 1f) { if (!twinBack.dispatch()) twinNav.pop() } }
    twin.pump(500)
    runApp(app) { window, nav ->
        thread(name = "window-clicks") {
            val code = try { drive(window, nav, twin, twinNav, out, useRobot) } catch (e: Throwable) { e.printStackTrace(System.out); 1 }
            System.exit(code)
        }
    }
}

private fun drive(window: ComposeWindow, nav: Navigator, twin: TestScene, twinNav: Navigator, out: File, useRobot: Boolean): Int {
    val robot = if (useRobot) Robot().apply { autoDelay = 60; isAutoWaitForIdle = false } else null
    fun <T> edt(block: () -> T): T { var r: T? = null; SwingUtilities.invokeAndWait { r = block() }; @Suppress("UNCHECKED_CAST") return r as T }
    fun t(id: Int) = R.texts[id]

    // The window on the visible part of the screen, in front of everything, with the focus.
    edt {
        val gc = window.graphicsConfiguration
        val insets = Toolkit.getDefaultToolkit().getScreenInsets(gc)
        val b = gc.bounds
        val usable = Rectangle(b.x + insets.left, b.y + insets.top, b.width - insets.left - insets.right, b.height - insets.top - insets.bottom)
        window.bounds = Rectangle(usable.x, usable.y, minOf(1440, usable.width), minOf(900, usable.height))
        window.isAlwaysOnTop = true
        window.toFront()
        window.requestFocus()
    }
    Thread.sleep(2500)
    val scale = edt { window.graphicsConfiguration.defaultTransform.scaleX.toFloat() }
    val pane = edt { window.contentPane }
    val paneSize = edt { pane.size }
    println("finestra: ${edt { window.bounds }}  contenuto: ${paneSize.width}x${paneSize.height}  scala: $scale  schermo: ${GraphicsEnvironment.getLocalGraphicsEnvironment().defaultScreenDevice.displayMode.let { "${it.width}x${it.height}" }}  input: ${if (useRobot) "robot" else "awt"}  render: ${runCatching { window.renderApi }.getOrNull()}")
    twin.resize((paneSize.width * scale).toInt(), (paneSize.height * scale).toInt(), scale)

    fun shot(name: String) {
        if (robot == null) return
        runCatching { ImageIO.write(robot.createScreenCapture(edt { window.bounds }), "png", File(out, "$name.png")) }
    }
    /** Screen position (AWT units) of a point of the twin (pixels). */
    fun onScreen(p: Offset): Point = edt { pane.locationOnScreen.let { Point(it.x + (p.x / scale).toInt(), it.y + (p.y / scale).toInt()) } }
    fun post(p: Point, id: Int, modifiers: Int, clicks: Int, button: Int) = edt {
        val local = Point(p); SwingUtilities.convertPointFromScreen(local, window)
        val target = SwingUtilities.getDeepestComponentAt(window, local.x, local.y) ?: window
        val q = SwingUtilities.convertPoint(window, local, target)
        target.dispatchEvent(MouseEvent(target, id, System.currentTimeMillis(), modifiers, q.x, q.y, p.x, p.y, clicks, false, button))
    }
    fun realClick(p: Point, times: Int = 1) {
        if (robot != null) {
            robot.mouseMove(p.x - 8, p.y - 8); robot.mouseMove(p.x, p.y)
            repeat(times) { robot.mousePress(InputEvent.BUTTON1_DOWN_MASK); robot.mouseRelease(InputEvent.BUTTON1_DOWN_MASK) }
        } else {
            post(Point(p.x - 8, p.y - 8), MouseEvent.MOUSE_MOVED, 0, 0, MouseEvent.NOBUTTON)
            post(p, MouseEvent.MOUSE_MOVED, 0, 0, MouseEvent.NOBUTTON)
            for (i in 1..times) {
                post(p, MouseEvent.MOUSE_PRESSED, InputEvent.BUTTON1_DOWN_MASK, i, MouseEvent.BUTTON1)
                post(p, MouseEvent.MOUSE_RELEASED, 0, i, MouseEvent.BUTTON1)
                post(p, MouseEvent.MOUSE_CLICKED, 0, i, MouseEvent.BUTTON1)
                Thread.sleep(50)
            }
        }
    }
    fun until(timeoutMs: Long = 8_000, condition: () -> Boolean): Boolean {
        val end = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < end) { if (edt(condition)) return true; Thread.sleep(50) }
        return edt(condition)
    }
    fun route() = nav.current.route

    var failures = 0
    var n = 0
    class Failed(msg: String) : Exception(msg)
    fun step(name: String, block: () -> Unit) {
        n++
        try { block(); println("OK    $n. $name") } catch (e: Throwable) {
            failures++
            println("ERRORE $n. $name: ${e.message ?: e}")
            if (e !is Failed) e.printStackTrace(System.out)
            shot("finestra-errore-$n")
        }
    }
    /** Click in the real window on what the twin shows as [label]; with [alsoTwin] the twin follows. */
    fun click(label: String, alsoTwin: Boolean = true, where: (TestScene.Found) -> Boolean = { true }) {
        if (!twin.waitFor(8_000) { twin.visible().any { it.label == label && where(it) } }) throw Failed("«$label» non è sullo schermo")
        twin.pump(400)
        val f = twin.visible().first { it.label == label && where(it) }
        realClick(onScreen(f.center))
        if (alsoTwin) twin.click(f.center)
    }
    fun expect(what: String, timeoutMs: Long = 8_000, condition: () -> Boolean) { if (!until(timeoutMs, condition)) throw Failed(what) }
    val inRail: (TestScene.Found) -> Boolean = { it.bounds.right <= 92f * scale }

    shot("finestra-inizio")
    step("finestra: Impostazioni dalla barra laterale") {
        click(t(R.string.nav_settings), where = inRail)
        expect("il clic non è arrivato: le Impostazioni non si sono aperte") { route() == Route.Settings }
    }
    shot("finestra-impostazioni")
    step("finestra: freccia Indietro") {
        click(t(R.string.back))
        expect("il clic non è arrivato: le Impostazioni sono rimaste aperte") { route() == Route.Main }
    }
    step("finestra: Cerca dalla barra laterale, poi Indietro") {
        click(t(R.string.nav_search), where = inRail)
        expect("il clic non è arrivato: la ricerca non si è aperta") { route() == Route.Search }
        click(t(R.string.back))
        expect("il clic non è arrivato: la ricerca è rimasta aperta") { route() == Route.Main }
    }
    step("finestra: «Dettagli» del film in evidenza") {
        click(t(R.string.details), where = { it.bounds.top < 420f * scale })
        expect("il clic non è arrivato: la scheda del film non si è aperta") { route() is Route.MovieDetail }
    }
    step("finestra: «Riproduci» apre il player") {
        click(t(R.string.play), alsoTwin = false)
        expect("il clic non è arrivato: il player non si è aperto") { route() is Route.Player }
    }
    step("finestra: doppio clic sul video = schermo intero / finestra, di nuovo = come prima") {
        if (route() !is Route.Player) throw Failed("il player non è aperto")
        Thread.sleep(1800)
        shot("finestra-player")
        // A new installation opens the player in full screen: a double click must switch, a second one switch back.
        val before = WindowControl.fullscreen
        fun centre(): Point = edt { pane.locationOnScreen.let { Point(it.x + pane.width / 2, it.y + pane.height / 3) } }
        // A machine that draws slowly (no graphics card, as the build servers) can let the two clicks through as two
        // single ones now and then: the double click is tried again, three times in all, and the log says so.
        fun doubleClickUntil(fullscreen: Boolean): Boolean {
            repeat(3) { attempt ->
                realClick(centre(), times = 2)
                if (until(3_000) { WindowControl.fullscreen == fullscreen }) {
                    if (attempt > 0) println("      (doppio clic riconosciuto al tentativo ${attempt + 1})")
                    return true
                }
            }
            return false
        }
        if (!doubleClickUntil(!before)) throw Failed("il doppio clic non ha cambiato lo schermo intero (era ${if (before) "attivo" else "spento"})")
        Thread.sleep(1200)
        shot("finestra-player-dopo-doppio-clic")
        if (!doubleClickUntil(before)) throw Failed("il secondo doppio clic non ha riportato lo schermo intero com'era")
        Thread.sleep(500)
    }
    if (robot != null) step("finestra: Esc lascia lo schermo intero, poi torna indietro") {
        // From the player when the (short) test film is still on, otherwise from the settings in full screen.
        if (route() !is Route.Player) { edt { nav.navigate(Route.Settings) }; Thread.sleep(600) }
        edt { WindowControl.fullscreen = true }
        Thread.sleep(1200)
        val screen = edt { nav.current }
        robot.keyPress(KeyEvent.VK_ESCAPE); robot.keyRelease(KeyEvent.VK_ESCAPE)
        expect("Esc non ha lasciato lo schermo intero") { !WindowControl.fullscreen }
        if (edt { nav.current } !== screen) throw Failed("il primo Esc ha anche chiuso la schermata")
        Thread.sleep(800)
        robot.keyPress(KeyEvent.VK_ESCAPE); robot.keyRelease(KeyEvent.VK_ESCAPE)
        expect("il secondo Esc non ha chiuso la schermata") { nav.current !== screen }
    }
    shot("finestra-fine")
    println(if (failures == 0) "FINESTRA: tutte le $n prove superate" else "FINESTRA: $failures prove fallite su $n")
    return if (failures == 0) 0 else 1
}
