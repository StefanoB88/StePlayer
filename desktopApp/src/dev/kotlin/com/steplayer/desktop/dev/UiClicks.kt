package com.steplayer.desktop.dev

import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.pointer.PointerButton
import com.steplayer.app.R
import com.steplayer.app.StePlayerApp
import com.steplayer.app.platform.BackDispatcher
import com.steplayer.app.ui.nav.Navigator
import com.steplayer.app.ui.nav.Route
import com.steplayer.desktop.AppRoot
import com.steplayer.desktop.WindowControl
import java.io.File

/**
 * Development check: uses the app with the mouse only, off screen, on the same root the window shows ([AppRoot]),
 * and fails when a click does not do what it should. Needs the tizenApp dev server:
 *   (tizenApp) NO_EXPIRY=1 node dev/server.mjs 8080 ;  ./gradlew :desktopApp:uiClicks -Pout=<dir>
 * A screenshot of every failed step is saved in <dir>.
 */
fun main(args: Array<String>) {
    val out = File(args.getOrNull(0) ?: "clicks").apply { mkdirs() }
    val server = args.getOrNull(1) ?: "http://127.0.0.1:8080"
    val verbose = System.getProperty("dump") == "1"
    val app = StePlayerApp()
    val demo = seedDemo(app, server)
    val nav = Navigator(Route.Main)
    val back = BackDispatcher()
    fun goBack() { if (back.dispatch()) return; if (WindowControl.fullscreen) { WindowControl.fullscreen = false; return }; nav.pop() }
    val scene = TestScene(1440, 900) { AppRoot(app, nav, back, 1f) { goBack() } }
    fun t(id: Int) = R.texts[id]

    class Failed(msg: String) : Exception(msg)
    fun fail(msg: String): Nothing = throw Failed(msg)
    fun on(label: String, contains: Boolean = false, where: (TestScene.Found) -> Boolean = { true }): TestScene.Found =
        scene.visible().firstOrNull { (if (contains) it.label.contains(label, true) else it.label == label) && where(it) }
            ?: fail("«$label» non è sullo schermo")
    fun click(label: String, contains: Boolean = false, where: (TestScene.Found) -> Boolean = { true }) = scene.click(on(label, contains, where).center)
    fun expect(what: String, timeoutMs: Long = 8_000, condition: () -> Boolean) { if (!scene.waitFor(timeoutMs, condition)) fail("dopo il clic: $what") }
    fun route() = nav.current.route
    val inRail: (TestScene.Found) -> Boolean = { it.bounds.right <= 92f }

    var failures = 0
    var n = 0
    fun step(name: String, block: () -> Unit) {
        n++
        try {
            block()
            println("OK    $n. $name")
        } catch (e: Throwable) {
            failures++
            println("ERRORE $n. $name: ${e.message ?: e}")
            if (e !is Failed) e.printStackTrace(System.out)
            runCatching { scene.screenshot(File(out, "errore-$n.png")) }
            println("      sullo schermo: " + scene.visible().map { it.label.take(40) }.distinct().take(40).joinToString(" | "))
        }
        if (verbose) println("      [$n] " + scene.visible().joinToString(" | ") { "${it.label.take(40)}@${it.bounds.left.toInt()},${it.bounds.top.toInt()}" })
    }
    /** Back to the main screen on Home, whatever the previous step left. */
    fun home() {
        scene.ui { WindowControl.fullscreen = false; nav.reset(Route.Main) }
        if (!scene.waitFor { scene.has("Continua a guardare") || scene.has("Film aggiunti di recente") }) fail("la Home non si è caricata")
    }

    scene.pump(1500)
    step("la Home si carica") { home() }

    // ------------------------------------------------------------------------------------------ side rail
    step("barra laterale: Film") {
        click(t(R.string.nav_movies), where = inRail)
        expect("la sezione Film non si è aperta") { !scene.has("Continua a guardare") && scene.visible().any { !inRail(it) && it.label == "Le lanterne di Vetrano" } }
    }
    step("barra laterale: Serie") {
        click(t(R.string.nav_series), where = inRail)
        expect("la sezione Serie non si è aperta") { scene.visible().any { !inRail(it) && it.label == "I giorni di Valmora" } && !scene.has("Le lanterne di Vetrano") }
    }
    step("barra laterale: Live") {
        click(t(R.string.nav_live), where = inRail)
        expect("la sezione Live non si è aperta") { !scene.has("I giorni di Valmora") && scene.visible().count { !inRail(it) } > 3 }
    }
    step("barra laterale: Download") {
        click(t(R.string.nav_downloads), where = inRail)
        expect("la sezione Download non si è aperta") { scene.visible().count { it.label == t(R.string.nav_downloads) && !inRail(it) } >= 1 }
    }
    step("barra laterale: Home") {
        click(t(R.string.nav_home), where = inRail)
        expect("la Home non è tornata") { scene.has("Continua a guardare") }
    }
    step("barra laterale: Impostazioni, poi freccia Indietro") {
        click(t(R.string.nav_settings), where = inRail)
        expect("le Impostazioni non si sono aperte") { route() == Route.Settings }
        scene.pump(400)
        click(t(R.string.back))
        expect("la freccia Indietro non ha chiuso le Impostazioni") { route() == Route.Main }
    }
    step("barra laterale: Cerca, poi tasto laterale del mouse (Indietro)") {
        home()
        click(t(R.string.nav_search), where = inRail)
        expect("la ricerca non si è aperta") { route() == Route.Search }
        scene.pump(400)
        scene.click(Offset(700f, 500f), PointerButton.Back)
        expect("il tasto Indietro del mouse non ha chiuso la ricerca") { route() == Route.Main }
    }

    // ----------------------------------------------------------------------------------------------- Home
    step("Home: icona Impostazioni in alto a destra") {
        home()
        click(t(R.string.nav_settings), where = { !inRail(it) })
        expect("le Impostazioni non si sono aperte") { route() == Route.Settings }
    }
    step("Home: «Dettagli» del film in evidenza") {
        home()
        click(t(R.string.details), where = { it.bounds.top < 420f })
        expect("la scheda del film non si è aperta") { route() is Route.MovieDetail }
    }
    step("Continua a guardare: «i» apre la scheda") {
        home()
        click(t(R.string.details), where = { it.bounds.top > 500f })
        expect("la scheda non si è aperta") { route() is Route.SeriesDetail || route() is Route.MovieDetail }
    }
    step("Continua a guardare: ⋮ apre il menu, «Rimuovi» toglie la scheda") {
        home()
        val cards = scene.visible().count { it.label == t(R.string.player_menu) }
        click(t(R.string.player_menu))
        expect("il menu non si è aperto") { scene.has(t(R.string.remove_continue)) }
        scene.pump(300)
        click(t(R.string.remove_continue))
        expect("la scheda non è stata rimossa") { scene.visible().count { it.label == t(R.string.player_menu) } == cards - 1 }
    }
    step("rotellina del mouse: la Home scorre") {
        home()
        val before = on("Film aggiunti di recente").bounds.top
        scene.wheel(Offset(760f, 500f), 6f)
        expect("la pagina non è scorsa") { (scene.find("Film aggiunti di recente")?.bounds?.top ?: -1f) < before - 40f }
    }

    // ------------------------------------------------------------------------------------- film and player
    step("Film: clic su una locandina apre la scheda") {
        home()
        click(t(R.string.nav_movies), where = inRail)
        expect("la sezione Film non si è aperta") { !scene.has("Continua a guardare") && scene.visible().any { !inRail(it) && it.label == "Nebbia su Borgo Asterio" } }
        scene.pump(400)
        click("Nebbia su Borgo Asterio")
        expect("la scheda del film non si è aperta") { route() is Route.MovieDetail }
    }
    step("scheda film: «Riproduci» apre il player") {
        expect("la scheda non mostra «Riproduci»") { scene.has(t(R.string.play)) }
        scene.pump(400)
        click(t(R.string.play))
        expect("il player non si è aperto") { route() is Route.Player }
    }
    step("player: il mouse mostra i controlli, pausa e ripresa") {
        if (route() !is Route.Player) fail("il player non è aperto")
        scene.pump(2500)
        scene.moveTo(Offset(700f, 400f)); scene.moveTo(Offset(720f, 420f))
        expect("i controlli non sono comparsi muovendo il mouse") { scene.has(t(R.string.pause)) || scene.has(t(R.string.play)) }
        val first = if (scene.has(t(R.string.pause))) t(R.string.pause) else t(R.string.play)
        val then = if (first == t(R.string.pause)) t(R.string.play) else t(R.string.pause)
        click(first)
        expect("il pulsante «$first» non ha risposto") { scene.has(then) }
    }
    step("player: doppio clic sul video = schermo intero / finestra, di nuovo = come prima") {
        if (route() !is Route.Player) fail("il player non è aperto")
        scene.pump(600)
        // A new installation opens the player in full screen, later it opens as it was left: either way a double
        // click must switch, and a second one switch back.
        val before = WindowControl.fullscreen
        scene.doubleClick(Offset(720f, 300f))
        expect("il doppio clic non ha cambiato lo schermo intero (era ${if (before) "attivo" else "spento"})") { WindowControl.fullscreen != before }
        scene.pump(600)
        scene.doubleClick(Offset(720f, 300f))
        expect("il secondo doppio clic non ha riportato lo schermo intero com'era") { WindowControl.fullscreen == before }
    }
    step("player: freccia Indietro") {
        if (route() !is Route.Player) fail("il player non è aperto")
        scene.pump(600)
        scene.moveTo(Offset(600f, 380f)); scene.moveTo(Offset(620f, 400f))
        expect("i controlli non sono comparsi") { scene.has(t(R.string.back)) }
        click(t(R.string.back))
        expect("il player non si è chiuso") { route() !is Route.Player }
    }

    // ---------------------------------------------------------------------------------------- full screen
    step("schermo intero: i clic funzionano e «Esci da schermo intero» risponde") {
        home()
        scene.ui { WindowControl.fullscreen = true }
        scene.pump(300)
        click(t(R.string.nav_movies), where = inRail)
        expect("a schermo intero il clic sulla barra laterale non funziona") { !scene.has("Continua a guardare") }
        scene.moveTo(Offset(600f, 300f)); scene.moveTo(Offset(640f, 320f))
        expect("il pulsante «Esci da schermo intero» non compare muovendo il mouse") { scene.has("Esci da schermo intero") }
        scene.pump(300)
        click("Esci da schermo intero")
        expect("«Esci da schermo intero» non ha risposto") { !WindowControl.fullscreen }
    }

    // ----------------------------------------------------------------------------------------- first run
    step("primo avvio: casella di conferma e «Ho capito e accetto»") {
        scene.ui { app.prefs.disclaimerAccepted = false; nav.reset(Route.Onboarding) }
        expect("la schermata di benvenuto non è comparsa") { scene.has(t(R.string.disclaimer_accept)) }
        scene.pump(400)
        click(t(R.string.disclaimer_checkbox))
        scene.pump(300)
        click(t(R.string.disclaimer_accept))
        expect("«${t(R.string.disclaimer_accept)}» non ha risposto") { route() != Route.Onboarding }
    }

    scene.screenshot(File(out, "fine.png"))
    println("CLIC: fotogramma medio %.0f ms".format(scene.averageFrameMs))
    println(if (failures == 0) "CLIC: tutte le $n prove superate" else "CLIC: $failures prove fallite su $n")
    System.exit(if (failures == 0) 0 else 1)
}
