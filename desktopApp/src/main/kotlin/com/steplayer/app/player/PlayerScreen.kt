package com.steplayer.app.player

import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import com.steplayer.app.ui.nav.AppActions
import com.steplayer.app.ui.rememberApp
import com.steplayer.desktop.WindowControl

/**
 * The player as a screen of the main window (androidApp PlayerActivity). Opens in full screen when the user left
 * the previous video in full screen; the choice is remembered.
 */
@Composable
fun PlayerScreen(request: PlayRequest, actions: AppActions) {
    val app = rememberApp()
    val scope = rememberCoroutineScope()
    val controller = remember { PlayerController(app, scope, onRevokedExternally = { actions.back() }) }
    LaunchedEffect(request) { controller.open(request) }
    DisposableEffect(Unit) {
        val wasFullscreen = WindowControl.fullscreen
        if (app.prefs.playerFullscreen) WindowControl.fullscreen = true
        onDispose {
            app.prefs.playerFullscreen = WindowControl.fullscreen
            controller.release()
            if (!wasFullscreen) WindowControl.fullscreen = false
        }
    }
    PlayerView(
        controller,
        onBack = actions::back,
        onDiagnose = { actions.openConnectionTest(request.sourceId) },
        onStopped = { actions.back() },
    )
}
