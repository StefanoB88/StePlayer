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
#if os(iOS)
import Accelerate
import AVKit
import CoreMedia
import CoreVideo
#endif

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
    /// `AspectMode` raw value: 0 the whole picture, 1 stretched to the view, 2 cropped to fill it.
    private var aspectMode = 0

    #if os(iOS)
    // Picture in Picture. VLC draws with its own view, which iOS can't put in the Picture in Picture window: a
    // stream opened with `rendersForPictureInPicture` has its pictures sent to a sample-buffer layer instead
    // (`VLCFrameBridge`), the kind of layer Picture in Picture takes. It costs a conversion of every picture on the
    // processor, so it is only done from the first time Picture in Picture is asked for.
    var rendersForPictureInPicture = false
    var onPictureInPictureReady: (() -> Void)?
    var onPictureInPictureClosed: (() -> Void)?
    /// The layer and its controller live as long as the engine: a new stream opened during Picture in Picture
    /// (the next episode) goes on in the same window.
    private var pipView: SampleBufferView?
    private var pipController: AVPictureInPictureController?
    /// The pictures of the player that is open now (a player that is closing has its own, already cut off).
    private var frameBridge: VLCFrameBridge?
    private var pipRestoring = false
    private var pipEngaged = false
    /// The layer could not be given this player's pictures: no Picture in Picture with it (asking again would
    /// only reopen the stream for nothing).
    private var pipAttachFailed = false
    var isPictureInPictureActive: Bool { pipEngaged || (pipController?.isPictureInPictureActive ?? false) }
    var pictureInPicture: PictureInPictureSupport {
        guard AVPictureInPictureController.isPictureInPictureSupported(), VLCFrameBridge.isAvailable, !pipAttachFailed else { return .unavailable }
        return frameBridge != nil && pipController != nil ? .ready : .afterReopen
    }
    #endif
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
    private var sawDisplayedPictures = false
    private var sawDecodedVideo = false
    var hasFailed: Bool { player?.state == .error }
    var hasVideoTrack: Bool {
        guard let player else { return false }
        if player.videoSize.width > 0 && player.videoSize.height > 0 { return true }
        #if canImport(MobileVLCKit) || canImport(TVVLCKit)
        return !declaredTracks(VLCMediaTracksInformationTypeVideo).isEmpty
        #else
        return false
        #endif
    }
    var renderedVideoFrames: Int64? {
        #if os(iOS)
        if let bridge = frameBridge { return bridge.displayedFrames }
        #endif
        #if canImport(MobileVLCKit) || canImport(TVVLCKit)
        guard let stats = player?.media?.statistics else { return nil }
        let displayed = Int64(stats.displayedPictures)
        if displayed > 0 { sawDisplayedPictures = true }
        if sawDisplayedPictures { return displayed }
        let decoded = Int64(stats.decodedVideo)
        if decoded > 0 { sawDecodedVideo = true }
        if sawDecodedVideo { return decoded }
        // Stats are active when audio buffers are advancing: 0 displayed pictures with a video track means video never rendered.
        if stats.playedAudioBuffers > 0 { return 0 }
        #endif
        return nil
    }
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
                let budgetMb = min(48, min(Int(p.readAheadMb), Int(ProcessInfo.processInfo.physicalMemory / 1_048_576 / 16)))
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
        sawDisplayedPictures = false
        sawDecodedVideo = false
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
        var attached = false
        #if os(iOS)
        if rendersForPictureInPicture {
            attached = attachForPictureInPicture(player)
            pipAttachFailed = !attached
        }
        #endif
        if !attached {
            let surface = UIView(frame: container.bounds)
            surface.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            surface.backgroundColor = .black
            container.addSubview(surface)
            player.drawable = surface
            drawable = surface
        }
        applyAspect()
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
                #if os(iOS)
                // Known a moment after the first pictures (MPEG-TS: only once the decoder has seen them).
                if let bridge = self.frameBridge, let shape = self.displayAspect(), abs(bridge.displayAspect - shape) > 0.001 {
                    PlaybackErrorText.note(String(format: "advanced player: picture shape %.3f on the Picture in Picture layer (delivered %@)", shape, bridge.pictureSize))
                    bridge.displayAspect = shape
                }
                #endif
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
        #if os(iOS)
        pipController?.invalidatePlaybackState()
        #endif
        guard drawable != nil else { return } // not attached yet: `begin` starts it
        player?.play()
    }

    func pause() {
        wantsToPlay = false
        #if os(iOS)
        pipController?.invalidatePlaybackState()
        #endif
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

    func setAspect(_ mode: Int) {
        aspectMode = mode
        applyAspect()
    }

    /// VLC fits the whole picture in its view by itself. Given the view's shape as the picture's shape it
    /// stretches it to the view ("Riempi"); given it as the crop it cuts what doesn't fit ("Zoom").
    private func applyAspect() {
        guard let player, let surface = drawable else { return }
        #if os(iOS)
        if let pipView, surface === pipView {
            // Drawn by the sample-buffer layer: the format is the layer's.
            pipView.displayLayer.videoGravity = aspectMode == 1 ? .resize : (aspectMode == 2 ? .resizeAspectFill : .resizeAspect)
            return
        }
        #endif
        let size = surface.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        let shape = "\(Int(size.width.rounded())):\(Int(size.height.rounded()))"
        // The setters copy the string (libvlc `var_SetString`); nil = VLC's default.
        func with(_ text: String?, _ set: (UnsafeMutablePointer<CChar>?) -> Void) {
            if let text { text.withCString { set(UnsafeMutablePointer(mutating: $0)) } } else { set(nil) }
        }
        with(aspectMode == 1 ? shape : nil) { player.videoAspectRatio = $0 }
        with(aspectMode == 2 ? shape : nil) { player.videoCropGeometry = $0 }
    }

    #if os(iOS)
    // MARK: Picture in Picture

    /// Sends this player's pictures to the sample-buffer layer. False when it can't be done (the layer's way in
    /// to libvlc is missing): the stream then plays the usual way, without Picture in Picture.
    private func attachForPictureInPicture(_ player: VLCMediaPlayer) -> Bool {
        let view = pipView ?? SampleBufferView(frame: container.bounds)
        let bridge = VLCFrameBridge(renderer: view.displayLayer.sampleBufferRenderer)
        guard bridge.attach(to: player) else {
            PlaybackErrorText.note("advanced player: no way to its pictures, Picture in Picture not available")
            return false
        }
        if pipView == nil {
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.backgroundColor = .black
            container.addSubview(view)
            pipView = view
            // A clock of its own for the layer (the pictures are shown as they come: it only has to run).
            var clock: CMTimebase?
            CMTimebaseCreateWithSourceClock(allocator: nil, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &clock)
            if let clock {
                CMTimebaseSetTime(clock, time: .zero)
                CMTimebaseSetRate(clock, rate: 1)
                view.displayLayer.controlTimebase = clock
            }
            let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: view.displayLayer, playbackDelegate: self)
            let controller = AVPictureInPictureController(contentSource: source)
            controller.delegate = self
            controller.requiresLinearPlayback = true // no timeline in the small window: no skip buttons either
            pipController = controller
        }
        bridge.onFirstFrame = { [weak self, weak bridge] in
            Task { @MainActor in
                guard let self, let bridge, self.frameBridge === bridge else { return }
                PlaybackErrorText.note("advanced player: first picture on the Picture in Picture layer (\(bridge.pictureSize))")
                self.onPictureInPictureReady?()
            }
        }
        frameBridge = bridge
        drawable = view
        return true
    }

    /// Width / height of the picture as it must be seen (the stream's own size and pixel shape). VLC hands the
    /// pictures over in the decoder's size, which can have rows of padding and non-square pixels: the layer is
    /// told the real shape, or the picture comes out squeezed.
    private func displayAspect() -> Double? {
        #if canImport(MobileVLCKit)
        guard let tracks = player?.media?.tracksInformation as? [[String: Any]] else { return nil }
        for t in tracks where (t[VLCMediaTracksInformationType] as? String) == VLCMediaTracksInformationTypeVideo {
            guard let w = (t[VLCMediaTracksInformationVideoWidth] as? NSNumber)?.doubleValue, w > 0,
                  let h = (t[VLCMediaTracksInformationVideoHeight] as? NSNumber)?.doubleValue, h > 0 else { continue }
            let num = (t[VLCMediaTracksInformationSourceAspectRatio] as? NSNumber)?.doubleValue ?? 1
            let den = (t[VLCMediaTracksInformationSourceAspectRatioDenominator] as? NSNumber)?.doubleValue ?? 1
            let pixel = num > 0 && den > 0 ? num / den : 1
            return w * pixel / h
        }
        #endif
        return nil
    }

    func startPictureInPicture() {
        guard let controller = pipController else { return }
        if controller.isPictureInPicturePossible { controller.startPictureInPicture(); return }
        // The layer has just received its first picture: AVKit takes a moment to say it is possible.
        Task { @MainActor [weak self] in
            for _ in 0..<30 {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, self.pipController === controller, self.frameBridge != nil,
                      UIApplication.shared.applicationState == .active else { return }
                if controller.isPictureInPicturePossible { controller.startPictureInPicture(); return }
            }
        }
    }

    func endPictureInPicture() {
        guard let controller = pipController, isPictureInPictureActive else { return }
        pipRestoring = true // closed by the player itself: not the ✕ of the window
        controller.stopPictureInPicture()
    }
    #endif

    func stop() { _ = stopAndWait() }

    /// Detaches the current player at once (no more callbacks, UI free) and stops/releases it on a background
    /// queue. The returned task finishes when VLC has really closed the stream (the provider connection is gone).
    @discardableResult
    func stopAndWait() -> Task<Void, Never>? {
        scrubbing = false
        scrubTarget = nil
        scrubTask?.cancel()
        scrubTask = nil
        sawDisplayedPictures = false
        sawDecodedVideo = false
        guard let old = player else { return nil }
        player = nil
        old.delegate = nil
        let attached = drawable
        drawable = nil
        #if os(tvOS)
        DisplayCriteria.reset()
        #endif
        #if os(iOS)
        // No more pictures from this player (it may take seconds to stop); the layer stays for the next one.
        let bridge = frameBridge
        frameBridge = nil
        bridge?.detach()
        let surface: UIView? = attached === pipView ? nil : attached
        #else
        let surface = attached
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
            #if os(iOS)
            withExtendedLifetime(bridge) {} // VLC called into it until `stop` returned
            #endif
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

#if os(iOS)
extension VLCPlayerEngine: AVPictureInPictureControllerDelegate {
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

/// What the Picture in Picture window asks about the video it shows. It gets no timeline (an endless range, as a
/// live stream has): play / pause only, the same for films and channels.
extension VLCPlayerEngine: AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, setPlaying playing: Bool) {
        Task { @MainActor in
            if playing { self.play() } else { self.pause() }
            self.onStateChange?()
        }
    }

    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
        guard Thread.isMainThread else { return false }
        return MainActor.assumeIsolated { self.isPaused }
    }

    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                                didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, skipByInterval skipInterval: CMTime,
                                                completion completionHandler: @escaping () -> Void) {
        Task { @MainActor in
            if self.duration > 0 { self.seek(to: max(0, self.currentTime + skipInterval.seconds)) }
            completionHandler()
        }
    }
}

/// A view whose layer is the one Picture in Picture can show.
final class SampleBufferView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    var displayLayer: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer } // swiftlint:disable:this force_cast
}

/// libvlc's "video callbacks": instead of drawing, VLC hands every picture over. They are C functions of the VLC
/// library that VLCKit does not show to Swift: looked up by name in the library that is loaded (they are part of
/// libvlc's public interface, exported by MobileVLCKit). nil if a build of the library doesn't have them: the
/// advanced player then simply has no Picture in Picture.
private struct LibVLCVideo {
    typealias Lock = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutablePointer<UnsafeMutableRawPointer?>?) -> UnsafeMutableRawPointer?
    typealias Unlock = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafePointer<UnsafeMutableRawPointer?>?) -> Void
    typealias Display = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void
    typealias Setup = @convention(c) (UnsafeMutablePointer<UnsafeMutableRawPointer?>?, UnsafeMutablePointer<CChar>?, UnsafeMutablePointer<UInt32>?,
                                      UnsafeMutablePointer<UInt32>?, UnsafeMutablePointer<UInt32>?, UnsafeMutablePointer<UInt32>?) -> UInt32
    typealias Cleanup = @convention(c) (UnsafeMutableRawPointer?) -> Void
    typealias SetCallbacks = @convention(c) (UnsafeMutableRawPointer, Lock?, Unlock?, Display?, UnsafeMutableRawPointer?) -> Void
    typealias SetFormatCallbacks = @convention(c) (UnsafeMutableRawPointer, Setup?, Cleanup?) -> Void
    typealias GetSize = @convention(c) (UnsafeMutableRawPointer, UInt32, UnsafeMutablePointer<UInt32>, UnsafeMutablePointer<UInt32>) -> Int32

    let setCallbacks: SetCallbacks
    let setFormatCallbacks: SetFormatCallbacks
    /// The size of the video as its file declares it (the callbacks are given the decoder's, which is padded).
    let getSize: GetSize?

    static let shared: LibVLCVideo? = {
        let anyLoadedImage = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        guard let callbacks = dlsym(anyLoadedImage, "libvlc_video_set_callbacks"),
              let format = dlsym(anyLoadedImage, "libvlc_video_set_format_callbacks") else { return nil }
        return LibVLCVideo(setCallbacks: unsafeBitCast(callbacks, to: SetCallbacks.self),
                           setFormatCallbacks: unsafeBitCast(format, to: SetFormatCallbacks.self),
                           getSize: dlsym(anyLoadedImage, "libvlc_video_get_size").map { unsafeBitCast($0, to: LibVLCVideo.GetSize.self) })
    }()
}

/// Takes the pictures VLC decodes and shows them in a sample-buffer layer. VLC calls it from its own video thread:
/// `setup` once the size of the video is known, then for every picture `lock` (where to write it), `unlock`
/// (written) and `display` (now is its time). One bridge per VLC player; `detach` cuts it off from the layer.
final class VLCFrameBridge: @unchecked Sendable {
    static var isAvailable: Bool { LibVLCVideo.shared != nil }

    /// Pictures larger than this (4K) are scaled down by VLC: converting them at full size would take the
    /// processor more than a phone screen or the small window gives back.
    private static let longestSide = 1920

    private let renderer: AVSampleBufferVideoRenderer
    private let lock = NSLock()
    private var active = true
    private var pool: CVPixelBufferPool?
    /// Never handed to the layer: where a picture is written if the pool has nothing to give (VLC must get memory).
    private var spare: CVPixelBuffer?
    private var formatDescription: CMVideoFormatDescription?
    /// The picture VLC is writing, or has written and not yet shown.
    private var pending: CVPixelBuffer?
    private var shown = false
    private var renderedCount: Int64 = 0
    /// Total frames delivered to the sample-buffer renderer (used by `VideoFreezeWatchdog` in PiP mode).
    var displayedFrames: Int64 { lock.withLock { renderedCount } }
    /// The first picture reached the layer (called on VLC's thread).
    var onFirstFrame: (() -> Void)?
    /// "1920×1080": the size VLC was asked to deliver (for the log).
    var pictureSize: String { lock.withLock { size } }
    private var size = "?"
    /// Width / height the picture must be shown with (see `VLCPlayerEngine.displayAspect`); 0 = as delivered.
    /// VLC delivers the decoder's picture, which can be padded or have pixels that are not square: a picture
    /// whose shape is off by more than a hair is redrawn with the right one (`reshaped`), because neither the
    /// layer nor the Picture in Picture window looks at anything but the size of what they are given.
    var displayAspect: Double {
        get { lock.withLock { aspect } }
        set { lock.withLock { aspect = newValue } }
    }
    private var aspect = 0.0
    /// Where pictures of the wrong shape are redrawn, and the size it makes them.
    private var reshapePool: CVPixelBufferPool?
    private var reshapeSize = (width: 0, height: 0)
    /// The libvlc player the pictures come from (alive as long as it sends any).
    private var instance: UnsafeMutableRawPointer?

    init(renderer: AVSampleBufferVideoRenderer) {
        self.renderer = renderer
    }

    /// Before `play`: tells this VLC player to hand its pictures over instead of drawing them.
    @MainActor
    func attach(to player: VLCMediaPlayer) -> Bool {
        guard let api = LibVLCVideo.shared else { return false }
        // VLCKit's own (undeclared) way to the libvlc player behind a VLCMediaPlayer.
        let accessor = NSSelectorFromString("libVLCMediaPlayer")
        guard player.responds(to: accessor), let instance = player.perform(accessor)?.toOpaque() else { return false }
        lock.withLock { self.instance = instance }
        let me = Unmanaged.passUnretained(self).toOpaque() // kept alive by the engine until the player has stopped
        api.setCallbacks(instance, vlcFrameLock, vlcFrameUnlock, vlcFrameDisplay, me)
        api.setFormatCallbacks(instance, vlcFrameSetup, vlcFrameCleanup)
        return true
    }

    /// The player is closing: whatever it still sends is dropped.
    func detach() {
        lock.withLock {
            active = false
            onFirstFrame = nil
        }
    }

    fileprivate func setup(chroma: UnsafeMutablePointer<CChar>, width: UnsafeMutablePointer<UInt32>, height: UnsafeMutablePointer<UInt32>,
                           pitches: UnsafeMutablePointer<UInt32>, lines: UnsafeMutablePointer<UInt32>) -> UInt32 {
        var w = Int(width.pointee), h = Int(height.pointee)
        guard w > 1, h > 1 else { return 0 }
        // What arrives is the decoder's size, padding included (640×386 for a 640×360 video), and VLC stretches
        // the picture over whatever is asked for here: ask for the size the video declares, when it is known
        // and is this picture's (a little smaller at most; turned if the video is).
        var asksDeclared = true
        #if DEBUG
        // Test hook: keep the padded size, so that the redraw in `reshaped` is what gives the picture its shape.
        if ProcessInfo.processInfo.environment["STEPLAYER_DEMO_PIP_PADDED"] == "1" { asksDeclared = false }
        #endif
        if asksDeclared, let declared = LibVLCVideo.shared?.getSize, let instance = lock.withLock({ self.instance }) {
            var dw: UInt32 = 0, dh: UInt32 = 0
            if declared(instance, 0, &dw, &dh) == 0 {
                if (dw > dh) != (w > h) { swap(&dw, &dh) }
                if Int(dw) <= w, Int(dh) <= h, Int(dw) * 5 >= w * 4, Int(dh) * 5 >= h * 4 { w = Int(dw); h = Int(dh) }
            }
        }
        let longest = max(w, h)
        if longest > Self.longestSide {
            let scale = Double(Self.longestSide) / Double(longest)
            w = max(2, Int(Double(w) * scale) & ~1)
            h = max(2, Int(Double(h) * scale) & ~1)
        }
        // BGRA, on an IOSurface (what the layer shows without another copy); a few rows of margin under the
        // picture for converters that write whole blocks of lines.
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: w,
            kCVPixelBufferHeightKey: h,
            kCVPixelBufferExtendedPixelsBottomKey: 32,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        var newPool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &newPool)
        var first: CVPixelBuffer?
        if let newPool { CVPixelBufferPoolCreatePixelBuffer(nil, newPool, &first) }
        guard let newPool, let first else { return 0 }
        lock.withLock {
            pool = newPool
            spare = first
            formatDescription = nil
            reshapePool = nil
            pending = nil
            size = "\(w)×\(h)"
        }
        for (i, byte) in "BGRA".utf8.enumerated() { chroma[i] = CChar(bitPattern: byte) }
        width.pointee = UInt32(w)
        height.pointee = UInt32(h)
        pitches[0] = UInt32(CVPixelBufferGetBytesPerRow(first))
        lines[0] = UInt32(h)
        return 1
    }

    fileprivate func lockFrame(_ planes: UnsafeMutablePointer<UnsafeMutableRawPointer?>) {
        lock.withLock {
            guard let pool, let spare else { return }
            var fresh: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &fresh)
            let buffer = fresh ?? spare
            CVPixelBufferLockBaseAddress(buffer, [])
            planes[0] = CVPixelBufferGetBaseAddress(buffer)
            pending = buffer
        }
    }

    fileprivate func unlockFrame() {
        lock.withLock {
            if let pending { CVPixelBufferUnlockBaseAddress(pending, []) }
        }
    }

    fileprivate func display() {
        let frame: (buffer: CVPixelBuffer, format: CMVideoFormatDescription, first: (() -> Void)?)? = lock.withLock {
            guard active, let delivered = pending, delivered !== spare else { pending = nil; return nil }
            pending = nil
            let buffer = reshaped(delivered)
            if formatDescription == nil || !CMVideoFormatDescriptionMatchesImageBuffer(formatDescription!, imageBuffer: buffer) {
                formatDescription = nil
                CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer, formatDescriptionOut: &formatDescription)
            }
            guard let format = formatDescription else { return nil }
            let first = shown ? nil : onFirstFrame
            shown = true
            renderedCount += 1
            return (buffer, format, first)
        }
        guard let frame else { return }
        // VLC calls `display` when the picture is due: shown at once, no timeline of its own.
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: frame.buffer, formatDescription: frame.format,
                                                 sampleTiming: &timing, sampleBufferOut: &sample)
        guard let sample else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true), CFArrayGetCount(attachments) > 0 {
            let first = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(first, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        // The layer asks for this when its pictures move to another place (the Picture in Picture window, back).
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding { renderer.flush() }
        renderer.enqueue(sample)
        frame.first?()
    }

    /// The picture with the shape it must be shown with: itself if it already has it (within 1.5 %, which
    /// nobody sees), otherwise a copy stretched to it. Called with the lock held.
    private func reshaped(_ buffer: CVPixelBuffer) -> CVPixelBuffer {
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        guard aspect > 0, h > 0, abs(Double(w) / Double(h) / aspect - 1) > 0.015 else { return buffer }
        var width = Int((Double(h) * aspect).rounded()) & ~1, height = h
        if width > Self.longestSide {
            width = Self.longestSide
            height = Int((Double(width) / aspect).rounded()) & ~1
        }
        guard width > 1, height > 1 else { return buffer }
        if reshapePool == nil || reshapeSize != (width, height) {
            let attributes: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey: width,
                kCVPixelBufferHeightKey: height,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            ]
            reshapePool = nil
            CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &reshapePool)
            reshapeSize = (width, height)
        }
        var made: CVPixelBuffer?
        if let reshapePool { CVPixelBufferPoolCreatePixelBuffer(nil, reshapePool, &made) }
        guard let made else { return buffer }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        CVPixelBufferLockBaseAddress(made, [])
        defer {
            CVPixelBufferUnlockBaseAddress(made, [])
            CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
        }
        guard let from = CVPixelBufferGetBaseAddress(buffer), let to = CVPixelBufferGetBaseAddress(made) else { return buffer }
        var source = vImage_Buffer(data: from, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: CVPixelBufferGetBytesPerRow(buffer))
        var target = vImage_Buffer(data: to, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: CVPixelBufferGetBytesPerRow(made))
        return vImageScale_ARGB8888(&source, &target, nil, vImage_Flags(kvImageNoFlags)) == kvImageNoError ? made : buffer
    }
}

private func vlcBridge(_ opaque: UnsafeMutableRawPointer?) -> VLCFrameBridge? {
    opaque.map { Unmanaged<VLCFrameBridge>.fromOpaque($0).takeUnretainedValue() }
}

private let vlcFrameSetup: LibVLCVideo.Setup = { opaque, chroma, width, height, pitches, lines in
    guard let bridge = vlcBridge(opaque?.pointee), let chroma, let width, let height, let pitches, let lines else { return 0 }
    return bridge.setup(chroma: chroma, width: width, height: height, pitches: pitches, lines: lines)
}

private let vlcFrameCleanup: LibVLCVideo.Cleanup = { _ in }

private let vlcFrameLock: LibVLCVideo.Lock = { opaque, planes in
    if let planes { vlcBridge(opaque)?.lockFrame(planes) }
    return nil
}

private let vlcFrameUnlock: LibVLCVideo.Unlock = { opaque, _, _ in
    vlcBridge(opaque)?.unlockFrame()
}

private let vlcFrameDisplay: LibVLCVideo.Display = { opaque, _ in
    vlcBridge(opaque)?.display()
}
#endif

#if canImport(MobileVLCKit) || canImport(TVVLCKit)
extension VLCPlayerEngine: VLCMediaPlayerDelegate {
    /// Playing / buffering changes reach the UI right away instead of on the next 1 s tick (spinner).
    nonisolated func mediaPlayerStateChanged(_ aNotification: Notification) {
        Task { @MainActor [weak self] in self?.onStateChange?() }
    }
}
#endif
#endif
