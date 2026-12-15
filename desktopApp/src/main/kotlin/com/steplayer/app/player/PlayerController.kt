package com.steplayer.app.player

import androidx.compose.runtime.Immutable
import com.steplayer.app.R
import com.steplayer.app.StePlayerApp
import com.steplayer.app.player.vlc.VlcEvent
import com.steplayer.app.player.vlc.VlcPlayer
import com.steplayer.app.player.vlc.VlcTrack
import com.steplayer.app.ui.live.nowNextLive
import com.steplayer.app.ui.onboarding.errorMessage
import com.steplayer.shared.model.Channel
import com.steplayer.shared.model.ChannelWithEpg
import com.steplayer.shared.model.ContentType
import com.steplayer.shared.model.EpgProgram
import com.steplayer.shared.model.Episode
import com.steplayer.shared.model.Movie
import com.steplayer.shared.model.PlayableStream
import com.steplayer.shared.model.Series
import com.steplayer.shared.model.SourceType
import com.steplayer.shared.net.NetworkStatus
import com.steplayer.shared.playback.AcquireResult
import com.steplayer.shared.playback.BufferProfile
import com.steplayer.shared.playback.ConnectionLease
import com.steplayer.shared.playback.PlaybackError
import com.steplayer.shared.playback.PlaybackErrorKind
import com.steplayer.shared.playback.PlaybackErrors
import com.steplayer.shared.playback.RetryPolicy
import com.steplayer.shared.playback.SessionState
import com.steplayer.shared.playback.StallWatchdog
import com.steplayer.shared.playback.StopReason
import com.steplayer.shared.playback.TrackInfo
import com.steplayer.shared.playback.VideoFreezeWatchdog
import com.steplayer.shared.playback.WatchSessionTimer
import com.steplayer.shared.settings.PlayerPreferences
import com.steplayer.shared.settings.PlayerSettings
import com.steplayer.shared.settings.SubtitleStyle
import com.steplayer.shared.zap.ChannelZapper
import com.steplayer.shared.playback.Tracks as TrackPicker
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.flowOn
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.Locale
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.TimeUnit

/** Media3's track type numbers, kept so the player screen ported from Android reads the same. */
object C {
    const val TRACK_TYPE_AUDIO = 1
    const val TRACK_TYPE_TEXT = 3
}

/** Playback position, polled twice a second while visible (kept apart from [PlayerUiState]). */
@Immutable
data class PlaybackPosition(val positionMs: Long = 0, val bufferedMs: Long = 0)

/** A track in the pickers: [trackIndex] is libVLC's track id. */
@Immutable
data class TrackOption(val groupIndex: Int, val trackIndex: Int, val label: String, val selected: Boolean)

/** Live diagnostics for the stats overlay. */
@Immutable
data class PlayerStats(
    val resolution: String = "—",
    val fps: String = "—",
    val videoCodec: String = "—",
    val audioCodec: String = "—",
    val bitrateKbps: Long? = null,
    val bufferSec: Float = 0f,
    val droppedFrames: Int = 0,
    val stalls: Int = 0,
    val networkKbps: Long? = null,
    val bufferProfile: String = "",
    val decoder: String = "",
)

@Immutable
data class PlayerUiState(
    val title: String = "",
    val subtitle: String? = null,
    val artwork: String? = null,
    val isLive: Boolean = false,
    val isPlaying: Boolean = false,
    val buffering: Boolean = true,
    val notice: String? = null,
    val durationMs: Long = 0,
    val error: PlaybackError? = null,
    val retryIn: Int? = null,
    val retryError: PlaybackError? = null,
    val busy: AcquireResult.Denied? = null,
    val now: EpgProgram? = null,
    val next: EpgProgram? = null,
    val channels: List<ChannelWithEpg> = emptyList(),
    val channelIndex: Int = -1,
    val audioTracks: List<TrackOption> = emptyList(),
    val textTracks: List<TrackOption> = emptyList(),
    val textEnabled: Boolean = true,
    val aspectMode: Int = 0,
    val speed: Float = 1f,
    val nextEpisode: Episode? = null,
    val nextCountdown: Int? = null,
    val episodeNav: EpisodeNav? = null,
    /** The series in order, for the player's «Episodi» list (empty until loaded), and the one playing. */
    val episodes: List<Episode> = emptyList(),
    val currentEpisodeId: String? = null,
    val controlsVisible: Boolean = false,
    val drawerOpen: Boolean = false,
    val zapBanner: Boolean = false,
    val pendingNumber: String = "",
    val hasLastChannel: Boolean = false,
    val session: SessionState? = null,
    val stoppedReason: StopReason? = null,
    val sleepEndsAt: Long? = null,
    val statsVisible: Boolean = false,
    val stats: PlayerStats = PlayerStats(),
    val audioDelayMs: Long = 0,
    val subtitleDelayMs: Long = 0,
    val subtitleStyle: SubtitleStyle = SubtitleStyle(),
    val localPath: String? = null,
    /** 0..150 % (libVLC amplifies above 100). */
    val volume: Int = 100,
    val muted: Boolean = false,
    /** Display aspect ratio of the picture (0 = unknown yet) and its visible size in the frame buffer. */
    val videoAspect: Float = 0f,
    val videoWidth: Int = 0,
    val videoHeight: Int = 0,
) {
    val canSeek get() = !isLive && durationMs > 0
    val blocking get() = error != null || retryIn != null || busy != null
}

@Immutable
data class EpisodeNav(val hasPrevious: Boolean, val hasNext: Boolean)

/**
 * Owns the libVLC player (androidApp PlayerController with libVLC instead of ExoPlayer; no Cast, no PiP).
 *
 * Connection hygiene (many streaming accounts allow ONE connection): every start, zap and retry goes
 * stop → release lease → acquire lease → open. Any error stops the player and releases the lease BEFORE a retry
 * is scheduled, and there is never more than one pending retry. libVLC calls that can block (stop, open) run in
 * order on one "vlc" thread, never on the UI thread.
 */
class PlayerController(
    private val app: StePlayerApp,
    private val scope: CoroutineScope,
    /** Another player took over our connection: the host should close. */
    private val onRevokedExternally: () -> Unit,
) {
    private val core = app.core
    private val _ui = MutableStateFlow(PlayerUiState(aspectMode = app.prefs.aspectMode, volume = app.prefs.volume))
    val ui = _ui.asStateFlow()

    private val _position = MutableStateFlow(PlaybackPosition())
    val position = _position.asStateFlow()

    private val _interaction = MutableStateFlow(0L)
    /** Bumped on every user interaction; the UI restarts its auto-hide timer from it. */
    val interaction = _interaction.asStateFlow()

    private val vlcExecutor = Executors.newSingleThreadExecutor { r -> Thread(r, "vlc-control").apply { isDaemon = true } }
    private val vlcThread = vlcExecutor.asCoroutineDispatcher()
    /**
     * Concurrent teardown pool for broken/stalled libVLC instances: a `stop()` hung on a dead TCP socket must never
     * jam [vlcExecutor] and force an app restart.
     */
    private val vlcTeardownExecutor = Executors.newCachedThreadPool { r -> Thread(r, "vlc-teardown").apply { isDaemon = true } }
    @Volatile private var pendingTeardown: CompletableFuture<Void>? = null

    /** The libVLC player; created on the vlc thread at the first start, rebuilt when its options change. */
    @Volatile var player: VlcPlayer? = null
        private set
    private val _playerFlow = MutableStateFlow<VlcPlayer?>(null)
    /** The current libVLC player (the video surface binds to its frames). */
    val playerFlow: StateFlow<VlcPlayer?> = _playerFlow.asStateFlow()
    private var playerStyle: SubtitleStyle? = null
    private var playerHw: Boolean? = null

    private var settings = PlayerSettings()
    private var currentProfile: BufferProfile = app.bufferAdvisor(settings.bufferMode).profile()
    private var sessionTimer = WatchSessionTimer(settings.stillWatchingAfterHours)
    private var contentKey: String? = null
    private var manualAudio = false
    private var manualText = false
    private var autoTracksApplied = false
    private var stallCount = 0
    private var hadBeenReady = false
    private var bufferingSince = 0L
    private var stallReported = false

    private var request: PlayRequest? = null
    private var stream: PlayableStream? = null
    private var lease: ConnectionLease? = null
    private var leaseToken: Any? = null
    private var released = false
    private var resumePositionMs = 0L
    @Volatile private var lastKnownPositionMs = 0L
    @Volatile private var lastKnownDurationMs = 0L
    /** A stream is loaded in libVLC (between open and stop): events and the watchdog only count then. */
    private var active = false
    private var userPaused = false
    private var ended = false

    private var retryPolicy: RetryPolicy = core.playback.retryPolicy(false)
    private var watchdog: StallWatchdog = core.playback.stallWatchdog(false)
    private var videoFreezeWatchdog: VideoFreezeWatchdog = core.playback.videoFreezeWatchdog(false)
    private var healthySince = 0L

    private var openJob: Job? = null
    private var retryJob: Job? = null
    /** Asking the server why the stream failed (before a retry is scheduled). */
    private var diagnoseJob: Job? = null
    private var startJob: Job? = null
    private var startGeneration = 0
    private var zapJob: Job? = null
    private var epgJob: Job? = null
    private var countdownJob: Job? = null
    private var bannerJob: Job? = null
    private var tracksJob: Job? = null
    private var pendingZapIndex: Int? = null
    private var numberJob: Job? = null
    private var zapper: ChannelZapper? = null

    private var channel: Channel? = null
    private var movie: Movie? = null
    private var episode: Episode? = null
    private var series: Series? = null
    private var allEpisodes: List<Episode> = emptyList()

    // ------------------------------------------------------------------ libVLC plumbing

    private fun onVlcEvent(e: VlcEvent) {
        scope.launch { handleEvent(e) }
    }

    /** Runs [block] on the vlc thread with the current player (if any), in order with every other call. */
    private fun vlc(block: (VlcPlayer) -> Unit) {
        if (released) return
        vlcExecutor.execute { player?.let { p -> runCatching { block(p) } } }
    }

    /** (Re)creates the player when hardware decoding or the subtitle style changed (between streams only). */
    private suspend fun ensurePlayer(): VlcPlayer? = withContext(vlcThread) {
        val hw = !app.prefs.softwareDecoder.value
        val style = settings.subtitleStyle
        val current = player
        if (current != null && playerHw == hw && playerStyle == style) return@withContext current
        current?.let { old -> player = null; runCatching { old.close() } }
        val created = runCatching { VlcPlayer(hw, style, ::onVlcEvent) }.getOrElse { null }
        player = created
        playerHw = hw
        playerStyle = style
        created?.let { p -> p.setVolume(_ui.value.volume); p.setMute(_ui.value.muted) }
        _playerFlow.value = created
        created
    }

    private fun handleEvent(e: VlcEvent) {
        if (released || !active) return
        when (e) {
            VlcEvent.Playing -> {
                hadBeenReady = true
                bufferingSince = 0
                stallReported = false
                ended = false
                _ui.update { it.copy(isPlaying = true, buffering = false, error = null, retryIn = null) }
                refreshGeometry()
            }
            is VlcEvent.Buffering -> {
                val b = e.percent < 100f
                if (b != _ui.value.buffering) _ui.update { it.copy(buffering = b) }
                if (b && hadBeenReady && bufferingSince == 0L) bufferingSince = System.currentTimeMillis()
                if (!b) { bufferingSince = 0; stallReported = false }
            }
            VlcEvent.Paused -> _ui.update { it.copy(isPlaying = false) }
            VlcEvent.Stopped -> _ui.update { it.copy(isPlaying = false) }
            is VlcEvent.Length -> if (e.ms > 0 && e.ms != _ui.value.durationMs) _ui.update { it.copy(durationMs = e.ms) }
            VlcEvent.TracksChanged -> scheduleTracksUpdate()
            VlcEvent.VideoOutput -> refreshGeometry()
            VlcEvent.Ended -> {
                _ui.update { it.copy(isPlaying = false, buffering = false) }
                val s = stream ?: return
                if (s.isLive) {
                    // A live stream never ends: the server closed it. Rebuild libVLC and reconnect via retry policy.
                    stopLocal(forceRebuild = true)
                    handleFailure(PlaybackErrors.stalled())
                } else {
                    ended = true
                    onEnded()
                }
            }
            VlcEvent.Error -> {
                val s = stream ?: return
                val position = if (s.isLive) 0L else lastKnownPositionMs.coerceAtLeast(resumePositionMs)
                val wasPlaying = hadBeenReady
                // Rule: close the connection and detach the failed libVLC instance immediately, before deciding anything.
                stopLocal(forceRebuild = true)
                resumePositionMs = position
                // Asking the server what happened takes seconds. If the user moves on meanwhile (zap, another
                // episode, retry), the answer is about a stream that is gone: it must not stop or restart the new one.
                val generation = startGeneration
                diagnoseJob?.cancel()
                diagnoseJob = scope.launch {
                    val err = mapError(s, wasPlaying)
                    if (generation == startGeneration && stream === s) handleFailure(err)
                }
            }
            VlcEvent.Opening -> Unit
        }
    }

    private fun refreshGeometry() {
        scope.launch {
            val g = withContext(vlcThread) { player?.videoGeometry() } ?: return@launch
            val (size, aspect) = g
            if (size.first != _ui.value.videoWidth || size.second != _ui.value.videoHeight || aspect != _ui.value.videoAspect) {
                _ui.update { it.copy(videoWidth = size.first, videoHeight = size.second, videoAspect = aspect) }
            }
        }
    }

    // ------------------------------------------------------------------ open

    fun open(req: PlayRequest) {
        saveProgressNow()
        cancelPending()
        stopLocal()
        releaseLease()
        request = req
        stream = null
        manualAudio = false
        manualText = false
        contentKey = null
        retryPolicy = core.playback.retryPolicy(req.kind == PlayKind.LIVE)
        _position.value = PlaybackPosition()
        lastKnownPositionMs = 0L
        lastKnownDurationMs = 0L
        _ui.update {
            it.copy(
                error = null, retryIn = null, busy = null, nextEpisode = null, nextCountdown = null, episodeNav = null, episodes = emptyList(), currentEpisodeId = null,
                isLive = req.kind == PlayKind.LIVE, buffering = true, durationMs = 0,
            )
        }
        openJob = scope.launch {
            try {
                when (req.kind) {
                    PlayKind.LIVE -> openLive(req)
                    PlayKind.MOVIE -> openMovie(req)
                    PlayKind.EPISODE -> openEpisode(req)
                    PlayKind.CATCHUP -> openCatchup(req)
                }
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Throwable) {
                showFinalError(PlaybackError(PlaybackErrorKind.UNKNOWN, app.getString(R.string.player_error), errorMessage(app, e), true))
            }
        }
    }

    private suspend fun openLive(req: PlayRequest) {
        val ch = core.catalog.channel(req.sourceId, req.itemId) ?: error(app.getString(R.string.empty_channels))
        val categoryId = req.categoryId ?: ch.categoryId
        if (_ui.value.channels.none { it.channel.id == ch.id }) loadChannelList(req.sourceId, categoryId, ch)
        playChannel(ch)
    }

    private fun loadChannelList(sourceId: Long, categoryId: String?, current: Channel) {
        epgJob?.cancel()
        epgJob = scope.launch {
            val list = if (categoryId != null) core.catalog.channels(sourceId, categoryId).first() else listOf(current)
            val channels = list.ifEmpty { listOf(current) }
            zapper?.updateList(channels) ?: run { zapper = ChannelZapper(channels, channel ?: current) }
            core.nowNextLive(sourceId, channels).flowOn(Dispatchers.Default).collect { withEpg ->
                _ui.update { s ->
                    val shownId = pendingZapIndex?.let { s.channels.getOrNull(it)?.channel?.id } ?: channel?.id
                    val idx = withEpg.indexOfFirst { it.channel.id == shownId }
                    val cur = withEpg.getOrNull(idx)
                    s.copy(channels = withEpg, channelIndex = idx, now = cur?.now ?: s.now, next = cur?.next ?: s.next)
                }
            }
        }
    }

    private fun showChannelInfo(ch: Channel) {
        val idx = _ui.value.channels.indexOfFirst { it.channel.id == ch.id }
        val epg = _ui.value.channels.getOrNull(idx)
        _ui.update { it.copy(title = ch.name, subtitle = null, artwork = ch.logo, isLive = true, channelIndex = idx, now = epg?.now, next = epg?.next) }
    }

    private suspend fun playChannel(ch: Channel) {
        channel = ch; movie = null; episode = null
        zapper?.select(ch)
        _ui.update { it.copy(hasLastChannel = zapper?.lastChannel != null) }
        showChannelInfo(ch)
        retryPolicy = core.playback.retryPolicy(true)
        val s = withContext(Dispatchers.Default) { core.streams.live(ch) }
        startStream(s, 0)
        core.library.saveProgress(ch.sourceId, ContentType.LIVE, ch.id, null, ch.name, null, ch.logo, 0, 0)
    }

    private suspend fun openMovie(req: PlayRequest) {
        val m = core.catalog.movie(req.sourceId, req.itemId)
            ?: Movie(req.sourceId, req.itemId, req.title ?: "", null, null, null, null, req.extension, null)
        movie = m; channel = null; episode = null
        _ui.update { it.copy(title = m.name, subtitle = m.year?.toString(), artwork = m.poster, isLive = false) }
        startStream(withContext(Dispatchers.Default) { core.streams.movie(m) }, startPosition(req, ContentType.MOVIE, m.id))
    }

    private suspend fun openEpisode(req: PlayRequest) {
        val seriesId = req.seriesId.orEmpty()
        val ser = core.catalog.seriesById(req.sourceId, seriesId)
        val ep = core.catalog.episode(req.sourceId, req.itemId)
            ?: Episode(req.sourceId, seriesId, req.itemId, 0, 0, req.subtitle ?: req.title ?: "", null, null, null, req.extension)
        series = ser; episode = ep; movie = null; channel = null
        if (allEpisodes.firstOrNull()?.seriesId != ep.seriesId) allEpisodes = emptyList()
        _ui.update { it.copy(title = ser?.name ?: req.title ?: ep.title, subtitle = episodeLabel(ep), artwork = ep.image ?: ser?.cover, isLive = false, episodeNav = episodeNav(), episodes = allEpisodes, currentEpisodeId = ep.id) }
        // Before the stream, not after: «Episodi» and «Prossimo episodio» are ready while the video is still opening.
        if (ser != null) scope.launch {
            val all = runCatching { core.catalog.seriesDetail(ser).episodes }.getOrDefault(emptyList())
            if (episode?.id == ep.id) {
                allEpisodes = all
                _ui.update { it.copy(episodeNav = episodeNav(), episodes = allEpisodes) }
            }
        }
        startStream(withContext(Dispatchers.Default) { core.streams.episode(ep) }, startPosition(req, ContentType.EPISODE, ep.id))
    }

    private suspend fun openCatchup(req: PlayRequest) {
        val ch = core.catalog.channel(req.sourceId, req.itemId) ?: error(app.getString(R.string.empty_channels))
        channel = null; movie = null; episode = null
        val program = EpgProgram(ch.epgId.orEmpty(), req.catchupStart, req.catchupEnd, req.title ?: ch.name, null)
        _ui.update { it.copy(title = req.title ?: ch.name, subtitle = "${app.getString(R.string.catchup)} · ${ch.name}", artwork = ch.logo, isLive = false) }
        startStream(withContext(Dispatchers.Default) { core.streams.catchup(ch, program) }, 0)
    }

    private suspend fun startPosition(req: PlayRequest, type: ContentType, id: String): Long {
        if (req.startMs >= 0) return req.startMs
        val p = core.library.progress(req.sourceId, type, id) ?: return 0
        return if (p.positionMs > 30_000 && p.fraction < 0.95f) p.positionMs else 0
    }

    private fun episodeLabel(ep: Episode) =
        if (ep.season > 0) "S${ep.season} E${ep.number} · ${ep.title}" else ep.title

    // ------------------------------------------------------------------ connection-safe start

    private fun PlayableStream.isLocal() = url.startsWith("file://")

    /** The ONLY place a stream is opened. Order: stop → release → acquire → open. */
    private suspend fun startStream(s: PlayableStream, startMs: Long) {
        if (released) return
        val self = currentCoroutineContext()[Job]
        if (retryJob !== self) retryJob?.cancel()
        if (diagnoseJob !== self) diagnoseJob?.cancel()
        if (startJob !== self) startJob?.cancel()
        stopLocal()
        releaseLease()
        val generation = startGeneration
        // Wait briefly for any torn-down libVLC instance to finish closing its socket before asking for a new lease.
        awaitPendingTeardown()
        if (generation != startGeneration || released) return
        stream = s
        resumePositionMs = startMs
        val localPath = if (s.isLocal()) s.url.removePrefix("file://") else null
        _ui.update { it.copy(buffering = true, error = null, retryIn = null, busy = null, localPath = localPath) }

        if (!s.isLocal()) {
            if (!acquireLease(_ui.value.title)) return
        }
        watchdog = core.playback.stallWatchdog(s.isLive)
        videoFreezeWatchdog = core.playback.videoFreezeWatchdog(s.isLive)
        healthySince = 0
        hadBeenReady = false
        stallReported = false
        autoTracksApplied = false
        ended = false
        userPaused = false
        currentProfile = app.bufferAdvisor(settings.bufferMode).profile()
        loadDelays()
        val p = ensurePlayer()
        if (generation != startGeneration || released) return
        if (p == null) {
            releaseLease()
            showFinalError(PlaybackError(PlaybackErrorKind.UNKNOWN, app.getString(R.string.player_error), "Componente video (libVLC) non disponibile.", false))
            return
        }
        prepareLocal(s, startMs)
    }

    private fun launchStart(s: PlayableStream, startMs: Long) {
        startJob?.cancel()
        startJob = scope.launch { startStream(s, startMs) }
    }

    /** @return true if granted. On denial the UI shows the "Connessione occupata" dialog. */
    private suspend fun acquireLease(label: String): Boolean {
        val req = request ?: return false
        val token = Any()
        leaseToken = token
        return when (val r = core.playback.connections.acquirePlayback(req.sourceId, label) { onLeaseRevoked(token) }) {
            is AcquireResult.Granted -> {
                if (released || leaseToken !== token) { r.lease.release(); false }
                else { lease = r.lease; true }
            }
            is AcquireResult.Denied -> {
                _ui.update { it.copy(busy = r, buffering = false) }
                false
            }
        }
    }

    /** Another player in the app took the connection: stop now. */
    private fun onLeaseRevoked(token: Any) {
        scope.launch {
            if (leaseToken === token) {
                cancelPending()
                stopLocal()
                lease = null
                leaseToken = null
                _ui.update { it.copy(buffering = false) }
                onRevokedExternally()
            }
        }
    }

    /**
     * Gives the connection back. On the vlc thread, behind the stop that closes the stream ([stopLocal] comes first):
     * the others (a waiting download) see the slot free only once libVLC has really closed its socket. The task holds
     * this lease only, so it can never release a newer one.
     */
    private fun releaseLease() {
        val l = lease
        lease = null
        leaseToken = null
        if (l == null) return
        try {
            vlcExecutor.execute { l.release() }
        } catch (e: RejectedExecutionException) {
            l.release() // the vlc thread is gone (after release()): nothing is open any more
        }
    }

    private suspend fun awaitPendingTeardown(timeoutMs: Long = TEARDOWN_WAIT_MS) {
        val done = pendingTeardown ?: return
        withContext(Dispatchers.IO) { runCatching { done.get(timeoutMs, TimeUnit.MILLISECONDS) } }
        if (pendingTeardown === done && done.isDone) pendingTeardown = null
    }

    private fun stopLocal(forceRebuild: Boolean = false) {
        if (released) return
        startGeneration++
        stopScrubbing()
        val wasActive = active
        active = false
        if (forceRebuild) {
            // Detach the stuck/errored libVLC instance and close it on a separate daemon pool so a hung socket
            // never blocks vlcExecutor (and a fresh VlcPlayer instance is created cleanly on the next start).
            val old = player
            player = null
            _playerFlow.value = null
            val oldLease = lease
            lease = null
            leaseToken = null
            if (old != null) {
                val done = CompletableFuture.runAsync({ runCatching { old.close() } }, vlcTeardownExecutor)
                pendingTeardown = done
                if (oldLease != null) {
                    app.appScope.launch(Dispatchers.IO) {
                        runCatching { done.get(TEARDOWN_WAIT_MS, TimeUnit.MILLISECONDS) }
                        oldLease.release()
                    }
                }
            } else {
                oldLease?.release()
            }
        } else if (wasActive) {
            vlc { it.stop() }
        }
        _ui.update { it.copy(isPlaying = false) }
    }

    private fun cancelPending() {
        openJob?.cancel()
        retryJob?.cancel()
        diagnoseJob?.cancel()
        startJob?.cancel()
        zapJob?.cancel()
        countdownJob?.cancel()
        numberJob?.cancel()
        retryJob = null
        startJob = null
        pendingZapIndex = null
    }

    /** "Sospendi i download e guarda": pause downloads, give them a moment to let go, retry. */
    fun pauseDownloadsAndRetry() {
        val s = stream ?: return
        _ui.update { it.copy(busy = null, buffering = true) }
        startJob?.cancel()
        startJob = scope.launch {
            runCatching { withContext(Dispatchers.Default) { core.downloads.pauseAll() } }
            repeat(8) {
                delay(500)
                startStream(s, resumePositionMs)
                if (_ui.value.busy == null) return@launch
            }
        }
    }

    private fun prepareLocal(s: PlayableStream, startMs: Long) {
        active = true
        val ua = s.headers["User-Agent"] ?: app.userAgent
        val referrer = s.headers.entries.firstOrNull { it.key.equals("Referer", true) }?.value
        // libVLC's network buffer: the profile's start buffer, larger for live (jitter of IPTV servers).
        val caching = if (s.isLive) currentProfile.bufferForPlaybackAfterRebufferMs.coerceIn(1_500, 8_000)
        else currentProfile.bufferForPlaybackAfterRebufferMs.coerceIn(1_000, 6_000)
        val profile = currentProfile
        val url = if (s.isLocal()) s.url.removePrefix("file://") else s.url
        val speed = if (s.isLive) 1f else _ui.value.speed
        val audioDelay = _ui.value.audioDelayMs
        val subDelay = _ui.value.subtitleDelayMs
        vlc { p ->
            p.open(url, ua, referrer, caching, startMs.coerceAtLeast(0), s.isLive, profile.maxBufferMs, profile.liveTargetOffsetMs, profile.readAheadMb)
            if (speed != 1f) p.setRate(speed)
            p.setAudioDelay(audioDelay)
            p.setSubtitleDelay(subDelay)
        }
    }

    private suspend fun loadDelays() {
        val key = currentContentKey() ?: return
        if (key == contentKey) return
        contentKey = key
        val a = core.playerPreferences.audioDelayMs(key)
        val t = core.playerPreferences.subtitleDelayMs(key)
        _ui.update { it.copy(audioDelayMs = a, subtitleDelayMs = t) }
    }

    private fun currentContentKey(): String? {
        val req = request ?: return null
        return when {
            channel != null -> PlayerPreferences.contentKey(req.sourceId, "LIVE", channel!!.id)
            movie != null -> PlayerPreferences.contentKey(req.sourceId, "MOVIE", movie!!.id)
            episode != null -> PlayerPreferences.contentKey(req.sourceId, "EPISODE", episode!!.id)
            else -> null
        }
    }

    fun setAudioDelay(ms: Long) {
        val v = ms.coerceIn(-3_000, 3_000)
        vlc { it.setAudioDelay(v) }
        _ui.update { it.copy(audioDelayMs = v) }
        val key = contentKey ?: return
        app.appScope.launch { core.playerPreferences.setAudioDelayMs(key, v) }
        userInteraction()
    }

    /** Subtitle style changed from the player: saved as the default; libVLC draws it from the next (re)start. */
    fun updateSubtitleStyle(change: (SubtitleStyle) -> SubtitleStyle) {
        app.appScope.launch { core.playerPreferences.update { it.copy(subtitleStyle = change(it.subtitleStyle)) } }
        userInteraction()
    }

    fun setSubtitleDelay(ms: Long) {
        val v = ms.coerceIn(-10_000, 10_000)
        vlc { it.setSubtitleDelay(v) }
        _ui.update { it.copy(subtitleDelayMs = v) }
        val key = contentKey ?: return
        app.appScope.launch { core.playerPreferences.setSubtitleDelayMs(key, v) }
        userInteraction()
    }

    // ------------------------------------------------------------------ errors and retries

    /**
     * libVLC reports only "error": ask the Xtream account API (never the stream URL itself — an extra HTTP probe
     * to the stream URL collides with 1-connection limits and misclassifies transient glitches as "unsupported").
     */
    private suspend fun mapError(s: PlayableStream, hadPlayed: Boolean): PlaybackError {
        val sourceId = request?.sourceId ?: return PlaybackErrors.unknown()
        if (s.isLocal()) return PlaybackErrors.unsupported(s.container)
        // Let the detached libVLC instance finish closing before asking the provider about active connections.
        awaitPendingTeardown(2_000)
        val xtream = core.sources.byId(sourceId)?.type == SourceType.XTREAM
        if (xtream) {
            core.playback.diagnose(sourceId)?.let { return it }
        }
        val net = withContext(Dispatchers.IO) { app.platform.networkStatus() }
        if (net == NetworkStatus.OFFLINE || net == NetworkStatus.CONNECTED_NO_INTERNET) {
            return PlaybackErrors.network()
        }
        return if (hadPlayed) PlaybackErrors.stalled() else PlaybackErrors.unknown()
    }

    /** Schedules at most one retry with a visible countdown, or shows the final error. */
    private fun handleFailure(err: PlaybackError) {
        retryJob?.cancel()
        val wait = retryPolicy.nextDelayMs(err)
        val s = stream
        if (wait == null || s == null) { showFinalError(err); return }
        retryJob = scope.launch {
            var left = ((wait + 999) / 1000).toInt()
            while (left > 0) {
                _ui.update { it.copy(retryIn = left, retryError = err, buffering = false) }
                delay(1_000)
                left--
            }
            _ui.update { it.copy(retryIn = null) }
            startStream(s, resumePositionMs)
        }
    }

    private fun showFinalError(err: PlaybackError) {
        retryJob?.cancel()
        stopLocal()
        releaseLease()
        _ui.update { it.copy(error = err, retryIn = null, buffering = false) }
    }

    fun cancelRetry() {
        val err = _ui.value.retryError ?: PlaybackErrors.unknown()
        showFinalError(err)
    }

    /** "Riprova" (user action): fresh retry budget. */
    fun retry() {
        val req = request ?: return
        val s = stream
        retryPolicy.reset()
        _ui.update { it.copy(error = null) }
        if (s == null) open(req) else launchStart(s, resumePositionMs)
    }

    private fun onEnded() {
        saveProgressNow()
        releaseLease()
        val next = nextEpisode() ?: return
        _ui.update { it.copy(nextEpisode = next) }
        countdownJob?.cancel()
        countdownJob = scope.launch {
            for (i in 8 downTo 1) {
                _ui.update { it.copy(nextCountdown = i) }
                delay(1_000)
            }
            playNextEpisode()
        }
    }

    private fun nextEpisode(): Episode? = neighbourEpisode(+1)
    private fun previousEpisode(): Episode? = neighbourEpisode(-1)

    private fun neighbourEpisode(delta: Int): Episode? {
        val ep = episode ?: return null
        val idx = allEpisodes.indexOfFirst { it.id == ep.id }
        return if (idx >= 0) allEpisodes.getOrNull(idx + delta) else null
    }

    private fun episodeNav(): EpisodeNav? =
        if (episode == null) null else EpisodeNav(hasPrevious = previousEpisode() != null, hasNext = nextEpisode() != null)

    fun playPreviousEpisode() {
        countdownJob?.cancel()
        val prev = previousEpisode() ?: return
        val req = request ?: return
        open(req.copy(itemId = prev.id, startMs = 0, title = null, subtitle = null, extension = null))
    }

    fun playNextEpisode() {
        countdownJob?.cancel()
        val next = _ui.value.nextEpisode ?: nextEpisode() ?: return
        val req = request ?: return
        open(req.copy(itemId = next.id, startMs = 0, title = null, subtitle = null, extension = null))
    }

    /** «Episodi» list of the player: any episode of the series, resumed where it was left. */
    fun playEpisode(id: String) {
        if (id == episode?.id) return
        val target = allEpisodes.firstOrNull { it.id == id } ?: return
        countdownJob?.cancel()
        val req = request ?: return
        open(req.copy(itemId = target.id, startMs = -1, title = null, subtitle = null, extension = null))
    }

    fun cancelNextEpisode() {
        countdownJob?.cancel()
        _ui.update { it.copy(nextEpisode = null, nextCountdown = null) }
    }

    // ------------------------------------------------------------------ controls

    fun togglePlay() {
        val s = stream
        if (s != null && (ended || (!active && _ui.value.error == null && _ui.value.retryIn == null && _ui.value.busy == null))) {
            launchStart(s, 0)
            showControls()
            return
        }
        if (_ui.value.isPlaying) { userPaused = true; vlc { it.pause() }; _ui.update { it.copy(isPlaying = false) } }
        else { userPaused = false; vlc { it.play() } }
        showControls()
    }

    fun seekBy(deltaMs: Long) {
        if (!_ui.value.canSeek) return
        val cur = _position.value.positionMs
        seekTo(cur + deltaMs)
    }

    fun seekTo(ms: Long) {
        if (!_ui.value.canSeek) return
        val target = ms.coerceIn(0, _ui.value.durationMs)
        if (ended) {
            stream?.let { launchStart(it, target) }
        } else {
            vlc { it.seek(target) }
        }
        _position.update { it.copy(positionMs = target) }
    }

    // ------------------------------------------------------------------ scrubbing (preview while dragging)

    private var scrubJob: Job? = null
    @Volatile private var scrubTarget: Long? = null

    /** The seek bar is being dragged: throttled seeks (one in flight at a time) so the picture follows the mouse. */
    fun scrub(ms: Long) {
        if (released || !active || !_ui.value.canSeek) return
        scrubTarget = ms.coerceIn(0, _ui.value.durationMs)
        if (scrubJob?.isActive == true) return
        scrubJob = scope.launch {
            while (true) {
                val target = scrubTarget ?: break
                scrubTarget = null
                vlc { it.seek(target) }
                delay(SCRUB_MIN_INTERVAL_MS)
            }
        }
    }

    private val _keyScrub = MutableStateFlow<Long?>(null)
    val keyScrub: StateFlow<Long?> = _keyScrub.asStateFlow()

    var seekBarFocused = false

    fun keyScrub(ms: Long) {
        if (!_ui.value.canSeek) return
        _keyScrub.value = ms.coerceIn(0, _ui.value.durationMs)
        showControls()
    }

    /** Mouse released: exact seek to [ms] (null = stay where the preview is). */
    fun endScrub(ms: Long?) {
        _keyScrub.value = null
        stopScrubbing()
        if (ms != null) seekTo(ms)
    }

    private fun stopScrubbing() {
        scrubJob?.cancel()
        scrubJob = null
        scrubTarget = null
    }

    /** +1 = next channel in the current category, -1 = previous (wraps). */
    fun zap(delta: Int) {
        userInteraction()
        val z = zapper ?: return
        if (!_ui.value.isLive) return
        scheduleZap(if (delta > 0) z.next() else z.previous())
    }

    fun lastChannel() {
        val target = zapper?.back() ?: return
        scheduleZap(target)
    }

    /** The overlay updates instantly; the old stream closes right away and the new one opens after 500 ms without presses. */
    private fun scheduleZap(target: Channel) {
        showChannelInfo(target)
        pendingZapIndex = _ui.value.channels.indexOfFirst { it.channel.id == target.id }.takeIf { it >= 0 }
        _ui.update { it.copy(hasLastChannel = zapper?.lastChannel != null) }
        flashBanner()
        openJob?.cancel()
        retryJob?.cancel()
        diagnoseJob?.cancel()
        stopLocal()
        releaseLease()
        zapJob?.cancel()
        zapJob = scope.launch {
            delay(500)
            pendingZapIndex = null
            request = request?.copy(itemId = target.id, kind = PlayKind.LIVE)
            runCatching { playChannel(target) }.onFailure { e ->
                if (e is kotlinx.coroutines.CancellationException) throw e
                showFinalError(PlaybackError(PlaybackErrorKind.UNKNOWN, app.getString(R.string.player_error), errorMessage(app, e), true))
            }
        }
    }

    /** Number keys: "2", "0", "1" → channel 201 after 1.8 s (or at 4 digits). */
    fun typeDigit(digit: Int) {
        val z = zapper ?: return
        if (!_ui.value.isLive) return
        val complete = z.typeDigit(digit, System.currentTimeMillis())
        _ui.update { it.copy(pendingNumber = z.pendingNumber) }
        numberJob?.cancel()
        numberJob = scope.launch {
            if (!complete) delay(1_850)
            commitNumber(force = complete)
        }
    }

    private suspend fun commitNumber(force: Boolean) {
        val z = zapper ?: return
        val n = z.commitIfDue(System.currentTimeMillis(), force)
        _ui.update { it.copy(pendingNumber = "") }
        if (n == null) return
        val req = request ?: return
        val target = z.channelForNumber(n) ?: core.catalog.channelByNumber(req.sourceId, n) ?: return
        if (_ui.value.channels.none { it.channel.id == target.id }) loadChannelList(req.sourceId, target.categoryId, target)
        scheduleZap(target)
    }

    fun playChannelFromList(ch: Channel) {
        cancelPending()
        zapper?.select(ch)
        request = request?.copy(itemId = ch.id, kind = PlayKind.LIVE)
        _ui.update { it.copy(drawerOpen = false, error = null) }
        openJob = scope.launch {
            runCatching { playChannel(ch) }.onFailure { e ->
                if (e is kotlinx.coroutines.CancellationException) throw e
                showFinalError(PlaybackError(PlaybackErrorKind.UNKNOWN, app.getString(R.string.player_error), errorMessage(app, e), true))
            }
        }
        flashBanner()
    }

    private fun flashBanner() {
        bannerJob?.cancel()
        _ui.update { it.copy(zapBanner = true) }
        bannerJob = scope.launch { delay(4_000); _ui.update { it.copy(zapBanner = false) } }
    }

    fun showControls() {
        userInteraction()
        _interaction.value = System.nanoTime()
        if (!_ui.value.controlsVisible) _ui.update { it.copy(controlsVisible = true) }
    }

    fun showControlsIfVisible() {
        if (_ui.value.controlsVisible) _interaction.value = System.nanoTime()
    }

    fun hideControls() = _ui.update { it.copy(controlsVisible = false) }

    fun showInfo() = flashBanner()

    fun toggleControls() {
        userInteraction()
        _ui.update { it.copy(controlsVisible = !it.controlsVisible) }
    }

    fun setDrawer(open: Boolean) = _ui.update { it.copy(drawerOpen = open, controlsVisible = if (open) false else it.controlsVisible) }

    fun setAspect(mode: Int) {
        app.prefs.aspectMode = mode
        _ui.update { it.copy(aspectMode = mode) }
    }

    fun setSpeed(speed: Float) {
        vlc { it.setRate(speed) }
        _ui.update { it.copy(speed = speed) }
    }

    fun setVolume(percent: Int) {
        val v = percent.coerceIn(0, 150)
        app.prefs.volume = v
        vlc { it.setVolume(v); if (_ui.value.muted && v > 0) it.setMute(false) }
        _ui.update { it.copy(volume = v, muted = if (v > 0) false else it.muted) }
        showControlsIfVisible()
    }

    fun changeVolume(delta: Int) {
        setVolume(_ui.value.volume + delta)
        flashVolume()
    }

    fun toggleMute() {
        val m = !_ui.value.muted
        vlc { it.setMute(m) }
        _ui.update { it.copy(muted = m) }
        flashVolume()
    }

    private val _volumeFlash = MutableStateFlow(0L)
    /** Bumped when the volume changes from the keyboard or wheel: the screen shows the level for a moment. */
    val volumeFlash = _volumeFlash.asStateFlow()
    private fun flashVolume() { _volumeFlash.value = System.nanoTime() }

    // ------------------------------------------------------------------ tracks

    private fun scheduleTracksUpdate() {
        tracksJob?.cancel()
        tracksJob = scope.launch {
            delay(250)
            val (audio, text, sel) = withContext(vlcThread) {
                val p = player ?: return@withContext Triple(emptyList<VlcTrack>(), emptyList<VlcTrack>(), -1 to -1)
                Triple(p.audioTracks(), p.subtitleTracks(), p.selectedAudio to p.selectedSubtitle)
            }
            if (!active) return@launch
            updateTracks(audio, text, sel.first, sel.second)
        }
    }

    private fun VlcTrack.info() = TrackInfo(
        id = id.toString(),
        language = language,
        label = name.takeIf { it.isNotBlank() },
        channelCount = channels,
        isForced = name.contains("forced", ignoreCase = true) || name.contains("forzat", ignoreCase = true),
    )

    private fun updateTracks(audioTracks: List<VlcTrack>, textTracks: List<VlcTrack>, selectedAudio: Int, selectedText: Int) {
        val audioInfo = audioTracks.map { it.info() }.toMutableList()
        val textInfo = textTracks.map { it.info() }.toMutableList()
        val audio = audioTracks.mapIndexed { i, t -> TrackOption(C.TRACK_TYPE_AUDIO, t.id, TrackPicker.displayName(audioInfo[i], i), t.id == selectedAudio) }.toMutableList()
        val text = textTracks.mapIndexed { i, t -> TrackOption(C.TRACK_TYPE_TEXT, t.id, TrackPicker.displayName(textInfo[i], i), t.id == selectedText) }.toMutableList()
        fun dedupe(options: MutableList<TrackOption>, infos: MutableList<TrackInfo>) {
            val selectedId = options.indexOfFirst { it.selected }.takeIf { it >= 0 }?.let { infos[it].id }
            val keep = TrackPicker.distinct(infos, selectedId).map { it.id }.toSet()
            val kept = infos.indices.filter { infos[it].id in keep }
            val o = kept.map { options[it] }; val i = kept.map { infos[it] }
            options.clear(); options += o.mapIndexed { n, opt -> opt.copy(label = TrackPicker.displayName(i[n], n)) }
            infos.clear(); infos += i
        }
        dedupe(audio, audioInfo)
        dedupe(text, textInfo)
        _ui.update { it.copy(audioTracks = audio, textTracks = text, textEnabled = selectedText >= 0) }
        if (!autoTracksApplied && (audioInfo.isNotEmpty() || textInfo.isNotEmpty())) {
            autoTracksApplied = true
            autoSelect(audio, audioInfo, text, textInfo)
        }
    }

    /** Preferred audio/subtitle languages (shared rules); manual choices win for the session. */
    private fun autoSelect(audio: List<TrackOption>, audioInfo: List<TrackInfo>, text: List<TrackOption>, textInfo: List<TrackInfo>) {
        val langs = listOf(Locale.getDefault().language, "it").distinct()
        val pickedAudio = if (manualAudio) null else TrackPicker.pickAudio(audioInfo, settings, langs)
        pickedAudio?.let { pick ->
            val opt = audio[audioInfo.indexOf(pick)]
            if (!opt.selected) applyTrack(C.TRACK_TYPE_AUDIO, opt)
        }
        if (!manualText) {
            val selectedAudio = pickedAudio ?: audio.indexOfFirst { it.selected }.takeIf { it >= 0 }?.let { audioInfo[it] }
            val sub = TrackPicker.pickSubtitle(textInfo, selectedAudio, settings, langs)
            applyTrack(C.TRACK_TYPE_TEXT, sub?.let { text[textInfo.indexOf(it)] })
        }
    }

    fun clearNotice() = _ui.update { it.copy(notice = null) }

    /** Manual choice from the picker: remembered for the rest of the session. */
    fun selectTrack(type: Int, option: TrackOption?) {
        if (type == C.TRACK_TYPE_AUDIO) manualAudio = true else manualText = true
        applyTrack(type, option)
        userInteraction()
    }

    private fun applyTrack(type: Int, option: TrackOption?) {
        val id = option?.trackIndex ?: -1
        vlc { if (type == C.TRACK_TYPE_AUDIO) it.selectAudio(id) else it.selectSubtitle(id) }
        _ui.update { s ->
            if (type == C.TRACK_TYPE_AUDIO) s.copy(audioTracks = s.audioTracks.map { it.copy(selected = it.trackIndex == id) })
            else s.copy(textTracks = s.textTracks.map { it.copy(selected = it.trackIndex == id) }, textEnabled = id >= 0)
        }
    }

    // ------------------------------------------------------------------ position, health, progress

    private suspend fun pollPosition() {
        while (scope.isActive) {
            if (!released && active && player != null) {
                val sample = runCatching {
                    withContext(vlcThread) {
                        val p = player ?: return@withContext null
                        p.timeMs to p.lengthMs
                    }
                }.getOrNull()
                if (sample != null && active && !released) {
                    val (pos, d) = sample
                    lastKnownPositionMs = pos
                    if (pos != _position.value.positionMs) _position.value = PlaybackPosition(pos, pos)
                    if (d > 0) {
                        lastKnownDurationMs = d
                        if (d != _ui.value.durationMs) _ui.update { it.copy(durationMs = d) }
                    }
                }
            }
            delay(500)
        }
    }

    /** 1 s health check: stall watchdog + retry-budget reset after 30 s of healthy playback. */
    private suspend fun healthLoop() {
        while (scope.isActive) {
            delay(1_000)
            val now = System.currentTimeMillis()
            tickSession(now)
            val s = stream ?: continue
            val p = player
            if (released || !active || p == null || (lease == null && !s.isLocal())) { healthySince = 0; continue }
            if (scrubJob?.isActive == true) { watchdog.reset(); videoFreezeWatchdog.reset(); healthySince = 0; continue }
            if (_ui.value.statsVisible) updateStats()
            if (bufferingSince > 0 && !stallReported && now - bufferingSince > 1_000 && _ui.value.buffering) {
                stallReported = true
                stallCount++
                if (app.bufferAdvisor(settings.bufferMode).onStall(now)) app.toast(app.getString(R.string.buffer_increased))
            }
            val wants = !userPaused && !ended
            val position = lastKnownPositionMs
            if (watchdog.tick(now, position, wants)) {
                resumePositionMs = if (s.isLive) 0 else position
                stopLocal(forceRebuild = true)
                watchdog.reset()
                videoFreezeWatchdog.reset()
                handleFailure(PlaybackErrors.stalled())
                continue
            }
            val hasVideo = p.frames.width > 0
            val videoActive = _ui.value.isPlaying && hasVideo && wants && !_ui.value.buffering
            if (videoFreezeWatchdog.tick(now, position, p.frames.counter.get(), videoActive)) {
                resumePositionMs = if (s.isLive) 0 else position
                stopLocal(forceRebuild = true)
                watchdog.reset()
                videoFreezeWatchdog.reset()
                handleFailure(PlaybackErrors.stalled())
                continue
            }
            if (_ui.value.isPlaying) {
                if (healthySince == 0L) healthySince = now
                else if (now - healthySince > 30_000) { retryPolicy.reset(); healthySince = now }
            } else healthySince = 0
        }
    }

    private suspend fun saveProgressLoop() {
        while (scope.isActive) {
            delay(10_000)
            if (_ui.value.isPlaying) saveProgressNow()
        }
    }

    fun saveProgressNow() {
        if (released || !active) return
        val pos = lastKnownPositionMs
        val dur = lastKnownDurationMs.takeIf { it > 0 } ?: _ui.value.durationMs.takeIf { it > 0 } ?: return
        movie?.let { m ->
            app.appScope.launch { core.library.saveProgress(m.sourceId, ContentType.MOVIE, m.id, null, m.name, m.year?.toString(), m.poster, pos, dur) }
        }
        episode?.let { ep ->
            val ser = series
            app.appScope.launch {
                core.library.saveProgress(ep.sourceId, ContentType.EPISODE, ep.id, ep.seriesId, ser?.name ?: ep.title, episodeLabel(ep), ep.image ?: ser?.cover, pos, dur)
            }
        }
    }

    // ------------------------------------------------------------------ session timer & stats

    fun userInteraction() {
        sessionTimer.onInteraction(System.currentTimeMillis())
        if (_ui.value.session is SessionState.AskStillWatching) _ui.update { it.copy(session = null) }
    }

    private fun tickSession(now: Long) {
        if (stream == null || released || !_ui.value.isPlaying) return
        when (val st = sessionTimer.tick(now)) {
            SessionState.Running -> if (_ui.value.session != null) _ui.update { it.copy(session = null) }
            is SessionState.Stop -> {
                cancelPending()
                stopLocal()
                releaseLease()
                _ui.update { it.copy(session = null, stoppedReason = st.reason, sleepEndsAt = null) }
            }
            else -> _ui.update { it.copy(session = st, sleepEndsAt = sessionTimer.sleepRemainingMs(now)?.let { r -> now + r }) }
        }
    }

    /** minutes = 0 → off; -1 → end of the current programme (live). */
    fun setSleepTimer(minutes: Int) {
        val now = System.currentTimeMillis()
        when {
            minutes == 0 -> sessionTimer.cancelSleep()
            minutes < 0 -> _ui.value.now?.endAt?.let { sessionTimer.setSleepAt(it) } ?: return
            else -> sessionTimer.setSleepTimer(minutes, now)
        }
        _ui.update { it.copy(sleepEndsAt = sessionTimer.sleepRemainingMs(now)?.let { r -> now + r }, session = null) }
        userInteraction()
    }

    fun extendSleep(minutes: Int) {
        val now = System.currentTimeMillis()
        sessionTimer.extendSleep(minutes, now)
        _ui.update { it.copy(session = null, sleepEndsAt = sessionTimer.sleepRemainingMs(now)?.let { r -> now + r }) }
    }

    fun cancelSleep() {
        sessionTimer.cancelSleep()
        _ui.update { it.copy(session = null, sleepEndsAt = null) }
    }

    fun toggleStats() {
        _ui.update { it.copy(statsVisible = !it.statsVisible) }
        if (_ui.value.statsVisible) updateStats()
    }

    private fun updateStats() {
        scope.launch {
            val st = withContext(vlcThread) { player?.stats() } ?: return@launch
            val audioCh = _ui.value.audioTracks.firstOrNull { it.selected }
            _ui.update {
                it.copy(
                    stats = PlayerStats(
                        resolution = if (st.width > 0) "${st.width}×${st.height}" else "—",
                        fps = st.fps.takeIf { f -> f > 0 }?.let { f -> String.format(Locale.ROOT, "%.2f", f) } ?: "—",
                        videoCodec = st.videoCodec ?: "—",
                        audioCodec = (st.audioCodec ?: "—") + (audioCh?.let { "" } ?: ""),
                        bitrateKbps = st.inputKbps.toLong().takeIf { b -> b > 0 },
                        bufferSec = 0f,
                        droppedFrames = st.lost,
                        stalls = stallCount,
                        networkKbps = st.inputKbps.toLong().takeIf { b -> b > 0 },
                        bufferProfile = currentProfile.name,
                        decoder = if (playerHw == true) "Hardware" else "Software",
                    ),
                )
            }
        }
    }

    private fun observeSettings() {
        scope.launch {
            var first = true
            core.playerPreferences.settings.collect { st ->
                val hoursChanged = st.stillWatchingAfterHours != settings.stillWatchingAfterHours
                val styleChanged = st.subtitleStyle != settings.subtitleStyle
                settings = st
                if (hoursChanged) {
                    val sleepLeft = sessionTimer.sleepRemainingMs(System.currentTimeMillis())
                    sessionTimer = WatchSessionTimer(st.stillWatchingAfterHours).also { t ->
                        t.start(System.currentTimeMillis())
                        sleepLeft?.let { left -> t.setSleepAt(System.currentTimeMillis() + left) }
                    }
                }
                _ui.update { it.copy(subtitleStyle = st.subtitleStyle, statsVisible = it.statsVisible || st.showStatsOverlay) }
                // libVLC draws subtitles with options fixed at creation: restart the stream where it is with the new style.
                if (styleChanged && !first && active && _ui.value.textEnabled && _ui.value.textTracks.isNotEmpty()) {
                    stream?.let { s -> launchStart(s, if (s.isLive) 0 else _position.value.positionMs) }
                }
                first = false
            }
        }
    }

    /** Idempotent. */
    fun release() {
        if (released) return
        saveProgressNow()
        cancelPending()
        epgJob?.cancel()
        val l = lease
        lease = null
        leaseToken = null
        val p = player
        player = null
        _playerFlow.value = null
        active = false
        released = true
        // Close on the teardown pool so a hung socket never delays shutdown, releasing the lease once closed (or after timeout).
        if (p != null) {
            val done = CompletableFuture.runAsync({ runCatching { p.close() } }, vlcTeardownExecutor)
            if (l != null) {
                app.appScope.launch(Dispatchers.IO) {
                    runCatching { done.get(TEARDOWN_WAIT_MS, TimeUnit.MILLISECONDS) }
                    l.release()
                }
            }
        } else {
            l?.release()
        }
        vlcExecutor.shutdown()
        vlcTeardownExecutor.shutdown()
    }

    private companion object {
        const val SCRUB_MIN_INTERVAL_MS = 250L
        const val TEARDOWN_WAIT_MS = 3_000L
    }

    init {
        sessionTimer.start(System.currentTimeMillis())
        observeSettings()
        scope.launch { pollPosition() }
        scope.launch { healthLoop() }
        scope.launch { saveProgressLoop() }
    }
}
