package com.steplayer.app.player.vlc

import com.steplayer.desktop.AppDirs
import com.steplayer.shared.settings.SubtitleBackground
import com.steplayer.shared.settings.SubtitleColor
import com.steplayer.shared.settings.SubtitleEdge
import com.steplayer.shared.settings.SubtitleStyle
import com.sun.jna.Pointer
import com.sun.jna.ptr.IntByReference
import org.jetbrains.skia.Bitmap
import org.jetbrains.skia.ColorAlphaType
import org.jetbrains.skia.ColorType
import org.jetbrains.skia.Image
import org.jetbrains.skia.ImageInfo
import java.util.concurrent.atomic.AtomicLong

/**
 * Decoded video frames shared between libVLC's video thread and the UI, without copies on the way in: VLC writes each
 * picture straight into one of three Skia bitmaps (BGRA, VLC "RV32"), the UI turns the newest one into an image.
 * Three buffers so VLC always has a free one while the UI reads the latest.
 */
class VideoFrames {
    private val lock = Object()
    private var bitmaps: Array<Bitmap>? = null
    private var addrs = LongArray(0)
    private var latest = -1
    private var reading = -1
    private var writing = -1

    @Volatile var width = 0; private set
    @Volatile var height = 0; private set
    /** Bumped on every new picture: the video surface redraws when it changes. */
    val counter = AtomicLong()

    internal fun setup(w: Int, h: Int) = synchronized(lock) {
        freeLocked()
        val info = ImageInfo(w, h, ColorType.BGRA_8888, ColorAlphaType.OPAQUE)
        val bs = Array(3) { Bitmap().apply { allocPixels(info, w * 4) ; erase(0xFF000000.toInt()) } }
        bitmaps = bs
        addrs = LongArray(3) { bs[it].peekPixels()!!.addr }
        width = w; height = h
        latest = -1; reading = -1; writing = -1
    }

    /** Called by VLC before decoding a picture: the buffer it may write. */
    internal fun lockBuffer(): Long = synchronized(lock) {
        val i = (0 until 3).first { it != latest && it != reading }
        writing = i
        addrs[i]
    }

    internal fun displayed() {
        synchronized(lock) { if (writing >= 0) { latest = writing; writing = -1 } }
        counter.incrementAndGet()
    }

    /** The newest picture as a Skia image (a copy the UI owns), or null before the first frame. */
    fun snapshot(): Image? {
        val bmp: Bitmap
        synchronized(lock) {
            val bs = bitmaps ?: return null
            if (latest < 0) return null
            reading = latest
            bmp = bs[reading]
        }
        return try {
            bmp.notifyPixelsChanged()
            Image.makeFromBitmap(bmp)
        } finally {
            synchronized(lock) { reading = -1 }
        }
    }

    internal fun clear() = synchronized(lock) { latest = -1; counter.incrementAndGet() }

    internal fun free() = synchronized(lock) { freeLocked() }

    private fun freeLocked() {
        bitmaps?.forEach { it.close() }
        bitmaps = null
        addrs = LongArray(0)
        width = 0; height = 0; latest = -1
    }
}

/** What happened in the player, reported off libVLC's threads (never call back into libVLC from its own event thread). */
sealed interface VlcEvent {
    data object Opening : VlcEvent
    data class Buffering(val percent: Float) : VlcEvent
    data object Playing : VlcEvent
    data object Paused : VlcEvent
    data object Stopped : VlcEvent
    data object Ended : VlcEvent
    data object Error : VlcEvent
    data class Length(val ms: Long) : VlcEvent
    data object TracksChanged : VlcEvent
    data object VideoOutput : VlcEvent
}

data class VlcTrack(val id: Int, val name: String, val language: String?, val channels: Int, val codec: String?)

data class VlcStats(
    val width: Int, val height: Int, val fps: Float,
    val videoCodec: String?, val audioCodec: String?,
    val inputKbps: Int, val decodedVideo: Int, val displayed: Int, val lost: Int,
)

/**
 * One libVLC media player rendering into [frames]. Hardware decoding through Direct3D 11 (DXVA) on Windows,
 * VideoToolbox on macOS: the GPU decodes, the picture is copied back once into the frame buffer.
 */
class VlcPlayer(
    hardwareDecoding: Boolean,
    subtitleStyle: SubtitleStyle = SubtitleStyle(),
    private val onEvent: (VlcEvent) -> Unit,
) : AutoCloseable {
    private val vlc: LibVlc = LibVlcLoader.get() ?: error(LibVlcLoader.failureMessage() ?: "libVLC non disponibile")
    private val instance: Pointer
    private val mp: Pointer
    val frames = VideoFrames()
    @Volatile private var media: Pointer? = null
    @Volatile private var released = false

    // Strong references: JNA callbacks must outlive their registration.
    private val formatCb = LibVlc.FormatCallback { _, chroma, width, height, pitches, lines ->
        val w = width.getInt(0).coerceAtLeast(2)
        val h = height.getInt(0).coerceAtLeast(2)
        chroma.write(0, "RV32".toByteArray(), 0, 4)
        pitches.setInt(0, w * 4)
        lines.setInt(0, h)
        frames.setup(w, h)
        1
    }
    private val cleanupCb = LibVlc.CleanupCallback { frames.free() }
    private val lockCb = LibVlc.LockCallback { _, planes ->
        planes.setPointer(0, Pointer(frames.lockBuffer()))
        null
    }
    private val displayCb = LibVlc.DisplayCallback { _, _ -> frames.displayed() }
    private val eventCb = LibVlc.EventCallback { event, _ ->
        if (released) return@EventCallback
        val e = when (event.getInt(0)) {
            LibVlc.MediaPlayerOpening -> VlcEvent.Opening
            LibVlc.MediaPlayerBuffering -> VlcEvent.Buffering(event.getFloat(16))
            LibVlc.MediaPlayerPlaying -> VlcEvent.Playing
            LibVlc.MediaPlayerPaused -> VlcEvent.Paused
            LibVlc.MediaPlayerStopped -> VlcEvent.Stopped
            LibVlc.MediaPlayerEndReached -> VlcEvent.Ended
            LibVlc.MediaPlayerEncounteredError -> VlcEvent.Error
            LibVlc.MediaPlayerLengthChanged -> VlcEvent.Length(event.getLong(16))
            LibVlc.MediaPlayerESAdded, LibVlc.MediaPlayerESDeleted, LibVlc.MediaPlayerESSelected -> VlcEvent.TracksChanged
            LibVlc.MediaPlayerVout -> VlcEvent.VideoOutput
            else -> null
        }
        if (e != null) runCatching { onEvent(e) }
    }

    init {
        val args = buildList {
            add("--no-video-title-show"); add("--no-osd"); add("--no-snapshot-preview")
            add("--quiet"); add("--no-lua"); add("--ignore-config")
            add("--stats") // read/demux/decode counters for the statistics panel
            add("--http-reconnect")
            add("--avcodec-hw=" + if (!hardwareDecoding) "none" else if (AppDirs.isWindows) "d3d11va" else "any")
            add("--avcodec-threads=0")
            add("--audio-time-stretch")
            add("--sub-autodetect-file")
            // Subtitles are drawn by libVLC into the picture: the app's subtitle style as freetype options.
            add("--freetype-rel-fontsize=${(16f / subtitleStyle.scale).toInt().coerceIn(6, 24)}")
            add("--freetype-color=${if (subtitleStyle.color == SubtitleColor.YELLOW) 0xFFFF00 else 0xFFFFFF}")
            add("--freetype-background-color=0")
            add("--freetype-background-opacity=" + when (subtitleStyle.background) {
                SubtitleBackground.NONE -> 0; SubtitleBackground.SEMI_TRANSPARENT -> 150; SubtitleBackground.OPAQUE -> 255
            })
            add("--freetype-outline-thickness=" + if (subtitleStyle.edge == SubtitleEdge.OUTLINE) 4 else 0)
            add("--freetype-shadow-opacity=" + if (subtitleStyle.edge == SubtitleEdge.SHADOW) 160 else 0)
        }.toTypedArray()
        instance = vlc.libvlc_new(args.size, args) ?: error("libVLC: ${vlc.libvlc_errmsg() ?: "avvio non riuscito"}")
        mp = vlc.libvlc_media_player_new(instance) ?: error("libVLC: impossibile creare il player")
        vlc.libvlc_video_set_format_callbacks(mp, formatCb, cleanupCb)
        vlc.libvlc_video_set_callbacks(mp, lockCb, null, displayCb, null)
        val em = vlc.libvlc_media_player_event_manager(mp)
        listOf(
            LibVlc.MediaPlayerOpening, LibVlc.MediaPlayerBuffering, LibVlc.MediaPlayerPlaying, LibVlc.MediaPlayerPaused,
            LibVlc.MediaPlayerStopped, LibVlc.MediaPlayerEndReached, LibVlc.MediaPlayerEncounteredError,
            LibVlc.MediaPlayerLengthChanged, LibVlc.MediaPlayerVout, LibVlc.MediaPlayerESAdded,
            LibVlc.MediaPlayerESDeleted, LibVlc.MediaPlayerESSelected,
        ).forEach { vlc.libvlc_event_attach(em, it, eventCb, null) }
    }

    /**
     * Opens [url] (http(s), file path or file:// URL). [cachingMs]: network buffer; [startMs] > 0 starts there
     * (VOD resume). Headers: VLC's http module only takes a user agent and a referrer.
     */
    fun open(
        url: String, userAgent: String?, referrer: String?, cachingMs: Int, startMs: Long, isLive: Boolean,
        readAheadMs: Int = 30_000, liveDelayMs: Int = 15_000, readAheadMb: Int = 64,
    ) {
        check(!released)
        val m = if (url.startsWith("/") || (AppDirs.isWindows && url.length > 2 && url[1] == ':')) vlc.libvlc_media_new_path(instance, url)
        else vlc.libvlc_media_new_location(instance, url)
        m ?: error("libVLC: indirizzo non valido")
        vlc.libvlc_media_add_option(m, ":network-caching=$cachingMs")
        vlc.libvlc_media_add_option(m, ":live-caching=$cachingMs")
        vlc.libvlc_media_add_option(m, ":file-caching=600")
        if (!userAgent.isNullOrBlank()) vlc.libvlc_media_add_option(m, ":http-user-agent=$userAgent")
        if (!referrer.isNullOrBlank()) vlc.libvlc_media_add_option(m, ":http-referrer=$referrer")
        if (isLive) vlc.libvlc_media_add_option(m, ":clock-jitter=0")
        // Reserve against network drops: HLS reads up to [readAheadMs] ahead (live: [liveDelayMs] behind the edge);
        // plain HTTP files (MP4/MKV/AVI) go through VLC's prefetch filter with a [readAheadMb] memory buffer.
        vlc.libvlc_media_add_option(m, ":adaptive-maxbuffer=$readAheadMs")
        vlc.libvlc_media_add_option(m, ":adaptive-livedelay=$liveDelayMs")
        val path = url.substringBefore('?').lowercase()
        if (!isLive && url.startsWith("http", ignoreCase = true) && !path.endsWith(".m3u8") && !path.endsWith(".mpd")) {
            vlc.libvlc_media_add_option(m, ":stream-filter=prefetch")
            vlc.libvlc_media_add_option(m, ":prefetch-buffer-size=${readAheadMb * 1024}")
        }
        if (startMs > 1000 && !isLive) vlc.libvlc_media_add_option(m, ":start-time=${startMs / 1000.0}")
        frames.clear()
        vlc.libvlc_media_player_set_media(mp, m)
        media?.let { vlc.libvlc_media_release(it) }
        media = m
        vlc.libvlc_media_player_play(mp)
    }

    fun play() { if (!released) vlc.libvlc_media_player_set_pause(mp, 0) }
    fun pause() { if (!released) vlc.libvlc_media_player_set_pause(mp, 1) }

    /** Stops and closes the connection to the server (blocking for a few ms: call off the UI thread). */
    fun stop() {
        if (released) return
        vlc.libvlc_media_player_stop(mp)
        frames.clear()
    }

    val isPlaying: Boolean get() = !released && vlc.libvlc_media_player_is_playing(mp) != 0
    val timeMs: Long get() = if (released) 0 else vlc.libvlc_media_player_get_time(mp).coerceAtLeast(0)
    val lengthMs: Long get() = if (released) 0 else vlc.libvlc_media_player_get_length(mp).coerceAtLeast(0)
    val isSeekable: Boolean get() = !released && vlc.libvlc_media_player_is_seekable(mp) != 0
    val hasEnded: Boolean get() = !released && vlc.libvlc_media_player_get_state(mp).let { it == LibVlc.StateEnded }

    fun seek(ms: Long) { if (!released) vlc.libvlc_media_player_set_time(mp, ms.coerceAtLeast(0)) }
    fun setRate(rate: Float) { if (!released) vlc.libvlc_media_player_set_rate(mp, rate) }
    fun setVolume(percent: Int) { if (!released) vlc.libvlc_audio_set_volume(mp, percent.coerceIn(0, 200)) }
    fun setMute(mute: Boolean) { if (!released) vlc.libvlc_audio_set_mute(mp, if (mute) 1 else 0) }
    fun setAudioDelay(ms: Long) { if (!released) vlc.libvlc_audio_set_delay(mp, ms * 1000) }
    fun setSubtitleDelay(ms: Long) { if (!released) vlc.libvlc_video_set_spu_delay(mp, ms * 1000) }

    private fun streams(): List<MediaTrack> = media?.let { runCatching { vlc.readMediaTracks(it) }.getOrNull() }.orEmpty()

    /** Audio tracks, with language and channel count from the media's elementary streams. */
    fun audioTracks(): List<VlcTrack> {
        if (released) return emptyList()
        val es = streams().filter { it.type == LibVlc.TrackAudio }.associateBy { it.id }
        return vlc.readTrackList(vlc.libvlc_audio_get_track_description(mp)).filter { it.id >= 0 }.map { d ->
            val s = es[d.id]
            VlcTrack(d.id, d.name, s?.language, s?.channels ?: 0, s?.codec)
        }
    }

    fun subtitleTracks(): List<VlcTrack> {
        if (released) return emptyList()
        val es = streams().filter { it.type == LibVlc.TrackText }.associateBy { it.id }
        return vlc.readTrackList(vlc.libvlc_video_get_spu_description(mp)).filter { it.id >= 0 }.map { d ->
            val s = es[d.id]
            VlcTrack(d.id, d.name, s?.language, 0, s?.codec)
        }
    }

    val selectedAudio: Int get() = if (released) -1 else vlc.libvlc_audio_get_track(mp)
    val selectedSubtitle: Int get() = if (released) -1 else vlc.libvlc_video_get_spu(mp)
    fun selectAudio(id: Int) { if (!released) vlc.libvlc_audio_set_track(mp, id) }
    /** -1 = subtitles off. */
    fun selectSubtitle(id: Int) { if (!released) vlc.libvlc_video_set_spu(mp, id) }

    /** Visible picture size and display aspect ratio (sample aspect applied), or null before the video starts. */
    fun videoGeometry(): Pair<Pair<Int, Int>, Float>? {
        if (released) return null
        val w = IntByReference(); val h = IntByReference()
        if (vlc.libvlc_video_get_size(mp, 0, w, h) != 0 || w.value <= 0 || h.value <= 0) return null
        val v = streams().firstOrNull { it.type == LibVlc.TrackVideo }
        val sar = if (v != null) v.sarNum.toFloat() / v.sarDen else 1f
        return (w.value to h.value) to (w.value * sar / h.value)
    }

    fun stats(): VlcStats? {
        if (released) return null
        val m = media ?: return null
        val s = MediaStats()
        if (vlc.libvlc_media_get_stats(m, s) == 0) return null
        val es = streams()
        val w = IntByReference(); val h = IntByReference()
        vlc.libvlc_video_get_size(mp, 0, w, h)
        return VlcStats(
            width = w.value, height = h.value, fps = vlc.libvlc_media_player_get_fps(mp),
            videoCodec = es.firstOrNull { it.type == LibVlc.TrackVideo }?.codec,
            audioCodec = es.firstOrNull { it.type == LibVlc.TrackAudio && it.id == selectedAudio }?.codec
                ?: es.firstOrNull { it.type == LibVlc.TrackAudio }?.codec,
            inputKbps = (s.f_input_bitrate * 8000).toInt(),
            decodedVideo = s.i_decoded_video, displayed = s.i_displayed_pictures, lost = s.i_lost_pictures,
        )
    }

    override fun close() {
        if (released) return
        released = true
        runCatching { vlc.libvlc_media_player_stop(mp) }
        val em = vlc.libvlc_media_player_event_manager(mp)
        listOf(
            LibVlc.MediaPlayerOpening, LibVlc.MediaPlayerBuffering, LibVlc.MediaPlayerPlaying, LibVlc.MediaPlayerPaused,
            LibVlc.MediaPlayerStopped, LibVlc.MediaPlayerEndReached, LibVlc.MediaPlayerEncounteredError,
            LibVlc.MediaPlayerLengthChanged, LibVlc.MediaPlayerVout, LibVlc.MediaPlayerESAdded,
            LibVlc.MediaPlayerESDeleted, LibVlc.MediaPlayerESSelected,
        ).forEach { runCatching { vlc.libvlc_event_detach(em, it, eventCb, null) } }
        vlc.libvlc_media_player_release(mp)
        media?.let { vlc.libvlc_media_release(it) }
        media = null
        vlc.libvlc_release(instance)
        frames.free()
    }
}
