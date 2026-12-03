package com.steplayer.desktop.dev

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.ImageComposeScene
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.unit.Density
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.LifecycleRegistry
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.steplayer.app.StePlayerApp
import com.steplayer.app.platform.BackDispatcher
import com.steplayer.app.platform.Configuration
import com.steplayer.app.platform.LocalBackDispatcher
import com.steplayer.app.platform.LocalConfiguration
import com.steplayer.app.platform.LocalContext
import com.steplayer.app.player.PlayKind
import com.steplayer.app.player.PlayRequest
import com.steplayer.app.ui.nav.AppNavHost
import com.steplayer.app.ui.nav.Navigator
import com.steplayer.app.ui.nav.Route
import com.steplayer.app.ui.theme.Palette
import com.steplayer.app.ui.theme.StePlayerTheme
import com.steplayer.shared.model.ContentType
import com.steplayer.shared.model.SourceInput
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import org.jetbrains.skia.EncodedImageFormat
import java.io.File

/**
 * Development check of the whole UI without a window: adds the tizenApp dev server as a source, syncs, renders the
 * main screens (and a few seconds of the player) off screen and saves PNGs.
 *   (tizenApp) NO_EXPIRY=1 node dev/server.mjs 8080 ;  ./gradlew :desktopApp:uiShots -Pout=<dir>
 */
@OptIn(ExperimentalComposeUiApi::class)
private var seriesId: String? = null

fun main(args: Array<String>) {
    val out = File(args.getOrNull(0) ?: "shots").apply { mkdirs() }
    val server = args.getOrNull(1) ?: "http://127.0.0.1:8080"
    val app = StePlayerApp()
    app.prefs.disclaimerAccepted = true
    val store = System.getProperty("store") == "1"
    val (sourceId, movieId, channelId) = runBlocking(Dispatchers.IO) {
        val id = app.core.sources.current()?.id ?: app.core.sources.add(SourceInput.Xtream("Demo", server, "demo", "demo"))
        app.core.sync.sync(id)
        val movie = app.core.catalog.categories(id, ContentType.MOVIE).first().firstNotNullOfOrNull { c -> app.core.catalog.movies(id, c.id).first().firstOrNull() }
        val ch = app.core.catalog.categories(id, ContentType.LIVE).first().firstNotNullOfOrNull { c -> app.core.catalog.channels(id, c.id).first().firstOrNull() }
        seriesId = app.core.catalog.categories(id, ContentType.SERIES).first().firstNotNullOfOrNull { c -> app.core.catalog.series(id, c.id).first().firstOrNull() }?.id
        Triple(id, movie?.id, ch?.id)
    }
    println("source=$sourceId movie=$movieId channel=$channelId")

    val lifecycle = object : LifecycleOwner {
        val registry = LifecycleRegistry.createUnsafe(this).apply { currentState = Lifecycle.State.RESUMED }
        override val lifecycle: Lifecycle get() = registry
    }
    // Store screenshots: a 1440-point wide window rendered at 4K (3840×2160); otherwise a 1440×900 window at 1×.
    val density = if (store) 3840f / 1440f else 1f
    val w = if (store) 3840 else 1440; val h = if (store) 2160 else 900
    fun shoot(name: String, route: Route, seconds: Double, before: (ImageComposeScene, Navigator) -> Unit = { _, _ -> }) {
        val nav = Navigator(route)
        val scene = ImageComposeScene(w, h, Density(density), coroutineContext = Dispatchers.Main) {
            // The real root of the window (overlays included), not a copy of it.
            CompositionLocalProvider(LocalLifecycleOwner provides lifecycle) {
                com.steplayer.desktop.AppRoot(app, nav, BackDispatcher(), 1f) { nav.pop() }
            }
        }
        val end = System.nanoTime() + (seconds * 1e9).toLong()
        var did = false
        while (System.nanoTime() < end) {
            runBlocking(Dispatchers.Main) { scene.render(System.nanoTime()) }
            if (!did && System.nanoTime() > end - 1_500_000_000L) { did = true; runBlocking(Dispatchers.Main) { before(scene, nav) } }
            Thread.sleep(40)
        }
        val img = runBlocking(Dispatchers.Main) { scene.render(System.nanoTime()) }
        File(out, "$name.png").writeBytes(img.encodeToData(EncodedImageFormat.PNG)!!.bytes)
        runBlocking(Dispatchers.Main) { scene.close() }
        println("shot $name")
    }
    if (store) {
        val n = intArrayOf(0)
        fun s(route: Route, seconds: Double, before: (ImageComposeScene, Navigator) -> Unit = { _, _ -> }) { n[0]++; shoot("screenshot-${n[0]}-3840x2160", route, seconds, before) }
        s(Route.MainTab(com.steplayer.app.ui.Tab.HOME), 5.0)
        s(Route.MainTab(com.steplayer.app.ui.Tab.LIVE), 4.0)
        s(Route.MainTab(com.steplayer.app.ui.Tab.MOVIES), 4.0)
        movieId?.let { s(Route.MovieDetail(sourceId, it), 4.0) }
        seriesId?.let { s(Route.SeriesDetail(sourceId, it), 4.0) }
        s(Route.SearchFor("Vetrano"), 4.0)
        movieId?.let {
            s(Route.Player(PlayRequest(PlayKind.MOVIE, sourceId, it, startMs = 0)), 8.0) { scene, _ ->
                scene.sendPointerEvent(PointerEventType.Enter, Offset(1700f, 1000f))
                scene.sendPointerEvent(PointerEventType.Move, Offset(1800f, 1050f))
                scene.sendPointerEvent(PointerEventType.Move, Offset(1900f, 1100f))
            }
        }
        System.exit(0)
    }
    val only = System.getProperty("shots")?.split(',')?.toSet()
    fun want(n: String) = only == null || n in only
    if (want("continue")) {
        // "Continua a guardare": a film and an episode watched half way.
        runBlocking(Dispatchers.IO) {
            movieId?.let { app.core.catalog.movie(sourceId, it) }?.let { m ->
                app.core.library.saveProgress(m.sourceId, ContentType.MOVIE, m.id, null, m.name, m.year?.toString(), m.poster, 40 * 60_000L, 90 * 60_000L)
            }
            seriesId?.let { app.core.catalog.seriesById(sourceId, it) }?.let { se ->
                app.core.catalog.seriesDetail(se).episodes.firstOrNull()?.let { ep ->
                    app.core.library.saveProgress(ep.sourceId, ContentType.EPISODE, ep.id, se.id, se.name, "S${ep.season} E${ep.number}", ep.image ?: se.cover, 20 * 60_000L, 45 * 60_000L)
                }
            }
        }
        shoot("continue", Route.Main, 4.0)
    }
    if (want("onboarding")) shoot("onboarding", Route.Onboarding, 2.0)
    if (want("addsource")) shoot("addsource", Route.AddSource(first = true), 2.0)
    if (want("home")) shoot("home", Route.Main, 4.0)
    if (want("search")) shoot("search", Route.Search, 2.0)
    if (want("settings")) shoot("settings", Route.Settings, 2.0)
    if (want("movie")) movieId?.let { shoot("movie", Route.MovieDetail(sourceId, it), 3.0) }
    if (want("player-movie")) movieId?.let {
        shoot("player-movie", Route.Player(PlayRequest(PlayKind.MOVIE, sourceId, it, startMs = 0)), 8.0) { scene, _ ->
            scene.sendPointerEvent(PointerEventType.Enter, Offset(600f, 380f))
            scene.sendPointerEvent(PointerEventType.Move, Offset(650f, 390f))
            scene.sendPointerEvent(PointerEventType.Move, Offset(700f, 400f))
        }
    }
    if (want("player-live")) channelId?.let {
        shoot("player-live", Route.Player(PlayRequest(PlayKind.LIVE, sourceId, it)), 8.0) { scene, _ ->
            scene.sendPointerEvent(PointerEventType.Press, Offset(700f, 400f))
            scene.sendPointerEvent(PointerEventType.Release, Offset(700f, 400f))
        }
    }
    if (want("live")) shoot("live", Route.Main, 3.0) { scene, _ -> scene.sendPointerEvent(PointerEventType.Press, Offset(46f, 256f)); scene.sendPointerEvent(PointerEventType.Release, Offset(46f, 256f)) }
    runBlocking { withContext(Dispatchers.IO) { Thread.sleep(500) } }
    System.exit(0)
}
