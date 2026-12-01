package com.steplayer.app.player.vlc

import com.sun.jna.Callback
import com.sun.jna.Library
import com.sun.jna.Native
import com.sun.jna.NativeLibrary
import com.sun.jna.Pointer
import com.sun.jna.Structure
import com.sun.jna.ptr.IntByReference
import com.sun.jna.ptr.PointerByReference
import com.steplayer.desktop.AppDirs
import java.io.File

/**
 * Minimal JNA binding to libVLC 3 (LGPL 2.1, loaded dynamically from the vlc folder next to the app).
 * Only what StePlayer uses: one media player rendering into memory (video callbacks), events, tracks, stats.
 * Written by hand on purpose: no third-party wrapper (vlcj is GPL) between the app and libVLC.
 */
@Suppress("FunctionName", "LocalVariableName")
internal interface LibVlc : Library {
    fun libvlc_new(argc: Int, argv: Array<String>?): Pointer?
    fun libvlc_release(instance: Pointer)
    fun libvlc_get_version(): String
    fun libvlc_errmsg(): String?

    fun libvlc_media_new_location(instance: Pointer, mrl: String): Pointer?
    fun libvlc_media_new_path(instance: Pointer, path: String): Pointer?
    fun libvlc_media_add_option(media: Pointer, option: String)
    fun libvlc_media_release(media: Pointer)
    fun libvlc_media_get_stats(media: Pointer, stats: MediaStats): Int
    fun libvlc_media_tracks_get(media: Pointer, tracks: PointerByReference): Int
    fun libvlc_media_tracks_release(tracks: Pointer, count: Int)

    fun libvlc_media_player_new(instance: Pointer): Pointer?
    fun libvlc_media_player_release(mp: Pointer)
    fun libvlc_media_player_set_media(mp: Pointer, media: Pointer?)
    fun libvlc_media_player_get_media(mp: Pointer): Pointer?
    fun libvlc_media_player_play(mp: Pointer): Int
    fun libvlc_media_player_set_pause(mp: Pointer, pause: Int)
    fun libvlc_media_player_stop(mp: Pointer)
    fun libvlc_media_player_is_playing(mp: Pointer): Int
    fun libvlc_media_player_get_state(mp: Pointer): Int
    fun libvlc_media_player_get_time(mp: Pointer): Long
    fun libvlc_media_player_set_time(mp: Pointer, ms: Long)
    fun libvlc_media_player_get_length(mp: Pointer): Long
    fun libvlc_media_player_is_seekable(mp: Pointer): Int
    fun libvlc_media_player_set_rate(mp: Pointer, rate: Float): Int
    fun libvlc_media_player_get_fps(mp: Pointer): Float
    fun libvlc_media_player_event_manager(mp: Pointer): Pointer

    fun libvlc_event_attach(em: Pointer, type: Int, cb: EventCallback, userData: Pointer?): Int
    fun libvlc_event_detach(em: Pointer, type: Int, cb: EventCallback, userData: Pointer?)

    fun libvlc_video_set_callbacks(mp: Pointer, lock: LockCallback, unlock: UnlockCallback?, display: DisplayCallback, opaque: Pointer?)
    fun libvlc_video_set_format_callbacks(mp: Pointer, setup: FormatCallback, cleanup: CleanupCallback?)
    fun libvlc_video_get_size(mp: Pointer, num: Int, px: IntByReference, py: IntByReference): Int

    fun libvlc_audio_get_volume(mp: Pointer): Int
    fun libvlc_audio_set_volume(mp: Pointer, volume: Int): Int
    fun libvlc_audio_set_mute(mp: Pointer, mute: Int)
    fun libvlc_audio_get_track_description(mp: Pointer): Pointer?
    fun libvlc_audio_get_track(mp: Pointer): Int
    fun libvlc_audio_set_track(mp: Pointer, id: Int): Int
    fun libvlc_audio_set_delay(mp: Pointer, delayUs: Long): Int

    fun libvlc_video_get_spu_description(mp: Pointer): Pointer?
    fun libvlc_video_get_spu(mp: Pointer): Int
    fun libvlc_video_set_spu(mp: Pointer, id: Int): Int
    fun libvlc_video_set_spu_delay(mp: Pointer, delayUs: Long): Int

    fun libvlc_track_description_list_release(list: Pointer)

    // ---------------------------------------------------------------------------------------- callbacks

    /** void (*)(const libvlc_event_t *, void *) */
    fun interface EventCallback : Callback { fun invoke(event: Pointer, userData: Pointer?) }

    /** void *(*)(void *opaque, void **planes) */
    fun interface LockCallback : Callback { fun invoke(opaque: Pointer?, planes: Pointer): Pointer? }

    /** void (*)(void *opaque, void *picture, void *const *planes) */
    fun interface UnlockCallback : Callback { fun invoke(opaque: Pointer?, picture: Pointer?, planes: Pointer?) }

    /** void (*)(void *opaque, void *picture) */
    fun interface DisplayCallback : Callback { fun invoke(opaque: Pointer?, picture: Pointer?) }

    /** unsigned (*)(void **opaque, char *chroma, unsigned *width, unsigned *height, unsigned *pitches, unsigned *lines) */
    fun interface FormatCallback : Callback {
        fun invoke(opaque: PointerByReference, chroma: Pointer, width: Pointer, height: Pointer, pitches: Pointer, lines: Pointer): Int
    }

    /** void (*)(void *opaque) */
    fun interface CleanupCallback : Callback { fun invoke(opaque: Pointer?) }

    companion object {
        // libvlc_event_e (libvlc_events.h, VLC 3)
        const val MediaPlayerOpening = 258
        const val MediaPlayerBuffering = 259
        const val MediaPlayerPlaying = 260
        const val MediaPlayerPaused = 261
        const val MediaPlayerStopped = 262
        const val MediaPlayerEndReached = 265
        const val MediaPlayerEncounteredError = 266
        const val MediaPlayerLengthChanged = 273
        const val MediaPlayerVout = 274
        const val MediaPlayerESAdded = 276
        const val MediaPlayerESDeleted = 277
        const val MediaPlayerESSelected = 278

        // libvlc_state_t
        const val StateEnded = 6
        const val StateError = 7

        // libvlc_track_type_t
        const val TrackAudio = 0
        const val TrackVideo = 1
        const val TrackText = 2
    }
}

/** libvlc_media_stats_t (VLC 3). */
@Structure.FieldOrder(
    "i_read_bytes", "f_input_bitrate", "i_demux_read_bytes", "f_demux_bitrate", "i_demux_corrupted",
    "i_demux_discontinuity", "i_decoded_video", "i_decoded_audio", "i_displayed_pictures", "i_lost_pictures",
    "i_played_abuffers", "i_lost_abuffers", "i_sent_packets", "i_sent_bytes", "f_send_bitrate",
)
internal class MediaStats : Structure() {
    @JvmField var i_read_bytes = 0
    @JvmField var f_input_bitrate = 0f
    @JvmField var i_demux_read_bytes = 0
    @JvmField var f_demux_bitrate = 0f
    @JvmField var i_demux_corrupted = 0
    @JvmField var i_demux_discontinuity = 0
    @JvmField var i_decoded_video = 0
    @JvmField var i_decoded_audio = 0
    @JvmField var i_displayed_pictures = 0
    @JvmField var i_lost_pictures = 0
    @JvmField var i_played_abuffers = 0
    @JvmField var i_lost_abuffers = 0
    @JvmField var i_sent_packets = 0
    @JvmField var i_sent_bytes = 0
    @JvmField var f_send_bitrate = 0f
}

/** libvlc_track_description_t: { int i_id; char *psz_name; libvlc_track_description_t *p_next; } */
internal data class TrackDescription(val id: Int, val name: String)

internal fun LibVlc.readTrackList(head: Pointer?): List<TrackDescription> {
    if (head == null) return emptyList()
    val out = ArrayList<TrackDescription>()
    var p: Pointer? = head
    var guard = 0
    while (p != null && guard++ < 256) {
        val id = p.getInt(0)
        val name = p.getPointer(Native.POINTER_SIZE.toLong())?.getString(0, "UTF-8").orEmpty()
        out += TrackDescription(id, name)
        p = p.getPointer(Native.POINTER_SIZE * 2L)
    }
    libvlc_track_description_list_release(head)
    return out
}

/** One elementary stream of the media (libvlc_media_track_t), with what the UI needs. */
internal data class MediaTrack(
    val id: Int,
    val type: Int,
    val codec: String,
    val language: String?,
    val description: String?,
    val channels: Int = 0,
    val width: Int = 0,
    val height: Int = 0,
    val sarNum: Int = 1,
    val sarDen: Int = 1,
    val bitrate: Int = 0,
)

/**
 * libvlc_media_track_t (64-bit layout):
 *   uint32 i_codec @0, uint32 i_original_fourcc @4, int i_id @8, int i_type @12, int i_profile @16, int i_level @20,
 *   union { audio*, video*, subtitle* } @24, unsigned i_bitrate @32, char *psz_language @40, char *psz_description @48.
 * audio: { unsigned i_channels; unsigned i_rate; }   video: { unsigned i_height, i_width, i_sar_num, i_sar_den; ... }
 */
internal fun LibVlc.readMediaTracks(media: Pointer): List<MediaTrack> {
    val ref = PointerByReference()
    val n = libvlc_media_tracks_get(media, ref)
    val arr = ref.value ?: return emptyList()
    val out = ArrayList<MediaTrack>(n)
    try {
        for (i in 0 until n) {
            val t = arr.getPointer(i.toLong() * Native.POINTER_SIZE) ?: continue
            val fourcc = t.getInt(0)
            val type = t.getInt(12)
            val u = t.getPointer(24)
            val codec = String(ByteArray(4) { k -> ((fourcc ushr (8 * k)) and 0xFF).toByte() }).trim { it <= ' ' || it == '\u0000' }
            out += MediaTrack(
                id = t.getInt(8),
                type = type,
                codec = codec,
                language = t.getPointer(40)?.getString(0, "UTF-8"),
                description = t.getPointer(48)?.getString(0, "UTF-8"),
                channels = if (type == LibVlc.TrackAudio && u != null) u.getInt(0) else 0,
                height = if (type == LibVlc.TrackVideo && u != null) u.getInt(0) else 0,
                width = if (type == LibVlc.TrackVideo && u != null) u.getInt(4) else 0,
                sarNum = if (type == LibVlc.TrackVideo && u != null) u.getInt(8).coerceAtLeast(1) else 1,
                sarDen = if (type == LibVlc.TrackVideo && u != null) u.getInt(12).coerceAtLeast(1) else 1,
                bitrate = t.getInt(32),
            )
        }
    } finally {
        libvlc_media_tracks_release(arr, n)
    }
    return out
}

/**
 * Finds and loads libVLC: the app's own copy (packaged under resources/vlc, Compose sets compose.application.resources.dir),
 * STEPLAYER_VLC for development, or an installed VLC (Program Files, /Applications/VLC.app).
 */
object LibVlcLoader {
    @Volatile private var loaded: LibVlc? = null
    @Volatile private var failure: String? = null
    @Volatile private var loadedFrom: File? = null

    internal fun get(): LibVlc? {
        loaded?.let { return it }
        synchronized(this) {
            loaded?.let { return it }
            if (failure != null) return null
            return try {
                load().also { loaded = it }
            } catch (t: Throwable) {
                failure = t.message ?: t.toString()
                null
            }
        }
    }

    fun failureMessage(): String? = failure

    /** "libVLC 3.0.24 Vetinari" and how it was built (BUILD-INFO.txt of the LGPL build), for the licences screen. */
    fun versionInfo(): String? {
        val version = get()?.libvlc_get_version() ?: return null
        val info = loadedFrom?.let { File(it, "BUILD-INFO.txt") }?.takeIf { it.isFile }?.readText()?.trim()
        return listOfNotNull("libVLC $version", info).joinToString("\n")
    }

    private fun candidates(): List<File> {
        val list = ArrayList<File>()
        System.getProperty("compose.application.resources.dir")?.let { list += File(it, "vlc") }
        System.getenv("STEPLAYER_VLC")?.let { list += File(it) }
        if (AppDirs.isWindows) {
            listOfNotNull(System.getenv("ProgramFiles"), System.getenv("ProgramFiles(x86)")).forEach { list += File(it, "VideoLAN\\VLC") }
        } else if (AppDirs.isMac) {
            list += File("/Applications/VLC.app/Contents/MacOS/lib")
        } else {
            list += File("/usr/lib/x86_64-linux-gnu"); list += File("/usr/lib")
        }
        return list
    }

    private fun libFile(dir: File, base: String): File? = when {
        AppDirs.isWindows -> File(dir, "$base.dll")
        AppDirs.isMac -> File(dir, "$base.dylib")
        else -> File(dir, "$base.so.5").takeIf { it.isFile } ?: File(dir, "$base.so")
    }?.takeIf { it.isFile }

    private fun load(): LibVlc {
        val dir = candidates().firstOrNull { libFile(it, "libvlc") != null }
            ?: error("libVLC non trovato")
        loadedFrom = dir
        // Plugins: next to the DLLs on Windows; macOS/Linux builds need the path explicitly.
        val plugins = listOf(File(dir, "plugins"), File(dir.parentFile, "plugins")).firstOrNull { it.isDirectory }
        if (!AppDirs.isWindows && plugins != null) CLib.setenv("VLC_PLUGIN_PATH", plugins.absolutePath, 1)
        // libvlccore first, by full path: libvlc's dependency is then already in the process.
        libFile(dir, "libvlccore")?.let { NativeLibrary.getInstance(it.absolutePath) }
        val lib = libFile(dir, "libvlc")!!
        NativeLibrary.addSearchPath(lib.nameWithoutExtension, dir.absolutePath)
        return Native.load(lib.absolutePath, LibVlc::class.java)
    }

    private object CLib {
        private val lib: CLibApi by lazy { Native.load("c", CLibApi::class.java) }
        fun setenv(name: String, value: String, overwrite: Int) = runCatching { lib.setenv(name, value, overwrite) }
    }

    @Suppress("FunctionName")
    private interface CLibApi : Library { fun setenv(name: String, value: String, overwrite: Int): Int }
}
