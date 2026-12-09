package com.steplayer.app.player

import androidx.compose.ui.layout.layout
import androidx.compose.ui.unit.Constraints
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.foundation.layout.statusBarsPadding
import com.steplayer.shared.settings.SubtitleBackground
import com.steplayer.shared.settings.SubtitleColor
import androidx.annotation.OptIn
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.List
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.LightMode
import androidx.compose.material.icons.rounded.Lock
import androidx.compose.material.icons.rounded.LockOpen
import androidx.compose.material.icons.rounded.MoreHoriz
import androidx.compose.material.icons.rounded.Subtitles
import androidx.compose.material.icons.rounded.VideoLibrary
import androidx.compose.material.icons.rounded.Cast
import androidx.compose.material.icons.rounded.Forward10
import androidx.compose.material.icons.rounded.History
import androidx.compose.material.icons.rounded.Pause
import androidx.compose.material.icons.rounded.PictureInPictureAlt
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.Replay10
import androidx.compose.material.icons.rounded.SkipNext
import androidx.compose.material.icons.rounded.Speed
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Remove
import androidx.compose.material.icons.rounded.WifiOff
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.RadioButton
import androidx.compose.material3.RadioButtonDefaults
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.graphics.vector.ImageVector
import com.steplayer.shared.model.Episode
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.boundsInWindow
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.ui.input.pointer.positionChanged
import androidx.compose.foundation.gestures.drag
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.setProgress
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.ui.platform.LocalDensity
import com.steplayer.shared.playback.AcquireResult
import com.steplayer.shared.playback.SessionState
import com.steplayer.shared.playback.StopReason
import androidx.compose.ui.text.font.FontFamily
import com.steplayer.shared.playback.PlaybackError
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.media3.common.C
import androidx.media3.common.util.UnstableApi
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.PlayerView
import com.steplayer.app.R
import com.steplayer.app.cast.CastButton
import com.steplayer.app.ui.components.ArtImage
import com.steplayer.app.ui.components.LiveBadge
import com.steplayer.app.ui.components.PrimaryButton
import com.steplayer.app.ui.components.ProgressBar
import com.steplayer.app.ui.components.RoundIconButton
import com.steplayer.app.ui.components.SecondaryButton
import com.steplayer.app.ui.components.focusHighlight
import com.steplayer.app.ui.components.requestFocusWhenReady
import com.steplayer.app.ui.components.rememberNow
import com.steplayer.app.ui.theme.LocalIsTv
import com.steplayer.app.ui.theme.Palette
import com.steplayer.app.util.Format
import kotlinx.coroutines.delay

private val TopScrim = Brush.verticalGradient(listOf(Color.Black.copy(alpha = 0.75f), Color.Transparent))
private val BottomScrim = Brush.verticalGradient(listOf(Color.Transparent, Color.Black.copy(alpha = 0.85f)))

private enum class Sheet { AUDIO, TEXT, TEXT_TRACK, SUB_SIZE, SUB_COLOR, SUB_BG, ASPECT, SPEED, MENU, SLEEP, AUDIO_SYNC, SUB_SYNC, EPISODES }

@OptIn(UnstableApi::class)
@Composable
fun PlayerScreen(
    controller: PlayerController,
    onBack: () -> Unit,
    onPip: (() -> Unit)?,
    onDiagnose: () -> Unit = {},
    onStopped: (StopReason) -> Unit = {},
    /** Window bounds of the video area (Picture-in-Picture source rect hint). */
    onVideoBounds: (android.graphics.Rect) -> Unit = {},
) {
    val ui by controller.ui.collectAsStateWithLifecycle()
    val interaction by controller.interaction.collectAsStateWithLifecycle()
    val isTv = LocalIsTv.current
    var sheet by remember { mutableStateOf<Sheet?>(null) }
    // Subtitles menu: the entry last opened, focused again when its sub-page closes back to the menu.
    var textMenuIndex by remember { mutableStateOf(0) }
    LaunchedEffect(sheet == null) { if (sheet == null) textMenuIndex = 0 }
    // Spinner only for loads longer than ~300 ms: quick zaps/seeks don't flash it.
    val loading = rememberDelayedTrue(ui.buffering && !ui.blocking && ui.castDevice == null)
    // One clock for every EPG progress bar of the player (redraw only, no recomposition).
    val now = rememberNow()

    LaunchedEffect(ui.stoppedReason) { ui.stoppedReason?.let(onStopped) }

    // Auto-hide controls after 4 s of inactivity while playing.
    LaunchedEffect(ui.controlsVisible, ui.isPlaying, interaction, sheet) {
        if (ui.controlsVisible && ui.isPlaying && sheet == null) {
            delay(4_000)
            controller.hideControls()
        }
    }

    // Lock (phones and tablets): touches do nothing but show the unlock button for a few seconds; playback goes on.
    var locked by rememberSaveable { mutableStateOf(false) }
    var unlockTaps by remember { mutableIntStateOf(0) }
    var unlockVisible by remember { mutableStateOf(false) }
    LaunchedEffect(locked, unlockTaps) {
        unlockVisible = locked
        if (locked) { delay(3_000); unlockVisible = false }
    }
    // An error or a question needs its buttons: the lock ends.
    LaunchedEffect(ui.blocking, ui.session, ui.nextEpisode != null) {
        if (ui.blocking || ui.session is SessionState.AskStillWatching || ui.nextEpisode != null) locked = false
    }
    BackHandler(enabled = locked) { unlockTaps++ }

    var seekBurst by remember { mutableStateOf<SeekBurst?>(null) }

    // Two fingers on the video (phones and tablets): apart = the picture fills the screen (cropped), together =
    // the whole picture again. Same setting as "Formato" in the menu; the label says which one it is now.
    var zoomHint by remember { mutableStateOf<Int?>(null) }
    var zoomHints by remember { mutableIntStateOf(0) }
    LaunchedEffect(zoomHints) { if (zoomHint != null) { delay(1_300); zoomHint = null } }
    val onPinch: (Boolean) -> Unit = { zoomIn ->
        controller.setAspect(if (zoomIn) 2 else 0)
        zoomHint = if (zoomIn) R.string.zoom_to_fill else R.string.zoom_original
        zoomHints++
    }

    // Brightness (phones and tablets): the bar on the left of the controls. Only this screen's window is changed,
    // so the device's own setting is untouched and comes back by itself when the player closes. Below 0 = the
    // bar was never moved (the system's brightness). Not in Picture in Picture: that window is over other apps.
    var brightness by rememberSaveable { mutableFloatStateOf(-1f) }
    val window = (LocalContext.current as? android.app.Activity)?.window
    LaunchedEffect(window, brightness, ui.inPip) {
        val w = window ?: return@LaunchedEffect
        val wanted = if (brightness < 0f || ui.inPip) android.view.WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE else brightness
        if (w.attributes.screenBrightness != wanted) w.attributes = w.attributes.apply { screenBrightness = wanted }
    }
    val drawerOpen by rememberUpdatedState(ui.drawerOpen)
    val onVideoTap = remember(controller) { { if (drawerOpen) controller.setDrawer(false) else controller.toggleControls() } }

    Box(Modifier.fillMaxSize().background(Color.Black)) {
        // Plain values, so the view is only touched when one of them really changes.
        val generation = ui.playerGeneration
        val subtitleStyle = ui.subtitleStyle
        val resizeMode = when (ui.aspectMode) {
            1 -> AspectRatioFrameLayout.RESIZE_MODE_FILL
            2 -> AspectRatioFrameLayout.RESIZE_MODE_ZOOM
            else -> AspectRatioFrameLayout.RESIZE_MODE_FIT
        }
        AndroidView(
            factory = { ctx ->
                PlayerView(ctx).apply {
                    useController = false
                    player = controller.exo
                    setShutterBackgroundColor(android.graphics.Color.BLACK)
                    setKeepContentOnPlayerReset(true)
                    keepScreenOn = true
                }
            },
            update = { view ->
                if (generation >= 0 && view.player !== controller.exo) view.player = controller.exo
                if (view.getTag(R.id.subtitle_style_tag) != subtitleStyle) {
                    view.subtitleView?.applyStyle(subtitleStyle)
                    view.setTag(R.id.subtitle_style_tag, subtitleStyle)
                }
                if (view.resizeMode != resizeMode) view.resizeMode = resizeMode
            },
            modifier = Modifier
                .fillMaxSize()
                .onGloballyPositioned { c ->
                    val r = c.boundsInWindow()
                    onVideoBounds(android.graphics.Rect(r.left.toInt(), r.top.toInt(), r.right.toInt(), r.bottom.toInt()))
                }
                .then(if (ui.isLive && !isTv && !locked) Modifier.verticalSwipeToZap(controller) else Modifier)
                .then(
                    // Phones/tablets with a seekable item: double tap left/right = ∓10 s. Elsewhere (TV remote,
                    // live channels) the plain tap, without the double-tap wait.
                    if (locked) {
                        Modifier.clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) { unlockTaps++ }
                    } else if (!isTv && ui.canSeek) {
                        Modifier.doubleTapToSeek(controller, burst = { seekBurst }, onBurst = { seekBurst = it }, onTap = onVideoTap)
                    } else {
                        Modifier.clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) { onVideoTap() }
                    },
                )
                // Last = first to see the touches: with two fingers down it keeps them from the tap and swipe above.
                .then(if (!isTv && !locked && !ui.inPip) Modifier.pinchToZoom(onPinch) else Modifier),
        )
        if (!isTv && !ui.inPip) SeekBurstIndicator(seekBurst, onDone = { seekBurst = null })

        zoomHint?.let { hint ->
            Text(
                stringResource(hint),
                style = MaterialTheme.typography.labelLarge,
                color = Color.White,
                modifier = Modifier.align(Alignment.TopCenter).statusBarsPadding().padding(top = 24.dp)
                    .clip(RoundedCornerShape(50)).background(Color.Black.copy(alpha = 0.7f))
                    .padding(horizontal = 16.dp, vertical = 8.dp),
            )
        }

        if (ui.castDevice != null) CastingOverlay(ui)

        // Loading: only the spinner. When controls are visible the spinner takes the play button's
        // place instead (never a play button and a spinner at the same time).
        if (loading && !(ui.controlsVisible && !ui.inPip)) {
            CircularProgressIndicator(color = Palette.Accent, strokeWidth = 3.dp, modifier = Modifier.align(Alignment.Center).size(48.dp))
        }

        ui.retryIn?.let { secs -> RetryOverlay(secs, ui.retryError, onCancel = controller::cancelRetry) }
        ui.notice?.let { msg ->
            LaunchedEffect(msg) { kotlinx.coroutines.delay(6_000); controller.clearNotice() }
            if (!ui.inPip) {
                Text(
                    msg,
                    style = MaterialTheme.typography.bodyMedium,
                    color = Color.White,
                    modifier = Modifier.align(Alignment.TopCenter).statusBarsPadding().padding(top = 72.dp, start = 24.dp, end = 24.dp)
                        .widthIn(max = 640.dp).clip(RoundedCornerShape(14.dp)).background(Color.Black.copy(alpha = 0.75f))
                        .padding(horizontal = 16.dp, vertical = 10.dp),
                )
            }
        }
        ui.error?.let { ErrorOverlay(it.title, it.message, onRetry = controller::retry, onBack = onBack, onDiagnose = onDiagnose) }
        if (ui.statsVisible && !ui.inPip) StatsOverlay(ui.stats, Modifier.align(Alignment.TopStart))
        when (val st = ui.session) {
            is SessionState.AskStillWatching -> StillWatchingDialog(st.secondsLeft, onContinue = controller::userInteraction, onExit = onBack)
            is SessionState.SleepWarning -> SleepWarning(st.secondsLeft, controller, Modifier.align(Alignment.BottomStart))
            else -> Unit
        }
        ui.busy?.let { b -> BusyDialog(b, onPauseDownloads = controller::pauseDownloadsAndRetry, onCancel = onBack) }

        if (ui.pendingNumber.isNotEmpty()) NumberEntry(ui.pendingNumber, Modifier.align(Alignment.TopEnd))

        if (!ui.inPip) {
            // Not under the end-of-episode prompt: it sits on the row of actions (and the episode is over).
            AnimatedVisibility(ui.controlsVisible && !ui.blocking && !locked && ui.nextEpisode == null, enter = fadeIn(tween(180)), exit = fadeOut(tween(220))) {
                Controls(
                    ui, loading, now, controller, isTv, onBack, onPip,
                    onLock = { locked = true; unlockTaps++; controller.hideControls() },
                    onSheet = { sheet = it; controller.userInteraction() },
                    brightness = brightness,
                    onBrightness = { brightness = it; controller.showControls() },
                )
            }
            AnimatedVisibility(
                locked && unlockVisible, enter = fadeIn(tween(150)), exit = fadeOut(tween(250)),
                modifier = Modifier.align(Alignment.TopEnd),
            ) { UnlockButton(onUnlock = { locked = false; controller.showControls() }) }
            AnimatedVisibility(
                ui.zapBanner && !ui.controlsVisible && !ui.drawerOpen,
                enter = fadeIn(tween(150)), exit = fadeOut(tween(250)),
                modifier = Modifier.align(Alignment.BottomCenter),
            ) { ZapBanner(ui, now, onLastChannel = controller::lastChannel) }
            AnimatedVisibility(
                ui.drawerOpen,
                enter = slideInHorizontally(tween(220)) { -it }, exit = slideOutHorizontally(tween(200)) { -it },
            ) { ChannelDrawer(ui, now, controller) }
            ui.nextEpisode?.let { NextEpisodePrompt(ui, controller, Modifier.align(Alignment.BottomEnd)) }
            // Last part of the episode: the next one a tap away, without opening the controls (where the same
            // action is in the bottom row). Remote controls use that row: here nothing takes the focus.
            val offer = ui.nextOffer
            if (offer != null && ui.nextEpisode == null && !ui.controlsVisible && !ui.drawerOpen && !ui.blocking && !locked && !isTv) {
                NextOfferButton(offer, onPlay = controller::playNextEpisode, onDismiss = controller::dismissNextOffer, modifier = Modifier.align(Alignment.BottomEnd))
            }
        }
    }

    sheet?.let { s ->
        when (s) {
            Sheet.AUDIO -> OptionsDialog(
                stringResource(R.string.audio),
                ui.audioTracks.map { it.label to it.selected },
                onSelect = { i -> controller.selectTrack(C.TRACK_TYPE_AUDIO, ui.audioTracks[i]) },
                onDismiss = { sheet = Sheet.TEXT },
            )
            Sheet.TEXT -> {
                // Always reachable while watching: track, style (applied live, saved as the default) and delay.
                val style = ui.subtitleStyle
                val off = stringResource(R.string.subtitles_off)
                val current = ui.textTracks.firstOrNull { it.selected && ui.textEnabled }?.label ?: off
                val colorLabels = mapOf(SubtitleColor.WHITE to stringResource(R.string.sub_color_white), SubtitleColor.YELLOW to stringResource(R.string.sub_color_yellow))
                val bgLabels = mapOf(
                    SubtitleBackground.NONE to stringResource(R.string.sub_bg_none),
                    SubtitleBackground.SEMI_TRANSPARENT to stringResource(R.string.sub_bg_semi),
                    SubtitleBackground.OPAQUE to stringResource(R.string.sub_bg_opaque),
                )
                val entries = buildList {
                    // One entry point for both (the "Audio e sottotitoli" action): the audio track first.
                    if (ui.audioTracks.size > 1) {
                        add("${stringResource(R.string.audio)}: ${ui.audioTracks.firstOrNull { it.selected }?.label ?: "—"}" to Sheet.AUDIO)
                    }
                    if (ui.textTracks.isNotEmpty()) add("${stringResource(R.string.sub_track)}: $current" to Sheet.TEXT_TRACK)
                    else add(stringResource(if (ui.castDevice != null) R.string.cast_subtitles_unavailable else R.string.subtitles_none_available) to null)
                    add("${stringResource(R.string.sub_size)}: ${(style.scale * 100).toInt()}%" to Sheet.SUB_SIZE)
                    add("${stringResource(R.string.sub_color)}: ${colorLabels[style.color]}" to Sheet.SUB_COLOR)
                    add("${stringResource(R.string.sub_background)}: ${bgLabels[style.background]}" to Sheet.SUB_BG)
                    if (ui.textTracks.isNotEmpty()) add(stringResource(R.string.subtitle_sync) to Sheet.SUB_SYNC)
                }
                MenuDialog(
                    stringResource(R.string.audio_and_subtitles),
                    entries.map { it.first },
                    onSelect = { i -> textMenuIndex = i; sheet = entries[i].second ?: Sheet.TEXT },
                    onDismiss = { sheet = null },
                    initialIndex = textMenuIndex,
                )
            }
            Sheet.SUB_SIZE -> {
                val sizes = listOf(0.75f, 1.0f, 1.25f, 1.5f, 2.0f)
                OptionsDialog(
                    stringResource(R.string.sub_size),
                    sizes.map { "${(it * 100).toInt()}%" to (ui.subtitleStyle.scale == it) },
                    onSelect = { i -> controller.updateSubtitleStyle { s -> s.copy(scale = sizes[i]) }; sheet = Sheet.TEXT },
                    onDismiss = { sheet = Sheet.TEXT },
                )
            }
            Sheet.SUB_COLOR -> {
                val colors = listOf(SubtitleColor.WHITE to stringResource(R.string.sub_color_white), SubtitleColor.YELLOW to stringResource(R.string.sub_color_yellow))
                OptionsDialog(
                    stringResource(R.string.sub_color),
                    colors.map { (c, label) -> label to (ui.subtitleStyle.color == c) },
                    onSelect = { i -> controller.updateSubtitleStyle { s -> s.copy(color = colors[i].first) }; sheet = Sheet.TEXT },
                    onDismiss = { sheet = Sheet.TEXT },
                )
            }
            Sheet.SUB_BG -> {
                val bgs = listOf(
                    SubtitleBackground.NONE to stringResource(R.string.sub_bg_none),
                    SubtitleBackground.SEMI_TRANSPARENT to stringResource(R.string.sub_bg_semi),
                    SubtitleBackground.OPAQUE to stringResource(R.string.sub_bg_opaque),
                )
                OptionsDialog(
                    stringResource(R.string.sub_background),
                    bgs.map { (b, label) -> label to (ui.subtitleStyle.background == b) },
                    onSelect = { i -> controller.updateSubtitleStyle { s -> s.copy(background = bgs[i].first) }; sheet = Sheet.TEXT },
                    onDismiss = { sheet = Sheet.TEXT },
                )
            }
            Sheet.TEXT_TRACK -> OptionsDialog(
                stringResource(R.string.subtitles),
                listOf(stringResource(R.string.subtitles_off) to (!ui.textEnabled || ui.textTracks.none { it.selected })) +
                    ui.textTracks.map { it.label to (it.selected && ui.textEnabled) },
                onSelect = { i -> controller.selectTrack(C.TRACK_TYPE_TEXT, if (i == 0) null else ui.textTracks[i - 1]) },
                onDismiss = { sheet = null },
            )
            Sheet.ASPECT -> OptionsDialog(
                stringResource(R.string.aspect),
                listOf(R.string.aspect_fit, R.string.aspect_fill, R.string.aspect_zoom).mapIndexed { i, r -> stringResource(r) to (ui.aspectMode == i) },
                onSelect = controller::setAspect,
                onDismiss = { sheet = null },
            )
            Sheet.MENU -> {
                val entries = buildList {
                    add(stringResource(R.string.aspect) to Sheet.ASPECT)
                    add(stringResource(R.string.sleep_timer) to Sheet.SLEEP)
                    add(stringResource(R.string.audio_sync) to Sheet.AUDIO_SYNC)
                    if (ui.textTracks.isNotEmpty()) add(stringResource(R.string.subtitle_sync) to Sheet.SUB_SYNC)
                    add(stringResource(R.string.stats) to null)
                    add(stringResource(R.string.why_stalls) to null)
                }
                val stats = stringResource(R.string.stats)
                MenuDialog(
                    stringResource(R.string.more),
                    entries.map { (label, _) -> if (label == stats) "$label: ${if (ui.statsVisible) "ON" else "OFF"}" else label },
                    onSelect = { i ->
                        val (label, next) = entries[i]
                        when {
                            next != null -> sheet = next
                            label == stats -> { controller.toggleStats(); sheet = null }
                            else -> { sheet = null; onDiagnose() }
                        }
                    },
                    onDismiss = { sheet = null },
                )
            }
            Sheet.SLEEP -> {
                val values = buildList {
                    add(0); addAll(listOf(15, 30, 60, 90)); if (ui.isLive && ui.now != null) add(-1)
                }
                val off = stringResource(R.string.sleep_off)
                val eop = stringResource(R.string.sleep_end_of_program)
                val labels = values.map { v -> when (v) { 0 -> off; -1 -> eop; else -> stringResource(R.string.sleep_minutes, v) } }
                OptionsDialog(
                    ui.sleepEndsAt?.let { stringResource(R.string.sleep_active, Format.clock(it)) } ?: stringResource(R.string.sleep_timer),
                    labels.mapIndexed { i, l -> l to (values[i] == 0 && ui.sleepEndsAt == null) },
                    onSelect = { controller.setSleepTimer(values[it]) },
                    onDismiss = { sheet = null },
                )
            }
            Sheet.AUDIO_SYNC -> DelayDialog(
                stringResource(R.string.audio_sync), ui.audioDelayMs, step = 50, onChange = controller::setAudioDelay, onDismiss = { sheet = null },
            )
            Sheet.SUB_SYNC -> DelayDialog(
                stringResource(R.string.subtitle_sync), ui.subtitleDelayMs, step = 100, onChange = controller::setSubtitleDelay, onDismiss = { sheet = null },
            )
            Sheet.EPISODES -> OptionsDialog(
                stringResource(R.string.episodes),
                ui.episodes.map { episodeLabel(it) to (it.id == ui.currentEpisodeId) },
                onSelect = { i -> controller.playEpisode(ui.episodes[i].id) },
                onDismiss = { sheet = null },
            )
            Sheet.SPEED -> {
                val speeds = listOf(0.5f, 0.75f, 1f, 1.25f, 1.5f, 2f)
                OptionsDialog(
                    stringResource(R.string.speed),
                    speeds.map { (if (it == 1f) "Normale" else "${it}x") to (ui.speed == it) },
                    onSelect = { controller.setSpeed(speeds[it]) },
                    onDismiss = { sheet = null },
                )
            }
        }
    }
}

@Composable
private fun Controls(
    ui: PlayerUiState,
    loading: Boolean,
    now: State<Long>,
    controller: PlayerController,
    isTv: Boolean,
    onBack: () -> Unit,
    onPip: (() -> Unit)?,
    onLock: () -> Unit,
    onSheet: (Sheet) -> Unit,
    brightness: Float,
    onBrightness: (Float) -> Unit,
) {
    val playFocus = remember { FocusRequester() }
    LaunchedEffect(Unit) { if (isTv) runCatching { playFocus.requestFocus() } }

    // Heights of the top bar and of the bottom block (px): the brightness bar gets what is left between them.
    var topHeight by remember { mutableIntStateOf(0) }
    var bottomHeight by remember { mutableIntStateOf(0) }

    BoxWithConstraints(Modifier.fillMaxSize()) {
        // Top bar: leaving and the title on the left; on the right only the three buttons that act on the screen
        // itself (cast, picture in picture, lock), so they are always all there, whatever the width and the title.
        // Everything else is in the row of named actions at the bottom.
        Row(
            Modifier.fillMaxWidth().onSizeChanged { topHeight = it.height }.background(TopScrim).padding(horizontal = 16.dp, vertical = 14.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            RoundIconButton(if (isTv) Icons.AutoMirrored.Rounded.ArrowBack else Icons.Rounded.Close, stringResource(if (isTv) R.string.back else R.string.close), onBack, tint = Color.White)
            Spacer(Modifier.width(8.dp))
            Column(Modifier.weight(1f)) {
                Text(ui.title, style = MaterialTheme.typography.titleLarge, color = Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis)
                val sub = if (ui.isLive) ui.now?.title else ui.subtitle
                if (!sub.isNullOrBlank()) Text(sub, style = MaterialTheme.typography.bodyMedium, color = Color.White.copy(alpha = 0.75f), maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            if (!isTv) {
                Spacer(Modifier.width(8.dp))
                // Until Google Cast is ready (or where it is missing) its place is kept by the dimmed icon.
                CastButton(unavailable = { RoundIconButton(Icons.Rounded.Cast, stringResource(R.string.cast), {}, tint = Color.White, enabled = false) })
                if (onPip != null) RoundIconButton(Icons.Rounded.PictureInPictureAlt, stringResource(R.string.pip), onPip, tint = Color.White)
                RoundIconButton(Icons.Rounded.Lock, stringResource(R.string.lock_controls), onLock, tint = Color.White)
            }
        }

        // Center transport
        Row(
            Modifier.align(Alignment.Center),
            horizontalArrangement = Arrangement.spacedBy(36.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (ui.canSeek) RoundIconButton(Icons.Rounded.Replay10, stringResource(R.string.rewind_10), { controller.seekBy(-10_000); controller.showControls() }, size = 56.dp, tint = Color.White)
            // One focus target for both states: on TV the focus used to vanish when the spinner
            // was swapped for the play/pause button (or back) while the controls were open.
            Box(
                Modifier
                    .size(76.dp)
                    .focusRequester(playFocus)
                    .focusHighlight(CircleShape, 1.1f, enabled = !loading)
                    .clip(CircleShape)
                    .background(if (loading) Color.Transparent else Color.White.copy(alpha = 0.16f))
                    .clickable { if (!loading) controller.togglePlay() },
                contentAlignment = Alignment.Center,
            ) {
                if (loading) {
                    CircularProgressIndicator(color = Palette.Accent, strokeWidth = 3.dp, modifier = Modifier.size(48.dp))
                } else {
                    Icon(if (ui.isPlaying) Icons.Rounded.Pause else Icons.Rounded.PlayArrow, stringResource(if (ui.isPlaying) R.string.pause else R.string.play), tint = Color.White, modifier = Modifier.size(76.dp * 0.55f))
                }
            }
            if (ui.canSeek) RoundIconButton(Icons.Rounded.Forward10, stringResource(R.string.forward_10), { controller.seekBy(10_000); controller.showControls() }, size = 56.dp, tint = Color.White)
        }

        // Bottom: seek bar (VOD) or EPG info (live), then the named actions.
        Column(
            Modifier.align(Alignment.BottomCenter).fillMaxWidth().onSizeChanged { bottomHeight = it.height }.background(BottomScrim).padding(start = 24.dp, end = 24.dp, top = 18.dp, bottom = 10.dp),
        ) {
            if (ui.isLive) LiveInfo(ui, now) else SeekBar(ui, controller)
            Spacer(Modifier.height(6.dp))
            ActionRow(playerActions(ui, controller, onSheet))
        }

        // Brightness: a vertical bar on the left, under the close button, in the room between the top bar and the
        // bottom block. Not on a TV, and not in a window too narrow to keep it clear of the −10 s button (or too
        // short to leave a bar worth dragging).
        if (!isTv && maxWidth >= 420.dp && topHeight > 0 && bottomHeight > 0) {
            val top = with(LocalDensity.current) { topHeight.toDp() }
            val bottom = with(LocalDensity.current) { bottomHeight.toDp() }
            // 42 dp: the sun (22) and the 10 dp of touch area above and below the track.
            val track = (maxHeight - top - bottom - 42.dp).coerceAtMost(150.dp)
            if (track >= 56.dp) {
                BrightnessBar(
                    brightness, onBrightness, trackHeight = track,
                    modifier = Modifier.align(Alignment.CenterStart).padding(start = 16.dp, top = top, bottom = bottom),
                )
            }
        }
    }
}

/** 0.02 and not 0: at 0 some screens go fully black, and the bar that brings the light back with them. */
private const val MIN_BRIGHTNESS = 0.02f

/** The screen's brightness now (0..1) when the bar was never moved: the system's setting, as far as it can be read. */
private fun systemBrightness(context: android.content.Context): Float = runCatching {
    val value = android.provider.Settings.System.getInt(context.contentResolver, android.provider.Settings.System.SCREEN_BRIGHTNESS)
    // 255 on most devices; some use a wider range and say so in this (non public) resource.
    val res = android.content.res.Resources.getSystem()
    val id = res.getIdentifier("config_screenBrightnessSettingMaximum", "integer", "android")
    val max = (if (id != 0) res.getInteger(id) else 255).coerceAtLeast(1)
    (value.toFloat() / max).coerceIn(MIN_BRIGHTNESS, 1f)
}.getOrDefault(0.5f)

/**
 * The sun and, under it, a vertical bar filled from the bottom up to the brightness: touch or drag it to change it.
 * The bar's position is the perceived brightness (the square root of the screen's, which is linear): equal steps of
 * the finger look like equal steps of light, instead of all the change being in the bottom fifth.
 */
@Composable
private fun BrightnessBar(brightness: Float, onChange: (Float) -> Unit, trackHeight: androidx.compose.ui.unit.Dp, modifier: Modifier) {
    val context = LocalContext.current
    val current = if (brightness >= 0f) brightness else remember { systemBrightness(context) }
    val level = kotlin.math.sqrt(current.coerceIn(0f, 1f))
    val set by rememberUpdatedState { l: Float -> onChange((l.coerceIn(0f, 1f).let { it * it }).coerceIn(MIN_BRIGHTNESS, 1f)) }
    val label = stringResource(R.string.brightness)
    Column(
        modifier
            .width(44.dp)
            .semantics(mergeDescendants = true) {
                contentDescription = label
                progressBarRangeInfo = ProgressBarRangeInfo(level, 0f..1f)
                setProgress { set(it); true }
            },
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Icon(Icons.Rounded.LightMode, null, tint = Color.White, modifier = Modifier.size(22.dp))
        Box(
            Modifier
                .width(44.dp)
                .height(trackHeight + 20.dp)
                .pointerInput(Unit) {
                    // 10 dp above and below the track are still the bar (the ends are easy to reach).
                    val inset = 10.dp.toPx()
                    fun at(y: Float) = set(1f - (y - inset) / (size.height - 2 * inset))
                    awaitEachGesture {
                        val down = awaitFirstDown()
                        down.consume()
                        at(down.position.y)
                        drag(down.id) { it.consume(); at(it.position.y) }
                    }
                },
            contentAlignment = Alignment.Center,
        ) {
            Box(
                Modifier.width(5.dp).height(trackHeight).clip(RoundedCornerShape(50)).background(Color.White.copy(alpha = 0.25f)),
                contentAlignment = Alignment.BottomCenter,
            ) {
                Box(Modifier.fillMaxWidth().fillMaxHeight(level).background(Color.White))
            }
        }
    }
}

private class PlayerAction(val icon: ImageVector, val label: String, val enabled: Boolean = true, val accent: Boolean = false, val onClick: () -> Unit)

/** "1x", "1.5x", "0.75x". */
private fun speedLabel(speed: Float): String = (if (speed % 1f == 0f) speed.toInt().toString() else speed.toString()) + "x"

private fun episodeLabel(ep: Episode) = if (ep.season > 0) "S${ep.season} E${ep.number} · ${ep.title}" else ep.title

/** The bottom row, by kind of content. Nothing here depends on the width: every action is always present. */
@Composable
private fun playerActions(ui: PlayerUiState, controller: PlayerController, onSheet: (Sheet) -> Unit): List<PlayerAction> = buildList {
    if (ui.isLive) {
        if (ui.channels.size > 1) add(PlayerAction(Icons.AutoMirrored.Rounded.List, stringResource(R.string.channel_list)) { controller.setDrawer(true) })
        if (ui.hasLastChannel) add(PlayerAction(Icons.Rounded.History, stringResource(R.string.last_channel), onClick = controller::lastChannel))
    } else {
        add(PlayerAction(Icons.Rounded.Speed, stringResource(R.string.speed_value, speedLabel(ui.speed))) { onSheet(Sheet.SPEED) })
        // The whole series in order: also the way back to the previous episodes.
        if (ui.episodeNav != null) add(PlayerAction(Icons.Rounded.VideoLibrary, stringResource(R.string.episodes), enabled = ui.episodes.size > 1) { onSheet(Sheet.EPISODES) })
    }
    add(PlayerAction(Icons.Rounded.Subtitles, stringResource(R.string.audio_and_subtitles)) { onSheet(Sheet.TEXT) })
    add(PlayerAction(Icons.Rounded.MoreHoriz, stringResource(R.string.more)) { onSheet(Sheet.MENU) })
    ui.episodeNav?.let { nav ->
        add(PlayerAction(Icons.Rounded.SkipNext, stringResource(R.string.next_episode), enabled = nav.hasNext, accent = ui.nextOffer != null, onClick = controller::playNextEpisode))
    }
}

/**
 * Named actions under the seek bar. Narrow screens (phones in portrait): equal columns, icon above a short label
 * on up to two lines, so five actions fit in 320 dp; wide screens: icon and label side by side, evenly spaced.
 */
@Composable
private fun ActionRow(actions: List<PlayerAction>) {
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val wide = maxWidth >= 720.dp
        Row(
            Modifier.fillMaxWidth(),
            horizontalArrangement = if (wide) Arrangement.SpaceEvenly else Arrangement.Start,
            verticalAlignment = Alignment.Top,
        ) {
            for (a in actions) {
                val shape = RoundedCornerShape(12.dp)
                val tint = if (a.accent) Palette.Accent else Color.White
                val base = (if (wide) Modifier else Modifier.weight(1f))
                    .alpha(if (a.enabled) 1f else 0.35f)
                    .focusHighlight(shape, 1.05f)
                    .clip(shape)
                    .clickable(enabled = a.enabled, onClick = a.onClick)
                if (wide) {
                    Row(base.padding(horizontal = 12.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                        Icon(a.icon, null, tint = tint, modifier = Modifier.size(26.dp))
                        Spacer(Modifier.width(8.dp))
                        Text(a.label, style = MaterialTheme.typography.labelLarge, color = tint, maxLines = 1)
                    }
                } else {
                    Column(base.padding(horizontal = 2.dp, vertical = 6.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                        Icon(a.icon, null, tint = tint, modifier = Modifier.size(24.dp))
                        Spacer(Modifier.height(4.dp))
                        Text(a.label, style = MaterialTheme.typography.labelSmall, color = tint, maxLines = 2, textAlign = TextAlign.Center, overflow = TextOverflow.Ellipsis)
                    }
                }
            }
        }
    }
}

/** Locked: the only thing a touch brings up. Same corner as the lock button. */
@Composable
private fun UnlockButton(onUnlock: () -> Unit) {
    val shape = RoundedCornerShape(50)
    Row(
        Modifier
            .padding(horizontal = 16.dp, vertical = 14.dp)
            .clip(shape)
            .background(Color.Black.copy(alpha = 0.7f))
            .clickable(onClick = onUnlock)
            .padding(start = 16.dp, end = 12.dp, top = 10.dp, bottom = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(stringResource(R.string.tap_to_unlock), style = MaterialTheme.typography.labelLarge, color = Color.White)
        Spacer(Modifier.width(10.dp))
        Icon(Icons.Rounded.LockOpen, stringResource(R.string.unlock_controls), tint = Color.White, modifier = Modifier.size(24.dp))
    }
}

/** "Prossimo episodio" during the last part of an episode, with the controls closed: tap to go, ✕ to hide it. */
@Composable
private fun NextOfferButton(ep: Episode, onPlay: () -> Unit, onDismiss: () -> Unit, modifier: Modifier) {
    val shape = RoundedCornerShape(16.dp)
    Row(
        modifier.padding(end = 24.dp, bottom = 28.dp).clip(shape).background(Palette.Surface.copy(alpha = 0.94f)),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Row(
            Modifier.clip(shape).clickable(onClick = onPlay).padding(start = 14.dp, end = 8.dp, top = 10.dp, bottom = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(Icons.Rounded.SkipNext, null, tint = Palette.Accent, modifier = Modifier.size(28.dp))
            Spacer(Modifier.width(8.dp))
            Column(Modifier.widthIn(max = 220.dp)) {
                Text(stringResource(R.string.next_episode), style = MaterialTheme.typography.labelLarge, color = Palette.TextPrimary)
                Text(episodeLabel(ep), style = MaterialTheme.typography.bodySmall, color = Palette.TextSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        RoundIconButton(Icons.Rounded.Close, stringResource(R.string.close), onDismiss, size = 40.dp, tint = Palette.TextSecondary)
        Spacer(Modifier.width(4.dp))
    }
}

@Composable
private fun LiveInfo(ui: PlayerUiState, now: State<Long>) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        LiveBadge()
        Spacer(Modifier.width(10.dp))
        Text(ui.now?.title ?: stringResource(R.string.no_epg), style = MaterialTheme.typography.titleMedium, color = Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
        ui.now?.let { Text("${Format.clock(it.startAt)} – ${Format.clock(it.endAt)}", style = MaterialTheme.typography.labelLarge, color = Color.White.copy(alpha = 0.7f)) }
    }
    ui.now?.let {
        Spacer(Modifier.height(10.dp))
        ProgressBar({ it.progress(now.value) }, Modifier.fillMaxWidth(), height = 4.dp)
    }
    ui.next?.let {
        Spacer(Modifier.height(8.dp))
        Text("${stringResource(R.string.next)}: ${Format.clock(it.startAt)}  ${it.title}", style = MaterialTheme.typography.bodyMedium, color = Color.White.copy(alpha = 0.7f), maxLines = 1)
    }
}

@Composable
private fun SeekBar(ui: PlayerUiState, controller: PlayerController) {
    // Collected here, so the 2 Hz position updates recompose only the seek bar.
    val position by controller.position.collectAsStateWithLifecycle()
    var dragging by remember { mutableStateOf(false) }
    var dragValue by remember { mutableFloatStateOf(0f) }
    val duration = ui.durationMs.coerceAtLeast(1)
    // LEFT / RIGHT held on the remote: the position being chosen (committed when the key is released).
    val keyTarget by controller.keyScrub.collectAsStateWithLifecycle()
    val scrubbing = dragging || keyTarget != null
    val scrubValue = if (dragging) dragValue else (keyTarget ?: 0L).toFloat() / duration
    val value = if (scrubbing) scrubValue else position.positionMs.toFloat() / duration
    // Controls closed mid-drag (e.g. a dialog appeared): never leave the player stuck in scrubbing mode.
    DisposableEffect(Unit) { onDispose { controller.endScrub(null); controller.seekBarFocused = false } }
    // Downloads: frames of the file above the thumb; streaming: only the time (see SeekExtras.kt).
    val preview = rememberScrubPreview(ui.localPath, ui.durationMs) { if (scrubbing) scrubValue else null }
    var barWidth by remember { mutableIntStateOf(0) }
    val thumbInset = with(LocalDensity.current) { 10.dp.roundToPx() }
    Box(Modifier.fillMaxWidth().onSizeChanged { barWidth = it.width }) {
        Slider(
            value = value.coerceIn(0f, 1f),
            onValueChange = {
                dragging = true
                dragValue = it
                controller.showControls()
                // Preview: the video follows the finger (or the D-pad on TV).
                controller.scrub((it * duration).toLong())
            },
            onValueChangeFinished = {
                controller.endScrub((dragValue * duration).toLong())
                dragging = false
            },
            enabled = ui.canSeek,
            colors = SliderDefaults.colors(
                thumbColor = Color.White,
                activeTrackColor = Palette.Accent,
                inactiveTrackColor = Color.White.copy(alpha = 0.25f),
            ),
            modifier = Modifier.fillMaxWidth()
                .onFocusChanged { controller.seekBarFocused = it.isFocused || it.hasFocus }
                .focusHighlight(RoundedCornerShape(50), 1.0f),
        )
        if (scrubbing) {
            ScrubBubble(
                image = if (ui.localPath != null) preview.image else null,
                timeMs = (scrubValue * duration).toLong(),
                // Takes no room in the layout (the bar must not move while dragging): placed above it, centred over
                // the thumb (the track is inset by half a thumb) and kept within the bar's width.
                modifier = Modifier.layout { measurable, _ ->
                    val bubble = measurable.measure(Constraints())
                    layout(0, 0) {
                        val x = thumbInset + scrubValue.coerceIn(0f, 1f) * (barWidth - 2 * thumbInset) - bubble.width / 2
                        bubble.place(x.toInt().coerceIn(0, (barWidth - bubble.width).coerceAtLeast(0)), -bubble.height)
                    }
                },
            )
        }
    }
    Row {
        Text(Format.duration(if (scrubbing) (scrubValue * duration).toLong() else position.positionMs), style = MaterialTheme.typography.labelLarge, color = Color.White)
        Spacer(Modifier.weight(1f))
        Text(
            if (ui.durationMs > 0) "-" + Format.duration(ui.durationMs - if (scrubbing) (scrubValue * duration).toLong() else position.positionMs) else "",
            style = MaterialTheme.typography.labelLarge, color = Color.White.copy(alpha = 0.7f),
        )
    }
}

@Composable
private fun ZapBanner(ui: PlayerUiState, now: State<Long>, onLastChannel: () -> Unit) {
    Row(
        Modifier
            .padding(24.dp)
            .widthIn(max = 720.dp)
            .fillMaxWidth()
            .clip(RoundedCornerShape(18.dp))
            .background(Palette.Surface.copy(alpha = 0.92f))
            .padding(14.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        ArtImage(ui.artwork, ui.title, Modifier.size(width = 80.dp, height = 52.dp).clip(RoundedCornerShape(10.dp)), contentScale = ContentScale.Fit)
        Spacer(Modifier.width(14.dp))
        Column(Modifier.weight(1f)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                val num = ui.channels.getOrNull(ui.channelIndex)?.channel?.num
                if (num != null) Text("$num  ", style = MaterialTheme.typography.titleMedium, color = Palette.Accent2)
                Text(ui.title, style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            Text(ui.now?.title ?: stringResource(R.string.no_epg), style = MaterialTheme.typography.bodyMedium, color = Palette.TextSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
            ui.now?.let {
                Spacer(Modifier.height(6.dp))
                ProgressBar({ it.progress(now.value) }, Modifier.fillMaxWidth(), height = 3.dp)
            }
            ui.next?.let {
                Spacer(Modifier.height(6.dp))
                Text("${stringResource(R.string.next)}: ${Format.clock(it.startAt)}  ${it.title}", style = MaterialTheme.typography.bodySmall, color = Palette.TextSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        Spacer(Modifier.width(10.dp))
        Column(horizontalAlignment = Alignment.End) {
            LiveBadge()
            if (ui.hasLastChannel && !LocalIsTv.current) {
                Spacer(Modifier.height(6.dp))
                RoundIconButton(Icons.Rounded.History, stringResource(R.string.last_channel), onLastChannel, size = 36.dp)
            }
        }
    }
}

@Composable
private fun ChannelDrawer(ui: PlayerUiState, now: State<Long>, controller: PlayerController) {
    val listState = rememberLazyListState(initialFirstVisibleItemIndex = (ui.channelIndex - 3).coerceAtLeast(0))
    val currentFocus = remember { FocusRequester() }
    LaunchedEffect(Unit) { delay(250); runCatching { currentFocus.requestFocus() } }
    Column(
        Modifier
            .fillMaxHeight()
            .width(380.dp)
            .background(Brush.horizontalGradient(listOf(Palette.Background.copy(alpha = 0.97f), Palette.Background.copy(alpha = 0.88f))))
            .padding(vertical = 16.dp),
    ) {
        Text(stringResource(R.string.channel_list), style = MaterialTheme.typography.titleLarge, modifier = Modifier.padding(horizontal = 20.dp, vertical = 8.dp))
        LazyColumn(state = listState, modifier = Modifier.fillMaxSize()) {
            itemsIndexed(ui.channels, key = { _, it -> it.channel.id }, contentType = { _, _ -> "channel" }) { index, item ->
                val selected = index == ui.channelIndex
                val shape = RoundedCornerShape(12.dp)
                Row(
                    Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 10.dp, vertical = 3.dp)
                        .then(if (selected) Modifier.focusRequester(currentFocus) else Modifier)
                        .focusHighlight(shape, 1.02f)
                        .clip(shape)
                        .background(if (selected) Palette.Accent.copy(alpha = 0.22f) else Color.Transparent)
                        .clickable { controller.playChannelFromList(item.channel) }
                        .padding(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    ArtImage(item.channel.logo, item.channel.name, Modifier.size(width = 56.dp, height = 38.dp).clip(RoundedCornerShape(8.dp)), contentScale = ContentScale.Fit)
                    Spacer(Modifier.width(10.dp))
                    Column(Modifier.weight(1f)) {
                        Text(
                            listOfNotNull(item.channel.num?.toString(), item.channel.name).joinToString("  "),
                            style = MaterialTheme.typography.titleSmall, maxLines = 1, overflow = TextOverflow.Ellipsis,
                        )
                        item.now?.let {
                            Text(it.title, style = MaterialTheme.typography.bodySmall, color = Palette.TextSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            Spacer(Modifier.height(4.dp))
                            ProgressBar({ it.progress(now.value) }, Modifier.fillMaxWidth(), height = 2.dp)
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun NextEpisodePrompt(ui: PlayerUiState, controller: PlayerController, modifier: Modifier) {
    val ep = ui.nextEpisode ?: return
    val focus = remember { FocusRequester() }
    LaunchedEffect(ep.id) { runCatching { focus.requestFocus() } }
    Column(
        modifier
            .padding(28.dp)
            .width(340.dp)
            .clip(RoundedCornerShape(18.dp))
            .background(Palette.Surface.copy(alpha = 0.95f))
            .padding(16.dp),
    ) {
        Text(
            ui.nextCountdown?.let { stringResource(R.string.next_episode_in, it) } ?: stringResource(R.string.next_episode),
            style = MaterialTheme.typography.labelLarge, color = Palette.Accent2,
        )
        Spacer(Modifier.height(4.dp))
        Text("S${ep.season} E${ep.number} · ${ep.title}", style = MaterialTheme.typography.titleMedium, maxLines = 2, overflow = TextOverflow.Ellipsis)
        Spacer(Modifier.height(12.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            PrimaryButton(stringResource(R.string.play_now), onClick = controller::playNextEpisode, icon = Icons.Rounded.SkipNext, modifier = Modifier.focusRequester(focus))
            SecondaryButton(stringResource(R.string.cancel), onClick = controller::cancelNextEpisode)
        }
    }
}

@Composable
private fun CastingOverlay(ui: PlayerUiState) {
    Box(Modifier.fillMaxSize().background(Palette.Background), contentAlignment = Alignment.Center) {
        ArtImage(ui.artwork, ui.title, Modifier.fillMaxSize(), placeholderTextVisible = false)
        Box(Modifier.matchParentSize().background(Color.Black.copy(alpha = 0.7f)))
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            Icon(Icons.Rounded.Cast, null, tint = Palette.Accent2, modifier = Modifier.size(56.dp))
            Spacer(Modifier.height(12.dp))
            Text(stringResource(R.string.casting_to, ui.castDevice ?: ""), style = MaterialTheme.typography.titleMedium, color = Color.White)
        }
    }
}

@Composable
private fun ErrorOverlay(title: String, message: String, onRetry: () -> Unit, onBack: () -> Unit, onDiagnose: () -> Unit) {
    val focus = remember { FocusRequester() }
    LaunchedEffect(message) { runCatching { focus.requestFocus() } }
    Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.8f)), contentAlignment = Alignment.Center) {
        // Scrollable: a long message on a short screen (phone in landscape) must not push the buttons off screen.
        Column(Modifier.verticalScroll(rememberScrollState()).padding(32.dp).widthIn(max = 460.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            Icon(Icons.Rounded.WifiOff, null, tint = Palette.Live, modifier = Modifier.size(52.dp))
            Spacer(Modifier.height(14.dp))
            Text(title, style = MaterialTheme.typography.titleLarge, color = Color.White, textAlign = TextAlign.Center)
            Spacer(Modifier.height(6.dp))
            Text(message, color = Palette.TextSecondary, textAlign = TextAlign.Center)
            Spacer(Modifier.height(22.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                PrimaryButton(stringResource(R.string.retry), onClick = onRetry, modifier = Modifier.focusRequester(focus))
                SecondaryButton(stringResource(R.string.back), onClick = onBack)
            }
            Spacer(Modifier.height(10.dp))
            SecondaryButton(stringResource(R.string.why_stalls), onClick = onDiagnose)
        }
    }
}

@Composable
private fun OptionsDialog(title: String, options: List<Pair<String, Boolean>>, onSelect: (Int) -> Unit, onDismiss: () -> Unit) {
    // D-pad: focus opens on the current choice (highlighted and scrolled into view), so OK confirms
    // it and a single UP/DOWN moves one row. Without this nothing was focused and the first press
    // only moved focus into the dialog.
    val initial = remember { options.indexOfFirst { it.second }.coerceAtLeast(0) }
    val listState = rememberLazyListState(initialFirstVisibleItemIndex = (initial - 2).coerceAtLeast(0))
    val initialFocus = remember { FocusRequester() }
    LaunchedEffect(Unit) { initialFocus.requestFocusWhenReady() }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = {
            LazyColumn(state = listState) {
                itemsIndexed(options) { i, (label, selected) ->
                    val shape = RoundedCornerShape(10.dp)
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .then(if (i == initial) Modifier.focusRequester(initialFocus) else Modifier)
                            .focusHighlight(shape, 1.01f)
                            .clip(shape)
                            .clickable { onSelect(i); onDismiss() }
                            .padding(vertical = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        RadioButton(selected = selected, onClick = null, colors = RadioButtonDefaults.colors(selectedColor = Palette.Accent))
                        Spacer(Modifier.width(8.dp))
                        Text(label, style = MaterialTheme.typography.bodyLarge, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    }
                }
            }
        },
        confirmButton = { DialogCancelButton(onDismiss) },
        containerColor = Palette.SurfaceElevated,
    )
}

/** Dialog "Cancel" with the app's visible focus ring (the stock TextButton focus tint is barely visible on TV). */
@Composable
private fun DialogCancelButton(onClick: () -> Unit) {
    TextButton(onClick = onClick, modifier = Modifier.focusHighlight(RoundedCornerShape(20.dp), 1.04f)) {
        Text(stringResource(R.string.cancel))
    }
}

/** Phone/tablet: swipe up = next channel, swipe down = previous. */
@Composable
private fun Modifier.verticalSwipeToZap(controller: PlayerController): Modifier {
    val threshold = with(LocalDensity.current) { 80.dp.toPx() }
    return pointerInput(controller) {
        var total = 0f
        detectVerticalDragGestures(
            onDragStart = { total = 0f },
            onDragEnd = {
                when {
                    total < -threshold -> controller.zap(+1)
                    total > threshold -> controller.zap(-1)
                }
                total = 0f
            },
            onVerticalDrag = { change, dy -> change.consume(); total += dy },
        )
    }
}

/** On-screen remote number entry: "2 0 1 _". */
/**
 * Pinch on the video, as in the video apps people know: [onZoom] once per gesture, true when the fingers moved
 * apart (zoom in), false when they came together. While two fingers are down their moves are consumed, so the
 * same gesture is not also a tap, a double tap or a swipe to the next channel.
 */
@Composable
private fun Modifier.pinchToZoom(onZoom: (Boolean) -> Unit): Modifier {
    val zoom by rememberUpdatedState(onZoom)
    return pointerInput(Unit) {
        awaitEachGesture {
            awaitFirstDown(requireUnconsumed = false)
            var scale = 1f
            var decided = false
            do {
                val event = awaitPointerEvent()
                if (event.changes.count { it.pressed } >= 2) {
                    scale *= event.calculateZoom()
                    event.changes.forEach { if (it.positionChanged()) it.consume() }
                    if (!decided && (scale > 1.2f || scale < 0.83f)) {
                        decided = true
                        zoom(scale > 1f)
                    }
                }
            } while (event.changes.any { it.pressed })
        }
    }
}

@Composable
private fun NumberEntry(digits: String, modifier: Modifier) {
    val shown = (digits.toList().joinToString(" ") + if (digits.length < 4) " _" else "").trim()
    Box(
        modifier.padding(28.dp).clip(RoundedCornerShape(16.dp)).background(Palette.Surface.copy(alpha = 0.92f))
            .padding(horizontal = 22.dp, vertical = 12.dp),
    ) {
        Text(shown, style = MaterialTheme.typography.displaySmall, color = Palette.Accent2)
    }
}

@Composable
private fun RetryOverlay(seconds: Int, error: PlaybackError?, onCancel: () -> Unit) {
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { runCatching { focus.requestFocus() } }
    Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.6f)), contentAlignment = Alignment.Center) {
        // Scrollable: a long message on a short screen (phone in landscape) must not push the buttons off screen.
        Column(Modifier.verticalScroll(rememberScrollState()).padding(32.dp).widthIn(max = 460.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            CircularProgressIndicator(color = Palette.Accent, strokeWidth = 3.dp, modifier = Modifier.size(40.dp))
            Spacer(Modifier.height(16.dp))
            if (error != null) {
                Text(error.title, style = MaterialTheme.typography.titleMedium, color = Color.White, textAlign = TextAlign.Center)
                Spacer(Modifier.height(4.dp))
                Text(error.message, color = Palette.TextSecondary, textAlign = TextAlign.Center)
                Spacer(Modifier.height(10.dp))
            }
            Text(stringResource(R.string.player_retry_in, seconds), style = MaterialTheme.typography.labelLarge, color = Palette.Accent2)
            Spacer(Modifier.height(18.dp))
            SecondaryButton(stringResource(R.string.cancel), onClick = onCancel, modifier = Modifier.focusRequester(focus))
        }
    }
}

@Composable
private fun BusyDialog(busy: AcquireResult.Denied, onPauseDownloads: () -> Unit, onCancel: () -> Unit) {
    AlertDialog(
        onDismissRequest = onCancel,
        title = { Text(stringResource(R.string.player_busy_title)) },
        text = { Text(busy.message) },
        confirmButton = {
            if (busy.canPauseDownloads) {
                TextButton(onClick = onPauseDownloads) { Text(stringResource(R.string.player_busy_pause_downloads), color = Palette.Accent) }
            }
        },
        dismissButton = { TextButton(onClick = onCancel) { Text(stringResource(R.string.cancel)) } },
        containerColor = Palette.SurfaceElevated,
    )
}

@Composable
private fun MenuDialog(title: String, items: List<String>, onSelect: (Int) -> Unit, onDismiss: () -> Unit, initialIndex: Int = 0) {
    // D-pad: open with an entry already focused (the first, or the one the user came back from).
    val initial = remember { initialIndex.coerceIn(0, (items.size - 1).coerceAtLeast(0)) }
    val initialFocus = remember { FocusRequester() }
    LaunchedEffect(Unit) { initialFocus.requestFocusWhenReady() }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = {
            // Scrollable: on a short screen the last entries were clipped and unreachable with the D-pad.
            Column(Modifier.verticalScroll(rememberScrollState())) {
                items.forEachIndexed { i, label ->
                    val shape = RoundedCornerShape(10.dp)
                    Text(
                        label,
                        style = MaterialTheme.typography.bodyLarge,
                        modifier = Modifier.fillMaxWidth()
                            .then(if (i == initial) Modifier.focusRequester(initialFocus) else Modifier)
                            .focusHighlight(shape, 1.01f).clip(shape).clickable { onSelect(i) }.padding(vertical = 12.dp, horizontal = 8.dp),
                    )
                }
            }
        },
        confirmButton = { DialogCancelButton(onDismiss) },
        containerColor = Palette.SurfaceElevated,
    )
}

/** −/+ stepper with live preview (D-pad friendly; no slider precision issues on TV). */
@Composable
private fun DelayDialog(title: String, valueMs: Long, step: Long, onChange: (Long) -> Unit, onDismiss: () -> Unit) {
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { runCatching { focus.requestFocus() } }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.Center, verticalAlignment = Alignment.CenterVertically) {
                RoundIconButton(Icons.Rounded.Remove, null, { onChange(valueMs - step) }, size = 52.dp, background = Palette.Surface, modifier = Modifier.focusRequester(focus))
                Text(
                    String.format(java.util.Locale.ITALY, "%+.${if (step < 100) 2 else 1}f s", valueMs / 1000.0),
                    style = MaterialTheme.typography.headlineMedium,
                    modifier = Modifier.padding(horizontal = 24.dp).widthIn(min = 120.dp),
                    textAlign = TextAlign.Center,
                )
                RoundIconButton(Icons.Rounded.Add, null, { onChange(valueMs + step) }, size = 52.dp, background = Palette.Surface)
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("OK") } },
        dismissButton = { TextButton(onClick = { onChange(0) }) { Text(stringResource(R.string.reset)) } },
        containerColor = Palette.SurfaceElevated,
    )
}

@Composable
private fun StatsOverlay(stats: PlayerStats, modifier: Modifier) {
    val lines = listOf(
        "Risoluzione  ${stats.resolution} @ ${stats.fps} fps",
        "Video        ${stats.videoCodec}${stats.bitrateKbps?.let { "  ${it} kbps" } ?: ""}",
        "Audio        ${stats.audioCodec}",
        "Buffer       ${String.format(java.util.Locale.ROOT, "%.1f", stats.bufferSec)} s (${stats.bufferProfile})",
        "Rete         ${stats.networkKbps?.let { "$it kbps" } ?: "—"}",
        "Frame persi  ${stats.droppedFrames}",
        "Blocchi      ${stats.stalls}",
    )
    Column(
        modifier.padding(top = 84.dp, start = 16.dp).clip(RoundedCornerShape(10.dp)).background(Color.Black.copy(alpha = 0.6f)).padding(10.dp),
    ) {
        lines.forEach { Text(it, fontFamily = FontFamily.Monospace, style = MaterialTheme.typography.bodySmall, color = Color.White) }
    }
}

@Composable
private fun StillWatchingDialog(seconds: Int, onContinue: () -> Unit, onExit: () -> Unit) {
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { runCatching { focus.requestFocus() } }
    AlertDialog(
        onDismissRequest = onContinue,
        title = { Text(stringResource(R.string.still_watching_title)) },
        text = { Text(stringResource(R.string.still_watching_body, seconds)) },
        confirmButton = { PrimaryButton(stringResource(R.string.still_watching_continue), onClick = onContinue, modifier = Modifier.focusRequester(focus)) },
        dismissButton = { SecondaryButton(stringResource(R.string.exit), onClick = onExit) },
        containerColor = Palette.SurfaceElevated,
    )
}

@Composable
private fun SleepWarning(seconds: Int, controller: PlayerController, modifier: Modifier) {
    Row(
        modifier.padding(24.dp).clip(RoundedCornerShape(16.dp)).background(Palette.Surface.copy(alpha = 0.95f)).padding(horizontal = 16.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Text(stringResource(R.string.sleep_warning, seconds), style = MaterialTheme.typography.titleSmall)
        SecondaryButton(stringResource(R.string.sleep_plus15), onClick = { controller.extendSleep(15) })
        SecondaryButton(stringResource(R.string.cancel), onClick = controller::cancelSleep)
    }
}

/** [value], but becoming true only after it stayed true for [delayMs] (false is immediate). */
@Composable
private fun rememberDelayedTrue(value: Boolean, delayMs: Long = 300): Boolean {
    var shown by remember { mutableStateOf(false) }
    LaunchedEffect(value) {
        if (value) { delay(delayMs); shown = true } else shown = false
    }
    return value && shown
}
