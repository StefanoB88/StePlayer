package com.steplayer.app

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import java.util.prefs.Preferences

/** Small, non-sensitive UI preferences (Windows registry, HKCU). Secrets live in the shared CredentialStore. */
class AppPrefs {
    private val sp: Preferences = Preferences.userRoot().node("com/steplayer/desktop")

    private val _softwareDecoder = MutableStateFlow(sp.getBoolean(KEY_SW_DECODER, false))
    val softwareDecoder: StateFlow<Boolean> = _softwareDecoder.asStateFlow()

    fun setSoftwareDecoder(value: Boolean) {
        sp.putBoolean(KEY_SW_DECODER, value)
        _softwareDecoder.value = value
    }

    var disclaimerAccepted: Boolean
        get() = sp.getBoolean(KEY_DISCLAIMER, false)
        set(value) { sp.putBoolean(KEY_DISCLAIMER, value) }

    var aspectMode: Int
        get() = sp.getInt(KEY_ASPECT, 0)
        set(value) { sp.putInt(KEY_ASPECT, value) }

    /** Not used on Windows (kept so the shared settings screen compiles unchanged). */
    var frameRateMode: Int
        get() = sp.getInt(KEY_FRAME_RATE, 1)
        set(value) { sp.putInt(KEY_FRAME_RATE, value) }

    /** Window: last size/position and whether it was maximised; the player can start in full screen. */
    var windowBounds: String?
        get() = sp.get(KEY_WINDOW, null)
        set(value) { if (value == null) sp.remove(KEY_WINDOW) else sp.put(KEY_WINDOW, value) }

    var playerFullscreen: Boolean
        get() = sp.getBoolean(KEY_PLAYER_FS, true)
        set(value) { sp.putBoolean(KEY_PLAYER_FS, value) }

    /** Interface zoom (Ctrl + / Ctrl − / Ctrl 0), 1.0 = Windows scaling only. */
    var uiScale: Float
        get() = sp.getFloat(KEY_UI_SCALE, 1f).coerceIn(0.8f, 1.8f)
        set(value) { sp.putFloat(KEY_UI_SCALE, value) }

    var volume: Int
        get() = sp.getInt(KEY_VOLUME, 100)
        set(value) { sp.putInt(KEY_VOLUME, value) }

    private companion object {
        const val KEY_FRAME_RATE = "frame_rate_mode"
        const val KEY_SW_DECODER = "software_decoder"
        const val KEY_DISCLAIMER = "disclaimer_accepted"
        const val KEY_ASPECT = "aspect_mode"
        const val KEY_WINDOW = "window_bounds"
        const val KEY_PLAYER_FS = "player_fullscreen"
        const val KEY_VOLUME = "volume"
        const val KEY_UI_SCALE = "ui_scale"
    }
}
