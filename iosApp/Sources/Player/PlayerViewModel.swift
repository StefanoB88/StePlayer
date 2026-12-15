import AVFoundation
import Foundation
import Observation
import Shared
import UIKit

/// Drives playback with strict connection hygiene:
/// every start/zap/retry = tear down → release lease → acquire lease → open. Never two streams at once.
@MainActor
@Observable
final class PlayerViewModel {
    private(set) var item: PlayItem
    private(set) var engine: PlayerEngine?
    private(set) var engineGeneration = 0

    /// What the play/pause button shows: the user's intent (play unless paused by the user or the system), NOT the
    /// engine's moment-to-moment state. Opening, seeking and buffering briefly report "not playing": mirroring that
    /// made the button flip 2-3 times on its own at every start and seek. Buffering has its own indicator.
    private(set) var isPlaying = true
    private(set) var isBuffering = true
    /// The loading spinner: shown only when buffering lasts more than 300 ms (no flicker on fast starts/zaps).
    private(set) var spinnerVisible = false
    var currentTime: Double = 0
    var duration: Double = 0
    var nowProgram: EpgProgram?
    var nextProgram: EpgProgram?
    var audioTracks: [TrackOption] = []
    var subtitleTracks: [TrackOption] = []
    var subtitleStyle: SubtitleStyle? { settings?.subtitleStyle }
    var nextEpisodeCountdown: Int?
    var shouldDismiss = false

    /// Final error (retry exhausted / not retryable).
    var failure: PlaybackError?
    /// Seconds until the automatic retry, while one is pending.
    var retryCountdown: Int?
    /// The account's connections are all used by downloads.
    var busy: AcquireResultDenied?
    /// Zapping UI.
    var miniGuideVisible = false
    var showChannelList = false
    var lastChannelName: String?

    /// "Stai ancora guardando?" countdown (seconds) while the prompt is shown.
    var stillWatchingCountdown: Int?
    /// Sleep-timer warning countdown (seconds).
    var sleepWarning: Int?
    var sleepRemainingText: String?
    /// Why the player stopped on its own (inactivity / sleep timer), shown after dismissal.
    var stopMessage: String?
    var showStats = false
    var statsLines: [String] = []
    /// Technical code of the last engine failure ("CoreMediaErrorDomain -12646"): stats overlay only.
    @ObservationIgnored private var lastErrorCode: String?
    var bufferBanner = false
    var audioDelayMs: Int64 = 0
    var subtitleDelayMs: Int64 = 0
    var delayNotice: String?
    var showSyncPanel = false
    /// tvOS custom (VLC) player: "Audio e sottotitoli" (audio track, subtitle track and style).
    var showSubtitlePanel = false
    /// tvOS: the series' episode list ("Episodi").
    var showEpisodesPanel = false
    /// tvOS custom (VLC) player: "Altro" (sleep timer, sync, statistics, connection test).
    var showMorePanel = false
    var showConnectionTest = false
    private(set) var settings: PlayerSettings?

    @ObservationIgnored private let core: StePlayerCore
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastSave = Date.distantPast
    @ObservationIgnored private var lastEpgReload = Date.distantPast
    @ObservationIgnored private var currentStream: PlayableStream?
    /// The downloaded file being played (nil = streaming): the seek bar previews its frames.
    private(set) var localFile: URL?
    @ObservationIgnored private var forceVLC = false
    #if os(iOS)
    /// Picture in Picture was asked for while the advanced player (VLC) was playing: from then on, and until the
    /// player closes, its streams are opened the way Picture in Picture can show (`rendersForPictureInPicture`).
    @ObservationIgnored private var pipRendering = false
    /// That reopen is under way: Picture in Picture starts with its first picture (asked at this time).
    @ObservationIgnored private var pipPendingSince: Date?
    #endif
    @ObservationIgnored private var countdownTask: Task<Void, Never>?
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var zapTask: Task<Void, Never>?
    @ObservationIgnored private var startToken = 0
    @ObservationIgnored private var resumeAt: Double?
    @ObservationIgnored private var healthySince: Date?
    @ObservationIgnored private var userPaused = false
    /// Paused by the system (phone call, Siri, alarm): resumes by itself when the interruption allows it.
    @ObservationIgnored private var systemPaused = false
    @ObservationIgnored private var resumeAfterInterruption = false
    /// Between `start()` and the engine opening the stream (resolve, lease, probe): counts as buffering.
    @ObservationIgnored private var isStarting = false
    /// Since when the engine has disagreed with the intent (paused or resumed from outside the app's buttons).
    @ObservationIgnored private var externalChangeSince: Date?
    /// Last play/pause/seek from the user: engine states right after it are transitional and never followed.
    @ObservationIgnored private var lastTransportAction = Date.distantPast
    /// Where the last seek is going, until the engine's clock gets there (its time lags behind the seek: without
    /// this the position jumped back for a moment, and a second ±10 s counted from the old position).
    @ObservationIgnored private var seekTarget: (seconds: Double, at: Date)?
    @ObservationIgnored private var spinnerTask: Task<Void, Never>?
    /// Completes when the previous engine has really closed its stream and its lease was released. One for the
    /// whole app: a player opened right after another one was closed waits for that one's stream too (the
    /// provider would see two connections while VLC is still closing the first).
    private static var teardownDone: Task<Void, Never>?
    @ObservationIgnored private var isClosed = false
    @ObservationIgnored private var suspendedInBackground = false
    /// The film was paused when the app went to background: it comes back paused, not playing. Since the screen may
    /// now dim while paused, an auto-lock is enough to get here.
    @ObservationIgnored private var reopenPaused = false
    #if os(iOS)
    /// The app is in background with the stream still loaded and only paused (see `pauseForBackground`): whether
    /// it plays on when the app is back, and since when it has been away.
    @ObservationIgnored private var backgroundPause: (resume: Bool, since: Date)?
    @ObservationIgnored private var backgroundCloseTask: Task<Void, Never>?
    #endif
    /// "Annulla" on the next-episode prompt: declined for this episode (the tick used to bring the prompt back a
    /// second later, and the next episode started anyway).
    @ObservationIgnored private var nextEpisodeDeclined = false
    /// The current item has played to its end (only the next-episode prompt keeps the player open).
    @ObservationIgnored private var itemEnded = false
    /// AVPlayer couldn't play this live channel and VLC is trying: its source goes to `vlcLiveSources` once VLC
    /// has really played it (a channel that is simply offline must not move the whole list to VLC).
    @ObservationIgnored private var vlcLiveUnproven = false
    @ObservationIgnored private var lifecycleObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var zapper: ChannelZapper?
    @ObservationIgnored private var miniGuideTask: Task<Void, Never>?
    @ObservationIgnored private var epgSub: FlowSubscription?
    @ObservationIgnored private var settingsSub: FlowSubscription?
    @ObservationIgnored private var session: WatchSessionTimer?
    @ObservationIgnored private let advisorFor: (BufferMode) -> BufferAdvisor
    @ObservationIgnored private var manualAudio = false
    @ObservationIgnored private var manualSubtitle = false
    /// The audio track wanted for this item (the user's choice, or the preferred language when only VLC can play it):
    /// described by what survives a new engine or a retry, where track ids change.
    @ObservationIgnored private var chosenAudio: WantedAudio?
    /// `chosenAudio` still to be applied to the engine just opened (its tracks may show up a moment later).
    @ObservationIgnored private var pendingAudio: WantedAudio?
    /// VLC is opening this stream only for an audio track AVPlayer can't play, and hasn't played it yet.
    @ObservationIgnored private var audioSwitchUnproven = false
    /// ...and it couldn't: AVPlayer plays it with its own audio, the other tracks are no longer offered.
    @ObservationIgnored private var audioSwitchFailed = false
    @ObservationIgnored private var tracksTask: Task<Void, Never>?
    @ObservationIgnored private var bannerTask: Task<Void, Never>?
    @ObservationIgnored private var delaysKey: String?
    @ObservationIgnored private lazy var retryPolicy = core.playback.retryPolicy(isLive: isLive)
    @ObservationIgnored private lazy var watchdog = core.playback.stallWatchdog(isLive: isLive)
    @ObservationIgnored private lazy var videoFreezeWatchdog = core.playback.videoFreezeWatchdog(isLive: isLive)
    /// True when the source allows at most 1 connection (or unknown): avoids extra parallel/pre-open HTTP probes.
    @ObservationIgnored private var singleConnection = true
    /// Accessed from deinit as a last-resort safety net.
    @ObservationIgnored nonisolated(unsafe) private var lease: ConnectionLease?

    /// `startAt`: explicit start position in seconds ("Dall'inizio" = 0); nil resumes from saved progress.
    init(item: PlayItem, core: StePlayerCore, startAt: Double? = nil, advisorFor: @escaping (BufferMode) -> BufferAdvisor) {
        self.item = item
        self.core = core
        self.advisorFor = advisorFor
        self.resumeAt = startAt
        settingsSub = observe(core.playerPreferences.settings) { [weak self] (s: PlayerSettings) in
            self?.settings = s
            if self?.showStats == false, s.showStatsOverlay { self?.showStats = true }
        }
        if case let .live(c, list) = item {
            zapper = ChannelZapper(channels: list.isEmpty ? [c] : list, start: c, numberEntryTimeoutMs: 2000, maxDigits: 4)
            subscribeNowNext(c)
        }
        observeLifecycle()
        observeAudioSession()
    }

    deinit {
        lease?.release()
    }

    // MARK: Derived

    var isLive: Bool { if case .live = item { return true } else { return false } }

    /// The screen is kept on only while something is meant to be playing: not while paused, nor on an error or
    /// "connection busy" screen (it used to stay on for as long as the player was open).
    var keepsScreenAwake: Bool { isPlaying && failure == nil && busy == nil }

    var title: String {
        switch item {
        case let .live(c, _): return c.name
        case let .catchup(_, p): return p.title
        case let .movie(m): return m.name
        case let .episode(s, _, _): return s.name
        }
    }

    var subtitle: String? {
        switch item {
        case .live: return nowProgram?.title
        case let .catchup(c, p): return "\(c.name) · \(Fmt.dayTime(p.startAt))"
        case let .movie(m): return m.year.map { String($0.int32Value) }
        case let .episode(_, e, _): return "S\(e.season) · E\(e.number) — \(e.title)"
        }
    }

    var channel: Channel? {
        if case let .live(c, _) = item { return c }
        if case let .catchup(c, _) = item { return c }
        return nil
    }

    var zapList: [Channel] { if case let .live(_, list) = item { return list } else { return [] } }

    var sourceId: Int64 {
        switch item {
        case let .live(c, _), let .catchup(c, _): return c.sourceId
        case let .movie(m): return m.sourceId
        case let .episode(_, e, _): return e.sourceId
        }
    }

    var nextEpisode: Episode? {
        guard case let .episode(_, e, all) = item, let i = all.firstIndex(where: { $0.id == e.id }), i + 1 < all.count else { return nil }
        return all[i + 1]
    }

    /// The episode before this one in the same order as `nextEpisode` (across seasons).
    var previousEpisode: Episode? {
        guard case let .episode(_, e, all) = item, let i = all.firstIndex(where: { $0.id == e.id }), i > 0 else { return nil }
        return all[i - 1]
    }

    var isEpisode: Bool {
        if case .episode = item { return true }
        return false
    }

    /// Every episode of the series being played, in playing order (empty for anything else): the player's list.
    var episodes: [Episode] { if case let .episode(_, _, all) = item { return all } else { return [] } }

    var currentEpisodeId: String? { if case let .episode(_, e, _) = item { return e.id } else { return nil } }

    #if os(iOS)
    /// The episode is in its final part (shared rule: the last 5 %, between 30 s and 3 min) and another one follows:
    /// the player offers "Prossimo episodio". Only an offer: nothing advances before the episode really ends.
    var offersNextEpisode: Bool {
        guard nextEpisode != nil, !itemEnded, nextEpisodeCountdown == nil, failure == nil, retryCountdown == nil, duration > 0 else { return false }
        return EpisodeEnding.shared.offersNext(positionMs: Int64(currentTime * 1000), durationMs: Int64(duration * 1000))
    }
    #endif

    /// Paused by the app going to background, not by the user: the engine's "paused" is neither followed as an
    /// outside pause nor counted as a stall. Never on tvOS, where the background closes the stream.
    private var pausedInBackground: Bool {
        #if os(iOS)
        return backgroundPause != nil
        #else
        return false
        #endif
    }

    // MARK: Start / teardown

    /// Opens the current item. Safe to call repeatedly: cancels any in-flight start.
    func start() async {
        guard !isClosed else { return }
        cancelPendingRetry()
        startToken += 1
        let token = startToken
        teardown()
        failure = nil
        busy = nil
        isStarting = true
        setBuffering(true)
        userPaused = false
        systemPaused = false
        isPlaying = true
        externalChangeSince = nil
        seekTarget = nil
        itemEnded = false
        nextEpisodeCountdown = nil
        countdownTask?.cancel()
        startTimer()
        defer { if token == startToken { isStarting = false } }

        do {
            if settings == nil { settings = try? await core.playerPreferences.current() }
            if session == nil {
                let timer = WatchSessionTimer(stillWatchingAfterHours: settings?.stillWatchingAfterHours ?? 4,
                                              promptCountdownMs: 60_000, sleepWarningMs: 60_000)
                timer.start(nowMs: .nowMs)
                session = timer
            }
            await loadDelays()
            let source = try? await core.sources.byId(id: sourceId)
            singleConnection = (source?.maxConnections?.int32Value ?? 1) <= 1
            var stream = try await resolve()
            guard token == startToken, !isClosed else { return }
            let isLocal = stream.url.hasPrefix("file://")
            // Rule: the previous stream must be really closed (and its lease released) before a new acquire.
            if let pending = Self.teardownDone { await pending.value }
            guard token == startToken, !isClosed else {
                PlaybackErrorText.note("start superseded while the previous stream was closing: not opened")
                return
            }
            if !isLocal {
                let result = try await core.playback.connections.acquirePlayback(sourceId: sourceId, label: title) { [weak self] in
                    Self.onMain { self?.revokedByAnotherPlayer(acquiredBy: token) }
                }
                if let granted = result as? AcquireResultGranted {
                    guard token == startToken, !isClosed else { granted.lease.release(); return }
                    lease = granted.lease
                } else if let denied = result as? AcquireResultDenied {
                    guard token == startToken else { return }
                    busy = denied
                    isStarting = false
                    setBuffering(false)
                    return
                }
            }
            // VOD only: on local files or multi-connection accounts, look at the first bytes to learn the real
            // container. On 1-connection remote accounts skip the remote probe — opening a Range GET and then opening
            // the player 0 ms later collides with the provider's 1-connection slot (mislabeled files still fall back
            // to VLC automatically via `shouldTryVLC`).
            if isVod, let url = PlaybackURL.make(stream.url), isLocal || !singleConnection {
                let probe = isLocal ? StreamProbe.probeFile(path: url.path) : await StreamProbe.probe(url: url, headers: stream.headers)
                guard token == startToken, !isClosed else { releaseLease(); return }
                if let probe {
                    if case .serverError = probe.kind, !isLocal {
                        await failForServerErrorPage(token: token)
                        return
                    }
                    if let container = StreamProbe.container(for: probe.kind) {
                        if EngineRouting.prefersVLC(container) {
                            if VLCSupport.isAvailable { forceVLC = true }
                        } else {
                            // MP4 / HLS: AVPlayer (AirPlay, PiP), told the real format.
                            stream = EngineRouting.with(container: container, stream)
                        }
                    } else if probe.kind == .unknown, VLCSupport.isAvailable {
                        forceVLC = true // bytes AVFoundation has no parser for: VLC recognises far more formats
                    }
                }
            } else if isVod, !isLocal, stream.container == nil, VLCSupport.isAvailable {
                // Single-connection VOD without a file extension: route straight to VLC instead of opening a probe.
                forceVLC = true
            }
            let startAt: Double
            if let r = resumeAt { startAt = r } else { startAt = await savedPosition() }
            guard token == startToken, !isClosed else { releaseLease(); return }
            open(stream, startAt: startAt)
            isStarting = false
            syncEngineState()
            if case let .live(c, _) = item {
                _ = try? await core.library.saveProgress(sourceId: c.sourceId, type: .live, itemId: c.id, parentId: nil, title: c.name,
                                                         subtitle: nil, image: c.logo, positionMs: 0, durationMs: 0)
                if nowProgram == nil { await loadEpg(for: c) } // per-channel API fallback when the XMLTV has nothing
            }
        } catch {
            guard token == startToken else { return }
            teardown()
            PlaybackErrorText.record(PlaybackErrorText.code(error as NSError), context: "start failed")
            failure = PlaybackErrorText.startError(error)
            isStarting = false
            setBuffering(false)
        }
    }

    private var isVod: Bool {
        switch item {
        case .movie, .episode: return true
        default: return false
        }
    }

    #if DEBUG
    /// Development only: the player's state in one line, for `STEPLAYER_DEMO_SCRIPT` (see PlayerScreen).
    var demoState: String {
        var pip = "false"
        #if os(iOS)
        if let av = engine as? AVPlayerEngine {
            pip = av.isPictureInPictureActive ? "true" : (av.pipController == nil ? "unsupported" : "false(possible=\(av.pipController?.isPictureInPicturePossible ?? false))")
        } else if let engine {
            pip = engine.isPictureInPictureActive ? "true" : "false(\(engine.pictureInPicture))"
        }
        #endif
        let kind = engine == nil ? "none" : (engine is AVPlayerEngine ? "AVPlayer" : "VLC")
        return String(format: "t=%.1f/%.1f", currentTime, duration)
            + " engine=\(kind)#\(engineGeneration) playing=\(isPlaying) enginePlaying=\(engine?.isPlaying ?? false)"
            + " lease=\(lease != nil) starting=\(isStarting) failure=\(failure?.title ?? "-") retry=\(retryCountdown.map(String.init) ?? "-")"
            + " next=\(nextEpisodeCountdown.map(String.init) ?? "-") declined=\(nextEpisodeDeclined) pip=\(pip)"
            + " awake=\(UIApplication.shared.isIdleTimerDisabled) closed=\(isClosed) dismiss=\(shouldDismiss) title=\(title)"
            + " bgPaused=\(pausedInBackground) suspended=\(suspendedInBackground) offersNext=\(demoOffersNext) sub=\(subtitle ?? "-")"
    }
    #endif

    #if DEBUG
    private var demoOffersNext: Bool {
        #if os(iOS)
        return offersNextEpisode
        #else
        return false
        #endif
    }
    #endif

    /// The provider answered with an HTML/JSON/text page instead of the video: same path as a playback failure
    /// (tear down and free the connection first, then ask the server what's wrong).
    private func failForServerErrorPage(token: Int) async {
        teardown()
        let diagnosed = try? await core.playback.diagnose(sourceId: sourceId)
        guard token == startToken, !isClosed else { return }
        scheduleRetryOrFail(diagnosed ?? PlaybackError(
            kind: .unknown,
            title: "Il provider non ha inviato il video",
            message: "Il server ha risposto con un errore invece del contenuto. Riprova più tardi o verifica l'abbonamento.",
            retryable: true))
    }

    /// Stops decoding and frees the provider connection. Idempotent, never blocks the main thread.
    /// When the engine closes asynchronously (VLC), the lease is released once the stream is really gone
    /// (at most 5 s later) and the next `start()` waits for that before acquiring a new one.
    private func teardown() {
        // The track lists and the automatic selection belong to the stream being closed: a selection still
        // running must not act on it afterwards (it could reopen the stream after a teardown in background).
        tracksTask?.cancel()
        let pending = engine?.stopAndWait()
        if let pending, let lease {
            self.lease = nil
            Self.teardownDone = Task {
                await Self.waitAtMost(pending, seconds: 5)
                lease.release()
            }
        } else {
            releaseLease()
        }
        watchdog.reset()
        videoFreezeWatchdog.reset()
        healthySince = nil
    }

    /// Returns once the stream of a player that was just closed is really gone (at most 5 s): whatever talks to
    /// the provider next (the connection test) must not find its connection still open.
    static func streamClosed() async {
        await teardownDone?.value
    }

    private static func waitAtMost(_ task: Task<Void, Never>, seconds: Double) async {
        let once = OnceFlag()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            Task { await task.value; if once.fire() { cont.resume() } }
            Task { try? await Task.sleep(for: .seconds(seconds)); if once.fire() { cont.resume() } }
        }
    }

    /// Buffering state + delayed spinner.
    private func setBuffering(_ value: Bool) {
        if isBuffering != value { isBuffering = value }
        if value {
            guard !spinnerVisible, spinnerTask == nil else { return }
            spinnerTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                guard let self, !Task.isCancelled else { return }
                self.spinnerTask = nil
                if self.isBuffering && !self.spinnerVisible { self.spinnerVisible = true }
            }
        } else {
            spinnerTask?.cancel()
            spinnerTask = nil
            if spinnerVisible { spinnerVisible = false }
        }
    }

    /// Mirrors the engine's playing/buffering state (1 s tick, and immediately on engine state changes).
    private func syncEngineState() {
        guard let engine, !isClosed else { return }
        if scrubbing { setBuffering(false); return } // engine silenced on purpose: keep the play/pause button as it was
        followExternalPlayPause(engine)
        let intent = !userPaused && !systemPaused
        if isPlaying != intent { isPlaying = intent }
        setBuffering(isStarting || (isStreaming && engine.isBuffering))
    }

    /// Picture in Picture controls, an AirPlay receiver's remote or the end of the video can pause/resume the engine
    /// without our buttons: the button follows, but only once the disagreement has lasted a second with no user
    /// action in between, so transitional engine states (opening, seeking, buffering) never flip it.
    private func followExternalPlayPause(_ engine: PlayerEngine) {
        let intent = !userPaused && !systemPaused
        let disagrees = intent ? engine.isPaused : engine.isPlaying
        guard disagrees, !pausedInBackground, !isStarting, isStreaming, Date().timeIntervalSince(lastTransportAction) > 1.5 else {
            externalChangeSince = nil
            return
        }
        guard let since = externalChangeSince else { externalChangeSince = Date(); return }
        guard Date().timeIntervalSince(since) >= 1 else { return }
        externalChangeSince = nil
        if intent {
            userPaused = true
        } else {
            userPaused = false
            systemPaused = false
        }
        watchdog.reset()
    }

    /// A stream is open and healthy-or-loading (not failed, not waiting for a retry).
    private var isStreaming: Bool {
        !isStarting && (lease != nil || currentStream?.url.hasPrefix("file://") == true) && failure == nil && retryCountdown == nil
    }

    private func releaseLease() {
        lease?.release()
        lease = nil
    }

    /// User closed the player (or it was dismissed). Idempotent.
    func close() {
        guard !isClosed else { return }
        saveProgress()
        isClosed = true
        startToken += 1
        cancelPendingRetry()
        zapTask?.cancel()
        miniGuideTask?.cancel()
        bannerTask?.cancel()
        epgSub = nil
        settingsSub = nil
        countdownTask?.cancel()
        spinnerTask?.cancel()
        timer?.invalidate()
        timer = nil
        #if os(iOS)
        backgroundCloseTask?.cancel()
        backgroundCloseTask = nil
        backgroundPause = nil
        #endif
        #if os(iOS)
        pipPendingSince = nil
        engine?.endPictureInPicture()
        #endif
        teardown()
        lifecycleObservers.forEach { NotificationCenter.default.removeObserver($0) }
        lifecycleObservers = []
    }

    #if os(iOS)
    // MARK: Picture in Picture

    /// The Picture in Picture button. False = not possible with this video on this device (the button says why).
    /// With the advanced player the stream is first opened again, drawn where Picture in Picture can take it
    /// (a few seconds, at the same position): the window opens with its first picture.
    func requestPictureInPicture() -> Bool {
        guard let engine, !isClosed else { return false }
        switch engine.pictureInPicture {
        case .ready:
            engine.startPictureInPicture()
            return true
        case .afterReopen:
            guard failure == nil, busy == nil, retryCountdown == nil else { return false }
            if pipPendingSince != nil { return true } // already on its way
            PlaybackErrorText.note("Picture in Picture asked with the advanced player: reopening the stream on its layer")
            pipRendering = true
            pipPendingSince = Date()
            saveProgress()
            if !isLive && currentTime > 1 { resumeAt = currentTime }
            Task { await start() }
            return true
        case .unavailable:
            return false
        }
    }
    #endif

    private func revokedByAnotherPlayer(acquiredBy token: Int) {
        // The lease of a start that was already superseded (a zap, a retry, the background): that start gives it
        // back by itself, and the one revoking it may be this player's own next start. Nothing to close.
        guard token == startToken else { return }
        // Another playback took the connection: shut down synchronously and leave.
        lease = nil
        engine?.stop()
        close()
        shouldDismiss = true
    }

    private func resolve() async throws -> PlayableStream {
        switch item {
        case let .live(c, _): return try await core.streams.live(channel: c)
        case let .catchup(c, p): return try await core.streams.catchup(channel: c, program: p)
        case let .movie(m): return try await core.streams.movie(movie: m)
        case let .episode(_, e, _): return try await core.streams.episode(episode: e)
        }
    }

    private func savedPosition() async -> Double {
        let lookup: (Int64, ContentType, String)?
        switch item {
        case let .movie(m): lookup = (m.sourceId, .movie, m.id)
        case let .episode(_, e, _): lookup = (e.sourceId, .episode, e.id)
        default: lookup = nil
        }
        guard let (sid, type, id) = lookup,
              let p = try? await core.library.progress(sourceId: sid, type: type, itemId: id),
              p.positionMs > 30_000, p.fraction < 0.95 else { return 0 }
        return Double(p.positionMs) / 1000
    }

    private func open(_ stream: PlayableStream, startAt: Double) {
        currentStream = stream
        let file = stream.url.hasPrefix("file://") ? PlaybackURL.make(stream.url) : nil
        if localFile != file { localFile = file }
        let needsDelays = audioDelayMs != 0 || subtitleDelayMs != 0
        // Live / catch-up without an extension ("http://host/user/pass/123", typical of M3U lists) is almost always
        // raw MPEG-TS, which AVPlayer can't open over HTTP: VLC recognises the format by itself (like ExoPlayer).
        let unknownLive = !isVod && stream.container == nil && !stream.url.hasPrefix("file://")
        // This server's live HLS already failed in this session (disabled output, codec AVPlayer can't decode).
        let liveNeedsVLC = isLive && Self.vlcLiveSources.contains(sourceId)
        var wantsVLC = forceVLC || EngineRouting.prefersVLC(stream.container)
            || (VLCSupport.isAvailable && (needsDelays || unknownLive || liveNeedsVLC))
        // Picture in Picture runs on the layer of the AVPlayer engine it was started on.
        #if os(iOS)
        let pipActive = (engine as? AVPlayerEngine).flatMap { $0.isPictureInPictureActive ? $0 : nil }
        #else
        let pipActive: AVPlayerEngine? = nil
        #endif
        #if DEBUG
        // Development only: `STEPLAYER_DEMO_REUSE_ENGINE=1` reuses the AVPlayer engine as Picture in Picture does
        // (the simulator has no PiP): retries and next episodes on the same engine.
        let pipEngine = pipActive ?? (ProcessInfo.processInfo.environment["STEPLAYER_DEMO_REUSE_ENGINE"] == "1" ? engine as? AVPlayerEngine : nil)
        #else
        let pipEngine = pipActive
        #endif
        // A channel seen before in this session whose audio in the preferred language is a stream AVPlayer can't
        // reach (muxed in the HLS segments): VLC right away, instead of starting AVPlayer and switching.
        // Not during Picture in Picture, which only AVPlayer has (same rule as `canLeaveAVPlayer`).
        if !wantsVLC, VLCSupport.isAvailable, pipEngine == nil, !audioSwitchFailed, !manualAudio, chosenAudio == nil, let settings,
           let known = PlaybackURL.make(stream.url).flatMap({ MuxedAudioProbe.cached($0.absoluteString) }), known.count > 1,
           let pick = Tracks.shared.pickAudio(tracks: known, settings: settings, deviceLanguages: Locale.preferredLanguages),
           pick.id != known[0].id, Tracks.shared.languageOf(track: known[0]) != nil {
            chosenAudio = WantedAudio(pick, among: known)
            audioSwitchUnproven = true
            wantsVLC = true
        }
        #if DEBUG
        // Development only: `STEPLAYER_DEMO_FORCE_VLC=1` proves the VLC engine on the simulator.
        if ProcessInfo.processInfo.environment["STEPLAYER_DEMO_FORCE_VLC"] == "1" { wantsVLC = true }
        #endif
        #if DEBUG && os(iOS)
        // Development only: `STEPLAYER_DEMO_PIP_LAYER=1` opens the advanced player on the Picture in Picture layer
        // from the start (the iPhone simulator has no Picture in Picture to ask for it).
        if ProcessInfo.processInfo.environment["STEPLAYER_DEMO_PIP_LAYER"] == "1" { pipRendering = true }
        #endif
        #if os(iOS)
        // Picture in Picture running on the advanced player's layer: the new stream (a retry, the next episode)
        // goes to that same engine, whatever its format (VLC plays what AVPlayer plays too).
        let vlcPipEngine: PlayerEngine? = engine.flatMap { !($0 is AVPlayerEngine) && $0.isPictureInPictureActive ? $0 : nil }
        if vlcPipEngine != nil { wantsVLC = true }
        #else
        let vlcPipEngine: PlayerEngine? = nil
        #endif
        #if os(iOS)
        if wantsVLC, VLCSupport.isAvailable, pipEngine != nil, UIApplication.shared.applicationState == .background {
            // Only VLC can play this one, and VLC has no Picture in Picture: opened now, with the app in background,
            // nobody would see it. It opens when the app is back, like any stream suspended in background.
            PlaybackErrorText.note("Picture in Picture in background, the stream needs VLC: it opens when the app is back")
            releaseLease()
            suspendedInBackground = true
            return
        }
        #endif
        let newEngine: PlayerEngine
        var s = stream
        if wantsVLC, let vlc = vlcPipEngine ?? VLCSupport.makeEngine() {
            #if os(iOS)
            vlc.rendersForPictureInPicture = pipRendering
            #endif
            newEngine = vlc
            s = EngineRouting.tsVariant(of: stream) ?? stream // VLC plays live as MPEG-TS, the format Android uses
        } else {
            if wantsVLC { s = EngineRouting.hlsVariant(of: stream) ?? stream }
            // The engine Picture in Picture is running on gets the new stream (a retry, the next episode): a new
            // engine would leave the PiP window on a dead player, and this stream playing where nobody sees it.
            if pipEngine != nil { PlaybackErrorText.note("Picture in Picture active: the same AVPlayer engine gets the new stream") }
            newEngine = pipEngine ?? AVPlayerEngine()
        }
        // Callbacks from an engine that was already replaced (fast zapping, retries) are ignored.
        if newEngine !== engine { engineGeneration += 1 }
        let gen = engineGeneration
        newEngine.onError = { [weak self] f in
            guard let self, self.engineGeneration == gen, !self.isClosed else { return }
            self.handleFailure(f)
        }
        newEngine.onEnded = { [weak self] in
            guard let self, self.engineGeneration == gen, !self.isClosed else { return }
            self.handleEnded()
        }
        newEngine.onReady = { [weak self] in
            guard let self, self.engineGeneration == gen else { return }
            self.tracksChanged()
        }
        newEngine.onTracksChanged = { [weak self] in
            guard let self, self.engineGeneration == gen, !self.isClosed else { return }
            self.tracksChanged()
        }
        newEngine.onStall = { [weak self] in
            guard let self, self.engineGeneration == gen else { return }
            self.handleBufferStall()
        }
        newEngine.onStateChange = { [weak self] in
            guard let self, self.engineGeneration == gen else { return }
            self.syncEngineState()
        }
        let advisor = advisorFor(settings?.bufferMode ?? .large)
        newEngine.bufferProfile = advisor.profile()
        newEngine.subtitleStyle = settings?.subtitleStyle
        if newEngine.supportsDelays { newEngine.setDelays(audioMs: audioDelayMs, subtitleMs: subtitleDelayMs) }
        #if os(iOS)
        newEngine.onPictureInPictureClosed = { [weak self] in
            guard let self, self.engineGeneration == gen else { return }
            self.close()
            self.shouldDismiss = true
        }
        newEngine.onPictureInPictureReady = { [weak self, weak newEngine] in
            // The stream reopened for Picture in Picture shows its first picture: now the window can open.
            guard let self, let newEngine, self.engine === newEngine, !self.isClosed, self.pipPendingSince != nil else { return }
            self.pipPendingSince = nil
            guard UIApplication.shared.applicationState == .active else { return }
            newEngine.startPictureInPicture()
        }
        #endif
        (newEngine as? AVPlayerEngine)?.listsUnplayableAudio = !audioSwitchFailed
        (newEngine as? AVPlayerEngine)?.allowsExtraProbes = !singleConnection || stream.url.hasPrefix("file://")
        // The lists belong to the stream being opened: the previous one's tracks go away with it.
        tracksTask?.cancel()
        if !audioTracks.isEmpty { audioTracks = [] }
        if !subtitleTracks.isEmpty { subtitleTracks = [] }
        pendingAudio = chosenAudio
        engine = newEngine
        PlaybackErrorText.engineChoice(newEngine is AVPlayerEngine ? "AVPlayer" : "VLC", container: s.container,
                                       reason: forceVLC ? "forced" : (unknownLive ? "unknown-live" : (liveNeedsVLC ? "source-needs-vlc" : "routing")))
        newEngine.load(s, startAt: startAt, title: title, subtitle: subtitle)
    }

    // MARK: Failures & retry

    private func handleFailure(_ f: EngineFailure) {
        // Rule: tear down and free the connection BEFORE anything else.
        let position = currentTime
        if !isLive && position > 1 { resumeAt = position }
        #if os(iOS)
        // The stream kept paused in background is gone (the server closed it): no retry from there, it would open
        // and play a stream with the app in background. Closed as the background used to do; it reopens at the
        // same position when the app is back.
        if backgroundPause != nil {
            closeStreamPausedInBackground("its engine failed")
            return
        }
        #endif
        let wasVLC = !(engine is AVPlayerEngine)
        teardown()
        let token = startToken

        if isLive, wasVLC, f.neverPlayed || position < 1 {
            // Don't leave the whole source pinned to VLC for the rest of the session if VLC itself failed to open it.
            Self.vlcLiveSources.remove(sourceId)
        }
        if giveUpAudioSwitch() { return }
        // AVPlayer can't open or decode this stream: VLC gets it right away (after a brief grace delay on 1-conn).
        if shouldTryVLC(f) {
            PlaybackErrorText.record(PlaybackErrorText.code(f.nsError) ?? f.message, context: "AVPlayer failed, trying VLC")
            forceVLC = true
            if isLive && (f.unsupported || f.httpStatus == 404) { vlcLiveUnproven = true }
            let waitMs = singleConnection ? 1_500 : 0
            Task { [weak self] in
                if waitMs > 0 { try? await Task.sleep(for: .milliseconds(waitMs)) }
                guard let self, self.startToken == token, !self.isClosed else { return }
                await self.start()
            }
            return
        }

        Task {
            let error = await mapError(f)
            guard token == startToken, !isClosed else { return }
            scheduleRetryOrFail(error)
        }
    }

    /// Live sources whose HLS AVPlayer couldn't play in this session: their next channels open with VLC directly
    /// instead of failing once per zap.
    private static var vlcLiveSources = Set<Int64>()

    /// The same rule ExoPlayer gets for free by supporting every container: before showing an error, the other
    /// engine tries. Not for what no engine can fix (credentials, expired account, too many connections, offline).
    private func shouldTryVLC(_ f: EngineFailure) -> Bool {
        guard !forceVLC, VLCSupport.isAvailable, engine is AVPlayerEngine else { return false }
        if f.unsupported { return true }
        guard f.neverPlayed else { return false } // it was playing: network/server trouble, the normal retry
        if let status = f.httpStatus {
            // A 404 on the HLS address of a live channel usually means the server's HLS output is off: ".ts" works.
            return status == 404 && currentStream.flatMap(EngineRouting.tsVariant(of:)) != nil
        }
        return f.nsError?.domain != NSURLErrorDomain
    }

    private func mapError(_ f: EngineFailure) async -> PlaybackError {
        if let status = f.httpStatus, let e = try? await core.playback.errorForHttpStatus(sourceId: sourceId, status: Int32(status)) {
            return e
        }
        if f.unsupported {
            return PlaybackErrors.shared.unsupported(container: currentStream?.container)
        }
        // The user reads plain Italian; the raw domain/code goes to the log and the stats overlay only.
        let code = PlaybackErrorText.code(f.nsError)
        PlaybackErrorText.record(code, context: "engine failed")
        if let code { lastErrorCode = code }
        var mapped = PlaybackErrorText.playbackError(nsError: f.nsError, message: f.message, container: currentStream?.container)
        // Ambiguous: ask the server (Xtream) what's going on (expired, max connections, ...).
        if mapped.kind == PlaybackErrorKind.unknown || mapped.kind == PlaybackErrorKind.network {
            if let diagnosed = try? await core.playback.diagnose(sourceId: sourceId) { mapped = diagnosed }
        }
        return mapped
    }

    private func scheduleRetryOrFail(_ error: PlaybackError) {
        cancelPendingRetry()
        guard let delay = retryPolicy.nextDelayMs(error: error)?.int64Value else {
            failure = error
            setBuffering(false)
            return
        }
        failure = nil
        setBuffering(false)
        var seconds = max(1, Int((delay + 999) / 1000))
        retryCountdown = seconds
        retryTask = Task { [weak self] in
            while seconds > 0 {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                seconds -= 1
                self?.retryCountdown = seconds
            }
            guard let self, !Task.isCancelled else { return }
            // The countdown is over: from here this task is the attempt itself. `start()` cancels the pending
            // retry, which used to cancel this very task, so the attempt's network calls (probe, lease, resolve)
            // failed at once as "cancelled" (same bug fixed on Android).
            self.retryTask = nil
            self.retryCountdown = nil
            self.lastRetryError = error
            await self.startForRetry()
        }
        lastRetryError = error
    }

    @ObservationIgnored private var lastRetryError: PlaybackError?

    private func startForRetry() async {
        // Keep the retry budget across this automatic attempt.
        await start()
    }

    /// User tapped "Annulla" during the retry countdown.
    func cancelRetry() {
        cancelPendingRetry()
        failure = lastRetryError ?? PlaybackErrors.shared.network()
    }

    private func cancelPendingRetry() {
        retryTask?.cancel()
        retryTask = nil
        retryCountdown = nil
    }

    /// User tapped "Riprova".
    func retry() {
        retryPolicy.reset()
        Task { await start() }
    }

    /// "Sospendi i download e guarda".
    func pauseDownloadsAndPlay() {
        busy = nil
        Task {
            try? await core.downloads.pauseAll()
            await start()
        }
    }

    private func handleEnded() {
        if isLive {
            // A live stream has no end: the server closed it (channel down, the provider's "limit reached" clip).
            // AVPlayer just stops on its last frame, so it goes the way of any other failure: close, then retry.
            PlaybackErrorText.note("live stream ended by the server: reconnecting")
            handleFailure(EngineFailure(message: "La trasmissione si è interrotta"))
            return
        }
        saveProgress(finished: true)
        itemEnded = true
        PlaybackErrorText.note("playback ended")
        #if os(iOS)
        // Picture in Picture has no room for the countdown prompt: the next episode follows at once, instead of
        // 8 s of the last frame.
        if nextEpisode != nil, !nextEpisodeDeclined, engine?.isPictureInPictureActive == true {
            playNextEpisode()
            return
        }
        #endif
        if nextEpisode != nil, !nextEpisodeDeclined {
            startNextEpisodeCountdown()
        } else {
            // Also an episode whose prompt was declined: over like a film, not left on its last frame.
            teardown()
            shouldDismiss = true
        }
    }

    // MARK: Transport

    /// Decided on the intent shown by the button, never on the engine's momentary state: a tap while the stream is
    /// opening or buffering (engine "not playing" yet) used to send play again instead of pause.
    func togglePlay() {
        interaction()
        guard let engine else { return }
        lastTransportAction = Date()
        externalChangeSince = nil
        if isPlaying {
            engine.pause()
            userPaused = true
        } else {
            engine.play()
            userPaused = false
            systemPaused = false
        }
        watchdog.reset()
        isPlaying = !userPaused && !systemPaused
        setBuffering(isPlaying && isStreaming && engine.isBuffering)
    }

    /// Counted from where the previous seek is going, so quick repeated taps add up (+10, +10 = +20).
    func seek(by delta: Double) { seek(to: (seekTarget?.seconds ?? currentTime) + delta) }

    /// Seek bar being dragged: the video follows the finger. Play/pause, the stall watchdog and the spinner
    /// ignore the silenced engine until `endScrub`.
    private(set) var scrubbing = false

    func scrub(to seconds: Double) {
        guard !isLive, duration > 0, failure == nil else { return }
        interaction()
        scrubbing = true
        engine?.scrub(to: min(max(0, seconds), duration - 1))
    }

    /// Finger lifted: exact seek to `seconds` (nil = leave it where the preview is) and normal playback again.
    func endScrub(at seconds: Double?) {
        if scrubbing {
            engine?.endScrub()
            scrubbing = false
            lastTransportAction = Date()
            watchdog.reset()
        }
        if let seconds { seek(to: seconds) }
    }

    func seek(to seconds: Double) {
        interaction()
        let target = duration > 0 ? min(max(0, seconds), duration - 1) : max(0, seconds)
        engine?.seek(to: target)
        itemEnded = false // moved back from the end: it is playing again
        currentTime = target
        seekTarget = (target, Date())
        lastTransportAction = Date()
        watchdog.reset()
        videoFreezeWatchdog.reset()
    }

    /// Next/previous channel in the current list. The overlay updates instantly; the stream opens 500 ms after the last zap.
    func zap(_ delta: Int) {
        guard let zapper else { return }
        apply(delta > 0 ? zapper.next() : zapper.previous())
    }

    /// Jumps back to the previously watched channel.
    func back() {
        guard let ch = zapper?.back() else { return }
        apply(ch)
    }

    func switchTo(_ channel: Channel) {
        guard let zapper else { return }
        apply(zapper.select(channel: channel))
    }

    /// "Vai al numero": looks in the current list first, then the whole list.
    func goToNumber(_ number: Int) async -> Bool {
        guard let zapper else { return false }
        var target = zapper.channelForNumber(number: Int32(number))
        if target == nil {
            target = try? await core.catalog.channelByNumber(sourceId: sourceId, number: Int32(number))
        }
        guard let ch = target else { return false }
        apply(zapper.select(channel: ch))
        return true
    }

    private func apply(_ channel: Channel) {
        interaction()
        guard case let .live(current, list) = item else { return }
        lastChannelName = zapper?.lastChannel?.name
        guard channel.id != current.id else { showMiniGuide(); return }
        item = .live(channel, zapList: list)
        nowProgram = nil
        nextProgram = nil
        subscribeNowNext(channel)
        showMiniGuide()
        cancelPendingRetry()
        retryPolicy.reset()
        forceVLC = false
        vlcLiveUnproven = false
        resetTrackChoices()
        resumeAt = nil
        // A start still in flight for the previous channel (waiting for VLC to close, for the lease) must not open
        // its stream: every channel zapped through used to be opened and closed. The stream on screen closes now,
        // so the provider sees its connection gone before the next one is opened.
        startToken += 1
        teardown()
        isStarting = true
        setBuffering(true)
        zapTask?.cancel()
        zapTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, !Task.isCancelled else { return }
            await self.start()
        }
    }

    func showMiniGuide() {
        miniGuideVisible = true
        miniGuideTask?.cancel()
        miniGuideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.miniGuideVisible = false
        }
    }

    private func subscribeNowNext(_ channel: Channel) {
        epgSub = observeList(core.epg.nowNext(sourceId: channel.sourceId, channels: [channel], now: .nowMs), as: ChannelWithEpg.self) { [weak self] rows in
            guard let self, self.channel?.id == channel.id, let row = rows.first else { return }
            if let now = row.now { self.nowProgram = now }
            if let next = row.next { self.nextProgram = next }
        }
    }

    func playNextEpisode() {
        countdownTask?.cancel()
        nextEpisodeCountdown = nil
        guard let next = nextEpisode else { return }
        // The current episode counts as watched (also when skipped with the button): it leaves "Continua a guardare".
        switchEpisode(to: next, finished: true)
    }

    /// "Episodio precedente" button: the current episode keeps its position, the previous one resumes where it was
    /// left (or from the start when it was finished).
    func playPreviousEpisode() {
        countdownTask?.cancel()
        nextEpisodeCountdown = nil
        guard let previous = previousEpisode else { return }
        switchEpisode(to: previous, finished: false)
    }

    /// An episode chosen from the player's list. Like "Episodio precedente": the current one keeps its position (it
    /// is not marked as watched, only "Prossimo episodio" does that) and the chosen one resumes where it was left.
    func playEpisode(_ episode: Episode) {
        guard episode.id != currentEpisodeId else { return }
        countdownTask?.cancel()
        nextEpisodeCountdown = nil
        switchEpisode(to: episode, finished: false)
    }

    private func switchEpisode(to episode: Episode, finished: Bool) {
        guard case let .episode(s, _, all) = item else { return }
        PlaybackErrorText.note("episode switch: \(episode.id) (finished current: \(finished))")
        saveProgress(finished: finished)
        item = .episode(s, episode, all: all)
        nextEpisodeDeclined = false
        resumeAt = nil
        forceVLC = false
        resetTrackChoices()
        retryPolicy.reset()
        // start() bumps the start token and tears the current engine down before opening the new episode.
        Task { await start() }
    }

    func cancelNextEpisode() {
        countdownTask?.cancel()
        nextEpisodeCountdown = nil
        nextEpisodeDeclined = true
        PlaybackErrorText.note("next episode declined")
        // Declined after the episode ended: nothing left to play, the player closes as at the end of a film.
        if itemEnded {
            teardown()
            shouldDismiss = true
        }
    }

    private func startNextEpisodeCountdown() {
        guard nextEpisodeCountdown == nil else { return }
        countdownTask?.cancel()
        nextEpisodeCountdown = 8
        countdownTask = Task { [weak self] in
            while let self, let n = self.nextEpisodeCountdown, n > 0 {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                self.nextEpisodeCountdown = n - 1
            }
            if Task.isCancelled { return }
            self?.playNextEpisode()
        }
    }

    // MARK: Tracks

    func refreshTracks() async {
        guard let engine else { return }
        audioTracks = await engine.audioTracks()
        subtitleTracks = await engine.subtitleTracks()
        func names(_ list: [TrackOption]) -> String { list.map { ($0.isSelected ? "*" : "") + $0.name }.joined(separator: ", ") }
        PlaybackErrorText.note("tracks audio=[\(names(audioTracks))] subtitles=[\(names(subtitleTracks))]")
    }

    func selectAudio(_ t: TrackOption) {
        manualAudio = true
        interaction()
        guard let engine else { return }
        // A track the stream carries but this engine can't play (see `needsOtherEngine`): VLC plays it.
        let needsVLC = engine.needsOtherEngine(forAudio: t.id) && VLCSupport.isAvailable
        if !needsVLC { engine.selectAudio(t.id) }
        Task {
            let audio = await engine.trackInfos().audio
            guard self.engine === engine, !isClosed else { return }
            if let info = audio.first(where: { $0.id == t.id }) { chosenAudio = WantedAudio(info, among: audio) }
            if needsVLC, chosenAudio != nil {
                reopenWithVLCForAudio()
                return
            }
            try? await Task.sleep(for: .milliseconds(300))
            await refreshTracks()
        }
    }

    func selectSubtitle(_ t: TrackOption?) {
        manualSubtitle = true
        interaction()
        engine?.selectSubtitle(t?.id)
        Task { try? await Task.sleep(for: .milliseconds(300)); await refreshTracks() }
    }

    // MARK: Ticking (1 s)

    private func startTimer() {
        guard timer == nil else { return }
        // `.common` mode: keeps ticking (position, stall watchdog) while a list in the player is being scrolled.
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        guard let engine, !isClosed else { return }
        // Kept true here too: VLCKit switches the idle timer by itself at every state change of any of its players,
        // also of one that finishes closing after the next has started (the screen could then sleep while playing).
        if UIApplication.shared.isIdleTimerDisabled != keepsScreenAwake { UIApplication.shared.isIdleTimerDisabled = keepsScreenAwake }
        let streaming = isStreaming
        syncEngineState()
        #if os(iOS)
        // The stream reopened for Picture in Picture never showed a picture (or could not be drawn on its layer):
        // the request is dropped, so the window doesn't open by itself much later.
        if let since = pipPendingSince, Date().timeIntervalSince(since) > 20 || engine.pictureInPicture == .unavailable {
            pipPendingSince = nil
            delayNotice = "Picture in picture non è disponibile per questo video"
        }
        #endif
        var t = engine.currentTime
        if let target = seekTarget {
            // Keep showing the target until the engine's clock arrives there (or the seek clearly gave up).
            if abs(t - target.seconds) < 2 || Date().timeIntervalSince(target.at) > 5 { seekTarget = nil } else { t = target.seconds }
        }
        if currentTime != t { currentTime = t }
        let d = engine.duration
        if duration != d { duration = d }

        if streaming {
            let wantsToPlay = !userPaused && !systemPaused && !scrubbing && !pausedInBackground
            if watchdog.tick(nowMs: .nowMs, positionMs: Int64(currentTime * 1000), wantsToPlay: wantsToPlay) {
                handleStall()
                return
            }
            let appVisible: Bool = {
                #if os(iOS)
                return UIApplication.shared.applicationState == .active || engine.isPictureInPictureActive
                #else
                return true
                #endif
            }()
            let externalOutput = (engine as? AVPlayerEngine)?.isExternalPlaybackActive ?? false
            let videoActive = engine.isPlaying && engine.hasVideoTrack && wantsToPlay && appVisible && !externalOutput
            var videoFrozen = false
            if let frames = engine.renderedVideoFrames {
                videoFrozen = videoFreezeWatchdog.tick(nowMs: .nowMs, positionMs: Int64(currentTime * 1000),
                                                       renderedFrames: frames, active: videoActive)
            } else {
                videoFreezeWatchdog.reset()
            }
            if !videoFrozen && videoActive && engine.isVideoRendererStuck {
                videoFrozen = true
            }
            if videoFrozen {
                handleVideoFreeze()
                return
            }
            if engine.isPlaying {
                if audioSwitchUnproven, !(engine is AVPlayerEngine), currentTime > 0 { audioSwitchUnproven = false }
                if vlcLiveUnproven, !(engine is AVPlayerEngine), currentTime > 0 {
                    vlcLiveUnproven = false
                    Self.vlcLiveSources.insert(sourceId)
                }
                if healthySince == nil { healthySince = Date() }
                if let since = healthySince, Date().timeIntervalSince(since) > 30 {
                    retryPolicy.reset()
                    healthySince = .distantFuture
                }
            } else if healthySince != .distantFuture {
                healthySince = nil
            }
        }

        // Also while paused (a stream is open and its connection held): the sleep timer and "Stai ancora
        // guardando?" used to stop counting, so a paused player stayed open, with the screen on, all night.
        // Not while paused in background: nobody is there to answer "Stai ancora guardando?", and a tick can run
        // before `willEnterForeground` when the app wakes up after hours (it would close the player for inactivity).
        // The sleep timer is checked again at the first tick after the return, as it was when the stream was closed.
        if !pausedInBackground, streaming || engine.isPlaying || stillWatchingCountdown != nil || sleepWarning != nil {
            handleSession()
        }
        if showStats {
            var lines = engine.statsLines()
            if let code = lastErrorCode { lines.append("Ultimo errore \(code)") }
            if lines != statsLines { statsLines = lines }
        }

        if !isLive && Date().timeIntervalSince(lastSave) > 10 && currentTime > 5 {
            saveProgress()
        }
        if !isLive && currentTime > 1 { resumeAt = currentTime }
        // Apple TV: the countdown to the next episode starts 25 s before the end. iPhone / iPad: those last minutes
        // only offer a "Prossimo episodio" button (`offersNextEpisode`), the countdown starts when the episode
        // is really over (`handleEnded`).
        #if os(tvOS)
        if nextEpisode != nil, !nextEpisodeDeclined, duration > 120, duration - currentTime < 25, nextEpisodeCountdown == nil, isPlaying {
            startNextEpisodeCountdown()
        }
        #endif
        if isLive, let c = channel, let now = nowProgram, now.endAt < Int64.nowMs, Date().timeIntervalSince(lastEpgReload) > 30 {
            lastEpgReload = Date() // at most every 30 s while the guide has nothing newer
            Task { await loadEpg(for: c) }
        }
    }

    private func handleStall() {
        if !isLive && currentTime > 1 { resumeAt = currentTime }
        // AVPlayer accepted the stream but never showed a frame (segments it can't parse): VLC tries before a retry.
        if let av = engine as? AVPlayerEngine, !av.didPlay, !forceVLC, VLCSupport.isAvailable {
            PlaybackErrorText.record("no frames", context: "AVPlayer stalled before playing, trying VLC")
            teardown()
            let token = startToken
            forceVLC = true
            let waitMs = singleConnection ? 1_500 : 0
            Task { [weak self] in
                if waitMs > 0 { try? await Task.sleep(for: .milliseconds(waitMs)) }
                guard let self, self.startToken == token, !self.isClosed else { return }
                await self.start()
            }
            return
        }
        teardown()
        if giveUpAudioSwitch() { return }
        scheduleRetryOrFail(PlaybackErrors.shared.stalled())
    }

    /// Audio kept advancing while zero new video frames reached the screen: tear down and reconnect (moving off
    /// AVPlayer to VLC when AVPlayer's renderer wedged).
    private func handleVideoFreeze() {
        PlaybackErrorText.record("video frozen", context: "video frames stopped while audio playing")
        if !isLive && currentTime > 1 { resumeAt = currentTime }
        let wasAV = engine is AVPlayerEngine
        teardown()
        if wasAV && !forceVLC && VLCSupport.isAvailable {
            forceVLC = true
        }
        scheduleRetryOrFail(PlaybackErrors.shared.stalled())
    }

    private func saveProgress(finished: Bool = false) {
        guard !isClosed else { return }
        lastSave = Date()
        let pos = Int64((finished ? duration : currentTime) * 1000)
        let dur = Int64(duration * 1000)
        guard pos > 0 else { return }
        switch item {
        case let .movie(m):
            Task { _ = try? await core.library.saveProgress(sourceId: m.sourceId, type: .movie, itemId: m.id, parentId: nil, title: m.name,
                                                            subtitle: m.year.map { String($0.int32Value) }, image: m.poster,
                                                            positionMs: pos, durationMs: dur) }
        case let .episode(s, e, _):
            Task { _ = try? await core.library.saveProgress(sourceId: e.sourceId, type: .episode, itemId: e.id, parentId: s.id, title: s.name,
                                                            subtitle: "S\(e.season)·E\(e.number) — \(e.title)", image: e.image ?? s.cover,
                                                            positionMs: pos, durationMs: dur) }
        default:
            break
        }
    }

    private func loadEpg(for channel: Channel) async {
        let now = Int64.nowMs
        let list = (try? await core.epg.programs(channel: channel, from: now - 3600_000, to: now + 6 * 3600_000)) ?? []
        guard self.channel?.id == channel.id else { return }
        nowProgram = list.first { $0.isLive(now: now) }
        nextProgram = list.first { $0.startAt >= (nowProgram?.endAt ?? now) }
    }

    // MARK: Session timer ("Stai ancora guardando?" + sleep timer)

    /// Every touch, remote press, zap or menu action.
    func interaction() {
        session?.onInteraction(nowMs: .nowMs)
        if stillWatchingCountdown != nil { stillWatchingCountdown = nil }
    }

    private func handleSession() {
        guard let session else { return }
        let now = Int64.nowMs
        let state = session.tick(nowMs: now)
        if let ask = state as? SessionStateAskStillWatching {
            stillWatchingCountdown = Int(ask.secondsLeft)
            sleepWarning = nil
        } else if let warn = state as? SessionStateSleepWarning {
            sleepWarning = Int(warn.secondsLeft)
            stillWatchingCountdown = nil
        } else if let stop = state as? SessionStateStop {
            stopMessage = stop.reason == StopReason.inactivity
                ? "Riproduzione interrotta per inattività"
                : "Timer di spegnimento terminato"
            stillWatchingCountdown = nil
            sleepWarning = nil
            close()
            shouldDismiss = true
            return
        } else {
            stillWatchingCountdown = nil
            sleepWarning = nil
        }
        if let ms = session.sleepRemainingMs(nowMs: now)?.int64Value {
            sleepRemainingText = "Spegnimento tra \(Fmt.duration(seconds: Int(ms / 1000)))"
        } else {
            sleepRemainingText = nil
        }
    }

    func continueWatching() { interaction() }

    func exitFromPrompt() {
        close()
        shouldDismiss = true
    }

    /// nil = off.
    func setSleepTimer(minutes: Int?) {
        interaction()
        if let minutes { session?.setSleepTimer(minutes: Int32(minutes), nowMs: .nowMs) } else { session?.cancelSleep() }
        sleepWarning = nil
        handleSession()
    }

    var canSleepAtProgramEnd: Bool { isLive && nowProgram != nil }

    func sleepAtProgramEnd() {
        interaction()
        guard let end = nowProgram?.endAt else { return }
        session?.setSleepAt(epochMs: end)
        handleSession()
    }

    func extendSleep() {
        session?.extendSleep(minutes: 15, nowMs: .nowMs)
        sleepWarning = nil
        interaction()
    }

    func cancelSleep() {
        session?.cancelSleep()
        sleepWarning = nil
        sleepRemainingText = nil
        interaction()
    }

    // MARK: Buffer advisor

    private func handleBufferStall() {
        if scrubbing { return } // waiting for preview frames is not a stall
        let advisor = advisorFor(settings?.bufferMode ?? .large)
        if advisor.onStall(nowMs: .nowMs) {
            // Applied on the next start/retry.
            bufferBanner = true
            bannerTask?.cancel()
            bannerTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                self?.bufferBanner = false
            }
        }
    }

    // MARK: Tracks (automatic selection)

    /// The engine is ready, or its track list changed afterwards (streams that show up late): select again and
    /// refresh the lists. Only the latest run counts.
    private func tracksChanged() {
        tracksTask?.cancel()
        tracksTask = Task { [weak self] in await self?.autoSelectTracks() }
    }

    private func autoSelectTracks() async {
        guard let engine else { return }
        if let settings {
            let (audio, subs) = await engine.trackInfos()
            let current = await engine.audioTracks().first(where: \.isSelected)?.id
            guard !Task.isCancelled, self.engine === engine, !isClosed else { return }
            let languages = Locale.preferredLanguages
            var chosen = audio.first { $0.id == current } ?? audio.first(where: \.isDefault)
            // The track wanted from before this engine opened (the user's choice, kept across retries and engine
            // changes) comes first; otherwise the preferred language, unless the user chose by hand.
            var target: TrackInfo?
            if let pending = pendingAudio {
                let deadline = pending.deadline ?? Date().addingTimeInterval(6)
                pendingAudio?.deadline = deadline
                target = pendingAudio?.match(in: audio)
                if target != nil || Date() >= deadline { pendingAudio = nil } // found, or it isn't coming
            } else if !manualAudio {
                target = Tracks.shared.pickAudio(tracks: audio, settings: settings, deviceLanguages: languages)
            }
            if let target {
                if !engine.needsOtherEngine(forAudio: target.id) {
                    if target.id != current { engine.selectAudio(target.id) }
                    chosen = target
                } else if VLCSupport.isAvailable, !audioSwitchFailed, manualAudio || canLeaveAVPlayer(engine, playing: chosen) {
                    chosenAudio = WantedAudio(target, among: audio)
                    reopenWithVLCForAudio()
                    return
                }
            }
            if !manualSubtitle, !subs.isEmpty {
                let pick = Tracks.shared.pickSubtitle(tracks: subs, selectedAudio: chosen, settings: settings, deviceLanguages: languages)
                engine.selectSubtitle(pick?.id)
            }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, self.engine === engine, !isClosed else { return }
        }
        await refreshTracks()
        // The wanted track isn't listed (yet): look again once the wait for it is over.
        if let deadline = pendingAudio?.deadline {
            try? await Task.sleep(for: .seconds(max(0.5, deadline.timeIntervalSinceNow + 0.5)))
            guard !Task.isCancelled, self.engine === engine, !isClosed, pendingAudio != nil else { return }
            await autoSelectTracks()
        }
    }

    /// AVPlayer is the only engine with AirPlay and Picture in Picture: the automatic selection moves the stream
    /// to VLC only when the audio AVPlayer plays is known to be in another language (a stream without a language
    /// tag may well be the right one), and never while AirPlay or Picture in Picture is in use. A choice made by
    /// hand always does.
    private func canLeaveAVPlayer(_ engine: PlayerEngine, playing: TrackInfo?) -> Bool {
        guard let av = engine as? AVPlayerEngine else { return true }
        guard let playing, Tracks.shared.languageOf(track: playing) != nil else { return false }
        if av.isExternalPlaybackActive { return false }
        #if os(iOS)
        if av.isPictureInPictureActive { return false }
        #endif
        return true
    }

    /// Reopens the stream with VLC to play `chosenAudio`, a track AVPlayer lists but can't play.
    private func reopenWithVLCForAudio() {
        PlaybackErrorText.note("audio track not playable by AVPlayer: reopening with VLC")
        audioSwitchUnproven = true
        forceVLC = true
        if !isLive && currentTime > 1 { resumeAt = currentTime }
        Task { await start() }
    }

    /// VLC was opened only for an audio track and can't play this stream: back to AVPlayer and the audio it has.
    private func giveUpAudioSwitch() -> Bool {
        guard audioSwitchUnproven, let engine, !(engine is AVPlayerEngine) else { return false }
        PlaybackErrorText.note("VLC failed after an audio switch: back to AVPlayer")
        audioSwitchUnproven = false
        audioSwitchFailed = true
        chosenAudio = nil
        pendingAudio = nil
        forceVLC = false
        Task { await start() }
        return true
    }

    /// New content (zap, next episode): its tracks are chosen from scratch, like on Android.
    private func resetTrackChoices() {
        manualAudio = false
        manualSubtitle = false
        chosenAudio = nil
        pendingAudio = nil
        audioSwitchUnproven = false
        audioSwitchFailed = false
    }

    // MARK: Audio / subtitle sync

    private var contentKey: String {
        switch item {
        case let .live(c, _), let .catchup(c, _):
            return PlayerPreferences.companion.contentKey(sourceId: c.sourceId, type: "LIVE", id: c.id)
        case let .movie(m):
            return PlayerPreferences.companion.contentKey(sourceId: m.sourceId, type: "MOVIE", id: m.id)
        case let .episode(_, e, _):
            return PlayerPreferences.companion.contentKey(sourceId: e.sourceId, type: "EPISODE", id: e.id)
        }
    }

    private func loadDelays() async {
        let key = contentKey
        guard delaysKey != key else { return }
        delaysKey = key
        audioDelayMs = (try? await core.playerPreferences.audioDelayMs(contentKey: key))?.int64Value ?? 0
        subtitleDelayMs = (try? await core.playerPreferences.subtitleDelayMs(contentKey: key))?.int64Value ?? 0
    }

    func setAudioDelay(_ ms: Int64) { applyDelays(audio: min(3000, max(-3000, ms)), subtitle: subtitleDelayMs) }
    /// Subtitle style changed from the player: applied to the engine now and saved as the default.
    func updateSubtitleStyle(scale: Float? = nil, color: SubtitleColor? = nil, background: SubtitleBackground? = nil) {
        guard let s = settings else { return }
        let st = s.subtitleStyle
        let style = st.doCopy(scale: scale ?? st.scale, color: color ?? st.color, background: background ?? st.background,
                              edge: st.edge, bottomMarginPercent: st.bottomMarginPercent)
        let updated = s.doCopy(stillWatchingAfterHours: s.stillWatchingAfterHours, bufferMode: s.bufferMode,
                               preferredAudioLanguages: s.preferredAudioLanguages, preferredSubtitleLanguage: s.preferredSubtitleLanguage,
                               subtitleMode: s.subtitleMode, subtitleStyle: style, showStatsOverlay: s.showStatsOverlay)
        settings = updated
        engine?.subtitleStyle = style
        let core = self.core
        Task { try? await core.playerPreferences.save(settings: updated) }
    }

    func setSubtitleDelay(_ ms: Int64) { applyDelays(audio: audioDelayMs, subtitle: min(10_000, max(-10_000, ms))) }

    private func applyDelays(audio: Int64, subtitle: Int64) {
        interaction()
        guard let engine else { return }
        if engine.supportsDelays {
            audioDelayMs = audio
            subtitleDelayMs = subtitle
            engine.setDelays(audioMs: audio, subtitleMs: subtitle)
            persistDelays()
        } else if audio != 0 || subtitle != 0 {
            if VLCSupport.isAvailable {
                // AVPlayer has no offset API: reopen the same stream with the VLC engine.
                audioDelayMs = audio
                subtitleDelayMs = subtitle
                persistDelays()
                delayNotice = "Per regolare la sincronizzazione uso il lettore avanzato"
                forceVLC = true
                if !isLive && currentTime > 1 { resumeAt = currentTime }
                Task { await start() }
            } else {
                // Never fake it.
                delayNotice = "La sincronizzazione non è supportata per questo stream"
            }
        } else {
            audioDelayMs = 0
            subtitleDelayMs = 0
            persistDelays()
        }
    }

    private func persistDelays() {
        let key = contentKey
        let a = audioDelayMs, s = subtitleDelayMs
        Task {
            _ = try? await core.playerPreferences.setAudioDelayMs(contentKey: key, ms: a)
            _ = try? await core.playerPreferences.setSubtitleDelayMs(contentKey: key, ms: s)
        }
    }

    // MARK: App lifecycle

    private func observeLifecycle() {
        let nc = NotificationCenter.default
        lifecycleObservers = [
            nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.didEnterBackground() }
            },
            nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.willEnterForeground() }
            },
        ]
    }

    private func didEnterBackground() {
        // Also with no engine yet (the first start still resolving, waiting for the lease, probing): that start
        // used to go on and open its stream with the app already in background.
        guard !isClosed else { return }
        #if os(iOS)
        if let av = engine as? AVPlayerEngine, av.isPictureInPictureActive || av.isExternalPlaybackActive { return }
        if engine?.isPictureInPictureActive == true { return } // the advanced player's Picture in Picture
        // iPhone / iPad: a stream that is loaded stays loaded and is only paused.
        if pauseForBackground() { return }
        // The countdown at the end of an episode would open the next one with the app in background: it starts
        // again when the app is back.
        if nextEpisodeCountdown != nil {
            countdownTask?.cancel()
            nextEpisodeCountdown = nil
        }
        #endif
        // No PiP/AirPlay: nobody is watching, free the connection.
        PlaybackErrorText.note("app in background: stream closed")
        reopenPaused = userPaused && isVod
        saveProgress()
        if !isLive && currentTime > 1 { resumeAt = currentTime }
        cancelPendingRetry()
        zapTask?.cancel()
        startToken += 1
        teardown()
        suspendedInBackground = true
        holdBackgroundUntilStreamClosed()
    }

    #if os(iOS)
    /// App in background without Picture in Picture or AirPlay: playback is paused and the stream stays loaded, so
    /// coming back continues from the same frame with no reload (it used to be closed and opened again). False
    /// when there is nothing loaded to keep (still opening, waiting for a retry, an error or "busy" screen, the
    /// episode already over): those go the old way.
    private func pauseForBackground() -> Bool {
        // Keep only AVPlayer paused in background: MobileVLCKit's OpenGL/VideoToolbox surface is invalidated when
        // iOS suspends the app, which resumes audio-only with a frozen picture on return. Closing VLC frees the
        // 1-connection slot immediately and reopens cleanly at `resumeAt` when returning to foreground.
        guard let engine, engine is AVPlayerEngine, isStreaming, busy == nil, !itemEnded, !engine.hasFailed else { return false }
        if scrubbing { endScrub(at: nil) } // never left silenced in preview mode
        // The position of this very moment, not of the last tick: it is what gets saved and reopened.
        if seekTarget == nil, engine.currentTime > 0 { currentTime = engine.currentTime }
        saveProgress()
        // If the paused stream doesn't survive (connection dropped while away), the retry reopens it here.
        if !isLive && currentTime > 1 { resumeAt = currentTime }
        backgroundPause = (resume: !userPaused && !systemPaused, since: Date())
        // An automatic track selection still running could reopen the stream (another engine for the audio): it
        // is done again when the app is back.
        tracksTask?.cancel()
        // AVPlayer pauses a video by itself in background, VLC plays on: both are paused here, on purpose.
        engine.pause()
        lastTransportAction = Date()
        externalChangeSince = nil
        watchdog.reset()
        setBuffering(false)
        let keepMs = BackgroundPause.shared.keepLoadedMs(isLive: isLive)
        PlaybackErrorText.note("app in background: paused, stream kept loaded (up to \(keepMs / 1000) s)")
        // Past the time the shared rule allows, the stream is closed. iOS normally suspends the app long before
        // (nothing runs then): in that case `willEnterForeground` does it, on return.
        backgroundCloseTask?.cancel()
        backgroundCloseTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(keepMs))
            guard !Task.isCancelled, let self, !self.isClosed else { return }
            self.closeStreamPausedInBackground("away for more than \(keepMs / 1000) s")
        }
        return true
    }

    /// The stream paused in background can't stay loaded any longer (away too long, or its engine failed): closed
    /// as the background always did, and `willEnterForeground` opens it again at the same position.
    private func closeStreamPausedInBackground(_ why: String) {
        guard let pause = backgroundPause else { return }
        backgroundPause = nil
        backgroundCloseTask?.cancel()
        backgroundCloseTask = nil
        PlaybackErrorText.note("stream paused in background closed: \(why)")
        reopenPaused = !pause.resume && isVod
        if !isLive && currentTime > 1 { resumeAt = currentTime }
        cancelPendingRetry()
        startToken += 1
        teardown()
        suspendedInBackground = true
        holdBackgroundUntilStreamClosed()
    }

    /// Back in foreground with the stream still loaded: plays on from where it was paused (or stays paused, when
    /// the user had paused it). Nothing is reloaded.
    private func resumeAfterBackgroundPause(_ engine: PlayerEngine, play: Bool, awayMs: Int64) {
        PlaybackErrorText.note("app back in foreground after \(awayMs / 1000) s: \(play ? "playing on" : "still paused"), stream not reloaded")
        // Coming back is the user being there: the time away is not inactivity ("Stai ancora guardando?").
        interaction()
        // The position stood still on purpose: not a stall, not a pause from outside the app.
        watchdog.reset()
        lastTransportAction = Date()
        externalChangeSince = nil
        // Still interrupted (a phone call going on): the end of the interruption resumes it.
        if play, !userPaused, !systemPaused {
            try? AVAudioSession.sharedInstance().setActive(true) // the system deactivates it while the app is suspended
            engine.play()
        }
        tracksChanged()
        syncEngineState()
    }
    #endif

    /// VLC closes its stream on another thread: without this the app can be suspended first, with the provider
    /// connection still open. Ends as soon as the stream is closed (at most 5 s), or when the system says so.
    private func holdBackgroundUntilStreamClosed() {
        guard let pending = Self.teardownDone else { return }
        let hold = BackgroundHold()
        hold.id = UIApplication.shared.beginBackgroundTask(withName: "player-teardown") { hold.end() }
        Task {
            await pending.value
            hold.end()
        }
    }

    /// A background task that is always ended exactly once, whatever happens to the player in the meantime.
    @MainActor private final class BackgroundHold {
        var id = UIBackgroundTaskIdentifier.invalid
        func end() {
            guard id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
    }

    private func willEnterForeground() {
        #if os(iOS)
        if let pause = backgroundPause, !isClosed {
            let awayMs = Int64(Date().timeIntervalSince(pause.since) * 1000)
            if let engine, isStreaming, !engine.hasFailed, BackgroundPause.shared.resumesInPlace(isLive: isLive, awayMs: awayMs) {
                backgroundPause = nil
                backgroundCloseTask?.cancel()
                backgroundCloseTask = nil
                resumeAfterBackgroundPause(engine, play: pause.resume, awayMs: awayMs)
                return
            }
            // Away for too long (films: the provider's connection is not held for hours; live: too far behind):
            // closed now and opened again below, at the same position (live: at the live edge).
            closeStreamPausedInBackground("away for \(awayMs / 1000) s")
        }
        #endif
        guard suspendedInBackground, !isClosed else { return }
        suspendedInBackground = false
        // Like Android: an error screen stays as it is (no connection opened behind the user's back);
        // "Riprova" restarts on request.
        if failure != nil { return }
        #if os(iOS)
        // The episode ended and its countdown was stopped by the background: it starts again, nothing to reopen.
        if itemEnded, nextEpisode != nil, !nextEpisodeDeclined {
            startNextEpisodeCountdown()
            return
        }
        #endif
        PlaybackErrorText.note("app back in foreground: reopening the stream")
        let paused = reopenPaused
        reopenPaused = false
        Task {
            await start()
            // start() opens playing; a film the user had paused stays paused at its position.
            guard paused, !isClosed, let engine, failure == nil else { return }
            engine.pause()
            userPaused = true
            isPlaying = false
            setBuffering(false)
            lastTransportAction = Date()
            externalChangeSince = nil
            PlaybackErrorText.note("app back in foreground: kept paused")
        }
    }

    // MARK: Audio session (calls, Siri, alarms, headphones)

    private func observeAudioSession() {
        let nc = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        lifecycleObservers += [
            nc.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: .main) { [weak self] note in
                let info = note.userInfo ?? [:]
                guard let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                      let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
                let options = AVAudioSession.InterruptionOptions(rawValue: info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
                #if os(iOS)
                // Not a call or an alarm: the system's late notice that it deactivated the audio session while the
                // app was suspended. It arrives when the app is back and has no "ended": taken as an interruption,
                // it would pause the stream that was just resumed, for good.
                if type == .began, let reason = info[AVAudioSessionInterruptionReasonKey] as? UInt,
                   AVAudioSession.InterruptionReason(rawValue: reason) == .appWasSuspended { return }
                #endif
                MainActor.assumeIsolated { self?.audioInterruption(began: type == .began, shouldResume: options.contains(.shouldResume)) }
            },
            nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: .main) { [weak self] note in
                guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                      AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
                MainActor.assumeIsolated { self?.audioRouteLost() }
            },
        ]
    }

    /// Incoming call / Siri / alarm: pause (the system already silenced us); resume afterwards when allowed.
    private func audioInterruption(began: Bool, shouldResume: Bool) {
        guard !isClosed, let engine else { return }
        if began {
            guard !systemPaused else { return }
            resumeAfterInterruption = !userPaused
            systemPaused = true
            engine.pause()
            watchdog.reset() // a paused stream is not a stalled one
        } else {
            guard systemPaused else { return }
            systemPaused = false
            if shouldResume && resumeAfterInterruption && pausedInBackground {
                // The interruption ended with the app still in background: it plays again when the app is back.
                #if os(iOS)
                backgroundPause?.resume = true
                #endif
            } else if shouldResume && resumeAfterInterruption {
                try? AVAudioSession.sharedInstance().setActive(true)
                engine.play()
            } else {
                userPaused = true // stays paused until the user presses play
            }
            resumeAfterInterruption = false
            watchdog.reset()
        }
        syncEngineState()
    }

    /// Headphones / Bluetooth / AirPlay speaker went away: pause instead of playing out loud (Apple HIG).
    private func audioRouteLost() {
        guard !isClosed, let engine, !userPaused else { return }
        engine.pause()
        userPaused = true
        watchdog.reset()
        syncEngineState()
    }

    private final class OnceFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var fired = false
        func fire() -> Bool { lock.withLock { if fired { return false }; fired = true; return true } }
    }

    private static func onMain(_ work: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { work() }
        } else {
            DispatchQueue.main.async { work() }
        }
    }
}

/// An audio track described by what stays true when the stream is reopened (track ids differ between engines
/// and between two openings): the stream's PID, its language, its place among the audio tracks.
struct WantedAudio {
    let pid: Int?
    let language: String?
    let position: Int
    /// Until when to wait for a track in `language` before settling for the one at `position`.
    var deadline: Date?

    init(_ track: TrackInfo, among tracks: [TrackInfo]) {
        pid = track.id.hasPrefix(MuxedAudioProbe.idPrefix) ? Int(track.id.dropFirst(MuxedAudioProbe.idPrefix.count)) : nil
        language = Tracks.shared.languageOf(track: track)
        position = tracks.firstIndex { $0.id == track.id } ?? 0
    }

    /// nil while the track isn't listed yet (VLC adds the streams of an MPEG-TS as their data arrives).
    func match(in tracks: [TrackInfo]) -> TrackInfo? {
        // VLC numbers the streams of an MPEG-TS by their PID.
        if let pid, let same = tracks.first(where: { $0.id == String(pid) || $0.id == MuxedAudioProbe.idPrefix + String(pid) }) { return same }
        if let language {
            let same = tracks.filter { Tracks.shared.languageOf(track: $0) == language }
            if same.count == 1 { return same[0] }
            if position < tracks.count, same.contains(where: { $0.id == tracks[position].id }) { return tracks[position] }
            if let first = same.first { return first }
            if let deadline, Date() < deadline { return nil }
        }
        return position < tracks.count ? tracks[position] : nil
    }
}
