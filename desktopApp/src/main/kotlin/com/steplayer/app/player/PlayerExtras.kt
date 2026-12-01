package com.steplayer.app.player

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.VolumeDown
import androidx.compose.material.icons.automirrored.rounded.VolumeOff
import androidx.compose.material.icons.automirrored.rounded.VolumeUp
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEvent
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.isShiftPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.pointer.PointerIcon
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.steplayer.app.ui.components.RoundIconButton
import com.steplayer.app.ui.theme.Palette
import com.steplayer.app.util.Format
import com.steplayer.desktop.WindowControl
import kotlinx.coroutines.delay
import java.awt.Point
import java.awt.Toolkit
import java.awt.image.BufferedImage

/** Invisible mouse pointer over the video while the controls are hidden. */
internal val BlankPointer: PointerIcon by lazy {
    PointerIcon(Toolkit.getDefaultToolkit().createCustomCursor(BufferedImage(16, 16, BufferedImage.TYPE_INT_ARGB), Point(0, 0), "blank"))
}

/**
 * Keyboard in the player (no dialog or channel list open). Returns true when the key was used.
 *   Space / K: play-pause · ←/→ (J/L): ∓10 s, with Shift ∓60 s · ↑/↓: volume · M: mute · F: full screen
 *   PgUp/PgDn (or +/-): next/previous channel · 0-9: channel number · Backspace: last channel
 *   C: channel list · A: audio · S: subtitles · I: info · Enter: show/hide controls · Ctrl+I: statistics
 */
internal fun handlePlayerKey(e: KeyEvent, ui: PlayerUiState, controller: PlayerController, openSheet: (Sheet) -> Unit): Boolean {
    val step = if (e.isShiftPressed) 60_000L else 10_000L
    when (e.key) {
        Key.Spacebar, Key.K, Key.MediaPlayPause -> controller.togglePlay()
        Key.DirectionLeft, Key.J -> if (ui.canSeek) { controller.seekBy(-step); controller.showControls() } else controller.showControls()
        Key.DirectionRight, Key.L -> if (ui.canSeek) { controller.seekBy(step); controller.showControls() } else controller.showControls()
        Key.DirectionUp -> controller.changeVolume(5)
        Key.DirectionDown -> controller.changeVolume(-5)
        Key.M, Key.VolumeMute -> controller.toggleMute()
        Key.F -> WindowControl.toggleFullscreen()
        Key.PageUp, Key.ChannelUp, Key.Plus, Key.NumPadAdd -> if (ui.isLive) controller.zap(+1) else return false
        Key.PageDown, Key.ChannelDown, Key.Minus, Key.NumPadSubtract -> if (ui.isLive) controller.zap(-1) else return false
        Key.Backspace -> if (ui.isLive) controller.lastChannel() else return false
        Key.C -> if (ui.isLive && ui.channels.size > 1) controller.setDrawer(true) else return false
        Key.A -> if (ui.audioTracks.size > 1) openSheet(Sheet.AUDIO) else return false
        Key.S -> openSheet(Sheet.TEXT)
        Key.I -> if (e.isCtrlPressed) controller.toggleStats() else if (ui.isLive) controller.showInfo() else controller.showControls()
        Key.Enter, Key.NumPadEnter -> controller.toggleControls()
        Key.MediaNext -> if (ui.isLive) controller.zap(+1) else if (ui.episodeNav?.hasNext == true) controller.playNextEpisode() else return false
        Key.MediaPrevious -> if (ui.isLive) controller.zap(-1) else if (ui.episodeNav?.hasPrevious == true) controller.playPreviousEpisode() else return false
        else -> {
            val digit = digitOf(e.key) ?: return false
            if (!ui.isLive) return false
            controller.typeDigit(digit)
        }
    }
    return true
}

private fun digitOf(k: Key): Int? = when (k) {
    Key.Zero, Key.NumPad0 -> 0; Key.One, Key.NumPad1 -> 1; Key.Two, Key.NumPad2 -> 2; Key.Three, Key.NumPad3 -> 3
    Key.Four, Key.NumPad4 -> 4; Key.Five, Key.NumPad5 -> 5; Key.Six, Key.NumPad6 -> 6; Key.Seven, Key.NumPad7 -> 7
    Key.Eight, Key.NumPad8 -> 8; Key.Nine, Key.NumPad9 -> 9
    else -> null
}

/** Mute button + volume slider in the player's top bar. */
@Composable
internal fun VolumeControl(ui: PlayerUiState, controller: PlayerController) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        RoundIconButton(volumeIcon(ui), if (ui.muted) "Riattiva audio (M)" else "Disattiva audio (M)", controller::toggleMute, tint = Color.White)
        Slider(
            value = if (ui.muted) 0f else ui.volume / 150f,
            onValueChange = { controller.setVolume((it * 150).toInt()) },
            colors = SliderDefaults.colors(thumbColor = Color.White, activeTrackColor = Palette.Accent, inactiveTrackColor = Color.White.copy(alpha = 0.25f)),
            modifier = Modifier.width(120.dp),
        )
    }
}

private fun volumeIcon(ui: PlayerUiState) = when {
    ui.muted || ui.volume == 0 -> Icons.AutoMirrored.Rounded.VolumeOff
    ui.volume < 60 -> Icons.AutoMirrored.Rounded.VolumeDown
    else -> Icons.AutoMirrored.Rounded.VolumeUp
}

/** Volume level for 1.5 s after a change from the keyboard or the mouse wheel. */
@Composable
internal fun VolumeFlash(controller: PlayerController, ui: PlayerUiState, modifier: Modifier) {
    val flash by controller.volumeFlash.collectAsStateWithLifecycle()
    var visible by remember { mutableStateOf(false) }
    LaunchedEffect(flash) {
        if (flash == 0L) return@LaunchedEffect
        visible = true
        delay(1_500)
        visible = false
    }
    AnimatedVisibility(visible, modifier.padding(end = 32.dp), enter = fadeIn(), exit = fadeOut()) {
        Column(
            Modifier.clip(RoundedCornerShape(18.dp)).background(Color.Black.copy(alpha = 0.7f)).padding(horizontal = 14.dp, vertical = 16.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Icon(volumeIcon(ui), null, tint = Color.White, modifier = Modifier.size(28.dp))
            val level = if (ui.muted) 0f else ui.volume / 150f
            Box(Modifier.width(8.dp).height(140.dp).clip(RoundedCornerShape(4.dp)).background(Color.White.copy(alpha = 0.25f)), contentAlignment = Alignment.BottomCenter) {
                Box(Modifier.width(8.dp).height(140.dp * level).background(Palette.Accent))
            }
            Text(if (ui.muted) "Muto" else "${ui.volume}%", style = MaterialTheme.typography.labelLarge, color = Color.White)
        }
    }
}

/** Time under the mouse while dragging the seek bar. */
@Composable
internal fun ScrubBubble(timeMs: Long, modifier: Modifier = Modifier) {
    Box(modifier.padding(bottom = 10.dp).clip(RoundedCornerShape(10.dp)).background(Color.Black.copy(alpha = 0.8f)).padding(horizontal = 12.dp, vertical = 6.dp)) {
        Text(Format.duration(timeMs), style = MaterialTheme.typography.titleMedium, color = Color.White)
    }
}
