import AVFoundation
import AVKit
import UIKit
import Shared

final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

@MainActor
final class AVPlayerEngine: NSObject, PlayerEngine {
    let player = AVPlayer()
    private let layerView = PlayerLayerView()
    #if os(iOS)
    private(set) var pipController: AVPictureInPictureController?
    private var pipRestoring = false
    /// From "will start" until "did stop" / "failed": covers the moment the app goes to background while the
    /// automatic PiP animation is still running (`isPictureInPictureActive` is not true yet).
    private var pipEngaged = false
    /// Called when the user closes PiP without returning to the app (must tear down).
    var onPictureInPictureClosed: (() -> Void)?
    var isPictureInPictureActive: Bool { pipEngaged || (pipController?.isPictureInPictureActive ?? false) }
    var pictureInPicture: PictureInPictureSupport { pipController == nil ? .unavailable : .ready }
    /// AVPlayer's layer is always one Picture in Picture can show: nothing to ask for.
    var rendersForPictureInPicture = false
    var onPictureInPictureReady: (() -> Void)?
    func startPictureInPicture() { pipController?.startPictureInPicture() }
    /// Dropping the item (`stop`) ends it by itself.
    func endPictureInPicture() {}
    #endif
    private var statusObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?
    private var observers: [NSObjectProtocol] = []
    private var pendingStart: Double = 0
    private var failedReported = false
    private(set) var hasFailed = false
    /// The current item has really played (time advanced): failures after that are network/server problems,
    /// before that AVFoundation may simply be unable to open this stream (the view model then tries VLC).
    private(set) var didPlay = false
    /// Opening timeout + the one-off "is the picture/sound really decoded?" check of the current item.
    private var checksTask: Task<Void, Never>?

    var onEnded: (() -> Void)?
    var onError: ((EngineFailure) -> Void)?
    var onReady: (() -> Void)?
    var onStall: (() -> Void)?
    var onStateChange: (() -> Void)?
    var onTracksChanged: (() -> Void)?
    /// False when VLC already failed on this stream: tracks only VLC could play are then left out of the list.
    var listsUnplayableAudio = true
    /// False on 1-connection IPTV sources: never fire a parallel HTTP request to the live stream URL (`MuxedAudioProbe`)
    /// while AVPlayer already holds the account's single connection slot.
    var allowsExtraProbes = true
    /// Continuous video health (catches lost layer or sustained video frame drops while audio keeps playing).
    private var layerUnreadySeconds = 0
    private var lastDroppedVideoFrames = 0
    private var heavyDropStreakSeconds = 0
    private(set) var isVideoRendererStuck = false
    /// The stream being played (headers and container for the muxed-audio probe).
    private var stream: PlayableStream?
    /// The channel's audio streams found inside its HLS segments (empty: none looked for, or a single one).
    private var muxedAudio: [TrackInfo] = []
    private var muxedTask: Task<Void, Never>?
    /// Ids of the listed audio tracks AVPlayer can't play (refreshed with every listing).
    private var unplayableAudio = Set<String>()
    var bufferProfile: BufferProfile?
    var subtitleStyle: SubtitleStyle? {
        // Changed from the player's subtitle menu: restyle the current item live.
        didSet { if let s = subtitleStyle, let item = player.currentItem { item.textStyleRules = Self.textStyleRules(s) } }
    }
    /// AVPlayer has no audio/subtitle offset API.
    let supportsDelays = false
    func setDelays(audioMs: Int64, subtitleMs: Int64) {}

    override init() {
        super.init()
        layerView.backgroundColor = .black
        layerView.playerLayer.player = player
        layerView.playerLayer.videoGravity = .resizeAspect
        player.allowsExternalPlayback = true
        player.automaticallyWaitsToMinimizeStalling = true
        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in
                guard let self else { return }
                if self.player.timeControlStatus == .playing, self.player.currentItem != nil { self.didPlay = true }
                self.onStateChange?()
            }
        }
        #if os(iOS)
        if AVPictureInPictureController.isPictureInPictureSupported() {
            let pip = AVPictureInPictureController(playerLayer: layerView.playerLayer)
            pip?.canStartPictureInPictureAutomaticallyFromInline = true
            pip?.delegate = self
            pipController = pip
        }
        #endif
    }

    var view: UIView { layerView }
    var isPlaying: Bool { player.timeControlStatus == .playing }
    var isBuffering: Bool { player.timeControlStatus == .waitingToPlayAtSpecifiedRate }
    var isPaused: Bool { !scrubbing && player.currentItem?.status == .readyToPlay && player.timeControlStatus == .paused }
    var isExternalPlaybackActive: Bool { player.isExternalPlaybackActive }
    var hasVideoTrack: Bool {
        player.currentItem?.tracks.contains { $0.assetTrack?.mediaType == .video } ?? false
    }
    var currentTime: Double {
        let t = player.currentTime().seconds
        return t.isFinite ? t : 0
    }
    var duration: Double {
        guard let d = player.currentItem?.duration.seconds, d.isFinite else { return 0 }
        return d
    }

    func load(_ stream: PlayableStream, startAt: Double, title: String, subtitle: String?) {
        stop()
        hasFailed = false
        failedReported = false
        didPlay = false
        isVideoRendererStuck = false
        layerUnreadySeconds = 0
        lastDroppedVideoFrames = 0
        heavyDropStreakSeconds = 0
        self.stream = stream
        guard let url = PlaybackURL.make(stream.url) else {
            report(EngineFailure(message: "Indirizzo dello stream non valido"))
            return
        }
        var options: [String: Any] = [:]
        if !stream.headers.isEmpty { options["AVURLAssetHTTPHeaderFieldsKey"] = stream.headers }
        if let mime = EngineRouting.overrideMIME(for: stream, url: url) { options[AVURLAssetOverrideMIMETypeKey] = mime }
        let item = AVPlayerItem(asset: AVURLAsset(url: url, options: options.isEmpty ? nil : options))
        // Buffer profile from the shared BufferAdvisor (0 = let AVFoundation decide).
        item.preferredForwardBufferDuration = bufferProfile?.appleForwardBufferSec ?? (stream.isLive ? 6 : 0)
        player.automaticallyWaitsToMinimizeStalling = true
        if let style = subtitleStyle { item.textStyleRules = Self.textStyleRules(style) }
        #if os(tvOS)
        item.externalMetadata = Self.metadata(title: title, subtitle: subtitle)
        #endif
        pendingStart = startAt
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in self?.statusChanged(item) }
        }
        let nc = NotificationCenter.default
        // The hop to the main actor can land after `stop()` (or after the next `load`): an item that is no longer
        // the current one has nothing to report.
        observers = [
            nc.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self, weak item] _ in
                Task { @MainActor in
                    guard let self, let item, item === self.player.currentItem else { return }
                    self.onEnded?()
                }
            },
            nc.addObserver(forName: .AVPlayerItemPlaybackStalled, object: item, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.onStall?() }
            },
            nc.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self, weak item] note in
                let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError
                Task { @MainActor in
                    guard let self, let item, item === self.player.currentItem else { return }
                    self.report(self.failure(for: item, error: error))
                }
            },
        ]
        player.replaceCurrentItem(with: item)
        player.play()
        startChecks(for: item)
    }

    /// Two things AVPlayer doesn't report as errors:
    /// - a stream it can't parse sometimes never leaves `.unknown` (raw MPEG-TS over HTTP, odd servers):
    ///   after 10 s without becoming ready it counts as a failure, so VLC gets a chance at once;
    /// - a codec it can't decode inside a container it can open (HEVC tagged "hev1", MPEG-2 video, MP2/DTS
    ///   audio): it "plays" with a black picture or no sound. Once the clock has run for a few seconds the
    ///   picture must be on screen and at least one audio track must be decodable.
    private func startChecks(for item: AVPlayerItem) {
        checksTask?.cancel()
        checksTask = Task { @MainActor [weak self] in
            var waited = 0, played = 0
            var initialCheckDone = false
            // Keeps monitoring after the initial 3 s decoding check so mid-stream video freezes (lost layer or
            // sustained frame drops while audio continues) are detected and recovered.
            while true {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, self.player.currentItem === item, !self.failedReported else { return }
                if item.status == .unknown {
                    waited += 1
                    if waited >= 10 {
                        self.report(EngineFailure(message: "Lo stream non si apre", neverPlayed: true))
                        return
                    }
                    continue
                }
                guard item.status == .readyToPlay else { return } // .failed is reported by the observer
                if !initialCheckDone {
                    if self.player.timeControlStatus == .playing { played += 1 }
                    guard played >= 3, self.canVerifyDecoding else { continue } // 3 s of real playback, on screen
                    if let problem = self.decodingProblem(item) {
                        self.report(EngineFailure(message: problem, unsupported: true))
                        return
                    }
                    initialCheckDone = true
                    self.lastDroppedVideoFrames = item.accessLog()?.events.last?.numberOfDroppedVideoFrames ?? 0
                    continue
                }
                guard self.player.timeControlStatus == .playing, self.canVerifyDecoding, self.hasVideoTrack else {
                    self.layerUnreadySeconds = 0
                    self.heavyDropStreakSeconds = 0
                    continue
                }
                if !self.layerView.playerLayer.isReadyForDisplay {
                    self.layerUnreadySeconds += 1
                    if self.layerUnreadySeconds >= 5 {
                        self.isVideoRendererStuck = true
                        return
                    }
                } else {
                    self.layerUnreadySeconds = 0
                }
                if let dropped = item.accessLog()?.events.last?.numberOfDroppedVideoFrames, dropped >= 0 {
                    let delta = dropped - self.lastDroppedVideoFrames
                    self.lastDroppedVideoFrames = dropped
                    // Dropping >= 12 frames/sec for 6 consecutive seconds means video output is frozen/hopelessly behind audio.
                    if delta >= 12 {
                        self.heavyDropStreakSeconds += 1
                        if self.heavyDropStreakSeconds >= 6 {
                            self.isVideoRendererStuck = true
                            return
                        }
                    } else {
                        self.heavyDropStreakSeconds = 0
                    }
                }
            }
        }
    }

    /// In background / PiP / AirPlay the local layer legitimately shows nothing: check later.
    private var canVerifyDecoding: Bool {
        #if os(iOS)
        if isPictureInPictureActive { return false }
        #endif
        return UIApplication.shared.applicationState == .active && !player.isExternalPlaybackActive && layerView.window != nil
    }

    /// nil when picture and sound are really being decoded.
    private func decodingProblem(_ item: AVPlayerItem) -> String? {
        let tracks = item.tracks.filter(\.isEnabled).compactMap(\.assetTrack)
        let video = tracks.filter { $0.mediaType == .video }
        let audio = tracks.filter { $0.mediaType == .audio }
        if !video.isEmpty, !layerView.playerLayer.isReadyForDisplay || video.allSatisfy({ !$0.isPlayable }) {
            return "Video non decodificabile"
        }
        if !audio.isEmpty, audio.allSatisfy({ !$0.isPlayable }) {
            return "Audio non decodificabile"
        }
        return nil
    }

    private func statusChanged(_ item: AVPlayerItem) {
        guard item === player.currentItem else { return }
        switch item.status {
        case .readyToPlay:
            if pendingStart > 1 {
                player.seek(to: CMTime(seconds: pendingStart, preferredTimescale: 600))
                pendingStart = 0
            }
            enableSingleAudioTrack(item)
            findMuxedAudio(item)
            onReady?()
        case .failed:
            report(failure(for: item, error: item.error as NSError?))
        default:
            break
        }
    }

    private func report(_ failure: EngineFailure) {
        guard !failedReported else { return }
        failedReported = true
        hasFailed = true
        onError?(failure)
    }

    /// Extracts HTTP status and error codes from the item's error log and NSError chain.
    private func failure(for item: AVPlayerItem, error: NSError?) -> EngineFailure {
        var status: Int?
        if let events = item.errorLog()?.events {
            status = events.reversed().first(where: { $0.errorStatusCode >= 400 && $0.errorStatusCode < 600 })?.errorStatusCode
        }
        var unsupported = false
        var chain: [NSError] = []
        var current = error
        while let e = current, chain.count < 5 {
            chain.append(e)
            current = e.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        for e in chain {
            if e.domain == "CoreMediaErrorDomain" {
                switch e.code {
                case -12938: status = status ?? 404
                case -12660: status = status ?? 403
                case -12937: status = status ?? 401
                case -12847, -12848, -12927, -12642: unsupported = true
                default: break
                }
            }
            // VideoToolbox: bad / unsupported / broken video data.
            if e.domain == NSOSStatusErrorDomain, [-12909, -12910, -12911, -12906].contains(e.code) { unsupported = true }
            if e.domain == AVFoundationErrorDomain {
                // decodeFailed, fileFormatNotRecognized, fileFailedToParse, decoderNotFound,
                // operationNotSupportedForAsset, incompatibleAsset, serverIncorrectlyConfigured (no byte ranges).
                if [-11821, -11828, -11829, -11833, -11838, -11848, -11850].contains(e.code) { unsupported = true }
            }
        }
        let message = error?.localizedFailureReason ?? error?.localizedDescription ?? "Impossibile riprodurre questo contenuto"
        return EngineFailure(message: message, httpStatus: status, nsError: chain.first { $0.domain == NSURLErrorDomain } ?? error,
                             unsupported: unsupported, neverPlayed: !didPlay)
    }

    func play() { player.play() }
    func pause() { player.pause() }

    func seek(to seconds: Double) {
        player.seek(to: CMTime(seconds: max(0, seconds), preferredTimescale: 600),
                    toleranceBefore: CMTime(seconds: 0.5, preferredTimescale: 600),
                    toleranceAfter: CMTime(seconds: 0.5, preferredTimescale: 600))
    }

    // MARK: Scrubbing (preview while dragging)

    private var scrubbing = false
    private var scrubResume = false
    private var scrubSeeking = false
    private var scrubTarget: Double?
    /// Bumped on every start/end, so the completion of a seek from an older drag is ignored.
    private var scrubGeneration = 0

    func scrub(to seconds: Double) {
        guard player.currentItem != nil else { return }
        if !scrubbing {
            scrubbing = true
            scrubGeneration += 1
            scrubResume = player.timeControlStatus != .paused
            player.pause() // the paused layer still shows each frame the seeks land on
        }
        scrubTarget = max(0, seconds)
        nextScrubFrame()
    }

    private func nextScrubFrame() {
        guard scrubbing, !scrubSeeking, let target = scrubTarget else { return }
        scrubTarget = nil
        scrubSeeking = true
        let generation = scrubGeneration
        // Nearest key frame within ±0.2 % of the duration (1–15 s): far fewer bytes per frame than an exact seek.
        let tolerance = CMTime(seconds: min(15, max(1, duration * 0.002)), preferredTimescale: 600)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.scrubGeneration == generation else { return }
                self.scrubSeeking = false
                self.nextScrubFrame()
            }
        }
    }

    func endScrub() {
        guard scrubbing else { return }
        scrubbing = false
        scrubGeneration += 1
        scrubSeeking = false
        scrubTarget = nil
        if scrubResume { player.play() }
    }

    func stop() {
        if scrubbing { scrubbing = false; scrubGeneration += 1; scrubSeeking = false; scrubTarget = nil }
        checksTask?.cancel()
        checksTask = nil
        isVideoRendererStuck = false
        layerUnreadySeconds = 0
        lastDroppedVideoFrames = 0
        heavyDropStreakSeconds = 0
        muxedTask?.cancel()
        muxedTask = nil
        muxedAudio = []
        unplayableAudio = []
        player.pause()
        statusObservation?.invalidate()
        statusObservation = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        if let asset = player.currentItem?.asset { asset.cancelLoading() }
        player.replaceCurrentItem(with: nil)
    }

    /// AVPlayer closes synchronously and cheaply.
    func stopAndWait() -> Task<Void, Never>? {
        stop()
        return nil
    }

    // MARK: Stats

    func statsLines() -> [String] {
        guard let item = player.currentItem else { return ["Nessuno stream"] }
        var lines: [String] = []
        let size = item.presentationSize
        lines.append("Risoluzione  \(Int(size.width))×\(Int(size.height))")
        if let e = item.accessLog()?.events.last {
            lines.append(String(format: "Bitrate      %.2f Mb/s (indicato)", e.indicatedBitrate / 1_000_000))
            lines.append(String(format: "Rete         %.2f Mb/s (osservato)", e.observedBitrate / 1_000_000))
            lines.append("Blocchi      \(e.numberOfStalls)")
            lines.append("Frame persi  \(e.numberOfDroppedVideoFrames)")
        }
        let now = player.currentTime().seconds
        if let range = item.loadedTimeRanges.last?.timeRangeValue, now.isFinite {
            let end = (range.start + range.duration).seconds
            lines.append(String(format: "Buffer       %.1f s", max(0, end - now)))
        }
        lines.append("Profilo      \(bufferProfile?.name ?? "automatico")")
        lines.append("Motore       AVPlayer")
        return lines
    }

    // MARK: Subtitle style

    private static func textStyleRules(_ style: SubtitleStyle) -> [AVTextStyleRule] {
        var attrs: [String: Any] = [
            kCMTextMarkupAttribute_RelativeFontSize as String: NSNumber(value: Double(style.scale) * 100),
        ]
        let fg: [Double] = style.color == SubtitleColor.yellow ? [1, 1, 0, 1] : [1, 1, 1, 1]
        attrs[kCMTextMarkupAttribute_ForegroundColorARGB as String] = [fg[3], fg[0], fg[1], fg[2]]
        switch style.background {
        case SubtitleBackground.opaque: attrs[kCMTextMarkupAttribute_BackgroundColorARGB as String] = [1.0, 0, 0, 0]
        case SubtitleBackground.semiTransparent: attrs[kCMTextMarkupAttribute_BackgroundColorARGB as String] = [0.5, 0, 0, 0]
        default: attrs[kCMTextMarkupAttribute_BackgroundColorARGB as String] = [0.0, 0, 0, 0]
        }
        switch style.edge {
        case SubtitleEdge.outline: attrs[kCMTextMarkupAttribute_CharacterEdgeStyle as String] = kCMTextMarkupCharacterEdgeStyle_Uniform
        case SubtitleEdge.shadow: attrs[kCMTextMarkupAttribute_CharacterEdgeStyle as String] = kCMTextMarkupCharacterEdgeStyle_DropShadow
        default: attrs[kCMTextMarkupAttribute_CharacterEdgeStyle as String] = kCMTextMarkupCharacterEdgeStyle_None
        }
        return AVTextStyleRule(textMarkupAttributes: attrs).map { [$0] } ?? []
    }

    // MARK: Tracks

    /// Where the audio list comes from. AVFoundation only offers a choice (a media selection group) when the
    /// stream is authored for it: HLS audio renditions, or file tracks that share an alternate group.
    private enum AudioSource {
        /// Media selection options: ids are the option's position ("0", "1", ...).
        case selection(AVMediaSelectionGroup, [AVMediaSelectionOption])
        /// A file with several audio tracks: every one is listed, ids are "track:<track id>". AVFoundation's own
        /// choice covers only the tracks of ONE alternate group; files muxed differently (no group at all, a track
        /// added later outside it, a group per track) would lose languages. Tracks with an option are chosen
        /// through the media selection, the others by enabling just that track.
        case fileTracks([AVPlayerItemTrack], AVMediaSelectionGroup?, [CMPersistentTrackID: AVMediaSelectionOption])
        /// Audio streams muxed in the HLS segments (`MuxedAudioProbe`): AVPlayer plays the first, VLC any. Ids are "pid:<pid>".
        case muxed([TrackInfo])
        case none
    }

    private static let trackPrefix = "track:"

    private func audioSource() async -> AudioSource {
        guard let item = player.currentItem else { return .none }
        let selection = await options(for: .audible)
        let tracks = item.tracks.filter { $0.assetTrack?.mediaType == .audio }
        if tracks.count > 1 {
            var byTrack: [CMPersistentTrackID: AVMediaSelectionOption] = [:]
            for o in selection?.1 ?? [] { if let id = Self.trackID(of: o) { byTrack[id] = o } }
            return .fileTracks(tracks, selection?.0, byTrack)
        }
        if let (group, options) = selection, options.count > 1 { return .selection(group, options) }
        if listsUnplayableAudio, muxedAudio.count > 1 { return .muxed(muxedAudio) }
        if let (group, options) = selection, !options.isEmpty { return .selection(group, options) }
        return .none
    }

    /// Audio tracks in the shared form, the id of the one in use, and the ones this engine can't play itself.
    private func audioState() async -> (infos: [TrackInfo], selectedId: String?) {
        guard let item = player.currentItem else { return ([], nil) }
        var unplayable = Set<String>()
        defer { unplayableAudio = unplayable }
        switch await audioSource() {
        case let .selection(group, options):
            let selected = item.currentMediaSelection.selectedMediaOption(in: group)
            var infos: [TrackInfo] = []
            for (i, o) in options.enumerated() {
                infos.append(await info(i, o, group))
                if !o.isPlayable { unplayable.insert(String(i)) }
            }
            return (infos, options.firstIndex { $0 == selected }.map(String.init))
        case let .fileTracks(tracks, group, optionByTrack):
            let assetTracks = tracks.compactMap(\.assetTrack)
            // The file's default: the selection group's, else the first track the file marks as enabled.
            var defaultTrack = assetTracks.first { group?.defaultOption != nil && optionByTrack[$0.trackID] == group?.defaultOption }?.trackID
            if defaultTrack == nil {
                for track in assetTracks where (try? await track.load(.isEnabled)) == true { defaultTrack = track.trackID; break }
            }
            var infos: [TrackInfo] = []
            for track in assetTracks {
                let id = Self.trackPrefix + String(track.trackID)
                let title = await Self.title(of: track)
                var tag = try? await track.load(.extendedLanguageTag)
                if tag == nil { tag = try? await track.load(.languageCode) }
                let channels = ((try? await track.load(.formatDescriptions)) ?? []).first?.audioStreamBasicDescription?.mChannelsPerFrame ?? 0
                infos.append(TrackInfo(id: id, language: TrackListing.language(tag: tag, title: title), label: title,
                                       channelCount: Int32(channels), isDefault: track.trackID == (defaultTrack ?? assetTracks.first?.trackID),
                                       isForced: false))
                if (try? await track.load(.isPlayable)) == false { unplayable.insert(id) }
            }
            // In use: the selected option's track (its `isEnabled` is not kept up to date by AVPlayer), otherwise
            // the enabled track outside the group.
            var selected = group.flatMap { item.currentMediaSelection.selectedMediaOption(in: $0) }.flatMap(Self.trackID(of:))
            if selected == nil {
                let enabled = tracks.filter(\.isEnabled).compactMap(\.assetTrack?.trackID)
                selected = enabled.first { optionByTrack[$0] == nil } ?? enabled.first
            }
            return (infos, selected.map { Self.trackPrefix + String($0) })
        case let .muxed(tracks):
            // AVPlayer plays the first one; the others need VLC.
            tracks.dropFirst().forEach { unplayable.insert($0.id) }
            return (tracks, tracks.first?.id)
        case .none:
            return ([], nil)
        }
    }

    func trackInfos() async -> (audio: [TrackInfo], subtitles: [TrackInfo]) {
        let audio = await audioState().infos
        var subs: [TrackInfo] = []
        if let (group, options) = await options(for: .legible) {
            for (i, o) in options.enumerated() { subs.append(await info(i, o, group)) }
        }
        return (audio, subs)
    }

    private func options(for characteristic: AVMediaCharacteristic) async -> (AVMediaSelectionGroup, [AVMediaSelectionOption])? {
        guard let item = player.currentItem,
              let group = try? await item.asset.loadMediaSelectionGroup(for: characteristic) else { return nil }
        return (group, group.options)
    }

    private static func title(in metadata: [AVMetadataItem]) async -> String? {
        for m in AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .commonIdentifierTitle) {
            if let t = (try? await m.load(.stringValue))?.trimmingCharacters(in: .whitespaces), !t.isEmpty { return t }
        }
        return nil
    }

    /// A file track's name. ffmpeg, HandBrake and most tools behind streaming servers write it as a bare "name"
    /// box, which AVFoundation doesn't count as a title: it hands it over as raw bytes ("Italiano", "ITA AC3 5.1").
    private static func title(of track: AVAssetTrack) async -> String? {
        let metadata = (try? await track.load(.metadata)) ?? []
        if let title = await title(in: metadata) { return title }
        for m in metadata {
            guard let id = m.identifier?.rawValue, id.hasSuffix("/name") || id.hasSuffix("/tnam") else { continue }
            var text = (try? await m.load(.stringValue)) ?? nil
            if text == nil, let data = (try? await m.load(.dataValue)) ?? nil, data.count < 512 { text = String(data: data, encoding: .utf8) }
            if let t = text?.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters)), !t.isEmpty { return t }
        }
        return nil
    }

    /// The file track a media selection option stands for (nil for HLS renditions).
    private static func trackID(of option: AVMediaSelectionOption) -> CMPersistentTrackID? {
        ((option.propertyList() as? [String: Any])?["MediaSelectionOptionsPersistentID"] as? NSNumber)?.int32Value
    }

    /// The name of the file track behind an option, for options AVFoundation gives no title (see `title(of:)`).
    private func trackTitle(for option: AVMediaSelectionOption) async -> String? {
        guard let id = Self.trackID(of: option), let asset = player.currentItem?.asset,
              let track = ((try? await asset.load(.tracks)) ?? []).first(where: { $0.trackID == id }) else { return nil }
        return await Self.title(of: track)
    }

    /// Shared description of a media option; accessibility characteristics feed the "non udenti" / audiodescrizione variants.
    /// The label is the option's own title (the track's name, HLS `NAME`), not AVFoundation's display name: that one
    /// is the language in the device's language ("Lingua sconosciuta" for every track without a tag).
    private func info(_ i: Int, _ o: AVMediaSelectionOption, _ group: AVMediaSelectionGroup?) async -> TrackInfo {
        var name = await Self.title(in: o.commonMetadata)
        if name == nil { name = await trackTitle(for: o) }
        var label = name ?? ""
        if name == nil, o.mediaType == .closedCaption {
            label = "CC" // the captions inside the video stream: no title, no language
        } else if o.hasMediaCharacteristic(.describesMusicAndSoundForAccessibility) || o.hasMediaCharacteristic(.transcribesSpokenDialogForAccessibility) {
            label += " SDH"
        }
        if o.hasMediaCharacteristic(.describesVideoForAccessibility) { label += " audio description" }
        label = label.trimmingCharacters(in: .whitespaces)
        let tag = o.extendedLanguageTag ?? o.locale?.identifier
        return TrackInfo(id: String(i), language: TrackListing.language(tag: tag, title: name), label: label.isEmpty ? nil : label,
                         channelCount: 0, isDefault: o == group?.defaultOption,
                         isForced: o.hasMediaCharacteristic(.containsOnlyForcedSubtitles))
    }

    func audioTracks() async -> [TrackOption] {
        let (infos, selectedId) = await audioState()
        return TrackListing.audio(infos, selectedId: selectedId)
    }

    /// One entry per language (shared rules: the track in use, then the default, stays), named the same way on every platform.
    func subtitleTracks() async -> [TrackOption] {
        guard let (group, options) = await options(for: .legible), let item = player.currentItem else { return [] }
        let selected = item.currentMediaSelection.selectedMediaOption(in: group)
        var infos: [TrackInfo] = []
        for (i, o) in options.enumerated() { infos.append(await info(i, o, group)) }
        let selectedId = options.firstIndex { $0 == selected }.map(String.init)
        let kept = Tracks.shared.distinct(tracks: infos, selectedId: selectedId)
        return kept.enumerated().map { n, t in
            TrackOption(id: t.id, name: Tracks.shared.displayName(track: t, index: Int32(n)), isSelected: t.id == selectedId)
        }
    }

    func needsOtherEngine(forAudio id: String) -> Bool { unplayableAudio.contains(id) }

    func selectAudio(_ id: String) {
        if id.hasPrefix(Self.trackPrefix) {
            guard let item = player.currentItem, let trackID = Int32(id.dropFirst(Self.trackPrefix.count)) else { return }
            let tracks = item.tracks.filter { $0.assetTrack?.mediaType == .audio }
            guard tracks.contains(where: { $0.assetTrack?.trackID == trackID }) else { return }
            Task {
                let selection = await options(for: .audible)
                guard player.currentItem === item else { return }
                if let (group, options) = selection, let option = options.first(where: { Self.trackID(of: $0) == trackID }) {
                    // One of the group's alternatives: AVPlayer's own selection (it also reaches AirPlay), and
                    // silence for the tracks outside the group, which would otherwise keep playing on top of it.
                    let grouped = Set(options.compactMap(Self.trackID(of:)))
                    item.select(option, in: group)
                    for t in tracks { if let id = t.assetTrack?.trackID, !grouped.contains(id) { t.isEnabled = false } }
                } else {
                    // Outside the group (or no group): this track alone. Disabling the group's tracks empties its selection.
                    tracks.forEach { $0.isEnabled = $0.assetTrack?.trackID == trackID }
                }
            }
            return
        }
        guard !id.hasPrefix(MuxedAudioProbe.idPrefix) else { return } // not ours to play: see `needsOtherEngine`
        Task {
            guard let (group, options) = await options(for: .audible), let i = Int(id), i < options.count else { return }
            player.currentItem?.select(options[i], in: group)
        }
    }

    /// A file whose audio tracks aren't alternatives of each other has them all enabled: AVPlayer mixes every
    /// language together. Keep one (the first it can decode) until the automatic selection picks the right one.
    private func enableSingleAudioTrack(_ item: AVPlayerItem) {
        let enabled = item.tracks.filter { $0.assetTrack?.mediaType == .audio && $0.isEnabled }
        guard enabled.count > 1 else { return }
        let keep = enabled.first { $0.assetTrack?.isPlayable == true } ?? enabled[0]
        enabled.forEach { $0.isEnabled = $0 === keep }
    }

    /// HLS without audio renditions: look inside a segment for the channel's other audio streams (see `MuxedAudioProbe`).
    private func findMuxedAudio(_ item: AVPlayerItem) {
        muxedTask?.cancel()
        guard VLCSupport.isAvailable, listsUnplayableAudio, let stream,
              let url = (item.asset as? AVURLAsset)?.url, !url.isFileURL else { return }
        let ext = url.pathExtension.lowercased()
        let container = stream.container?.lowercased()
        guard container == "m3u8" || ext == "m3u8" || (container == nil && ext.isEmpty) else { return }
        if let known = MuxedAudioProbe.cached(url.absoluteString) {
            muxedAudio = known
            return
        }
        guard allowsExtraProbes else { return }
        muxedTask = Task { @MainActor [weak self] in
            // With audio renditions (or several file tracks) AVPlayer already offers the choice.
            if let options = try? await item.asset.loadMediaSelectionGroup(for: .audible)?.options, options.count > 1 { return }
            let found = await MuxedAudioProbe.tracks(url: url, headers: stream.headers)
            guard let self, !Task.isCancelled, self.player.currentItem === item, found.count > 1 else { return }
            self.muxedAudio = found
            self.onTracksChanged?()
        }
    }

    func selectSubtitle(_ id: String?) {
        Task {
            guard let (group, options) = await options(for: .legible) else { return }
            if let id, let i = Int(id), i < options.count {
                player.currentItem?.select(options[i], in: group)
            } else {
                player.currentItem?.select(nil, in: group)
            }
        }
    }

    #if os(tvOS)
    private static func metadata(title: String, subtitle: String?) -> [AVMetadataItem] {
        func item(_ id: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
            let m = AVMutableMetadataItem()
            m.identifier = id
            m.value = value as NSString
            m.extendedLanguageTag = "und"
            return m.copy() as! AVMetadataItem
        }
        var items = [item(.commonIdentifierTitle, title)]
        if let subtitle { items.append(item(.iTunesMetadataTrackSubTitle, subtitle)) }
        return items
    }
    #endif
}

#if os(iOS)
extension AVPlayerEngine: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        Task { @MainActor in
            self.pipRestoring = true
            completionHandler(true)
        }
    }

    nonisolated func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated { self.pipEngaged = true }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        Task { @MainActor in self.pipEngaged = false }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor in
            self.pipEngaged = false
            // Closed with the "X" (no restore): the stream must not stay open in the background.
            if !self.pipRestoring { self.onPictureInPictureClosed?() }
            self.pipRestoring = false
        }
    }
}
#endif
