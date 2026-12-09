import AVKit
import SwiftUI
import Shared

struct PlayerScreen: View {
    let item: PlayItem
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var vm: PlayerViewModel?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let vm {
                #if os(tvOS)
                TVPlayerContent(vm: vm, close: close, diagnose: diagnose)
                #else
                IOSPlayerContent(vm: vm, close: close, diagnose: diagnose)
                #endif
            }
        }
        .task {
            guard vm == nil else { return } // re-appearing must never open a second player
            #if DEBUG
            // Development only: `STEPLAYER_DEMO_EPISODES=1` plays the first episode of the first series instead
            // (with the episodes after it): next-episode checks without touches.
            var item = item
            if ProcessInfo.processInfo.environment["STEPLAYER_DEMO_EPISODES"] == "1", vm == nil,
               let episode = await Self.demoEpisode(app) { item = episode }
            guard vm == nil else { return }
            #endif
            let model = PlayerViewModel(item: item, core: app.core, startAt: app.pendingStartAt,
                                        advisorFor: { [app] mode in app.bufferAdvisor(for: mode) })
            app.pendingStartAt = nil
            vm = model
            UIApplication.shared.isIdleTimerDisabled = model.keepsScreenAwake
            #if os(iOS)
            AppDelegate.lockPlayerOrientation() // normally already landscape: AppModel.play rotates first
            #endif
            await model.start()
        }
        // Screen on while playing only: paused or on an error screen the device may sleep again. On tvOS too,
        // where the VLC player (unlike AVPlayerViewController) doesn't hold the screen saver off by itself.
        .onChange(of: vm?.keepsScreenAwake ?? false) { _, awake in
            UIApplication.shared.isIdleTimerDisabled = awake
        }
        .onChange(of: vm?.shouldDismiss ?? false) { _, done in
            guard done else { return }
            if let message = vm?.stopMessage { app.showToast(message) }
            close()
        }
        .onDisappear {
            vm?.close()
            UIApplication.shared.isIdleTimerDisabled = false
            #if os(iOS)
            AppDelegate.lockOrientation(.allButUpsideDown, rotateTo: .portrait)
            #endif
        }
        #if os(iOS)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        #endif
    }

    private func close() {
        vm?.close()
        dismiss()
    }

    #if DEBUG
    private static func demoEpisode(_ app: AppModel) async -> PlayItem? {
        let list = await firstList(app.core.catalog.series(sourceId: app.activeId, categoryId: "__all__", limit: 1, offset: 0), as: Series.self)
        guard let series = list.first, let detail = try? await app.core.catalog.seriesDetail(series: series),
              let first = detail.episodes.first else { return nil }
        return .episode(detail.series, first, all: detail.episodes)
    }
    #endif

    /// "Perché si blocca?": stop the stream (frees the connection), then open the connection test.
    private func diagnose() {
        let sid = vm?.sourceId ?? app.activeId
        close()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            // The test talks to the provider: not before the stream just closed is really gone (VLC closes on
            // another thread), or it would find the connection still in use.
            await PlayerViewModel.streamClosed()
            app.open(.connectionTest(sourceId: sid))
        }
    }
}

// MARK: - iOS (Android PlayerScreen replica)

#if os(iOS)
private struct IOSPlayerContent: View {
    @Bindable var vm: PlayerViewModel
    @Environment(AppModel.self) private var app
    let close: () -> Void
    let diagnose: () -> Void

    /// Controls start HIDDEN: when a channel starts only the loading spinner is visible.
    @State private var controlsVisible = false
    @State private var drawerOpen = false
    @State private var sheet: PlayerSheet?
    @State private var interaction = 0
    @State private var aspect: AspectMode = .fit
    @State private var speed: Float = 1
    @State private var scrub: Double?
    @State private var demoPinned = false
    /// Bumped by the ±10 s buttons: a light haptic per tap.
    @State private var skipTaps = 0
    /// Double tap on the video: the current run of ±10 s taps (shown by `SeekBurstIndicator`).
    @State private var seekBurst: SeekBurst?
    @State private var thumbnails = ScrubThumbnails()
    /// Touch lock (the padlock at the top right): the controls are hidden and taps, double taps and swipes do
    /// nothing; a tap only shows the unlock button for a few seconds. Playback goes on. It ends with the player.
    @State private var locked = false
    /// When the unlock button was last asked for (the lock itself, or a tap while locked); nil = not shown.
    @State private var unlockShownAt: Date?
    /// The "Prossimo episodio" offer near the end was closed with its ✕: not shown again for this episode (its id).
    @State private var nextOfferHiddenFor: String?
    /// Height of the bottom controls (seek bar or live info, and the actions): the offer sits right above them.
    @State private var bottomHeight: CGFloat = 0
    /// Why an action that is always in its place can't be used now (Picture in Picture, speed), shown for 4 s.
    @State private var hint: String?
    /// Two fingers on the video: apart = the picture fills the screen (cropped), together = the whole picture.
    /// One change per gesture; `pinchAt` is when the fingers last moved (that swipe is not a channel change).
    @State private var pinchDecided = false
    @State private var pinchAt = Date.distantPast
    /// What the pinch just did ("Zoom per riempire lo schermo" / "Formato originale"), shown for a moment.
    @State private var zoomHint: String?
    /// The screen's brightness, changed with the bar on the left of the controls for as long as the player is open.
    @State private var brightness = PlayerBrightness()

    private var blocking: Bool { vm.failure != nil || vm.retryCountdown != nil || vm.busy != nil }
    private var avEngine: AVPlayerEngine? { vm.engine as? AVPlayerEngine }
    /// Not under the prompt at the end of an episode ("Prossimo episodio tra N s"): it sat on the row of actions.
    private var controlsShown: Bool { controlsVisible && !blocking && !locked && vm.nextEpisodeCountdown == nil }

    var body: some View {
        ZStack {
            if let engine = vm.engine {
                EngineView(engine: engine)
                    .id(vm.engineGeneration)
                    .ignoresSafeArea()
            }
            // Gesture surface: tap toggles controls (or closes the drawer), vertical swipe zaps on live, double tap
            // left/right seeks ∓10 s where seeking is possible (elsewhere the single tap stays immediate).
            // Locked: a tap shows the unlock button, nothing else.
            GeometryReader { geo in
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(locked ? AnyGesture(TapGesture().onEnded { unlockShownAt = Date() }) : videoTapGesture(width: geo.size.width))
                    .gesture(DragGesture(minimumDistance: 30).onEnded { value in
                        guard !locked, vm.isLive, abs(value.translation.height) > abs(value.translation.width), abs(value.translation.height) > 80,
                              Date().timeIntervalSince(pinchAt) > 0.5 else { return }
                        vm.zap(value.translation.height < 0 ? 1 : -1)
                    })
                    .simultaneousGesture(MagnifyGesture()
                        .onChanged { value in
                            pinchAt = Date()
                            guard !locked, !pinchDecided, value.magnification > 1.2 || value.magnification < 0.83 else { return }
                            pinchDecided = true
                            pinch(zoomIn: value.magnification > 1)
                        }
                        .onEnded { _ in
                            pinchAt = Date()
                            pinchDecided = false
                        })
                    // A new size (an iPad turned or resized): "Riempi" and "Zoom" are worked out from it.
                    .onChange(of: geo.size) { _, _ in applyVideoSettings() }
            }
            .ignoresSafeArea()
            SeekBurstIndicator(burst: seekBurst)
                .allowsHitTesting(false)
                .ignoresSafeArea()
                .task(id: seekBurst?.at) {
                    guard let at = seekBurst?.at else { return }
                    try? await Task.sleep(for: .seconds(SeekBurst.window + 0.2))
                    if seekBurst?.at == at { seekBurst = nil }
                }

            // Loading: only the spinner. With controls visible the spinner takes the play button's place.
            if vm.spinnerVisible && !blocking && !controlsShown {
                ProgressView().controlSize(.large).tint(Theme.primary).scaleEffect(1.2)
                    .allowsHitTesting(false)
            }

            if let seconds = vm.retryCountdown {
                RetryOverlay(seconds: seconds) { vm.cancelRetry() }
            } else if let error = vm.failure {
                ErrorOverlay(title: error.title, message: error.message, onRetry: { vm.retry() }, onBack: close, onDiagnose: diagnose)
            }

            if vm.showStats && !vm.statsLines.isEmpty {
                StatsOverlay(lines: vm.statsLines)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.top, 84).padding(.leading, 16)
            }

            VStack(spacing: 8) {
                if vm.bufferBanner { PlayerNotice(text: "Buffer aumentato per ridurre i blocchi") }
                if let notice = vm.delayNotice {
                    PlayerNotice(text: notice)
                        .task(id: notice) {
                            try? await Task.sleep(for: .seconds(4))
                            if vm.delayNotice == notice { vm.delayNotice = nil }
                        }
                }
                if let text = hint {
                    PlayerNotice(text: text)
                        .task(id: text) {
                            try? await Task.sleep(for: .seconds(4))
                            if hint == text { hint = nil }
                        }
                }
                if let text = zoomHint {
                    PlayerNotice(text: text)
                        .task(id: text) {
                            try? await Task.sleep(for: .seconds(1.3))
                            if zoomHint == text { zoomHint = nil }
                        }
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .padding(.top, 84)

            if let seconds = vm.sleepWarning {
                SleepWarningPill(seconds: seconds, onExtend: { vm.extendSleep() }, onCancel: { vm.cancelSleep() })
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }

            if controlsShown {
                controls.transition(.opacity)
            }

            if vm.isLive && vm.miniGuideVisible && !controlsVisible && !drawerOpen {
                ZapBanner(vm: vm)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .allowsHitTesting(!locked)
                    .transition(.opacity)
            }

            // Last part of an episode: "Prossimo episodio" at the bottom right, with the controls hidden too (above
            // the seek bar when they are shown). Only an offer: the countdown prompt comes when the episode ends.
            if showsNextOffer, let next = vm.nextEpisode {
                GeometryReader { geo in
                    NextEpisodeOffer(episode: next, onPlay: { vm.playNextEpisode() }, onHide: { nextOfferHiddenFor = vm.currentEpisodeId })
                        .frame(maxWidth: nextOfferMaxWidth(in: geo.size), alignment: .trailing)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .padding(.trailing, 24)
                        .padding(.bottom, controlsShown ? bottomHeight + 6 : 24)
                }
                .transition(.opacity)
            }

            if locked, unlockShownAt != nil {
                unlockButton.transition(.opacity)
            }

            if drawerOpen {
                HStack(spacing: 0) {
                    ChannelDrawer(vm: vm, core: app.core) { withAnimation(.easeOut(duration: 0.2)) { drawerOpen = false } }
                        .frame(width: 380)
                        .background(
                            LinearGradient(colors: [Theme.background.opacity(0.97), Theme.background.opacity(0.88)], startPoint: .leading, endPoint: .trailing)
                                .ignoresSafeArea()
                        )
                    Spacer(minLength: 0)
                }
                .transition(.move(edge: .leading))
            }

            if let countdown = vm.nextEpisodeCountdown, let next = vm.nextEpisode {
                NextEpisodePrompt(episode: next, countdown: countdown, onPlay: { vm.playNextEpisode() }, onCancel: { vm.cancelNextEpisode() })
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            }

            if let busy = vm.busy {
                BusyDialog(busy: busy, onPauseDownloads: { vm.pauseDownloadsAndPlay() }, onCancel: close)
            }
            if let seconds = vm.stillWatchingCountdown {
                StillWatchingDialog(seconds: seconds, onContinue: { vm.continueWatching() }, onExit: { vm.exitFromPrompt() })
            }
            if let sheet {
                DialogHost(onDismiss: { self.sheet = nil }) { dialog(sheet) }
            }
        }
        .animation(.easeOut(duration: 0.2), value: controlsVisible)
        .animation(.easeOut(duration: 0.2), value: locked)
        .animation(.easeOut(duration: 0.2), value: unlockShownAt != nil)
        .animation(.easeOut(duration: 0.25), value: showsNextOffer)
        .task(id: unlockShownAt) {
            // The unlock button goes away again 3 s after the last tap.
            guard let at = unlockShownAt else { return }
            try? await Task.sleep(for: .seconds(3))
            if unlockShownAt == at { unlockShownAt = nil }
        }
        // The frame reader opens with the film (not with the controls), so the first drag already has frames.
        .onChange(of: vm.localFile, initial: true) { _, file in thumbnails.open(file) }
        .animation(.easeOut(duration: 0.2), value: vm.miniGuideVisible)
        .animation(.easeOut(duration: 0.2), value: sheet)
        .task(id: "\(controlsVisible)-\(vm.isPlaying)-\(interaction)-\(sheet != nil)") {
            // Auto-hide controls after 4 s of inactivity while playing.
            guard controlsVisible, vm.isPlaying, sheet == nil, scrub == nil, !demoPinned else { return }
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            controlsVisible = false
        }
        .onChange(of: vm.engineGeneration) { _, _ in applyVideoSettings() }
        .onChange(of: aspect) { _, _ in applyVideoSettings() }
        #if DEBUG
        .task {
            // Development only (simulator screenshots without touches):
            // STEPLAYER_DEMO_CONTROLS=1 shows the controls after 6 s, STEPLAYER_DEMO_ZAP=1 zaps after 6 s.
            let env = ProcessInfo.processInfo.environment
            guard env["STEPLAYER_DEMO_CONTROLS"] == "1" || env["STEPLAYER_DEMO_ZAP"] == "1" else { return }
            try? await Task.sleep(for: .seconds(6))
            // STEPLAYER_DEMO_SELECT_AUDIO=<n>: picks the n-th audio track (0-based) as a tap in the Audio dialog would,
            // 6 s before the rest (track switching and engine changes without touches).
            if let n = env["STEPLAYER_DEMO_SELECT_AUDIO"].flatMap(Int.init), n < vm.audioTracks.count {
                vm.selectAudio(vm.audioTracks[n])
                try? await Task.sleep(for: .seconds(6))
            }
            if env["STEPLAYER_DEMO_ZAP"] == "1" { vm.zap(1) } else { demoPinned = true; poke() }
            // STEPLAYER_DEMO_SHEET=menu|text|sleep|speed|aspect|audio|episodes (with STEPLAYER_DEMO_CONTROLS=1): opens that dialog.
            if let sheet = env["STEPLAYER_DEMO_SHEET"].flatMap(Self.demoSheet) { open(sheet) }
        }
        .task {
            // STEPLAYER_DEMO_SCRIPT="6:zap,0.7:zap,5:toggle,1:seek=-0,3:state": timed player actions, each
            // "<seconds to wait>:<action>", logged with the player's state (lifecycle checks without touches).
            // Actions: zap, toggle, seek=<s> (negative: from the end), cancelnext, next, prev, pip, sleep=<minutes>,
            // close, reopen (close, then the same item again 0.6 s later), state, controls (a tap on the video),
            // lock, unlock, hidenext (the ✕ of the next-episode offer), episode=<n> (n-th of the episode list, 0-based),
            // brightness=<0...1> (the brightness bar),
            // sheet=<name> (a dialog, names as STEPLAYER_DEMO_SHEET; sheet=none closes it).
            guard let script = ProcessInfo.processInfo.environment["STEPLAYER_DEMO_SCRIPT"], !Self.demoScriptStarted else { return }
            Self.demoScriptStarted = true // once per launch: not again in a player reopened by the script
            let vm = vm, app = app, close = close
            let pip = { [weak vm] in
                let asked = vm?.requestPictureInPicture() ?? false
                PlaybackErrorText.note("demo pip: asked=\(asked) support=\(String(describing: vm?.engine?.pictureInPicture))")
            }
            Task { @MainActor in // not the view's task: it goes on after the player is closed
                for step in script.split(separator: ",") {
                    let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
                    guard parts.count == 2, let wait = Double(parts[0]) else { continue }
                    try? await Task.sleep(for: .seconds(wait))
                    let action = parts[1]
                    switch action.split(separator: "=").first.map(String.init) {
                    case "zap": vm.zap(1)
                    case "toggle": vm.togglePlay()
                    case "seek":
                        let value = String(action.dropFirst(5))
                        if let s = Double(value) { vm.seek(to: value.hasPrefix("-") ? vm.duration + s : s) }
                    case "cancelnext": vm.cancelNextEpisode()
                    case "next": vm.playNextEpisode()
                    case "prev": vm.playPreviousEpisode()
                    case "pip": pip()
                    case "sleep": vm.setSleepTimer(minutes: Int(action.dropFirst(6)))
                    case "close": close()
                    case "controls": if locked { unlockShownAt = Date() } else { videoTap() }
                    case "lock": lock()
                    case "unlock": unlock()
                    case "hidenext": nextOfferHiddenFor = vm.currentEpisodeId
                    case "sheet": sheet = Self.demoSheet(String(action.dropFirst(6)))
                    case "episode":
                        if let n = Int(action.dropFirst(8)), n < vm.episodes.count { vm.playEpisode(vm.episodes[n]) }
                    case "dtap": burstSeek(forward: action.hasSuffix("right")) // dtap=left|right: one double-tap step
                    case "brightness": // brightness=<0...1>: the bar on the left dragged to that level
                        if let level = Double(action.dropFirst(11)) { brightness.set(level); poke() }
                    case "scrub": // scrub=<s>: the seek bar held at that position (bubble + preview), as a finger would
                        if let to = Double(action.dropFirst(6)) { scrub = to; vm.scrub(to: to); thumbnails.request(to) }
                    case "endscrub": vm.endScrub(at: scrub); scrub = nil; thumbnails.reset()
                    case "reopen":
                        let item = vm.item
                        close()
                        try? await Task.sleep(for: .milliseconds(600))
                        app.play(item)
                    default: break
                    }
                    PlaybackErrorText.note("demo \(action): \(vm.demoState) controls=\(controlsShown) locked=\(locked) offer=\(showsNextOffer) brightness=\(brightness.level) screen=\(UIScreen.main.brightness)")
                }
            }
        }
        #endif
        .onChange(of: speed) { _, _ in applyVideoSettings() }
        // The brightness chosen here is the player's: the device gets its own back as soon as the app is no longer
        // in front (Control Centre, the app switcher, another app, Picture in Picture from the Home screen) and
        // when the player closes.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in brightness.suspend() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in brightness.resume() }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.brightnessDidChangeNotification)) { _ in brightness.refresh() }
        .onDisappear { brightness.end() }
        #if DEBUG
        // STEPLAYER_DEMO_PLAYER_WIDTH=<points>: the player laid out that wide (a narrow iPad split view, a phone in
        // portrait) on whatever simulator is at hand.
        .frame(maxWidth: ProcessInfo.processInfo.environment["STEPLAYER_DEMO_PLAYER_WIDTH"].flatMap(Double.init).map { CGFloat($0) } ?? .infinity)
        #endif
    }

    #if DEBUG
    private static var demoScriptStarted = false

    private static func demoSheet(_ name: String) -> PlayerSheet? {
        switch name {
        case "episodes": return .episodes
        case "menu": return .menu
        case "audio": return .audio
        case "text": return .text
        case "sleep": return .sleep
        case "speed": return .speed
        case "aspect": return .aspect
        default: return nil
        }
    }
    #endif

    // MARK: Lock, next-episode offer

    private func lock() {
        vm.interaction()
        locked = true
        controlsVisible = false
        unlockShownAt = Date() // shown at once: where to tap to get the controls back
    }

    private func unlock() {
        locked = false
        unlockShownAt = nil
        poke()
    }

    /// Where the padlock of the top bar is: the only thing a locked screen answers to.
    private var unlockButton: some View {
        Button(action: unlock) {
            HStack(spacing: 4) {
                Text("Tocca per sbloccare").font(AppFont.labelLarge).lineLimit(1)
                Image(systemName: "lock.open").font(.system(size: 18, weight: .semibold)).frame(width: 44, height: 44)
            }
            .foregroundStyle(.white)
            .padding(.leading, 16)
            .background(.black.opacity(0.6), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(PressStyle(radius: 22, scale: 1.04))
        .accessibilityLabel("Sblocca i controlli")
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .padding(.horizontal, 16).padding(.vertical, 14)
    }

    private var showsNextOffer: Bool {
        vm.offersNextEpisode && !blocking && !locked && sheet == nil && !drawerOpen && scrub == nil
            && vm.stillWatchingCountdown == nil && nextOfferHiddenFor != vm.currentEpisodeId
            && !(vm.engine?.isPictureInPictureActive ?? false)
    }

    /// With the controls on a short screen (a phone in landscape) the offer is level with the ±10 s buttons: it
    /// only gets the room to their right. Anywhere else it is as wide as it likes.
    private func nextOfferMaxWidth(in size: CGSize) -> CGFloat {
        guard controlsShown, canSeek else { return 340 }
        let transportBottom = size.height / 2 + 38
        let offerTop = size.height - bottomHeight - 6 - 56
        if offerTop >= transportBottom + 8 { return 340 }
        return max(132, size.width / 2 - 122 - 24 - 12) // 122: half of "−10, play, +10"; 24: the trailing margin
    }

    private func videoTap() {
        if drawerOpen { withAnimation(.easeOut(duration: 0.2)) { drawerOpen = false } } else { toggleControls() }
    }

    /// Double tap on the left 40 % / right 40 %: ∓10 s. Single taps on the same side while the indicator is up add
    /// 10 s each (YouTube style); any other single tap is the normal one. The middle never seeks. Live channels keep
    /// the plain tap, without the short wait a double-tap gesture puts on the single tap.
    private func videoTapGesture(width: CGFloat) -> AnyGesture<Void> {
        guard canSeek else { return AnyGesture(TapGesture().onEnded { videoTap() }) }
        func side(_ x: CGFloat) -> Bool? { x < width * 0.4 ? false : (x > width * 0.6 ? true : nil) }
        func seek(_ forward: Bool) { burstSeek(forward: forward) }
        return AnyGesture(SpatialTapGesture(count: 2)
            .onEnded { e in if let s = side(e.location.x) { seek(s) } else { videoTap() } }
            .exclusively(before: SpatialTapGesture(count: 1).onEnded { e in
                if let b = seekBurst, Date().timeIntervalSince(b.at) < SeekBurst.window, side(e.location.x) == b.forward {
                    seek(b.forward)
                } else {
                    videoTap()
                }
            })
            .map { _ in () })
    }

    /// One ±10 s step of a double-tap run: adds to the run while taps keep coming on the same side.
    private func burstSeek(forward: Bool) {
        let now = Date()
        let seconds = seekBurst.map { $0.forward == forward && now.timeIntervalSince($0.at) < SeekBurst.window ? $0.seconds + 10 : 10 } ?? 10
        vm.seek(by: forward ? 10 : -10)
        skipTaps += 1
        seekBurst = SeekBurst(forward: forward, seconds: seconds, at: now)
    }

    private func toggleControls() {
        vm.interaction()
        controlsVisible.toggle()
        interaction += 1
    }

    private func poke() {
        vm.interaction()
        controlsVisible = true
        interaction += 1
    }

    private func open(_ s: PlayerSheet) {
        vm.interaction()
        sheet = s
    }

    private func pinch(zoomIn: Bool) {
        vm.interaction()
        aspect = zoomIn ? .zoom : .fit
        zoomHint = zoomIn ? "Zoom per riempire lo schermo" : "Formato originale"
    }

    private func applyVideoSettings() {
        // The advanced player (VLC) has the format too; the speed is AVPlayer's only.
        if avEngine == nil { vm.engine?.setAspect(aspect.rawValue) }
        guard let av = avEngine, let layer = av.view.layer as? AVPlayerLayer else { return }
        switch aspect {
        case .fit: layer.videoGravity = .resizeAspect
        case .fill: layer.videoGravity = .resize
        case .zoom: layer.videoGravity = .resizeAspectFill
        }
        if !vm.isLive {
            av.player.defaultRate = speed
            if av.player.rate > 0 { av.player.rate = speed }
        }
    }

    // MARK: Controls (top bar, centre transport, bottom live info / seek bar + actions)

    private var controls: some View {
        ZStack {
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(0.75), .clear], startPoint: .top, endPoint: .bottom).frame(height: 150)
                Spacer()
                LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom).frame(height: 210)
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)

            VStack(spacing: 0) {
                topBar
                // Between the top bar and the seek bar, on the left under the back button: the brightness. Not
                // where the room is too narrow to keep it clear of the −10 s button (an iPad split view), nor
                // where it is too short for a bar worth dragging.
                GeometryReader { geo in
                    let track = min(150, geo.size.height - 44)
                    if geo.size.width >= 380, track >= 56 {
                        BrightnessBar(level: brightness.level, trackHeight: track) { brightness.set($0); poke() }
                            .frame(width: 44, height: geo.size.height)
                            .padding(.leading, 16)
                    }
                }
                bottom
                    .padding(.horizontal, 24).padding(.top, 12).padding(.bottom, 8)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bottomHeight = $0 }
            }
            centre
        }
        // Over the video in landscape: past this size the title, transport and programme lines collide.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    /// Back and title on the left; on the right always the same three: AirPlay, Picture in Picture, lock. The row
    /// used to carry up to nine icons, each one there or not depending on the content and on the player in use
    /// (no format, speed or Picture in Picture with the advanced player, audio only with several tracks, ...):
    /// everything else now has a fixed place in the row of actions at the bottom.
    private var topBar: some View {
        HStack(spacing: 0) {
            RoundIconButton(symbol: "arrow.left", label: "Indietro", tint: .white, action: close)
            Spacer().frame(width: 8)
            titleBlock.frame(maxWidth: .infinity, alignment: .leading)
            Spacer().frame(width: 8)
            topActions
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(vm.title).font(AppFont.titleLarge).foregroundStyle(.white).lineLimit(1)
            let sub = vm.isLive ? vm.nowProgram?.title : vm.subtitle
            if let sub, !sub.isEmpty {
                Text(sub).font(AppFont.bodyMedium).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
            }
        }
    }

    /// Never compressed (fixed size): only the title gives way.
    private var topActions: some View {
        HStack(spacing: 0) {
            AirPlayButton().frame(width: 44, height: 44).accessibilityLabel("AirPlay")
            // AVPlayer has Picture in Picture as it is. The advanced player (MKV, AVI, MPEG-TS, a stream opened
            // for its audio track or for a sync adjustment) gets it by opening the stream again on a layer that
            // can show it. Dimmed (and saying why) only where the device has none.
            let pip = vm.engine?.pictureInPicture ?? .unavailable
            RoundIconButton(symbol: "pip.enter", label: "Picture in picture", tint: .white) {
                guard vm.engine != nil else { return }
                if vm.requestPictureInPicture() {
                    // The advanced player opens the stream again for it: a few seconds before the window appears.
                    if pip == .afterReopen { hint = "Preparo il Picture in picture…" }
                } else {
                    hint = AVPictureInPictureController.isPictureInPictureSupported()
                        ? "Picture in picture non è disponibile per questo video"
                        : "Picture in picture non è disponibile su questo dispositivo"
                }
                poke()
            }
            .opacity(pip == .unavailable ? 0.38 : 1)
            // Each padlock shows what its button does: closed here (it locks), open on the button that unlocks.
            RoundIconButton(symbol: "lock", label: "Blocca i controlli", tint: .white) { lock() }
        }
        .fixedSize()
    }

    /// −10 s, play / pause, +10 s (live: play / pause only). Previous / next episode are in the actions below.
    private var centre: some View {
        HStack(spacing: 28) {
            if canSeek {
                RoundIconButton(symbol: "gobackward.10", label: "Indietro 10 secondi", size: 56, tint: .white) { skipTaps += 1; vm.seek(by: -10); poke() }
            }
            PlayPauseButton(isPlaying: vm.isPlaying, buffering: vm.spinnerVisible) { vm.togglePlay(); poke() }
            if canSeek {
                RoundIconButton(symbol: "goforward.10", label: "Avanti 10 secondi", size: 56, tint: .white) { skipTaps += 1; vm.seek(by: 10); poke() }
            }
        }
        .sensoryFeedback(.impact(weight: .light, intensity: 0.6), trigger: skipTaps)
    }

    private var canSeek: Bool { !vm.isLive && vm.duration > 0 }

    private var bottom: some View {
        VStack(spacing: 6) {
            if vm.isLive { LiveProgramInfo(vm: vm) } else { seekRow }
            actionRow
        }
    }

    /// Elapsed time, seek bar, time left: one line (the times used to be on a line of their own under the bar).
    private var seekRow: some View {
        let total = max(vm.duration, 1)
        let value = scrub ?? vm.currentTime
        return HStack(spacing: 12) {
            Text(Fmt.clock(value)).font(AppFont.labelLarge).foregroundStyle(.white).monospacedDigit().fixedSize()
            SeekBar(value: min(value, total), total: total, enabled: canSeek,
                    // Preview: the video follows the finger, as on Android.
                    onScrub: { scrub = $0; vm.scrub(to: $0); thumbnails.request($0); poke() },
                    onCommit: { vm.endScrub(at: $0); scrub = nil; thumbnails.reset(); poke() })
                .overlay(alignment: .topLeading) {
                    // The bubble over the thumb: a frame of the downloaded file, or just the time when streaming.
                    if let scrub {
                        GeometryReader { geo in
                            // Centred on the thumb (same geometry as SeekBar), kept inside the bar's width.
                            let centre = (geo.size.width - 4) * min(max(scrub / total, 0), 1) + 2
                            let x = min(max(centre - ScrubBubble.width / 2, 0), max(0, geo.size.width - ScrubBubble.width))
                            Color.clear.overlay(alignment: .topLeading) {
                                ScrubBubble(image: thumbnails.image, seconds: scrub)
                                    .frame(width: ScrubBubble.width)
                                    .alignmentGuide(.top) { $0[.bottom] + 6 } // its bottom 6 pt above the bar
                                    .alignmentGuide(.leading) { _ in -x }
                            }
                        }
                        .allowsHitTesting(false)
                    }
                }
            if vm.duration > 0 {
                Text("-" + Fmt.clock(max(0, vm.duration - value)))
                    .font(AppFont.labelLarge).foregroundStyle(.white.opacity(0.7)).monospacedDigit().fixedSize()
            }
        }
        // Controls closed mid-drag (a dialog, PiP...): never leave the player silenced in preview mode.
        .onDisappear { if scrub != nil || vm.scrubbing { vm.endScrub(at: nil); scrub = nil; thumbnails.reset() } }
    }

    // MARK: Actions (the labelled row under the seek bar)

    /// The same actions in the same places whatever is playing with whichever player: one that can't be used now
    /// stays there dimmed instead of going away.
    private var actions: [PlayerAction] {
        let tracks = PlayerAction(.tracks) { open(.text) }
        let more = PlayerAction(.more) { open(.menu) }
        if vm.isLive {
            var list = [PlayerAction(.channels, enabled: vm.zapList.count > 1) {
                vm.interaction()
                controlsVisible = false
                withAnimation(.easeOut(duration: 0.22)) { drawerOpen = true }
            }]
            if vm.lastChannelName != nil {
                list.append(PlayerAction(.lastChannel) { vm.back(); poke() })
            }
            return list + [tracks, more]
        }
        // The speed is AVPlayer's: with the advanced player the action says so instead of opening the choices.
        let noSpeed = vm.engine != nil && avEngine == nil
        var list = [PlayerAction(.speed, label: PlayerAction.speedLabel(noSpeed ? 1 : speed), dimmed: noSpeed) {
            if noSpeed {
                hint = "La velocità non è disponibile per questo formato video"
                poke()
            } else {
                open(.speed)
            }
        }]
        if vm.isEpisode {
            list.append(PlayerAction(.episodes) { open(.episodes) })
        }
        list += [tracks, more]
        if vm.isEpisode {
            list.append(PlayerAction(.next, enabled: vm.nextEpisode != nil) {
                vm.playNextEpisode()
                poke()
            })
        }
        return list
    }

    /// Wide (a phone in landscape, an iPad): icon and label side by side, spread over the width. Narrow (portrait,
    /// an iPad split view, large text): equal columns with the icon above the label.
    private var actionRow: some View {
        let list = actions
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                ForEach(list) { action in
                    if action.id != list.first?.id { Spacer(minLength: 3) }
                    PlayerActionButton(action: action, stacked: false)
                    if action.id != list.last?.id { Spacer(minLength: 3) }
                }
                Spacer(minLength: 0)
            }
            HStack(alignment: .top, spacing: 0) {
                ForEach(list) { action in
                    PlayerActionButton(action: action, stacked: true)
                }
            }
        }
    }

    // MARK: Dialogs

    @ViewBuilder
    private func dialog(_ s: PlayerSheet) -> some View {
        let dismiss = { sheet = nil }
        switch s {
        case .audio:
            // The list can change while the dialog is open (tracks that show up late): select from the one shown.
            let tracks = vm.audioTracks
            OptionsDialog(title: "Audio", options: tracks.map { ($0.name, $0.isSelected) },
                          onSelect: { vm.selectAudio(tracks[$0]) }, onDismiss: dismiss)
        case .text:
            // "Audio e sottotitoli": the audio track (a choice with several tracks, otherwise just which one it is),
            // then the subtitle track, style and delay.
            let st = vm.subtitleStyle
            let current = vm.subtitleTracks.first { $0.isSelected }?.name ?? "Disattivati"
            let audio = vm.audioTracks.first { $0.isSelected } ?? vm.audioTracks.first
            let entries: [(String, PlayerSheet?)] =
                (audio.map { [("Audio: \($0.name)", vm.audioTracks.count > 1 ? PlayerSheet.audio : nil)] } ?? [])
                + (vm.subtitleTracks.isEmpty ? [("Nessun sottotitolo in questo contenuto", nil)] : [("Lingua sottotitoli: \(current)", .textTrack)])
                + [("Dimensione: \(Int((st?.scale ?? 1) * 100))%", .subSize),
                   ("Colore: \(SubtitleChoices.colorName(st?.color ?? .white))", .subColor),
                   ("Sfondo del testo: \(SubtitleChoices.backgroundName(st?.background ?? .none))", .subBackground)]
                + (vm.subtitleTracks.isEmpty ? [] : [("Ritardo sottotitoli", .subSync)])
            MenuDialog(title: "Audio e sottotitoli", items: entries.map(\.0), onSelect: { i in sheet = entries[i].1 ?? .text }, onDismiss: dismiss)
        case .episodes:
            EpisodesDialog(episodes: vm.episodes, currentId: vm.currentEpisodeId,
                           onSelect: { vm.playEpisode($0); sheet = nil; poke() }, onDismiss: dismiss)
        case .subSize:
            OptionsDialog(title: "Dimensione", options: SubtitleChoices.scales.map { ("\(Int($0 * 100))%", $0 == vm.subtitleStyle?.scale) },
                          onSelect: { vm.updateSubtitleStyle(scale: SubtitleChoices.scales[$0]); sheet = .text }, onDismiss: { sheet = .text })
        case .subColor:
            OptionsDialog(title: "Colore", options: SubtitleChoices.colors.map { (SubtitleChoices.colorName($0), $0 == vm.subtitleStyle?.color) },
                          onSelect: { vm.updateSubtitleStyle(color: SubtitleChoices.colors[$0]); sheet = .text }, onDismiss: { sheet = .text })
        case .subBackground:
            OptionsDialog(title: "Sfondo del testo", options: SubtitleChoices.backgrounds.map { (SubtitleChoices.backgroundName($0), $0 == vm.subtitleStyle?.background) },
                          onSelect: { vm.updateSubtitleStyle(background: SubtitleChoices.backgrounds[$0]); sheet = .text }, onDismiss: { sheet = .text })
        case .textTrack:
            OptionsDialog(title: "Sottotitoli",
                          options: [("Disattivati", !vm.subtitleTracks.contains { $0.isSelected })] + vm.subtitleTracks.map { ($0.name, $0.isSelected) },
                          onSelect: { i in vm.selectSubtitle(i == 0 ? nil : vm.subtitleTracks[i - 1]) }, onDismiss: dismiss)
        case .aspect:
            OptionsDialog(title: "Formato", options: AspectMode.allCases.map { ($0.title, $0 == aspect) },
                          onSelect: { aspect = AspectMode(rawValue: $0) ?? .fit }, onDismiss: dismiss)
        case .speed:
            let speeds = PlayerAction.speeds
            OptionsDialog(title: "Velocità", options: speeds.map { (PlayerAction.speedChoice($0), $0 == speed) },
                          onSelect: { speed = speeds[$0] }, onDismiss: dismiss)
        case .menu:
            // "Altro": what the top bar's format and options buttons used to open.
            let entries: [(String, PlayerSheet?)] = [("Formato: \(aspect.title)", PlayerSheet.aspect)]
                + [("Timer di spegnimento", .sleep), ("Sincronizzazione audio", .audioSync)]
                + (vm.subtitleTracks.isEmpty ? [] : [("Ritardo sottotitoli", .subSync)])
                + [("Statistiche: \(vm.showStats ? "ON" : "OFF")", nil), ("Perché si blocca?", nil)]
            MenuDialog(title: "Altro", items: entries.map(\.0), onSelect: { i in
                let (label, next) = entries[i]
                if let next { sheet = next }
                else if label.hasPrefix("Statistiche") { vm.showStats.toggle(); sheet = nil }
                else { sheet = nil; diagnose() }
            }, onDismiss: dismiss)
        case .sleep:
            let choices = SleepChoice.allCases.filter { $0 != .programEnd || vm.canSleepAtProgramEnd }
            OptionsDialog(title: vm.sleepRemainingText ?? "Timer di spegnimento",
                          options: choices.map { ($0.title, $0 == .off && vm.sleepRemainingText == nil) },
                          onSelect: { choices[$0].apply(to: vm) }, onDismiss: dismiss)
        case .audioSync:
            DelayDialog(title: "Sincronizzazione audio", valueMs: vm.audioDelayMs, step: 50, onChange: { vm.setAudioDelay($0) }, onDismiss: dismiss)
        case .subSync:
            DelayDialog(title: "Ritardo sottotitoli", valueMs: vm.subtitleDelayMs, step: 100, onChange: { vm.setSubtitleDelay($0) }, onDismiss: dismiss)
        }
    }
}

/// The screen's brightness for as long as the player is open. iOS has one brightness for the whole device, so
/// what was there before the first change is kept and put back whenever the app stops being in front.
@MainActor @Observable
final class PlayerBrightness {
    /// What the bar shows (0...1): the screen's brightness, or the one chosen here while the app is not in front.
    private(set) var level = Double(UIScreen.main.brightness)
    /// The device's brightness before the first change made here; nil = the bar was never moved.
    private var system: CGFloat?
    /// The device has its own brightness back for now (the app is not in front).
    private var suspended = false

    func set(_ value: Double) {
        let value = min(max(value, 0), 1)
        if system == nil { system = UIScreen.main.brightness }
        level = value
        if !suspended { UIScreen.main.brightness = CGFloat(value) }
    }

    func suspend() {
        guard let system, !suspended else { return }
        suspended = true
        UIScreen.main.brightness = system
    }

    /// Back in front: the player's brightness again. Unless it was changed in the meantime (Control Centre, the
    /// ambient light sensor after a while away): then that one stays, and the bar follows it.
    func resume() {
        guard suspended, let system else { return refresh() }
        suspended = false
        if abs(UIScreen.main.brightness - system) > 0.02 {
            self.system = nil
            level = Double(UIScreen.main.brightness)
        } else {
            UIScreen.main.brightness = CGFloat(level)
        }
    }

    /// The device's brightness changed by itself while the bar was never moved: the bar follows it.
    func refresh() {
        if system == nil { level = Double(UIScreen.main.brightness) }
    }

    /// The player closes.
    func end() {
        suspend()
        system = nil
        suspended = false
    }
}

/// The sun and, under it, a vertical bar filled from the bottom up to the brightness: touch or drag it to change it.
private struct BrightnessBar: View {
    let level: Double
    let trackHeight: CGFloat
    let onChange: (Double) -> Void

    /// Above and below the track, still part of the bar: the two ends are easy to reach.
    private static let inset: CGFloat = 10

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: "sun.max.fill")
                .font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 44, height: 24)
            Capsule().fill(.white.opacity(0.25))
                .overlay(alignment: .bottom) { Rectangle().fill(.white).frame(height: trackHeight * min(max(level, 0), 1)) }
                .clipShape(Capsule())
                .frame(width: 5, height: trackHeight)
                .padding(.vertical, Self.inset)
                .frame(width: 44)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    onChange(1 - (drag.location.y - Self.inset) / trackHeight)
                })
        }
        .accessibilityElement()
        .accessibilityLabel("Luminosità")
        .accessibilityValue("\(Int((level * 100).rounded())) %")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onChange(level + 0.1)
            case .decrement: onChange(level - 0.1)
            @unknown default: break
            }
        }
    }
}

private struct PlayerActionButton: View {
    let action: PlayerAction
    /// Icon above the label in a column as wide as the others (narrow screens), instead of side by side.
    let stacked: Bool

    var body: some View {
        Button(action: action.action) {
            Group {
                if stacked {
                    VStack(spacing: 4) {
                        Image(systemName: action.symbol).font(.system(size: 20, weight: .semibold)).frame(height: 24)
                        Text(action.label).font(AppFont.labelMedium).multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.75)
                    }
                    .padding(.vertical, 6).padding(.horizontal, 2)
                    .frame(maxWidth: .infinity)
                } else {
                    HStack(spacing: 8) {
                        Image(systemName: action.symbol).font(.system(size: 18, weight: .semibold))
                        Text(action.label).font(AppFont.labelLarge).lineLimit(1)
                    }
                    .fixedSize()
                    .padding(.vertical, 12).padding(.horizontal, 6)
                }
            }
            .foregroundStyle(.white)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(radius: 12, scale: 1.04))
        .disabled(!action.enabled)
        .opacity(action.enabled && !action.dimmed ? 1 : 0.38)
        .accessibilityLabel(action.label)
    }
}

/// "Prossimo episodio" offered in the last part of an episode (bottom right, also with the controls hidden): a tap
/// plays the next one, the ✕ hides the offer for this episode. Small on purpose: the rest of the screen stays free.
private struct NextEpisodeOffer: View {
    let episode: Episode
    let onPlay: () -> Void
    let onHide: () -> Void

    private var name: String { "S\(episode.season) E\(episode.number) · \(episode.title)" }
    /// Room for the second line (the episode), which follows the text size.
    @ScaledMetric(relativeTo: .caption) private var nameHeight: CGFloat = 16

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onPlay) {
                HStack(spacing: 10) {
                    Image(systemName: "forward.end.fill").font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.primary)
                    // The episode on a second line, never wider than the label: a long title doesn't stretch the button.
                    Text("Prossimo episodio").font(AppFont.labelLarge).foregroundStyle(Theme.textPrimary).lineLimit(1).minimumScaleFactor(0.7)
                        .padding(.bottom, nameHeight)
                        .overlay(alignment: .bottomLeading) {
                            Text(name).font(AppFont.bodySmall).foregroundStyle(Theme.textSecondary).lineLimit(1)
                        }
                }
                .padding(.leading, 16).padding(.trailing, 10)
                .frame(minHeight: 52)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle(radius: 26, scale: 1.03))
            .accessibilityLabel("Prossimo episodio: \(name)")
            Rectangle().fill(Theme.outline).frame(width: 1, height: 26)
            Button(action: onHide) {
                Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.textSecondary)
                    .frame(width: 42, height: 52)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle(radius: 26, scale: 1.05))
            .accessibilityLabel("Nascondi")
        }
        .background(Theme.surface.opacity(0.94), in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.outline, lineWidth: 1))
    }
}

/// Centre play/pause. Always on screen and tappable: loading is a ring spinning around it (it used to be swapped
/// for a spinner, so the button vanished and came back at every start and seek). The icon morphs between play and
/// pause only when the intent changes (`PlayerViewModel.isPlaying`), and every tap gives a haptic.
private struct PlayPauseButton: View {
    let isPlaying: Bool
    let buffering: Bool
    let action: () -> Void
    @State private var taps = 0

    var body: some View {
        Button {
            taps += 1
            action()
        } label: {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 32, weight: .semibold))
                .foregroundStyle(.white)
                .contentTransition(.symbolEffect(.replace))
                .offset(x: isPlaying ? 0 : 2) // the play triangle's optical centre
                .frame(width: 76, height: 76)
                .background(.white.opacity(0.16), in: Circle())
                .overlay {
                    if buffering { BufferingRing().transition(.opacity) }
                }
                .contentShape(Circle())
        }
        .buttonStyle(PlayPressStyle())
        .animation(.easeInOut(duration: 0.2), value: isPlaying)
        .animation(.easeInOut(duration: 0.25), value: buffering)
        .sensoryFeedback(.impact(weight: .medium, intensity: 0.8), trigger: taps)
        .accessibilityLabel(isPlaying ? "Pausa" : "Riproduci")
        .accessibilityValue(buffering ? "Caricamento" : "")
    }
}

/// Pressed: a quick, well-damped shrink (no overshoot) so the tap is felt immediately.
private struct PlayPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .brightness(configuration.isPressed ? 0.1 : 0)
            .animation(.spring(response: 0.22, dampingFraction: 0.9), value: configuration.isPressed)
    }
}

/// Indeterminate ring around the play/pause button while the stream loads.
private struct BufferingRing: View {
    var body: some View {
        TimelineView(.animation) { context in
            let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.9) / 0.9
            Circle()
                .trim(from: 0, to: 0.28)
                .stroke(Theme.primary, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(turn * 360))
        }
        .padding(-5) // just outside the 76 pt circle
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// One run of ±10 s taps on the same side of the video; taps within `window` of the last one add 10 s each.
private struct SeekBurst: Equatable {
    static let window: TimeInterval = 0.8
    let forward: Bool
    let seconds: Int
    let at: Date
}

/// "« 20 s" on the left / "20 s »" on the right after a double tap, fading out after the last tap.
private struct SeekBurstIndicator: View {
    let burst: SeekBurst?

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                side(forward: false).frame(width: geo.size.width * 0.4)
                Spacer(minLength: 0)
                side(forward: true).frame(width: geo.size.width * 0.4)
            }
        }
        .animation(.easeOut(duration: 0.2), value: burst)
    }

    @ViewBuilder private func side(forward: Bool) -> some View {
        if let burst, burst.forward == forward {
            VStack(spacing: 6) {
                Image(systemName: forward ? "forward.fill" : "backward.fill").font(.system(size: 30, weight: .semibold))
                Text(forward ? "+ \(burst.seconds) s" : "− \(burst.seconds) s").font(AppFont.titleMedium).monospacedDigit()
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                LinearGradient(colors: forward ? [.clear, .white.opacity(0.16)] : [.white.opacity(0.16), .clear],
                               startPoint: .leading, endPoint: .trailing)
            )
            .clipShape(UnevenRoundedRectangle(cornerRadii: forward
                ? .init(topLeading: 400, bottomLeading: 400) : .init(bottomTrailing: 400, topTrailing: 400)))
            .transition(.opacity)
            .accessibilityHidden(true)
        } else {
            Color.clear
        }
    }
}

/// Frames for the seek bar bubble, decoded from the DOWNLOADED file only: streaming providers offer no thumbnail
/// track and fetching frames over the network would need a second connection (many accounts allow one). Formats
/// AVFoundation can't open (MKV, AVI) give no frame: the bubble then shows only the time.
@MainActor @Observable
final class ScrubThumbnails {
    private(set) var image: UIImage?
    @ObservationIgnored private var generator: AVAssetImageGenerator?
    @ObservationIgnored private var file: URL?
    @ObservationIgnored private var target: Double?
    @ObservationIgnored private var working = false
    /// Bumped by `reset`: a frame decoded for a drag that has ended is dropped.
    @ObservationIgnored private var session = 0

    func open(_ file: URL?) {
        guard file != self.file else { return }
        self.file = file
        reset()
        generator?.cancelAllCGImageGeneration()
        generator = file.map { url in
            let g = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            g.appliesPreferredTrackTransform = true
            g.maximumSize = CGSize(width: ScrubBubble.width * 2, height: ScrubBubble.width * 2 * 9 / 16)
            // Nearest key frame within 2 s: fast enough to follow the finger.
            g.requestedTimeToleranceBefore = CMTime(seconds: 2, preferredTimescale: 600)
            g.requestedTimeToleranceAfter = CMTime(seconds: 2, preferredTimescale: 600)
            return g
        }
        // Warm-up: the first frame also loads the file's tracks (the slow part), so the first drag shows a frame at once.
        if let generator { Task { _ = try? await generator.image(at: .zero) } }
    }

    /// Newest position wins: while a frame is being decoded only the latest request waits (no backlog on a fast drag).
    func request(_ seconds: Double) {
        guard generator != nil else { return }
        target = seconds
        guard !working else { return }
        working = true
        Task { await drain() }
    }

    func reset() {
        target = nil
        image = nil
        session += 1
    }

    private func drain() async {
        defer { working = false }
        while let generator, let seconds = target {
            target = nil
            let current = session
            let time = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
            guard let frame = try? await generator.image(at: time).image else { continue }
            if session == current { image = UIImage(cgImage: frame) }
        }
    }
}

/// The bubble above the seek bar's thumb while dragging.
private struct ScrubBubble: View {
    static let width: CGFloat = 168
    let image: UIImage?
    let seconds: Double

    var body: some View {
        VStack(spacing: 6) {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(16 / 9, contentMode: .fill)
                    .frame(width: Self.width, height: Self.width * 9 / 16)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(.white, lineWidth: 2))
            }
            Text(Fmt.clock(seconds)).font(AppFont.labelLarge).monospacedDigit().foregroundStyle(.white)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }
}

/// Android's Material 3 seek bar, 1:1: thick track (accent / white 25%), vertical white thumb with a gap on both
/// sides, stop dot at the end. The whole bar responds like on Android: touch anywhere and drag, or tap to jump.
/// (The system Slider only moved when the drag started exactly on its small thumb, and a tap on the bar fell
/// through to the screen and hid the controls.)
private struct SeekBar: View {
    let value: Double
    let total: Double
    let enabled: Bool
    let onScrub: (Double) -> Void
    let onCommit: (Double) -> Void

    @State private var dragging = false
    /// Haptics: a tick when the finger grabs the bar, a light tap when it lets go.
    @State private var grabs = 0
    @State private var releases = 0
    private let trackHeight: CGFloat = 16
    private let thumbWidth: CGFloat = 4
    private let thumbHeight: CGFloat = 44
    private let gap: CGFloat = 6

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let fraction = total > 0 ? min(max(value / total, 0), 1) : 0
            let thumbX = (width - thumbWidth) * fraction // thumb's leading edge
            let activeWidth = max(0, thumbX - gap)
            let inactiveStart = thumbX + thumbWidth + gap
            let inactiveWidth = max(0, width - inactiveStart)
            ZStack(alignment: .leading) {
                UnevenRoundedRectangle(cornerRadii: .init(topLeading: 8, bottomLeading: 8, bottomTrailing: 2, topTrailing: 2), style: .continuous)
                    .fill(Theme.primary)
                    .frame(width: activeWidth, height: trackHeight)
                    .opacity(activeWidth > 0 ? 1 : 0)
                UnevenRoundedRectangle(cornerRadii: .init(topLeading: 2, bottomLeading: 2, bottomTrailing: 8, topTrailing: 8), style: .continuous)
                    .fill(Color.white.opacity(0.25))
                    .frame(width: inactiveWidth, height: trackHeight)
                    .offset(x: inactiveStart)
                    .opacity(inactiveWidth > 0 ? 1 : 0)
                if inactiveWidth > 16 { // stop indicator, hidden once the thumb reaches it
                    Circle().fill(Theme.primary).frame(width: 4, height: 4).offset(x: width - 10)
                }
                Capsule().fill(Color.white)
                    .frame(width: dragging ? 2 : thumbWidth, height: thumbHeight)
                    .offset(x: thumbX + (dragging ? 1 : 0))
            }
            .frame(width: width, height: geo.size.height, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        guard enabled, total > 0 else { return }
                        if !dragging { dragging = true; grabs += 1 }
                        onScrub(position(at: g.location.x, width: width))
                    }
                    .onEnded { g in
                        guard enabled, total > 0 else { dragging = false; return }
                        dragging = false
                        releases += 1
                        onCommit(position(at: g.location.x, width: width))
                    }
            )
        }
        .frame(height: thumbHeight)
        .opacity(enabled ? 1 : 0.38)
        .animation(.easeOut(duration: 0.12), value: dragging)
        .sensoryFeedback(.selection, trigger: grabs)
        .sensoryFeedback(.impact(weight: .light, intensity: 0.7), trigger: releases)
        .accessibilityElement()
        .accessibilityLabel("Posizione")
        .accessibilityValue(Fmt.clock(value))
        .accessibilityAdjustableAction { direction in
            guard enabled else { return }
            switch direction {
            case .increment: onCommit(min(total, value + 10))
            case .decrement: onCommit(max(0, value - 10))
            @unknown default: break
            }
        }
    }

    /// Seconds under the finger (the thumb's centre follows it).
    private func position(at x: CGFloat, width: CGFloat) -> Double {
        let usable = max(1, width - thumbWidth)
        let fraction = min(max((x - thumbWidth / 2) / usable, 0), 1)
        return Double(fraction) * total
    }
}
#endif

// MARK: - Shared by the iPhone / iPad and Apple TV players

/// One action of the row under the seek bar. The same actions, labels and icons in the same order on every
/// player: iPhone / iPad, the Apple TV player for the other formats, and the menu buttons of Apple's player.
private struct PlayerAction: Identifiable {
    enum Kind: String {
        case speed, episodes, tracks, more, next, channels, lastChannel

        var label: String {
            switch self {
            case .speed: return "Velocità"
            case .episodes: return "Episodi"
            case .tracks: return "Audio e sottotitoli"
            case .more: return "Altro"
            case .next: return "Prossimo episodio"
            case .channels: return "Canali"
            case .lastChannel: return "Ultimo canale"
            }
        }

        var symbol: String {
            switch self {
            case .speed: return "gauge.with.dots.needle.67percent"
            case .episodes: return "rectangle.stack"
            case .tracks: return "captions.bubble"
            case .more: return "ellipsis.circle"
            case .next: return "forward.end.fill"
            case .channels: return "list.bullet"
            case .lastChannel: return "clock.arrow.circlepath"
            }
        }
    }

    let kind: Kind
    let label: String
    /// False: in its place but not usable (no next episode, no channel list).
    let enabled: Bool
    /// Usable only to explain why it isn't available now.
    let dimmed: Bool
    let action: () -> Void

    var id: String { kind.rawValue }
    var symbol: String { kind.symbol }

    init(_ kind: Kind, label: String? = nil, enabled: Bool = true, dimmed: Bool = false, action: @escaping () -> Void) {
        self.kind = kind
        self.label = label ?? kind.label
        self.enabled = enabled
        self.dimmed = dimmed
        self.action = action
    }

    static let speeds: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 2]

    /// "1x", "1,5x", "0,75x".
    static func speedText(_ speed: Float) -> String {
        String(format: "%g", speed).replacingOccurrences(of: ".", with: ",") + "x"
    }

    /// "Velocità (1x)".
    static func speedLabel(_ speed: Float) -> String { "\(Kind.speed.label) (\(speedText(speed)))" }

    /// The speed in the list of choices: "Normale", "1,5x".
    static func speedChoice(_ speed: Float) -> String { speed == 1 ? "Normale" : speedText(speed) }
}

/// Live, in the place of the seek bar: the programme on air with its times and progress, and the one after it.
private struct LiveProgramInfo: View {
    @Bindable var vm: PlayerViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Theme.isTV ? 16 : 10) {
                LiveBadge()
                Text(vm.nowProgram?.title ?? "Nessuna informazione sul programma").font(AppFont.titleMedium).foregroundStyle(.white).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let p = vm.nowProgram {
                    Text("\(Fmt.time(p.startAt)) – \(Fmt.time(p.endAt))").font(AppFont.labelLarge).foregroundStyle(.white.opacity(0.7))
                }
            }
            if let p = vm.nowProgram {
                EpgProgressBar(startAt: p.startAt, endAt: p.endAt, height: Theme.isTV ? 6 : 4).padding(.top, Theme.isTV ? 14 : 10)
            }
            if let n = vm.nextProgram {
                Text("Dopo: \(Fmt.time(n.startAt))  \(n.title)").font(AppFont.bodyMedium).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                    .padding(.top, Theme.isTV ? 12 : 8)
            }
        }
    }
}

/// The series' episodes in playing order, season by season: the one on screen is marked and scrolled into view.
private struct EpisodesDialog: View {
    let episodes: [Episode]
    let currentId: String?
    let onSelect: (Episode) -> Void
    let onDismiss: () -> Void
    /// Apple TV: the list opens with the focus on the episode being played (the focus is also what scrolls it).
    @FocusState private var focusedId: String?

    /// Seasons in the order the episodes come in (the same as next / previous episode).
    private var seasons: [(number: Int32, episodes: [Episode])] {
        var out: [(number: Int32, episodes: [Episode])] = []
        for e in episodes {
            if let last = out.indices.last, out[last].number == e.season { out[last].episodes.append(e) } else { out.append((e.season, [e])) }
        }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Episodi").font(AppFont.headlineSmall).foregroundStyle(Theme.textPrimary)
            // A few episodes: the card is as tall as they are. A long list scrolls inside it, on the current one.
            if episodes.count <= 8 {
                ViewThatFits(in: .vertical) {
                    VStack(alignment: .leading, spacing: 0) { rows }
                    scrollingRows
                }
            } else {
                scrollingRows
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                TextAction(title: "Annulla", action: onDismiss)
            }
        }
        .padding(24)
        .frame(maxWidth: Theme.isTV ? 760 : 420, alignment: .leading)
        .background(Theme.surfaceElevated, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .padding(24)
        #if os(tvOS)
        .defaultFocus($focusedId, currentId)
        #endif
    }

    private var scrollingRows: some View {
        ScrollViewReader { proxy in
            ScrollView {
                #if os(tvOS)
                // Not lazy: the row of the episode being played must exist to take the focus, wherever it is.
                VStack(alignment: .leading, spacing: 0) { rows }
                #else
                LazyVStack(alignment: .leading, spacing: 0) { rows }
                #endif
            }
            .scrollBounceBehavior(.basedOnSize)
            .onAppear {
                if let currentId { DispatchQueue.main.async { proxy.scrollTo(currentId, anchor: .center) } }
            }
        }
    }

    @ViewBuilder private var rows: some View {
        ForEach(Array(seasons.enumerated()), id: \.offset) { _, season in
            Text("Stagione \(season.number)").font(AppFont.labelLarge).foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, 8).padding(.top, 10).padding(.bottom, 4)
                .accessibilityAddTraits(.isHeader)
            ForEach(season.episodes, id: \.id) { e in
                let current = e.id == currentId
                Button { if current { onDismiss() } else { onSelect(e) } } label: {
                    HStack(spacing: 12) {
                        Image(systemName: current ? "play.fill" : "play")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(current ? Theme.primary : Theme.textSecondary)
                            .frame(width: 18)
                        Text(e.title.isEmpty ? "Episodio \(e.number)" : "E\(e.number) · \(e.title)")
                            .font(AppFont.bodyLarge).foregroundStyle(Theme.textPrimary)
                            .multilineTextAlignment(.leading).lineLimit(2)
                        Spacer(minLength: 0)
                        if current {
                            Text("In riproduzione").font(AppFont.labelMedium).foregroundStyle(Theme.primary).lineLimit(1).fixedSize()
                        }
                    }
                    .padding(.vertical, 10).padding(.horizontal, 8)
                    .background(current ? Theme.primary.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle(radius: 10, scale: 1.01))
                .accessibilityLabel("Stagione \(e.season), episodio \(e.number), \(e.title)")
                .accessibilityAddTraits(current ? .isSelected : [])
                .focused($focusedId, equals: e.id)
                .id(e.id)
            }
        }
    }
}

#if os(tvOS)
/// Hold-to-scrub on the VLC player's seek bar (Siri Remote): a click on the left / right of the remote seeks ∓10 s;
/// held, the position moves on (10 s steps, 30 s after 1.5 s, 60 s after 3 s) on the bar only, and the video makes
/// one real seek on release (a stream over the network is never asked to follow every step).
@MainActor
@Observable
final class TVHoldScrubber {
    /// Where the bar shows the thumb while an arrow is held (nil: the playback position).
    private(set) var target: Double?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var forward = true
    @ObservationIgnored private var pressed = false

    func began(forward: Bool, vm: PlayerViewModel) {
        task?.cancel()
        self.forward = forward
        pressed = true
        vm.interaction()
        let start = Date()
        let base = vm.currentTime
        task = Task { [weak self] in
            // A click is shorter than this: it stays a ∓10 s seek.
            try? await Task.sleep(for: .milliseconds(400))
            var position = base
            while let self, !Task.isCancelled, self.pressed {
                let held = Date().timeIntervalSince(start)
                let step: Double = held < 1.5 ? 10 : (held < 3 ? 30 : 60)
                position = min(max(0, position + (self.forward ? step : -step)), max(0, vm.duration - 1))
                self.target = position
                vm.interaction()
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    func ended(vm: PlayerViewModel) {
        guard pressed else { return }
        pressed = false
        task?.cancel()
        task = nil
        if let target {
            PlaybackErrorText.note("tv hold scrub: seek to \(Int(target)) s")
            vm.seek(to: target)
            self.target = nil
        } else {
            vm.seek(by: forward ? 10 : -10)
        }
    }

    func cancel() {
        pressed = false
        task?.cancel()
        task = nil
        target = nil
    }
}

/// The VLC player's seek bar, focusable like the system player's: left / right click ∓10 s, held = scrub,
/// select = play / pause, up / down move focus as usual.
private struct TVSeekBar: View {
    @Bindable var vm: PlayerViewModel
    let scrubber: TVHoldScrubber
    var focus: FocusState<TVPlayerFocus?>.Binding
    @State private var focused = false

    var body: some View {
        let position = scrubber.target ?? vm.currentTime
        let total = max(vm.duration, 1)
        VStack(alignment: .leading, spacing: 10) {
            GeometryReader { geo in
                let x = geo.size.width * min(max(position / total, 0), 1)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.25)).frame(height: focused ? 10 : 6)
                    Capsule().fill(Theme.primary).frame(width: max(0, x), height: focused ? 10 : 6)
                    if focused {
                        Circle().fill(.white).frame(width: 26, height: 26).offset(x: x - 13)
                    }
                    if let target = scrubber.target {
                        Text(Fmt.clock(target)).monospacedDigit()
                            .font(AppFont.titleMedium).foregroundStyle(.white)
                            .padding(.horizontal, 14).padding(.vertical, 6)
                            .background(Color.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .fixedSize()
                            .offset(x: min(max(x - 60, 0), max(0, geo.size.width - 120)), y: -50)
                    }
                }
                .frame(maxHeight: .infinity)
            }
            .frame(height: 26)
            HStack {
                Text(Fmt.clock(position)).monospacedDigit()
                Spacer()
                Text(Fmt.clock(vm.duration)).monospacedDigit()
            }
            .font(AppFont.labelLarge).foregroundStyle(.white)
        }
        .padding(.vertical, 8)
        .background {
            TVPressCatcher(
                onFocus: { focused = $0; if !$0 { scrubber.ended(vm: vm) } },
                onArrow: { forward, down in down ? scrubber.began(forward: forward, vm: vm) : scrubber.ended(vm: vm) },
                onSelect: { vm.togglePlay() })
            .focused(focus, equals: .seekBar)
        }
        .animation(.easeOut(duration: 0.15), value: focused)
        .accessibilityElement()
        .accessibilityLabel("Posizione")
        .accessibilityValue(Fmt.clock(position))
        .onDisappear { scrubber.cancel() }
    }
}

/// A focusable UIKit view that reports the left / right arrow presses (began and ended: SwiftUI's onMoveCommand
/// only reports a direction, not how long it is held) and select. Up / down go on to the focus engine.
private struct TVPressCatcher: UIViewRepresentable {
    let onFocus: (Bool) -> Void
    let onArrow: (_ forward: Bool, _ down: Bool) -> Void
    let onSelect: () -> Void

    func makeUIView(context: Context) -> CatcherView { CatcherView() }
    func updateUIView(_ view: CatcherView, context: Context) {
        view.onFocus = onFocus
        view.onArrow = onArrow
        view.onSelect = onSelect
    }

    final class CatcherView: UIView {
        var onFocus: ((Bool) -> Void)?
        var onArrow: ((Bool, Bool) -> Void)?
        var onSelect: (() -> Void)?

        override var canBecomeFocused: Bool { true }

        override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
            super.didUpdateFocus(in: context, with: coordinator)
            if context.nextFocusedView === self { onFocus?(true) } else if context.previouslyFocusedView === self { onFocus?(false) }
        }

        private func arrow(_ presses: Set<UIPress>) -> Bool? {
            for p in presses {
                if p.type == .leftArrow { return false }
                if p.type == .rightArrow { return true }
            }
            return nil
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            if let forward = arrow(presses) { onArrow?(forward, true); return }
            if presses.contains(where: { $0.type == .select }) { return }
            super.pressesBegan(presses, with: event)
        }

        override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            if let forward = arrow(presses) { onArrow?(forward, false); return }
            if presses.contains(where: { $0.type == .select }) { onSelect?(); return }
            super.pressesEnded(presses, with: event)
        }

        override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            if let forward = arrow(presses) { onArrow?(forward, false); return }
            if presses.contains(where: { $0.type == .select }) { return }
            super.pressesCancelled(presses, with: event)
        }
    }
}
#endif

// MARK: - tvOS

#if os(tvOS)
private struct TVPlayerContent: View {
    @Bindable var vm: PlayerViewModel
    let close: () -> Void
    let diagnose: () -> Void
    @Environment(AppModel.self) private var app
    /// "Velocità" of Apple's player, kept from one episode to the next (each one has a new AVPlayer).
    @State private var speed: Float = 1
    /// The player on screen is the custom one, whose controls are always there: the banner of a channel change
    /// goes above them instead of on top of the row of actions. Kept while the next channel is opening.
    @State private var customControls = false

    private var blocking: Bool { vm.failure != nil || vm.retryCountdown != nil || vm.busy != nil }

    var body: some View {
        ZStack {
            if let av = vm.engine as? AVPlayerEngine {
                TVPlayerController(player: av.player, vm: vm, speed: $speed, diagnose: diagnose)
                    .id(vm.engineGeneration)
                    .ignoresSafeArea()
            } else if let engine = vm.engine {
                TVCustomPlayer(vm: vm, engine: engine, close: close)
            }
            if vm.spinnerVisible && !blocking {
                ProgressView().controlSize(.large).tint(Theme.primary).allowsHitTesting(false)
            }
            if vm.isLive && vm.miniGuideVisible {
                ZapBanner(vm: vm)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(40)
                    .padding(.bottom, customControls ? 290 : 0)
                    .allowsHitTesting(false)
            }
            if vm.showStats && !vm.statsLines.isEmpty {
                StatsOverlay(lines: vm.statsLines)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(60)
                    .padding(.top, customControls ? 110 : 0) // under the custom player's title
            }
            if let seconds = vm.retryCountdown {
                RetryOverlay(seconds: seconds) { vm.cancelRetry() }
            } else if let error = vm.failure {
                ErrorOverlay(title: error.title, message: error.message, onRetry: { vm.retry() }, onBack: close, onDiagnose: diagnose)
            }
            if let countdown = vm.nextEpisodeCountdown, let next = vm.nextEpisode {
                NextEpisodePrompt(episode: next, countdown: countdown, onPlay: { vm.playNextEpisode() }, onCancel: { vm.cancelNextEpisode() })
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(40)
            }
            if let seconds = vm.sleepWarning {
                SleepWarningPill(seconds: seconds, onExtend: { vm.extendSleep() }, onCancel: { vm.cancelSleep() })
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(40)
            }
            if let busy = vm.busy {
                BusyDialog(busy: busy, onPauseDownloads: { vm.pauseDownloadsAndPlay() }, onCancel: close)
            }
            if let seconds = vm.stillWatchingCountdown {
                StillWatchingDialog(seconds: seconds, onContinue: { vm.continueWatching() }, onExit: { vm.exitFromPrompt() })
            }
        }
        .animation(.easeOut(duration: 0.2), value: vm.miniGuideVisible)
        .onChange(of: vm.engineGeneration, initial: true) { _, _ in
            if let engine = vm.engine { customControls = !(engine is AVPlayerEngine) }
        }
        .sheet(isPresented: $vm.showChannelList) {
            ChannelDrawer(vm: vm, core: app.core) { vm.showChannelList = false }
                .frame(width: 900, height: 900)
                .background(Theme.background)
        }
        .sheet(isPresented: $vm.showSyncPanel) { TVSyncPanel(vm: vm) { vm.showSyncPanel = false } }
        .sheet(isPresented: $vm.showSubtitlePanel) { TVTracksPanel(vm: vm) }
        .sheet(isPresented: $vm.showEpisodesPanel) {
            EpisodesDialog(episodes: vm.episodes, currentId: vm.currentEpisodeId,
                           onSelect: { episode in
                               vm.showEpisodesPanel = false
                               // The player under this sheet is replaced when the episode changes: only once the
                               // sheet is gone, so that the focus goes back to a player that is there.
                               Task { @MainActor in
                                   try? await Task.sleep(for: .milliseconds(600))
                                   vm.playEpisode(episode)
                               }
                           },
                           onDismiss: { vm.showEpisodesPanel = false })
                .frame(width: 860) // a sheet is as wide as its content asks: room for the episode titles
        }
        .sheet(isPresented: $vm.showMorePanel) { TVMorePanel(vm: vm, diagnose: diagnose) }
        .onChange(of: vm.channel?.id) { _, _ in vm.showChannelList = false }
    }
}

/// Native tvOS player: Siri Remote transport, info panel, audio/subtitle menus.
private struct TVPlayerController: UIViewControllerRepresentable {
    let player: AVPlayer
    let vm: PlayerViewModel
    @Binding var speed: Float
    let diagnose: () -> Void

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = ZapPlayerViewController()
        vc.player = player
        vc.allowsPictureInPicturePlayback = false
        // Honours the user's "Adatta frequenza / gamma dinamica" system setting.
        vc.appliesPreferredDisplayCriteriaAutomatically = true
        vc.onAnyPress = { vm.interaction() }
        if vm.isLive {
            vc.onUp = { vm.zap(1) }
            vc.onDown = { vm.zap(-1) }
            vc.onLeft = { vm.showChannelList = true }
            vc.onPlayPauseDoubleTap = { vm.back() }
        }
        return vc
    }

    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {
        if vc.player !== player { vc.player = player }
        // "Velocità": the rate play starts and resumes at, and the current one when already playing.
        if !vm.isLive, player.defaultRate != speed {
            player.defaultRate = speed
            if player.rate > 0 { player.rate = speed }
        }
        vc.transportBarCustomMenuItems = Self.menu(vm, speed: $speed, diagnose: diagnose)
        // Only in the last seconds (next-episode countdown): a contextual action is shown with focus, and while it was
        // up for the whole episode it took the remote's clicks and held arrows away from the transport bar (no ±10 s,
        // no scrubbing). The transport bar has "Prossimo episodio" the rest of the time.
        if vm.nextEpisode != nil, !vm.isLive, vm.nextEpisodeCountdown != nil {
            vc.contextualActions = [UIAction(title: "Prossimo episodio", image: UIImage(systemName: "forward.end.fill")) { _ in
                vm.playNextEpisode()
            }]
        } else {
            vc.contextualActions = []
        }
    }

    /// The transport bar's buttons: the same actions in the same order as the row of the other players (Apple's
    /// bar shows them as icons next to the title; the name is the title of the menu each one opens).
    /// Episode: Velocità · Episodi · Audio e sottotitoli · Altro · Prossimo episodio. Film: Velocità · Audio e
    /// sottotitoli · Altro. Live: Canali · Ultimo canale · Audio e sottotitoli · Altro. The native bar has no
    /// ±10 s buttons: a click on the left / right of the remote does that.
    @MainActor static func menu(_ vm: PlayerViewModel, speed: Binding<Float>, diagnose: @escaping () -> Void) -> [UIMenuElement] {
        typealias Kind = PlayerAction.Kind
        func image(_ kind: Kind) -> UIImage? { UIImage(systemName: kind.symbol) }
        var items: [UIMenuElement] = []
        if vm.isLive {
            items.append(UIAction(title: Kind.channels.label, image: image(.channels),
                                  attributes: vm.zapList.count > 1 ? [] : .disabled) { _ in vm.showChannelList = true })
            if vm.lastChannelName != nil {
                items.append(UIAction(title: Kind.lastChannel.label, image: image(.lastChannel)) { _ in vm.back() })
            }
        } else {
            let current = speed.wrappedValue
            items.append(UIMenu(title: PlayerAction.speedLabel(current), image: image(.speed), options: .singleSelection,
                                children: PlayerAction.speeds.map { value in
                UIAction(title: PlayerAction.speedChoice(value), state: value == current ? .on : .off) { _ in speed.wrappedValue = value }
            }))
            if vm.isEpisode {
                items.append(UIAction(title: Kind.episodes.label, image: image(.episodes)) { _ in vm.showEpisodesPanel = true })
            }
        }
        items.append(tracksMenu(vm))
        items.append(UIMenu(title: Kind.more.label, image: image(.more), children: [
            UIMenu(title: "Timer di spegnimento", subtitle: vm.sleepRemainingText, image: UIImage(systemName: "moon.zzz"),
                   children: SleepChoice.allCases.filter { $0 != .programEnd || vm.canSleepAtProgramEnd }.map { choice in
                UIAction(title: choice.title) { _ in choice.apply(to: vm) }
            }),
            UIAction(title: "Sincronizzazione audio", image: UIImage(systemName: "waveform")) { _ in vm.showSyncPanel = true },
            UIAction(title: "Statistiche", image: UIImage(systemName: "chart.bar.xaxis"), state: vm.showStats ? .on : .off) { _ in
                vm.showStats.toggle()
            },
            UIAction(title: "Perché si blocca?", image: UIImage(systemName: "stethoscope")) { _ in diagnose() },
        ]))
        if vm.isEpisode {
            // Dimmed when there is no episode after this one. The previous one is in "Episodi".
            items.append(UIAction(title: Kind.next.label, image: image(.next),
                                  attributes: vm.nextEpisode == nil ? .disabled : []) { _ in vm.playNextEpisode() })
        }
        return items
    }

    /// "Audio e sottotitoli", always in the transport bar: the audio track, the subtitle track (both also offered
    /// by the system panel when the stream declares its tracks) and the subtitle style.
    @MainActor static func tracksMenu(_ vm: PlayerViewModel) -> UIMenu {
        let st = vm.subtitleStyle
        var children: [UIMenuElement] = []
        // Also the tracks the system panel doesn't know: a file's tracks outside an alternate group, the audio
        // streams muxed in a channel's HLS segments (played by reopening the stream with VLC).
        if vm.audioTracks.count > 1 {
            children.append(UIMenu(title: "Audio", options: .singleSelection, children: vm.audioTracks.map { t in
                UIAction(title: t.name, state: t.isSelected ? .on : .off) { _ in vm.selectAudio(t) }
            }))
        } else if let only = vm.audioTracks.first {
            children.append(UIAction(title: "Audio: \(only.name)", attributes: .disabled) { _ in })
        }
        if vm.subtitleTracks.isEmpty {
            // Short: the system menu cuts a longer line ("Nessun sottotitolo in questo co…").
            children.append(UIAction(title: "Nessun sottotitolo", attributes: .disabled) { _ in })
        } else {
            children.append(UIMenu(title: "Lingua sottotitoli", options: .singleSelection, children:
                [UIAction(title: "Disattivati", state: vm.subtitleTracks.contains { $0.isSelected } ? .off : .on) { _ in vm.selectSubtitle(nil) }]
                + vm.subtitleTracks.map { t in UIAction(title: t.name, state: t.isSelected ? .on : .off) { _ in vm.selectSubtitle(t) } }))
        }
        children.append(UIMenu(title: "Dimensione", options: .singleSelection, children: SubtitleChoices.scales.map { v in
            UIAction(title: "\(Int(v * 100))%", state: st?.scale == v ? .on : .off) { _ in vm.updateSubtitleStyle(scale: v) }
        }))
        children.append(UIMenu(title: "Colore", options: .singleSelection, children: SubtitleChoices.colors.map { c in
            UIAction(title: SubtitleChoices.colorName(c), state: st?.color == c ? .on : .off) { _ in vm.updateSubtitleStyle(color: c) }
        }))
        children.append(UIMenu(title: "Sfondo del testo", options: .singleSelection, children: SubtitleChoices.backgrounds.map { b in
            UIAction(title: SubtitleChoices.backgroundName(b), state: st?.background == b ? .on : .off) { _ in vm.updateSubtitleStyle(background: b) }
        }))
        return UIMenu(title: PlayerAction.Kind.tracks.label, image: UIImage(systemName: PlayerAction.Kind.tracks.symbol), children: children)
    }
}

/// Live zapping with the Siri Remote: click up/down = next/previous channel, left = channel list,
/// double Play/Pause = last channel. Other presses keep the native behaviour.
final class ZapPlayerViewController: AVPlayerViewController {
    var onUp: (() -> Void)?
    var onDown: (() -> Void)?
    var onLeft: (() -> Void)?
    var onPlayPauseDoubleTap: (() -> Void)?
    var onAnyPress: (() -> Void)?
    private var lastPlayPause = Date.distantPast

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        onAnyPress?()
        var handled = false
        for press in presses {
            switch press.type {
            case .upArrow where onUp != nil: onUp?(); handled = true
            case .downArrow where onDown != nil: onDown?(); handled = true
            case .leftArrow where onLeft != nil: onLeft?(); handled = true
            case .playPause where onPlayPauseDoubleTap != nil:
                if Date().timeIntervalSince(lastPlayPause) < 0.4 { onPlayPauseDoubleTap?(); handled = true }
                lastPlayPause = Date()
            default: break
            }
        }
        if !handled { super.pressesBegan(presses, with: event) }
    }
}

/// Audio / subtitle delay on tvOS (Android DelayDialog values).
private struct TVSyncPanel: View {
    @Bindable var vm: PlayerViewModel
    let onDone: () -> Void

    var body: some View {
        VStack(spacing: 40) {
            DelayDialog(title: "Sincronizzazione audio", valueMs: vm.audioDelayMs, step: 50, onChange: { vm.setAudioDelay($0) }, onDismiss: onDone)
            if !vm.subtitleTracks.isEmpty {
                DelayDialog(title: "Ritardo sottotitoli", valueMs: vm.subtitleDelayMs, step: 100, onChange: { vm.setSubtitleDelay($0) }, onDismiss: onDone)
            }
        }
    }
}

/// "Audio e sottotitoli" on tvOS with the custom (VLC) player: the audio track, then the subtitle track and style.
/// Same menu as the iOS player.
private struct TVTracksPanel: View {
    @Bindable var vm: PlayerViewModel
    @State private var page: PlayerSheet = .text

    var body: some View {
        let close = { vm.showSubtitlePanel = false }
        switch page {
        case .audio:
            // The list can change while the dialog is open (tracks that show up late): select from the one shown.
            let tracks = vm.audioTracks
            OptionsDialog(title: "Audio", options: tracks.map { ($0.name, $0.isSelected) },
                          onSelect: { vm.selectAudio(tracks[$0]); page = .text }, onDismiss: { page = .text })
        case .textTrack:
            OptionsDialog(title: "Sottotitoli",
                          options: [("Disattivati", !vm.subtitleTracks.contains { $0.isSelected })] + vm.subtitleTracks.map { ($0.name, $0.isSelected) },
                          onSelect: { i in vm.selectSubtitle(i == 0 ? nil : vm.subtitleTracks[i - 1]); page = .text }, onDismiss: { page = .text })
        case .subSize:
            OptionsDialog(title: "Dimensione", options: SubtitleChoices.scales.map { ("\(Int($0 * 100))%", $0 == vm.subtitleStyle?.scale) },
                          onSelect: { vm.updateSubtitleStyle(scale: SubtitleChoices.scales[$0]); page = .text }, onDismiss: { page = .text })
        case .subColor:
            OptionsDialog(title: "Colore", options: SubtitleChoices.colors.map { (SubtitleChoices.colorName($0), $0 == vm.subtitleStyle?.color) },
                          onSelect: { vm.updateSubtitleStyle(color: SubtitleChoices.colors[$0]); page = .text }, onDismiss: { page = .text })
        case .subBackground:
            OptionsDialog(title: "Sfondo del testo", options: SubtitleChoices.backgrounds.map { (SubtitleChoices.backgroundName($0), $0 == vm.subtitleStyle?.background) },
                          onSelect: { vm.updateSubtitleStyle(background: SubtitleChoices.backgrounds[$0]); page = .text }, onDismiss: { page = .text })
        default:
            let st = vm.subtitleStyle
            let current = vm.subtitleTracks.first { $0.isSelected }?.name ?? "Disattivati"
            // A choice with several audio tracks, otherwise just which one it is.
            let audio = vm.audioTracks.first { $0.isSelected } ?? vm.audioTracks.first
            let entries: [(String, PlayerSheet?)] =
                (audio.map { [("Audio: \($0.name)", vm.audioTracks.count > 1 ? PlayerSheet.audio : nil)] } ?? [])
                + (vm.subtitleTracks.isEmpty ? [("Nessun sottotitolo in questo contenuto", nil)] : [("Lingua sottotitoli: \(current)", .textTrack)])
                + [("Dimensione: \(Int((st?.scale ?? 1) * 100))%", .subSize),
                   ("Colore: \(SubtitleChoices.colorName(st?.color ?? .white))", .subColor),
                   ("Sfondo del testo: \(SubtitleChoices.backgroundName(st?.background ?? .none))", .subBackground)]
            MenuDialog(title: PlayerAction.Kind.tracks.label, items: entries.map(\.0), onSelect: { i in if let next = entries[i].1 { page = next } }, onDismiss: close)
        }
    }
}

/// "Altro" on tvOS with the custom (VLC) player: what the sync and statistics buttons of its row used to open,
/// plus the sleep timer and the connection test (which only Apple's player had). Same menu as the iOS player.
private struct TVMorePanel: View {
    @Bindable var vm: PlayerViewModel
    let diagnose: () -> Void
    @State private var page: PlayerSheet = .menu

    var body: some View {
        let close = { vm.showMorePanel = false }
        switch page {
        case .sleep:
            let choices = SleepChoice.allCases.filter { $0 != .programEnd || vm.canSleepAtProgramEnd }
            OptionsDialog(title: vm.sleepRemainingText ?? "Timer di spegnimento",
                          options: choices.map { ($0.title, $0 == .off && vm.sleepRemainingText == nil) },
                          onSelect: { choices[$0].apply(to: vm) }, onDismiss: close)
        case .audioSync:
            TVSyncPanel(vm: vm, onDone: close)
        default:
            let entries: [(String, PlayerSheet?)] = [("Timer di spegnimento", .sleep), ("Sincronizzazione audio", .audioSync),
                                                     ("Statistiche: \(vm.showStats ? "ON" : "OFF")", nil), ("Perché si blocca?", nil)]
            MenuDialog(title: PlayerAction.Kind.more.label, items: entries.map(\.0), onSelect: { i in
                let (label, next) = entries[i]
                if let next {
                    page = next
                } else if label.hasPrefix("Statistiche") {
                    vm.showStats.toggle()
                    close()
                } else {
                    close()
                    // This panel is a sheet over the player: the player closes (and the connection test opens)
                    // once the sheet is gone, not while it is still going away.
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(600))
                        diagnose()
                    }
                }
            }, onDismiss: close)
        }
    }
}

/// What can hold the focus by name in the custom player: the others are reached from these with the remote.
private enum TVPlayerFocus: Hashable {
    case seekBar, play
}

/// Remote-friendly controls for the VLC engine, arranged as on iPhone / iPad: title and subtitle at the top left,
/// −10 s / play-pause / +10 s, the seek bar (live: the programme on air) and under it one row of labelled actions.
private struct TVCustomPlayer: View {
    @Bindable var vm: PlayerViewModel
    let engine: PlayerEngine
    let close: () -> Void
    @State private var holdScrub = TVHoldScrubber()
    @FocusState private var focus: TVPlayerFocus?
    /// Why an action that is always in its place can't be used now (the speed, with this player), shown for 4 s.
    @State private var hint: String?

    private var canSeek: Bool { !vm.isLive && vm.duration > 0 }

    var body: some View {
        ZStack {
            EngineView(engine: engine).id(vm.engineGeneration).ignoresSafeArea()
            // Not under the next-episode prompt ("Prossimo episodio tra N s"): it sat on the row of actions, and
            // its two buttons are what the remote should reach then.
            if vm.nextEpisodeCountdown == nil {
                VStack(spacing: 0) {
                    top
                    Spacer(minLength: 0)
                    bottom
                }
            }
            if let text = hint {
                PlayerNotice(text: text)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 170)
                    .task(id: text) {
                        try? await Task.sleep(for: .seconds(4))
                        if hint == text { hint = nil }
                    }
            }
        }
        // VOD: the seek bar has the first focus, as in the system player (held arrows scrub at once). Live, or a
        // video whose length isn't known yet: play / pause.
        .defaultFocus($focus, canSeek ? .seekBar : .play)
        // The length arrives a moment after the player opens: the focus still on play / pause goes to the seek bar.
        .onChange(of: canSeek) { _, seekable in
            if seekable, focus == .play { focus = .seekBar }
        }
        // Another episode: focus back on the seek bar. "Prossimo episodio" just pressed can turn disabled (last
        // episode) and a disabled button must not keep the focus.
        .onChange(of: "\(vm.previousEpisode?.id ?? "-")|\(vm.nextEpisode?.id ?? "-")") { _, _ in
            focus = canSeek ? .seekBar : .play
        }
        // The prompt is gone ("Annulla"): the controls are back, and the focus with them.
        .onChange(of: vm.nextEpisodeCountdown == nil) { _, controlsBack in
            if controlsBack { focus = canSeek ? .seekBar : .play }
        }
        .onPlayPauseCommand { vm.togglePlay() }
        .onMoveCommand { direction in
            vm.interaction()
            guard vm.isLive else { return }
            switch direction {
            case .up: vm.zap(1)
            case .down: vm.zap(-1)
            case .left: vm.showChannelList = true
            default: break
            }
        }
        .onExitCommand(perform: close)
    }

    /// VOD: "Indietro" and the title. Live: the title only. The remote's up / down change channel there (every
    /// press, also one that moves the focus), so a live channel has a single row to focus, the one at the bottom;
    /// Menu / Back on the remote closes the player, as everywhere on Apple TV.
    private var top: some View {
        HStack(spacing: 24) {
            if !vm.isLive {
                RoundIconButton(symbol: "arrow.left", label: "Indietro", size: 76, tint: .white, action: close)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(vm.title).font(AppFont.titleLarge).foregroundStyle(.white).lineLimit(1)
                if let sub = vm.subtitle, !sub.isEmpty {
                    Text(sub).font(AppFont.bodyLarge).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 60).padding(.top, 20).padding(.bottom, 70)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LinearGradient(colors: [.black.opacity(0.7), .clear], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
        .focusSection()
    }

    private var bottom: some View {
        VStack(spacing: 22) {
            if vm.isLive {
                LiveProgramInfo(vm: vm)
            } else {
                // −10 s, play / pause, +10 s. Previous / next episode are "Episodi" and "Prossimo episodio" below.
                HStack(spacing: 40) {
                    RoundIconButton(symbol: "gobackward.10", label: "Indietro 10 secondi", size: 76, tint: .white) { vm.seek(by: -10) }
                    playPause
                    RoundIconButton(symbol: "goforward.10", label: "Avanti 10 secondi", size: 76, tint: .white) { vm.seek(by: 10) }
                }
                .frame(maxWidth: .infinity)
                .focusSection()
                if canSeek {
                    TVSeekBar(vm: vm, scrubber: holdScrub, focus: $focus)
                }
            }
            HStack(spacing: 14) {
                if vm.isLive { playPause }
                ForEach(actions) { TVActionButton(action: $0) }
            }
            .frame(maxWidth: .infinity)
            .focusSection()
        }
        .padding(60)
        .frame(maxWidth: .infinity)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
    }

    /// Always there (loading is the spinner in the middle of the screen): the focus never loses its button.
    private var playPause: some View {
        RoundIconButton(symbol: vm.isPlaying ? "pause.fill" : "play.fill", label: vm.isPlaying ? "Pausa" : "Riproduci", size: 76,
                        background: .white.opacity(0.16), tint: .white) { vm.togglePlay() }
            .focused($focus, equals: .play)
    }

    /// The same actions in the same order as on iPhone / iPad.
    private var actions: [PlayerAction] {
        let tracks = PlayerAction(.tracks) { vm.showSubtitlePanel = true }
        let more = PlayerAction(.more) { vm.showMorePanel = true }
        if vm.isLive {
            var list = [PlayerAction(.channels, enabled: vm.zapList.count > 1) { vm.showChannelList = true }]
            if vm.lastChannelName != nil {
                list.append(PlayerAction(.lastChannel) { vm.back() })
            }
            return list + [tracks, more]
        }
        // The speed is AVPlayer's: this player has the action in its place, dimmed, and says so.
        var list = [PlayerAction(.speed, label: PlayerAction.speedLabel(1), dimmed: true) {
            hint = "La velocità non è disponibile per questo formato video"
        }]
        if vm.isEpisode {
            list.append(PlayerAction(.episodes) { vm.showEpisodesPanel = true })
        }
        list += [tracks, more]
        if vm.isEpisode {
            list.append(PlayerAction(.next, enabled: vm.nextEpisode != nil) { vm.playNextEpisode() })
        }
        return list
    }
}

/// One action of the Apple TV player's row: icon and name, focusable. Not usable now: dimmed, and the focus skips it.
private struct TVActionButton: View {
    let action: PlayerAction

    var body: some View {
        Button(action: action.action) {
            HStack(spacing: 14) {
                Image(systemName: action.symbol).font(.system(size: 30, weight: .semibold))
                Text(action.label).font(AppFont.titleMedium).lineLimit(1)
            }
            .foregroundStyle(.white)
            .padding(.vertical, 18).padding(.horizontal, 26)
            .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(radius: 22, scale: 1.06))
        .disabled(!action.enabled)
        .opacity(action.enabled && !action.dimmed ? 1 : 0.38)
        .accessibilityLabel(action.label)
    }
}
#endif
