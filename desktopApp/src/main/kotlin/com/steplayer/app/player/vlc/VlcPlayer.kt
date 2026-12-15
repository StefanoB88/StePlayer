package com.steplayer.app.player.vlc

import com.steplayer.desktop.AppDirs
import com.steplayer.shared.settings.SubtitleBackground
import com.steplayer.shared.settings.SubtitleColor
import com.steplayer.shared.settings.SubtitleEdge
import com.steplayer.shared.settings.SubtitleStyle
import com.sun.jna.Native
import com.sun.jna.Pointer
import com.sun.jna.ptr.IntByReference
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import org.jetbrains.skia.ColorAlphaType
import org.jetbrains.skia.ColorType
import org.jetbrains.skia.Data
import org.jetbrains.skia.Image
import org.jetbrains.skia.ImageInfo
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

/**
 * One pinned I420 video frame backed directly by native [Data] buffers written by libVLC (zero CPU copy).
 * Always [close] when replaced or when the video surface leaves composition so its slot returns to the ring.
 */
class VideoFrame internal constructor(
    val frameId: Long,
    val width: Int,
    val height: Int,
    val y: Image,
    val u: Image,
    val v: Image,
    private val onRelease: () -> Unit,
) : AutoCloseable {
    private val closed = AtomicBoolean(false)
    val isClosed: Boolean get() = closed.get()

    override fun close() {
        if (!closed.compareAndSet(false, true)) return
        y.close()
        u.close()
        v.close()
        onRelease()
    }
}

/**
 * Decoded I420 (YUV 4:2:0) video frames shared between libVLC's video thread and the UI with zero CPU copies:
 * libVLC writes Y, U and V planes straight into one of four 64-byte-aligned native [Data] slots, and the UI wraps
 * the newest slot as three zero-copy GRAY_8 Skia images converted to RGB on the GPU ([YuvShader]).
 *
 * Four slots guarantee libVLC always has a free write buffer while the UI holds the displayed frame pinned across
 * redraws without copying pixels.
 */
class VideoFrames {
    private val lock = Object()
    private var pool: FramePool? = null
    private val _frameTick = MutableStateFlow(0L)

    @Volatile var width = 0; private set
    @Volatile var height = 0; private set
    /** Bumped on every new picture or clear: the video surface redraws only when it changes. */
    val counter = AtomicLong()
    /** Conflated, multi-consumer frame counter flow for event-driven UI redraws (0 wakeups when paused). */
    val frameTick: StateFlow<Long> = _frameTick.asStateFlow()

    internal class Slot(
        val index: Int,
        val yData: Data,
        val uData: Data,
        val vData: Data,
        val yPtr: Pointer,
        val uPtr: Pointer,
        val vPtr: Pointer,
    ) {
        fun close() {
            yData.close()
            uData.close()
            vData.close()
        }
    }

    internal class FramePool(val width: Int, val height: Int) {
        val uvWidth: Int = (width + 1) / 2
        val uvHeight: Int = (height + 1) / 2
        val yPitch: Int = align64(width)
        val uvPitch: Int = align64(uvWidth)
        val yInfo = ImageInfo(width, height, ColorType.GRAY_8, ColorAlphaType.OPAQUE)
        val uvInfo = ImageInfo(uvWidth, uvHeight, ColorType.GRAY_8, ColorAlphaType.OPAQUE)

        val slots: Array<Slot> = Array(SLOTS) { i ->
            val ySize = yPitch * height
            val uvSize = uvPitch * uvHeight
            val yData = Data.makeUninitialized(ySize)
            val uData = Data.makeUninitialized(uvSize)
            val vData = Data.makeUninitialized(uvSize)
            val yPtr = Pointer(yData.writableData()).also { it.setMemory(0L, ySize.toLong(), 16.toByte()) }
            val uPtr = Pointer(uData.writableData()).also { it.setMemory(0L, uvSize.toLong(), 128.toByte()) }
            val vPtr = Pointer(vData.writableData()).also { it.setMemory(0L, uvSize.toLong(), 128.toByte()) }
            Slot(i, yData, uData, vData, yPtr, uPtr, vPtr)
        }

        var refs = 1 // 1 owned by VideoFrames; each pinned VideoFrame adds 1
        var latest = -1
        var writingMask = 0
        var lastWriting = -1
        val pinCounts = IntArray(SLOTS)

        fun releaseRefLocked() {
            refs--
            if (refs <= 0) slots.forEach { it.close() }
        }
    }

    internal fun setup(w: Int, h: Int): FramePool = synchronized(lock) {
        freeLocked()
        val p = FramePool(w, h)
        pool = p
        width = w
        height = h
        p
    }

    /** Called by VLC before decoding a picture: returns a free slot it may write into. */
    internal fun lockBuffer(): Slot? = synchronized(lock) {
        val p = pool ?: return null
        var idx = -1
        for (i in 0 until SLOTS) {
            if ((p.writingMask and (1 shl i)) == 0 && i != p.latest && p.pinCounts[i] == 0) {
                idx = i
                break
            }
        }
        if (idx < 0) {
            for (i in 0 until SLOTS) {
                if ((p.writingMask and (1 shl i)) == 0 && p.pinCounts[i] == 0) {
                    idx = i
                    break
                }
            }
        }
        if (idx < 0) {
            for (i in 0 until SLOTS) {
                if ((p.writingMask and (1 shl i)) == 0) {
                    idx = i
                    break
                }
            }
        }
        if (idx < 0) idx = 0
        p.writingMask = p.writingMask or (1 shl idx)
        p.lastWriting = idx
        p.slots[idx]
    }

    internal fun displayed(slotIndex: Int = -1) {
        synchronized(lock) {
            val p = pool ?: return
            val idx = if (slotIndex in 0 until SLOTS) slotIndex else p.lastWriting
            if (idx in 0 until SLOTS) {
                p.writingMask = p.writingMask and (1 shl idx).inv()
                p.latest = idx
            }
        }
        _frameTick.value = counter.incrementAndGet()
    }

    /**
     * Returns the newest zero-copy [VideoFrame]. If [current] already matches the latest published frame,
     * returns [current] directly with zero allocations and zero GPU texture churn.
     * When a different [VideoFrame] (or null) is returned, the caller must [VideoFrame.close] the old [current].
     */
    fun acquireLatest(current: VideoFrame?): VideoFrame? {
        val id = counter.get()
        if (current != null && !current.isClosed && current.frameId == id) return current
        return synchronized(lock) {
            val p = pool ?: return null
            val idx = p.latest
            if (idx < 0) return null
            val liveId = counter.get()
            if (current != null && !current.isClosed && current.frameId == liveId) return current
            val slot = p.slots[idx]
            p.pinCounts[idx]++
            p.refs++
            val yImg = Image.makeRaster(p.yInfo, slot.yData, p.yPitch)
            val uImg = Image.makeRaster(p.uvInfo, slot.uData, p.uvPitch)
            val vImg = Image.makeRaster(p.uvInfo, slot.vData, p.uvPitch)
            VideoFrame(liveId, p.width, p.height, yImg, uImg, vImg) {
                synchronized(lock) {
                    p.pinCounts[idx]--
                    p.releaseRefLocked()
                }
            }
        }
    }

    /** The newest picture rendered to an RGBA Skia [Image] (for smoke tests/screenshots), or null before the first frame. */
    fun snapshot(): Image? {
        val frame = acquireLatest(null) ?: return null
        return try {
            YuvShader.renderToImage(frame)
        } finally {
            frame.close()
        }
    }

    internal fun clear() {
        synchronized(lock) { pool?.latest = -1 }
        _frameTick.value = counter.incrementAndGet()
    }

    internal fun free() = synchronized(lock) { freeLocked() }

    private fun freeLocked() {
        pool?.releaseRefLocked()
        pool = null
        width = 0
        height = 0
    }

    companion object {
        internal const val SLOTS = 4
        private fun align64(n: Int): Int = (n + 63) and 63.inv()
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
 * One libVLC media player rendering native I420 frames into [frames] (converted to RGB on the GPU by [YuvShader]).
 *
 * On Windows, libVLC renders via vmem callbacks so Compose draws controls/drawers above the video. Using d3d11va
 * with vmem forces VLC 3's d3d11_surface filter to do a synchronous GPU→CPU staging Map() stall on every frame
 * (especially severe on AMD Radeon GPUs alongside Skia's D3D12 device) and disables multi-threaded decode.
 * Multi-threaded FFmpeg decode straight into aligned I420 + GPU Direct3D 12 YUV→RGB rendering avoids all PCIe
 * readback stalls and CPU swscale conversion.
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
        val w = (width.getInt(0).coerceAtLeast(2) + 1) and 1.inv()
        val h = (height.getInt(0).coerceAtLeast(2) + 1) and 1.inv()
        chroma.write(0, "I420".toByteArray(), 0, 4)
        width.setInt(0, w)
        height.setInt(0, h)
        val pool = frames.setup(w, h)
        pitches.setInt(0, pool.yPitch)
        pitches.setInt(4, pool.uvPitch)
        pitches.setInt(8, pool.uvPitch)
        lines.setInt(0, pool.height)
        lines.setInt(4, pool.uvHeight)
        lines.setInt(8, pool.uvHeight)
        1
    }
    private val cleanupCb = LibVlc.CleanupCallback { frames.free() }
    private val lockCb = LibVlc.LockCallback { _, planes ->
        val slot = frames.lockBuffer() ?: return@LockCallback null
        planes.setPointer(0L, slot.yPtr)
        planes.setPointer(Native.POINTER_SIZE.toLong(), slot.uPtr)
        planes.setPointer(Native.POINTER_SIZE * 2L, slot.vPtr)
        Pointer.createConstant((slot.index + 1).toLong())
    }
    private val displayCb = LibVlc.DisplayCallback { _, picture ->
        val idx = if (picture != null) Pointer.nativeValue(picture).toInt() - 1 else -1
        frames.displayed(idx)
    }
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
            // No --http-reconnect: silent reconnects inside libVLC collide with 1-connection servers and cause
            // MPEG-TS PCR/PTS discontinuities (audio keeps playing while video freezes). RetryPolicy owns reconnects.
            add("--avcodec-hw=" + if (!hardwareDecoding || AppDirs.isWindows) "none" else "any")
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
        // Reserve against network drops: HLS reads up to [readAheadMs] ahead (live: [liveDelayMs] behind the edge);
        // plain HTTP files (MP4/MKV/AVI) go through VLC's prefetch filter with a [readAheadMb] memory buffer.
        vlc.libvlc_media_add_option(m, ":adaptive-maxbuffer=$readAheadMs")
        vlc.libvlc_media_add_option(m, ":adaptive-livedelay=$liveDelayMs")
        val path = url.substringBefore('?').lowercase()
        if (!isLive && url.startsWith("http", ignoreCase = true) && !path.endsWith(".m3u8") && !path.endsWith(".mpd")) {
            vlc.libvlc_media_add_option(m, ":stream-filter=prefetch")
            vlc.libvlc_media_add_option(m, ":prefetch-buffer-size=${readAheadMb.coerceIn(16, 48) * 1024}")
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
