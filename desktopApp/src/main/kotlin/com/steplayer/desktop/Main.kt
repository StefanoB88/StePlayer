package com.steplayer.desktop

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.FullscreenExit
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.PointerEventPass
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collectLatest
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.awt.ComposeWindow
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isAltPressed
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Density
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.pointer.PointerButton
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.onPointerEvent
import androidx.compose.ui.unit.DpSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Window
import androidx.compose.ui.window.WindowPlacement
import androidx.compose.ui.window.WindowPosition
import androidx.compose.ui.window.application
import androidx.compose.ui.window.rememberWindowState
import coil3.ImageLoader
import coil3.compose.setSingletonImageLoaderFactory
import coil3.disk.DiskCache
import coil3.memory.MemoryCache
import coil3.network.okhttp.OkHttpNetworkFetcherFactory
import coil3.request.crossfade
import com.steplayer.app.StePlayerApp
import com.steplayer.app.platform.BackDispatcher
import com.steplayer.app.platform.BrandMark
import com.steplayer.app.platform.Configuration
import com.steplayer.app.platform.LocalBackDispatcher
import com.steplayer.app.platform.LocalConfiguration
import com.steplayer.app.platform.LocalContext
import com.steplayer.app.platform.ToastHost
import com.steplayer.app.ui.nav.AppNavHost
import com.steplayer.app.ui.nav.Navigator
import com.steplayer.app.ui.nav.Route
import com.steplayer.app.ui.sync.UserSyncDialogHost
import com.steplayer.app.ui.theme.Palette
import com.steplayer.app.ui.theme.StePlayerTheme
import androidx.compose.ui.graphics.vector.rememberVectorPainter
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import okio.Path.Companion.toOkioPath
import java.io.File

/** Full screen of the main window: F11 / Alt+Enter anywhere, the player's button, double click on the video. */
object WindowControl {
    var fullscreen by mutableStateOf(false)
    fun toggleFullscreen() { fullscreen = !fullscreen }
}

fun main() = runApp()

/**
 * The application. The parameters are for the development checks only: they pass their own data ([app]), are told
 * when the window is up ([onWindow]) and may go on after the window is closed ([exitProcessOnClose] false).
 */
fun runApp(app: StePlayerApp = StePlayerApp(), exitProcessOnClose: Boolean = true, onWindow: ((ComposeWindow, Navigator) -> Unit)? = null) {
    // Skia on Direct3D 12 on Windows (the default), with vsync: smooth UI and video on any refresh rate.
    System.setProperty("skiko.vsync.enabled", "true")
    val start: Route = runBlocking(Dispatchers.IO) {
        val source = runCatching { app.core.sources.current() }.getOrNull()
        if (source != null) app.appScope.launch { runCatching { app.core.sync.syncIfStale(source.id) } }
        app.appScope.launch { app.downloadEngine.resumePending() }
        if (source == null || !app.prefs.disclaimerAccepted) Route.Onboarding else Route.Main
    }

    application(exitProcessOnExit = exitProcessOnClose) {
        val saved = remember { WindowBounds.parse(app.prefs.windowBounds) }
        val state = rememberWindowState(
            placement = if (saved?.maximized == true) WindowPlacement.Maximized else WindowPlacement.Floating,
            position = saved?.let { WindowPosition(it.x.dp, it.y.dp) } ?: WindowPosition.PlatformDefault,
            size = saved?.let { DpSize(it.w.dp, it.h.dp) } ?: DpSize(1440.dp, 900.dp),
        )
        val nav = remember { Navigator(start) }
        var uiScale by remember { mutableStateOf(app.prefs.uiScale) }
        fun zoom(to: Float) {
            uiScale = (Math.round(to * 20) / 20f).coerceIn(0.8f, 1.8f)
            app.prefs.uiScale = uiScale
            com.steplayer.app.platform.Toasts.show("Zoom interfaccia ${(uiScale * 100).toInt()}%")
        }
        val back = remember { BackDispatcher() }
        // What to save as "last window" while the window is in full screen: its bounds before entering.
        var windowedBounds by remember { mutableStateOf<String?>(null) }

        // Esc / mouse "back": first what is open on the screen (dialog, menu, channel list), then full screen, then
        // the previous screen. Full screen is never a trap: Esc leaves it from any screen, F11 at once.
        fun goBack() {
            if (back.dispatch()) return
            if (WindowControl.fullscreen) { WindowControl.fullscreen = false; return }
            nav.pop()
        }

        Window(
            onCloseRequest = {
                // Closed in full screen: the next start gets the window as it was before, not one as big as the screen.
                val bounds = if (WindowControl.fullscreen || state.placement == WindowPlacement.Fullscreen) windowedBounds else WindowBounds.of(state)
                if (bounds != null) app.prefs.windowBounds = bounds
                exitApplication()
            },
            state = state,
            title = "StePlayer",
            icon = rememberVectorPainter(BrandMark),
            onPreviewKeyEvent = { e ->
                if (e.type != KeyEventType.KeyDown) return@Window false
                when {
                    e.key == Key.F11 || (e.isAltPressed && e.key == Key.Enter) -> { WindowControl.toggleFullscreen(); true }
                    e.isCtrlPressed && (e.key == Key.Equals || e.key == Key.Plus || e.key == Key.NumPadAdd) -> { zoom(uiScale + 0.1f); true }
                    e.isCtrlPressed && (e.key == Key.Minus || e.key == Key.NumPadSubtract) -> { zoom(uiScale - 0.1f); true }
                    e.isCtrlPressed && (e.key == Key.Zero || e.key == Key.NumPad0) -> { zoom(1f); true }
                    else -> false
                }
            },
            // Esc after the screen had it: an open dialog or menu closes itself first (it takes the key), then goBack.
            onKeyEvent = { e ->
                if (e.type == KeyEventType.KeyDown && e.key == Key.Escape) { goBack(); true } else false
            },
        ) {
            window.minimumSize = java.awt.Dimension(960, 600)
            // The keys are heard by the window's content. If the keyboard focus ends up on the window frame itself,
            // F11 and Esc would do nothing (stuck in full screen with the keyboard): hand it on to the content.
            DisposableEffect(window) {
                val toContent = object : java.awt.event.FocusAdapter() {
                    override fun focusGained(e: java.awt.event.FocusEvent) {
                        val pane = window.contentPane
                        javax.swing.SwingUtilities.getDeepestComponentAt(pane, pane.width / 2, pane.height / 2)?.requestFocusInWindow()
                    }
                }
                window.addFocusListener(toContent)
                onDispose {
                    window.removeFocusListener(toContent)
                    if (WindowsFullscreen.available) WindowsFullscreen.disposeGuard()
                }
            }
            // The window follows WindowControl.fullscreen. Windows: the window itself without frame over its monitor
            // (WindowsFullscreen); elsewhere, or if Windows refuses, Compose's own full-screen placement.
            LaunchedEffect(window) {
                var native = WindowsFullscreen.available
                var lastPlacement = WindowPlacement.Floating
                fun standard(fs: Boolean) {
                    if (fs) {
                        if (state.placement != WindowPlacement.Fullscreen) lastPlacement = state.placement
                        state.placement = WindowPlacement.Fullscreen
                    } else if (state.placement == WindowPlacement.Fullscreen) {
                        state.placement = lastPlacement
                    }
                }
                var entered = false
                snapshotFlow { WindowControl.fullscreen }.collectLatest { fs ->
                    if (!fs && !entered) return@collectLatest
                    entered = fs
                    if (fs) windowedBounds = WindowBounds.of(state)
                    val handle = if (native) runCatching { window.windowHandle }.getOrDefault(0L) else 0L
                    if (handle != 0L) {
                        WindowsFullscreen.set(handle, fs, owner = window) { error ->
                            System.err.println("Schermo intero di Windows non riuscito, uso quello standard: $error")
                            javax.swing.SwingUtilities.invokeLater { native = false; standard(WindowControl.fullscreen) }
                        }
                    } else {
                        standard(fs)
                        // A system that animates its full screen (macOS) ignores a request made meanwhile: the window
                        // would stay as it is while the app believes otherwise. Ask again until they agree.
                        repeat(8) {
                            delay(500)
                            if ((window.placement == WindowPlacement.Fullscreen) != fs) {
                                window.placement = if (fs) WindowPlacement.Fullscreen else lastPlacement
                            }
                        }
                    }
                }
            }
            AppRoot(app, nav, back, uiScale, goBack = { goBack() })
            if (onWindow != null) LaunchedEffect(Unit) { onWindow(window, nav) }
        }
    }
}

/**
 * Everything inside the window. The development checks (UiShots, UiClicks) compose this same root, so what they
 * click and draw is what the user gets, overlays included.
 */
@OptIn(ExperimentalComposeUiApi::class)
@Composable
fun AppRoot(app: StePlayerApp, nav: Navigator, back: BackDispatcher, uiScale: Float, goBack: () -> Unit) {
    setSingletonImageLoaderFactory { ctx -> imageLoader(ctx, app) }
    val base = LocalDensity.current
    var lastMouseMove by remember { mutableStateOf(0L) }
    val lastMouseSent = remember { longArrayOf(0L) }
    StePlayerTheme {
        CompositionLocalProvider(
            LocalContext provides app, LocalBackDispatcher provides back,
            LocalDensity provides Density(base.density * uiScale, base.fontScale),
        ) {
            // The mouse is watched here, on the parent of every screen: a parent sees the events of its children
            // without taking them. (An overlay on top of the screens that listened to the mouse took every click.)
            BoxWithConstraints(
                Modifier.fillMaxSize().background(Palette.Background)
                    .onPointerEvent(PointerEventType.Press) { if (it.button == PointerButton.Back) goBack() }
                    .onPointerEvent(PointerEventType.Move, pass = PointerEventPass.Initial) {
                        // In the player FullscreenOverlay's exit button is hidden anyway; elsewhere throttle to 250 ms
                        // so 1000 Hz gaming mice never trigger continuous recompositions in full screen.
                        if (WindowControl.fullscreen && nav.current.route !is Route.Player) {
                            val now = System.nanoTime()
                            if (now - lastMouseSent[0] > 250_000_000L) {
                                lastMouseSent[0] = now
                                lastMouseMove = now
                            }
                        }
                    },
            ) {
                CompositionLocalProvider(LocalConfiguration provides Configuration(maxWidth.value.toInt(), maxHeight.value.toInt())) {
                    AppNavHost(nav)
                    UserSyncDialogHost(app)
                    FullscreenOverlay(showButton = nav.current.route !is Route.Player, lastMouseMove = lastMouseMove)
                    Box(Modifier.fillMaxSize()) { ToastHost() }
                }
            }
        }
    }
}

/**
 * In full screen: a hint on entering ("Esc or F11 to exit") and, while the mouse moves, an "exit full screen" button at
 * the top centre (the player has its own in its controls), so nobody is stuck without knowing the keys.
 * It lies over every screen, so nothing here may listen to the mouse except the button itself while it is shown:
 * [lastMouseMove] comes from [AppRoot].
 */
@Composable
private fun FullscreenOverlay(showButton: Boolean, lastMouseMove: Long) {
    val fullscreen = WindowControl.fullscreen
    var hint by remember { mutableStateOf(false) }
    var buttonVisible by remember { mutableStateOf(false) }
    LaunchedEffect(fullscreen) {
        hint = fullscreen
        if (fullscreen) { delay(3_500); hint = false }
    }
    LaunchedEffect(lastMouseMove) {
        if (lastMouseMove == 0L) return@LaunchedEffect
        buttonVisible = true
        delay(2_500)
        buttonVisible = false
    }
    Box(Modifier.fillMaxSize()) {
        // Top centre: the one place where no screen keeps its commands (top right has search, settings, TV guide:
        // a button there made them unreachable with the mouse).
        Column(
            Modifier.align(Alignment.TopCenter).padding(top = 16.dp),
            horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            AnimatedVisibility(fullscreen && showButton && buttonVisible, enter = fadeIn(), exit = fadeOut()) {
                Row(
                    Modifier.clip(RoundedCornerShape(24.dp)).background(Color(0xE6101426))
                        .clickable { WindowControl.fullscreen = false }
                        .padding(horizontal = 16.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Icon(Icons.Rounded.FullscreenExit, null, tint = Color.White, modifier = Modifier.size(22.dp))
                    Spacer(Modifier.width(8.dp))
                    Text("Esci da schermo intero", color = Color.White, style = MaterialTheme.typography.labelLarge)
                }
            }
            AnimatedVisibility(fullscreen && hint, enter = fadeIn(), exit = fadeOut()) {
                Text(
                    "Premi Esc o F11 per uscire dallo schermo intero",
                    color = Color.White, style = MaterialTheme.typography.titleSmall,
                    modifier = Modifier.clip(RoundedCornerShape(24.dp)).background(Color(0xE6101426)).padding(horizontal = 22.dp, vertical = 12.dp),
                )
            }
        }
    }
}

/** Artwork: OkHttp, a quarter of the heap in memory, 512 MB on disk; SVG logos too. */
fun imageLoader(ctx: coil3.PlatformContext, app: StePlayerApp): ImageLoader =
    ImageLoader.Builder(ctx)
        .components {
            add(OkHttpNetworkFetcherFactory(callFactory = { app.okHttp }))
            add(coil3.svg.SvgDecoder.Factory())
        }
        .memoryCache { MemoryCache.Builder().maxSizePercent(ctx, 0.25).build() }
        .diskCache { DiskCache.Builder().directory(File(AppDirs.data, "image-cache").toOkioPath()).maxSizeBytes(512L * 1024 * 1024).build() }
        .crossfade(true)
        .build()

/** Last window size/position (dp) and maximised state, kept in the preferences. */
private data class WindowBounds(val x: Float, val y: Float, val w: Float, val h: Float, val maximized: Boolean) {
    companion object {
        fun parse(s: String?): WindowBounds? = runCatching {
            val p = s!!.split(',')
            WindowBounds(p[0].toFloat(), p[1].toFloat(), p[2].toFloat(), p[3].toFloat(), p[4] == "1")
        }.getOrNull()?.takeIf { it.w >= 800 && it.h >= 500 }

        fun of(state: androidx.compose.ui.window.WindowState): String {
            val pos = state.position
            val x = if (pos is WindowPosition.Absolute) pos.x.value else 100f
            val y = if (pos is WindowPosition.Absolute) pos.y.value else 100f
            return "$x,$y,${state.size.width.value},${state.size.height.value},${if (state.placement == WindowPlacement.Maximized) 1 else 0}"
        }
    }
}
