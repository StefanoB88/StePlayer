// Optional VLCKit engine for containers AVFoundation can't open (MKV, AVI, raw MPEG-TS, ...).
// Compiled only when a VLCKit module is linked:
//   - SPM:       https://github.com/videolan/vlckit (product "VLCKit", iOS + tvOS)  → module VLCKit
//   - CocoaPods: MobileVLCKit (iOS) / TVVLCKit (tvOS)
#if canImport(VLCKit)
import VLCKit
#elseif canImport(MobileVLCKit)
import MobileVLCKit
#elseif canImport(TVVLCKit)
import TVVLCKit
#endif
import UIKit
import Shared

enum VLCSupport {
    #if canImport(VLCKit) || canImport(MobileVLCKit) || canImport(TVVLCKit)
    static let isAvailable = true
    #else
    static let isAvailable = false
    #endif

    @MainActor
    static func makeEngine() -> PlayerEngine? {
        #if canImport(VLCKit) || canImport(MobileVLCKit) || canImport(TVVLCKit)
        return VLCPlayerEngine()
        #else
        return nil
        #endif
    }
}

#if canImport(VLCKit) || canImport(MobileVLCKit) || canImport(TVVLCKit)
/// VLCKit calls that can block for seconds (`stop`, releasing a playing player) run on this queue, never on main:
/// a network stream that doesn't answer would otherwise freeze the UI, and VLC's video output dispatches
/// synchronously to the main thread while closing (deadlock if main is waiting for `stop`).
/// Concurrent: a `stop` that hangs on a dead server must not keep the players closed after it waiting in line,
/// still playing and still connected.
private let vlcTeardownQueue = DispatchQueue(label: "steplayer.vlc-teardown", qos: .userInitiated, attributes: .concurrent)

#if DEBUG
/// Development only (see `STEPLAYER_DEMO_SLOW_VLC_STOP`): true the first time it is asked.
private final class DemoOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    func fire() -> Bool { lock.withLock { if fired { return false }; fired = true; return true } }
}
private let demoSlowStop = DemoOnce()
#endif

@MainActor
final class VLCPlayerEngine: NSObject, PlayerEngine {
    /// One VLCMediaPlayer per opened stream; nil once stopped (the old one is torn down in the background).
    private var player: VLCMediaPlayer?
    /// Hosts one drawable subview per player, so a player that is still closing never draws into the next one.
    private let container = UIView()
    private var drawable: UIView?
    private var pendingStart: Double = 0
    private var endedReported = false
    /// Live streams have no end: one that stops was closed by the server (see the watchdog in `begin`).
    private var isLiveStream = false

    var onEnded: (() -> Void)?
    var onError: ((EngineFailure) -> Void)?
    var onReady: (() -> Void)?
    var onStall: (() -> Void)?
    var onStateChange: (() -> Void)?
    var onTracksChanged: (() -> Void)?
    var bufferProfile: BufferProfile?
    var subtitleStyle: SubtitleStyle?
    let supportsDelays = true
    private var audioDelayMs: Int64 = 0
    private var subtitleDelayMs: Int64 = 0

    func setDelays(audioMs: Int64, subtitleMs: Int64) {
        audioDelayMs = audioMs
        subtitleDelayMs = subtitleMs
        // VLC uses microseconds.
        player?.currentAudioPlaybackDelay = Int(audioMs * 1000)
        player?.currentVideoSubTitleDelay = Int(subtitleMs * 1000)
    }

    override init() {
        super.init()
        container.backgroundColor = .black
    }

    var view: UIView { container }
    /// The user's intent (play / pause). VLCKit 3 reports `.buffering` (and `isPlaying`) after a seek while
    /// paused: without this the paused player showed the spinner instead of the play button, with no way out.
    private var wantsToPlay = false
    var isPlaying: Bool { wantsToPlay && (player?.isPlaying ?? false) }
    var isPaused: Bool { !wantsToPlay }
    /// VLCKit 3 keeps reporting `.buffering` while it is playing normally, so "buffering" means: opening, or
    /// buffering while the position hasn't moved for a moment (otherwise the spinner stays on over the video).
    var isBuffering: Bool {
        guard let player, wantsToPlay else { return false }
        let time = player.time.intValue
        if time != lastTime {
            lastTime = time
            lastAdvance = Date()
        }
        switch player.state {
        case .opening: return true
        case .buffering: return Date().timeIntervalSince(lastAdvance) > 1
        default: return false
        }
    }
    private var lastTime: Int32 = 0
    private var lastAdvance = Date.distantPast
    var hasFailed: Bool { player?.state == .error }
    var currentTime: Double {
        guard let player else { return 0 }
        let time = player.time.intValue
        // Resuming: the seek to the saved position takes a while on a slow server and VLC plays from the start
        // meanwhile. Where it is going counts until it gets there (or clearly isn't going to: a stream that
        // can't seek), so nothing saves "0:07" over the place the film was left at.
        if let resume = resumeSeek {
            if Double(time) / 1000 >= resume.to - 10 || Date().timeIntervalSince(resume.at) > 15 { resumeSeek = nil } else { return resume.to }
        }
        // While paused VLC renders the new frame after a seek but keeps reporting the old time.
        if let seek = pendingSeek {
            if time == seek.from { return Double(seek.to) / 1000 }
            pendingSeek = nil
        }
        return Double(time) / 1000
    }
    private var pendingSeek: (from: Int32, to: Int32)?
    /// The seek to the start position of a resumed film, from when it is sent until VLC is there.
    private var resumeSeek: (to: Double, at: Date)?
    var duration: Double { Double(player?.media?.length.intValue ?? 0) / 1000 }

    func load(_ stream: PlayableStream, startAt: Double, title: String, subtitle: String?) {
        stop()
        guard let url = PlaybackURL.make(stream.url) else { onError?(EngineFailure(message: "Indirizzo dello stream non valido")); return }
        let media: VLCMedia? = VLCMedia(url: url)
        guard let media else { onError?(EngineFailure(message: "Impossibile aprire lo stream")); return }
        if let ua = stream.headers["User-Agent"] { media.addOption(":http-user-agent=\(ua)") }
        media.addOption(":network-caching=\(bufferProfile.map { Int($0.bufferForPlaybackAfterRebufferMs) } ?? 3000)")
        // Reserve against network drops (same as the Windows app): HLS reads ahead / stays behind the live edge,
        // plain HTTP files (MKV/AVI) go through VLC's prefetch buffer, capped for iPhone / Apple TV memory.
        if let p = bufferProfile {
            media.addOption(":adaptive-maxbuffer=\(p.maxBufferMs)")
            media.addOption(":adaptive-livedelay=\(p.liveTargetOffsetMs)")
            let path = stream.url.split(separator: "?").first.map { $0.lowercased() } ?? ""
            if !stream.isLive, stream.url.lowercased().hasPrefix("http"), !path.hasSuffix(".m3u8"), !path.hasSuffix(".mpd") {
                let budgetMb = min(Int(p.readAheadMb), Int(ProcessInfo.processInfo.physicalMemory / 1_048_576 / 16))
                media.addOption(":stream-filter=prefetch")
                media.addOption(":prefetch-buffer-size=\(max(16, budgetMb) * 1024)")
            }
        }
        if let style = subtitleStyle {
            media.addOption(":freetype-rel-fontsize=\(Int(16 / max(0.5, Double(style.scale))))")
            media.addOption(":freetype-color=\(style.color == SubtitleColor.yellow ? 16776960 : 16777215)")
            let bg = style.background == SubtitleBackground.opaque ? 255 : (style.background == SubtitleBackground.semiTransparent ? 128 : 0)
            media.addOption(":freetype-background-opacity=\(bg)")
            media.addOption(":freetype-outline-thickness=\(style.edge == SubtitleEdge.outline ? 4 : 0)")
        }
        let player = VLCMediaPlayer()
        player.delegate = self
        player.media = media
        self.player = player
        pendingStart = startAt
        endedReported = false
        isLiveStream = stream.isLive
        lastTime = 0
        lastAdvance = .distantPast
        pendingSeek = nil
        resumeSeek = nil
        wantsToPlay = true
        player.currentAudioPlaybackDelay = Int(audioDelayMs * 1000)
        player.currentVideoSubTitleDelay = Int(subtitleDelayMs * 1000)
        // The connection lease is already held (tear down → release → acquire → open): only the drawable and
        // `play` wait for the layout, the order of the stream lifecycle is unchanged.
        Task { @MainActor [weak self] in
            await self?.layoutSettled()
            guard let self, self.player === player else { return } // stopped / replaced meanwhile
            self.begin(player, startAt: startAt)
        }
    }

    /// VLC's OpenGL view resets its buffers whenever its bounds change; if that happens while the screen is
    /// still rotating (player presented → landscape), VLCKit touches its layer off the main thread. So the
    /// drawable is attached once the container has its final size: in a window, non-empty, landscape on an
    /// iPhone, and unchanged for two frames. Never more than ~250 ms (a normal start waits 2–3 frames).
    private func layoutSettled() async {
        var last = CGSize.zero
        var stable = 0
        for _ in 0..<14 {
            let size = container.window == nil ? .zero : container.bounds.size
            var ready = size.width > 0 && size.height > 0
            #if os(iOS)
            if UIDevice.current.userInterfaceIdiom == .phone { ready = ready && size.width > size.height }
            #endif
            if ready && size == last { stable += 1 } else { stable = 0 }
            if stable >= 2 { return }
            last = size
            try? await Task.sleep(for: .milliseconds(16))
        }
    }

    private func begin(_ player: VLCMediaPlayer, startAt: Double) {
        let surface = UIView(frame: container.bounds)
        surface.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        surface.backgroundColor = .black
        container.addSubview(surface)
        player.drawable = surface
        drawable = surface
        if wantsToPlay { player.play() }
        if startAt > 1 {
            // VLC ignores seeks before the media is opened: sent once it plays, however long the stream takes to
            // start (it used to give up after 5 s: a slow film then restarted from the beginning and its saved
            // position was overwritten).
            Task { @MainActor [weak self] in
                while true {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard let self, self.player === player else { return }
                    if player.isPlaying {
                        self.seek(to: self.pendingStart)
                        self.resumeSeek = (self.pendingStart, Date())
                        self.pendingStart = 0
                        return
                    }
                }
            }
        }
        #if os(tvOS)
        Task { @MainActor [weak self] in
            // Wait for the video track, then ask tvOS to match the display's refresh rate.
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, self.player === player else { return }
                if let fps = self.frameRate() { DisplayCriteria.apply(frameRate: fps); return }
            }
        }
        #endif
        Task { @MainActor [weak self] in
            // Signal readiness (tracks + delays) once playback has begun, however long the stream takes to start
            // (it used to give up after 10 s: a slow stream then never got its track lists), then every change of
            // the track list: VLC adds the streams of an MPEG-TS (and an MKV's subtitles) as their data arrives.
            var ready = false
            var tracks = ""
            while true {
                try? await Task.sleep(for: .milliseconds(ready ? 500 : 250))
                guard let self, self.player === player else { return }
                if !ready {
                    guard player.isPlaying else { continue }
                    ready = true
                    tracks = self.tracksSignature(player)
                    self.setDelays(audioMs: self.audioDelayMs, subtitleMs: self.subtitleDelayMs)
                    self.onReady?()
                    continue
                }
                let now = self.tracksSignature(player)
                if now != tracks {
                    tracks = now
                    self.onTracksChanged?()
                }
            }
        }
        // Lightweight watchdog for end/error (delegate signatures differ between VLCKit 3 and 4).
        Task { @MainActor [weak self] in
            var played = false
            var stoppedTicks = 0
            while true {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, self.player === player else { return }
                if player.state == .error {
                    self.onError?(EngineFailure(message: "Il server non risponde o lo stream non è disponibile"))
                    return
                }
                if player.time.intValue > 0 { played = true }
                let d = self.duration
                // VLC gives up on something it can't open (an HTML/JSON page instead of video, an empty answer)
                // by just stopping, without `.error`: a live stream that stops, or anything that never started,
                // is a failure (retry / error screen) instead of a black screen forever.
                let stopped = player.state == .stopped || player.state == .ended
                if stopped, !played || (d <= 0 && self.isLiveStream) {
                    stoppedTicks += 1
                    if stoppedTicks >= 2 {
                        self.onError?(EngineFailure(message: "Il server non ha inviato un video riproducibile"))
                        return
                    }
                } else if stopped, d <= 0 {
                    // A film or a replay whose duration VLC doesn't know, played and now over: that is its end
                    // (it used to count as a failure: two reconnections, straight to the end again, then an error).
                    stoppedTicks += 1
                    if stoppedTicks >= 2, !self.endedReported {
                        self.endedReported = true
                        self.onEnded?()
                    }
                } else {
                    stoppedTicks = 0
                }
                // Over = it played up to the end and stopped there by itself. Paused there by the user (or moved
                // there while paused: seeks stop 1 s before the end) it is not over: it closed the film.
                if d > 0, played, self.wantsToPlay, self.resumeSeek == nil, !player.isPlaying, !self.scrubbing, self.currentTime >= d - 1.5, !self.endedReported {
                    self.endedReported = true
                    self.onEnded?()
                }
            }
        }
    }

    func play() {
        wantsToPlay = true
        guard drawable != nil else { return } // not attached yet: `begin` starts it
        player?.play()
    }

    func pause() {
        wantsToPlay = false
        player?.pause()
    }

    func seek(to seconds: Double) {
        guard let player else { return }
        resumeSeek = nil
        let target = Int32(max(0, seconds) * 1000)
        pendingSeek = (player.time.intValue, target)
        player.time = VLCTime(int: target)
    }

    // MARK: Scrubbing (preview while dragging)

    private var scrubbing = false
    private var scrubResume = false
    private var scrubTarget: Int32?
    private var scrubTask: Task<Void, Never>?

    /// VLCKit 3 has no "seek done" signal (and keeps reporting `.buffering` / the old time while paused), so the
    /// frames are requested at a steady pace: one seek, then a short pause while VLC fetches and draws it.
    func scrub(to seconds: Double) {
        guard let player, drawable != nil else { return }
        resumeSeek = nil
        if !scrubbing {
            scrubbing = true
            scrubResume = wantsToPlay
            if wantsToPlay { player.pause() } // wantsToPlay is kept: endScrub restores it
        }
        scrubTarget = Int32(max(0, seconds) * 1000)
        guard scrubTask == nil else { return }
        scrubTask = Task { @MainActor [weak self] in
            while let self, self.scrubbing, let player = self.player, let target = self.scrubTarget {
                self.scrubTarget = nil
                self.pendingSeek = (player.time.intValue, target)
                player.time = VLCTime(int: target)
                try? await Task.sleep(for: .milliseconds(350))
            }
            self?.scrubTask = nil
        }
    }

    func endScrub() {
        guard scrubbing else { return }
        scrubbing = false
        scrubTarget = nil
        scrubTask?.cancel()
        scrubTask = nil
        if scrubResume, wantsToPlay { player?.play() }
    }

    func stop() { _ = stopAndWait() }

    /// Detaches the current player at once (no more callbacks, UI free) and stops/releases it on a background
    /// queue. The returned task finishes when VLC has really closed the stream (the provider connection is gone).
    @discardableResult
    func stopAndWait() -> Task<Void, Never>? {
        scrubbing = false
        scrubTarget = nil
        scrubTask?.cancel()
        scrubTask = nil
        guard let old = player else { return nil }
        player = nil
        old.delegate = nil
        let surface = drawable
        drawable = nil
        #if os(tvOS)
        DisplayCriteria.reset()
        #endif
        let box = UncheckedBox(old)
        return Task { @MainActor in
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                vlcTeardownQueue.async {
                    // Silent first: `stop` itself can take seconds on a stream that doesn't answer.
                    let audio: VLCAudio? = box.value.audio
                    audio?.isMuted = true
                    #if DEBUG
                    // Development only: `STEPLAYER_DEMO_SLOW_VLC_STOP=<s>` makes the first `stop` take that long
                    // (a server that doesn't answer): teardown checks.
                    if let slow = ProcessInfo.processInfo.environment["STEPLAYER_DEMO_SLOW_VLC_STOP"].flatMap(Double.init), demoSlowStop.fire() {
                        Thread.sleep(forTimeInterval: slow)
                    }
                    #endif
                    box.value.stop()
                    box.value.media = nil
                    cont.resume()
                }
            }
            // The last reference goes away here, after `stop` (releasing a stopped player is cheap).
            withExtendedLifetime(box) {}
            surface?.removeFromSuperview()
        }
    }

    /// Video frame rate when VLCKit exposes it (VLCKit 3 `tracksInformation`; VLCKit 4: TODO via `videoTracks`).
    private func frameRate() -> Float? {
        #if canImport(MobileVLCKit) || canImport(TVVLCKit)
        guard let tracks = player?.media?.tracksInformation as? [[String: Any]] else { return nil }
        for t in tracks where (t[VLCMediaTracksInformationType] as? String) == VLCMediaTracksInformationTypeVideo {
            if let num = (t[VLCMediaTracksInformationFrameRate] as? NSNumber)?.floatValue,
               let den = (t[VLCMediaTracksInformationFrameRateDenominator] as? NSNumber)?.floatValue, den > 0, num > 0 {
                return num / den
            }
        }
        return nil
        #else
        return nil
        #endif
    }

    func statsLines() -> [String] {
        [
            "Motore       VLC",
            "Stato        \(isPlaying ? "in riproduzione" : (isBuffering ? "buffering" : "in pausa"))",
            String(format: "Posizione    %.0f / %.0f s", currentTime, duration),
            "Profilo      \(bufferProfile?.name ?? "standard")",
        ]
    }

    // Track APIs differ between VLCKit 3 (index/name arrays) and 4 (track objects).
    #if canImport(MobileVLCKit) || canImport(TVVLCKit)
    /// Changes whenever VLC adds or drops an audio / subtitle stream (MPEG-TS streams show up as their data arrives).
    private func tracksSignature(_ player: VLCMediaPlayer) -> String {
        func ids(_ list: [Any]?) -> String { ((list as? [NSNumber]) ?? []).map(\.stringValue).joined(separator: ",") }
        return ids(player.audioTrackIndexes) + "|" + ids(player.videoSubTitlesIndexes)
    }

    /// Language, title and channels of a stream as the container declares them. VLC's track names alone
    /// ("Track 1 - [Italian]", "Dolby 5.1 - [English]") lose the language code and mix title and language.
    private struct Declared {
        let id: Int
        let language: String?
        let title: String?
        let channels: Int
    }

    private func declaredTracks(_ type: String) -> [Declared] {
        ((player?.media?.tracksInformation as? [[String: Any]]) ?? []).compactMap { t in
            guard (t[VLCMediaTracksInformationType] as? String) == type,
                  let id = (t[VLCMediaTracksInformationId] as? NSNumber)?.intValue else { return nil }
            func text(_ key: String) -> String? {
                (t[key] as? String).map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
            }
            return Declared(id: id, language: text(VLCMediaTracksInformationLanguage), title: text(VLCMediaTracksInformationDescription),
                            channels: (t[VLCMediaTracksInformationAudioChannelsNumber] as? NSNumber)?.intValue ?? 0)
        }
    }

    func trackInfos() async -> (audio: [TrackInfo], subtitles: [TrackInfo]) {
        guard let player else { return ([], []) }
        func map(_ names: [Any]?, _ ids: [Any]?, _ declared: [Declared]) -> [TrackInfo] {
            let n = (names as? [String]) ?? []
            let i = (ids as? [NSNumber]) ?? []
            let listed = zip(n, i).filter { $0.1.intValue >= 0 }
            // The two lists share the stream ids (MKV, MP4) or, when VLC numbers them differently (MPEG-TS: PIDs
            // here, 0, 1, 2... there), pair up by position. Neither (a stream just added): the name alone.
            let byId = Dictionary(declared.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var paired: [Declared?] = listed.map { byId[$0.1.intValue] }
            if paired.contains(where: { $0 == nil }) {
                paired = declared.count == listed.count ? declared : listed.map { _ in nil }
            }
            // VLC learns a stream's channels when it decodes it (MPEG-TS): "Stereo" on the track in use only would
            // read as a difference between the tracks, so channels are shown when known for all of them.
            let channelsKnown = paired.allSatisfy { ($0?.channels ?? 0) > 0 }
            return zip(listed, paired).map { entry, info in
                let (name, id) = entry
                // "Title - [Language]" / "Track 3": the part before the language, unless it's VLC's own placeholder.
                var title = name.replacingOccurrences(of: #"\s*-?\s*\[[^\]]*\]\s*$"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespaces)
                if title.range(of: #"^(Track|Traccia|Pista|Piste|Spur) \d+$"#, options: .regularExpression) != nil { title = "" }
                let label = info?.title ?? (title.isEmpty ? nil : title)
                // Without the declared language the shared rules read it from VLC's name ("... - [Italian]").
                let tag = TrackListing.language(tag: info?.language, title: label)
                return TrackInfo(id: id.stringValue, language: tag, label: tag == nil && name.contains("[") ? name : label,
                                 channelCount: channelsKnown ? Int32(info?.channels ?? 0) : 0, isDefault: false, isForced: false)
            }
        }
        return (map(player.audioTrackNames, player.audioTrackIndexes, declaredTracks(VLCMediaTracksInformationTypeAudio)),
                map(player.videoSubTitlesNames, player.videoSubTitlesIndexes, declaredTracks(VLCMediaTracksInformationTypeText)))
    }

    func audioTracks() async -> [TrackOption] {
        TrackListing.audio(await trackInfos().audio, selectedId: player.map { String($0.currentAudioTrackIndex) })
    }
    /// One entry per language for subtitles (shared rules).
    func subtitleTracks() async -> [TrackOption] {
        let infos = await trackInfos().subtitles
        let selectedId = player.map { String($0.currentVideoSubTitleIndex) }
        let kept = Tracks.shared.distinct(tracks: infos, selectedId: selectedId)
        return kept.enumerated().map { n, t in
            TrackOption(id: t.id, name: Tracks.shared.displayName(track: t, index: Int32(n)), isSelected: t.id == selectedId)
        }
    }
    func needsOtherEngine(forAudio id: String) -> Bool { false }
    func selectAudio(_ id: String) { if let i = Int32(id) { player?.currentAudioTrackIndex = i } }
    func selectSubtitle(_ id: String?) { player?.currentVideoSubTitleIndex = id.flatMap { Int32($0) } ?? -1 }
    #else
    // VLCKit 4: TODO map `audioTracks` / `textTracks` (VLCMediaPlayer.Track) to TrackInfo.
    private func tracksSignature(_ player: VLCMediaPlayer) -> String { "" }
    func trackInfos() async -> (audio: [TrackInfo], subtitles: [TrackInfo]) { ([], []) }
    func audioTracks() async -> [TrackOption] { [] }
    func subtitleTracks() async -> [TrackOption] { [] }
    func needsOtherEngine(forAudio id: String) -> Bool { false }
    func selectAudio(_ id: String) {}
    func selectSubtitle(_ id: String?) {}
    #endif
}

#if canImport(MobileVLCKit) || canImport(TVVLCKit)
extension VLCPlayerEngine: VLCMediaPlayerDelegate {
    /// Playing / buffering changes reach the UI right away instead of on the next 1 s tick (spinner).
    nonisolated func mediaPlayerStateChanged(_ aNotification: Notification) {
        Task { @MainActor [weak self] in self?.onStateChange?() }
    }
}
#endif
#endif
