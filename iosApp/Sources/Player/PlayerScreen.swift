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

    private var blocking: Bool { vm.failure != nil || vm.retryCountdown != nil || vm.busy != nil }
    private var avEngine: AVPlayerEngine? { vm.engine as? AVPlayerEngine }

    var body: some View {
        ZStack {
            if let engine = vm.engine {
                EngineView(engine: engine)
                    .id(vm.engineGeneration)
                    .ignoresSafeArea()
            }
            // Gesture surface: tap toggles controls (or closes the drawer), vertical swipe zaps on live, double tap
            // left/right seeks ∓10 s where seeking is possible (elsewhere the single tap stays immediate).
            GeometryReader { geo in
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(videoTapGesture(width: geo.size.width))
                    .gesture(DragGesture(minimumDistance: 30).onEnded { value in
                        guard vm.isLive, abs(value.translation.height) > abs(value.translation.width), abs(value.translation.height) > 80 else { return }
                        vm.zap(value.translation.height < 0 ? 1 : -1)
                    })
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
            if vm.spinnerVisible && !blocking && !controlsVisible {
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
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .padding(.top, 84)

            if let seconds = vm.sleepWarning {
                SleepWarningPill(seconds: seconds, onExtend: { vm.extendSleep() }, onCancel: { vm.cancelSleep() })
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }

            if controlsVisible && !blocking {
                controls.transition(.opacity)
            }

            if vm.isLive && vm.miniGuideVisible && !controlsVisible && !drawerOpen {
                ZapBanner(vm: vm)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .transition(.opacity)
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
            // STEPLAYER_DEMO_SHEET=menu|text|sleep|speed|aspect|audio (with STEPLAYER_DEMO_CONTROLS=1): opens that dialog.
            switch env["STEPLAYER_DEMO_SHEET"] {
            case "menu": open(.menu)
            case "audio": open(.audio)
            case "text": open(.text)
            case "sleep": open(.sleep)
            case "speed": open(.speed)
            case "aspect": open(.aspect)
            default: break
            }
        }
        .task {
            // STEPLAYER_DEMO_SCRIPT="6:zap,0.7:zap,5:toggle,1:seek=-0,3:state": timed player actions, each
            // "<seconds to wait>:<action>", logged with the player's state (lifecycle checks without touches).
            // Actions: zap, toggle, seek=<s> (negative: from the end), cancelnext, next, prev, pip, sleep=<minutes>,
            // close, reopen (close, then the same item again 0.6 s later), state.
            guard let script = ProcessInfo.processInfo.environment["STEPLAYER_DEMO_SCRIPT"], !Self.demoScriptStarted else { return }
            Self.demoScriptStarted = true // once per launch: not again in a player reopened by the script
            let vm = vm, app = app, close = close
            let pip = { [weak vm] in
                guard let controller = (vm?.engine as? AVPlayerEngine)?.pipController else { return }
                controller.startPictureInPicture()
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
                    case "dtap": burstSeek(forward: action.hasSuffix("right")) // dtap=left|right: one double-tap step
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
                    PlaybackErrorText.note("demo \(action): \(vm.demoState)")
                }
            }
        }
        #endif
        .onChange(of: speed) { _, _ in applyVideoSettings() }
    }

    #if DEBUG
    private static var demoScriptStarted = false
    #endif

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

    private func applyVideoSettings() {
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

    // MARK: Controls (top bar, centre transport, bottom live info / seek bar)

    private var controls: some View {
        ZStack {
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(0.75), .clear], startPoint: .top, endPoint: .bottom).frame(height: 150)
                Spacer()
                LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom).frame(height: 170)
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)

            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 0)
                bottom
                    .padding(.horizontal, 24).padding(.vertical, 18)
            }
            centre
        }
        // Over the video in landscape: past this size the title, transport and programme lines collide.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    /// Title on the left, actions on the right. With many actions (live: last channel, list; audio, subtitles,
    /// format, options, speed, PiP, AirPlay) on a narrow screen the row didn't fit and the title covered the
    /// actions: now the title shrinks first (ellipsis) and, if even that isn't enough, the actions move to a second
    /// row under the title.
    private var topBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                RoundIconButton(symbol: "arrow.left", label: "Indietro", tint: .white, action: close)
                Spacer().frame(width: 8)
                // Ideal width 160: the row "fits" as long as the actions and a short title do; the title then takes
                // whatever space is left and truncates.
                titleBlock.frame(minWidth: 0, idealWidth: 160, maxWidth: .infinity, alignment: .leading)
                Spacer().frame(width: 8)
                topActions
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 0) {
                    RoundIconButton(symbol: "arrow.left", label: "Indietro", tint: .white, action: close)
                    Spacer().frame(width: 8)
                    titleBlock.frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    topActions
                }
            }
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

    /// The action icons, never compressed (fixed size): only the title gives way.
    private var topActions: some View {
        HStack(spacing: 0) {
            if vm.isLive && vm.lastChannelName != nil {
                RoundIconButton(symbol: "clock.arrow.circlepath", label: "Ultimo canale", tint: .white) { vm.back(); poke() }
            }
            if vm.isLive && vm.zapList.count > 1 {
                RoundIconButton(symbol: "list.bullet", label: "Canali", tint: .white) {
                    vm.interaction()
                    controlsVisible = false
                    withAnimation(.easeOut(duration: 0.22)) { drawerOpen = true }
                }
            }
            if vm.audioTracks.count > 1 {
                RoundIconButton(symbol: "music.note", label: "Audio", tint: .white) { open(.audio) }
            }
            // Always visible: style and track choice even when the stream has no subtitles (or they load late).
            RoundIconButton(symbol: "captions.bubble", label: "Sottotitoli", tint: .white) { open(.text) }
            if avEngine != nil {
                RoundIconButton(symbol: "aspectratio", label: "Formato", tint: .white) { open(.aspect) }
            }
            RoundIconButton(symbol: "slider.horizontal.3", label: "Opzioni", tint: .white) { open(.menu) }
            if !vm.isLive && avEngine != nil {
                RoundIconButton(symbol: "gauge.with.dots.needle.67percent", label: "Velocità", tint: .white) { open(.speed) }
            }
            if let pip = avEngine?.pipController {
                RoundIconButton(symbol: "pip.enter", label: "Picture in picture", tint: .white) { pip.startPictureInPicture() }
            }
            AirPlayButton().frame(width: 44, height: 44).accessibilityLabel("AirPlay")
        }
        .fixedSize()
    }

    private var centre: some View {
        // Episodes: previous / next episode on the outside (Netflix / YouTube). Tighter spacing so the five buttons
        // fit a 375 pt wide phone in portrait.
        HStack(spacing: vm.isEpisode ? 16 : 28) {
            if vm.isEpisode {
                EpisodeStepButton(forward: false, size: 48, enabled: vm.previousEpisode != nil) { vm.playPreviousEpisode(); poke() }
            }
            if canSeek {
                RoundIconButton(symbol: "gobackward.10", label: "Indietro 10 secondi", size: 56, tint: .white) { skipTaps += 1; vm.seek(by: -10); poke() }
            }
            PlayPauseButton(isPlaying: vm.isPlaying, buffering: vm.spinnerVisible) { vm.togglePlay(); poke() }
            if canSeek {
                RoundIconButton(symbol: "goforward.10", label: "Avanti 10 secondi", size: 56, tint: .white) { skipTaps += 1; vm.seek(by: 10); poke() }
            }
            if vm.isEpisode {
                EpisodeStepButton(forward: true, size: 48, enabled: vm.nextEpisode != nil) { vm.playNextEpisode(); poke() }
            }
        }
        .sensoryFeedback(.impact(weight: .light, intensity: 0.6), trigger: skipTaps)
    }

    private var canSeek: Bool { !vm.isLive && vm.duration > 0 }

    @ViewBuilder private var bottom: some View {
        if vm.isLive {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    LiveBadge()
                    Text(vm.nowProgram?.title ?? "Nessuna informazione sul programma").font(AppFont.titleMedium).foregroundStyle(.white).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let p = vm.nowProgram {
                        Text("\(Fmt.time(p.startAt)) – \(Fmt.time(p.endAt))").font(AppFont.labelLarge).foregroundStyle(.white.opacity(0.7))
                    }
                }
                if let p = vm.nowProgram {
                    EpgProgressBar(startAt: p.startAt, endAt: p.endAt, height: 4).padding(.top, 10)
                }
                if let n = vm.nextProgram {
                    Text("Dopo: \(Fmt.time(n.startAt))  \(n.title)").font(AppFont.bodyMedium).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                        .padding(.top, 8)
                }
            }
        } else {
            let total = max(vm.duration, 1)
            let value = scrub ?? vm.currentTime
            VStack(spacing: 2) {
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
                HStack {
                    Text(Fmt.clock(value)).font(AppFont.labelLarge).foregroundStyle(.white).monospacedDigit()
                    Spacer()
                    Text(vm.duration > 0 ? "-" + Fmt.clock(max(0, vm.duration - value)) : "")
                        .font(AppFont.labelLarge).foregroundStyle(.white.opacity(0.7)).monospacedDigit()
                }
            }
            // Controls closed mid-drag (a dialog, PiP...): never leave the player silenced in preview mode.
            .onDisappear { if scrub != nil || vm.scrubbing { vm.endScrub(at: nil); scrub = nil; thumbnails.reset() } }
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
            let st = vm.subtitleStyle
            let current = vm.subtitleTracks.first { $0.isSelected }?.name ?? "Disattivati"
            let entries: [(String, PlayerSheet?)] =
                (vm.subtitleTracks.isEmpty ? [("Nessun sottotitolo in questo contenuto", nil)] : [("Lingua sottotitoli: \(current)", .textTrack)])
                + [("Dimensione: \(Int((st?.scale ?? 1) * 100))%", .subSize),
                   ("Colore: \(SubtitleChoices.colorName(st?.color ?? .white))", .subColor),
                   ("Sfondo del testo: \(SubtitleChoices.backgroundName(st?.background ?? .none))", .subBackground)]
                + (vm.subtitleTracks.isEmpty ? [] : [("Ritardo sottotitoli", .subSync)])
            MenuDialog(title: "Sottotitoli", items: entries.map(\.0), onSelect: { i in sheet = entries[i].1 ?? .text }, onDismiss: dismiss)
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
            let speeds: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 2]
            OptionsDialog(title: "Velocità",
                          options: speeds.map { ($0 == 1 ? "Normale" : "\(String(format: "%g", $0).replacingOccurrences(of: ".", with: ","))x", $0 == speed) },
                          onSelect: { speed = speeds[$0] }, onDismiss: dismiss)
        case .menu:
            let entries: [(String, PlayerSheet?)] = [("Timer di spegnimento", .sleep), ("Sincronizzazione audio", .audioSync)]
                + (vm.subtitleTracks.isEmpty ? [] : [("Ritardo sottotitoli", .subSync)])
                + [("Statistiche: \(vm.showStats ? "ON" : "OFF")", nil), ("Perché si blocca?", nil)]
            MenuDialog(title: "Opzioni", items: entries.map(\.0), onSelect: { i in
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
    var focus: FocusState<Bool>.Binding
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
            .focused(focus)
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

/// "Episodio precedente" / "Episodio successivo" next to the ±10 s buttons (iOS and tvOS). Without an episode in
/// that direction it stays in place, dimmed and disabled (not focusable on tvOS), so the row never shifts.
private struct EpisodeStepButton: View {
    let forward: Bool
    var size: CGFloat
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        RoundIconButton(symbol: forward ? "forward.end.fill" : "backward.end.fill",
                        label: forward ? "Episodio successivo" : "Episodio precedente", size: size, tint: .white, action: action)
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.35)
    }
}

// MARK: - tvOS

#if os(tvOS)
private struct TVPlayerContent: View {
    @Bindable var vm: PlayerViewModel
    let close: () -> Void
    let diagnose: () -> Void
    @Environment(AppModel.self) private var app

    private var blocking: Bool { vm.failure != nil || vm.retryCountdown != nil || vm.busy != nil }

    var body: some View {
        ZStack {
            if let av = vm.engine as? AVPlayerEngine {
                TVPlayerController(player: av.player, vm: vm, diagnose: diagnose)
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
                    .allowsHitTesting(false)
            }
            if vm.showStats && !vm.statsLines.isEmpty {
                StatsOverlay(lines: vm.statsLines)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(60)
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
        .sheet(isPresented: $vm.showChannelList) {
            ChannelDrawer(vm: vm, core: app.core) { vm.showChannelList = false }
                .frame(width: 900, height: 900)
                .background(Theme.background)
        }
        .sheet(isPresented: $vm.showSyncPanel) { TVSyncPanel(vm: vm) }
        .sheet(isPresented: $vm.showSubtitlePanel) { TVSubtitlePanel(vm: vm) }
        .sheet(isPresented: $vm.showAudioPanel) { TVAudioPanel(vm: vm) }
        .onChange(of: vm.channel?.id) { _, _ in vm.showChannelList = false }
    }
}

/// Native tvOS player: Siri Remote transport, info panel, audio/subtitle menus.
private struct TVPlayerController: UIViewControllerRepresentable {
    let player: AVPlayer
    let vm: PlayerViewModel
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
        vc.transportBarCustomMenuItems = Self.menu(vm, diagnose: diagnose)
        // Only in the last seconds (next-episode countdown): a contextual action is shown with focus, and while it was
        // up for the whole episode it took the remote's clicks and held arrows away from the transport bar (no ±10 s,
        // no scrubbing). The transport bar has "Episodio successivo" the rest of the time.
        if vm.nextEpisode != nil, !vm.isLive, vm.nextEpisodeCountdown != nil {
            vc.contextualActions = [UIAction(title: "Prossimo episodio", image: UIImage(systemName: "forward.end.fill")) { _ in
                vm.playNextEpisode()
            }]
        } else {
            vc.contextualActions = []
        }
    }

    /// Transport-bar menus (Android "Opzioni"): channel list, last channel, sleep timer, sync, stats, diagnosis.
    @MainActor static func menu(_ vm: PlayerViewModel, diagnose: @escaping () -> Void) -> [UIMenuElement] {
        var items: [UIMenuElement] = []
        // Episodes: previous / next episode as the first transport-bar buttons (the native bar has no ±10 s buttons:
        // a click on the left / right of the remote does that). Dimmed when there is no episode that way.
        if vm.isEpisode {
            items.append(UIAction(title: "Episodio precedente", image: UIImage(systemName: "backward.end.fill"),
                                  attributes: vm.previousEpisode == nil ? .disabled : []) { _ in vm.playPreviousEpisode() })
            items.append(UIAction(title: "Episodio successivo", image: UIImage(systemName: "forward.end.fill"),
                                  attributes: vm.nextEpisode == nil ? .disabled : []) { _ in vm.playNextEpisode() })
        }
        // Also the tracks the system panel doesn't know: a file's tracks outside an alternate group, the audio
        // streams muxed in a channel's HLS segments (played by reopening the stream with VLC).
        if vm.audioTracks.count > 1 {
            items.append(UIMenu(title: "Audio", image: UIImage(systemName: "music.note"), options: .singleSelection,
                                children: vm.audioTracks.map { t in
                UIAction(title: t.name, state: t.isSelected ? .on : .off) { _ in vm.selectAudio(t) }
            }))
        }
        items.append(subtitleMenu(vm))
        if vm.isLive && vm.zapList.count > 1 {
            items.append(UIAction(title: "Canali", image: UIImage(systemName: "list.bullet")) { _ in vm.showChannelList = true })
        }
        if vm.isLive && vm.lastChannelName != nil {
            items.append(UIAction(title: "Ultimo canale", image: UIImage(systemName: "clock.arrow.circlepath")) { _ in vm.back() })
        }
        items.append(UIMenu(title: "Timer di spegnimento", subtitle: vm.sleepRemainingText, image: UIImage(systemName: "moon.zzz"),
                            children: SleepChoice.allCases.filter { $0 != .programEnd || vm.canSleepAtProgramEnd }.map { choice in
            UIAction(title: choice.title) { _ in choice.apply(to: vm) }
        }))
        items.append(UIAction(title: "Sincronizzazione audio", image: UIImage(systemName: "waveform")) { _ in vm.showSyncPanel = true })
        items.append(UIAction(title: "Statistiche", image: UIImage(systemName: "chart.bar.xaxis"), state: vm.showStats ? .on : .off) { _ in
            vm.showStats.toggle()
        })
        items.append(UIAction(title: "Perché si blocca?", image: UIImage(systemName: "stethoscope")) { _ in diagnose() })
        return items
    }

    /// Always in the transport bar: track (also offered by the system panel when the stream has tracks) and style.
    @MainActor static func subtitleMenu(_ vm: PlayerViewModel) -> UIMenu {
        let st = vm.subtitleStyle
        var children: [UIMenuElement] = []
        if vm.subtitleTracks.isEmpty {
            children.append(UIAction(title: "Nessun sottotitolo in questo contenuto", attributes: .disabled) { _ in })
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
        return UIMenu(title: "Sottotitoli", image: UIImage(systemName: "captions.bubble"), children: children)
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
    var body: some View {
        VStack(spacing: 40) {
            DelayDialog(title: "Sincronizzazione audio", valueMs: vm.audioDelayMs, step: 50, onChange: { vm.setAudioDelay($0) }) { vm.showSyncPanel = false }
            if !vm.subtitleTracks.isEmpty {
                DelayDialog(title: "Ritardo sottotitoli", valueMs: vm.subtitleDelayMs, step: 100, onChange: { vm.setSubtitleDelay($0) }) { vm.showSyncPanel = false }
            }
        }
    }
}

/// Audio track on tvOS with the custom (VLC) player: same dialog as the iOS player.
private struct TVAudioPanel: View {
    @Bindable var vm: PlayerViewModel

    var body: some View {
        let tracks = vm.audioTracks
        OptionsDialog(title: "Audio", options: tracks.map { ($0.name, $0.isSelected) },
                      onSelect: { vm.selectAudio(tracks[$0]) }, onDismiss: { vm.showAudioPanel = false })
    }
}

/// Subtitle track and style on tvOS with the custom (VLC) player: same menu as the iOS player.
private struct TVSubtitlePanel: View {
    @Bindable var vm: PlayerViewModel
    @State private var page: PlayerSheet = .text

    var body: some View {
        let close = { vm.showSubtitlePanel = false }
        switch page {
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
            let entries: [(String, PlayerSheet?)] =
                (vm.subtitleTracks.isEmpty ? [("Nessun sottotitolo in questo contenuto", nil)] : [("Lingua sottotitoli: \(current)", .textTrack)])
                + [("Dimensione: \(Int((st?.scale ?? 1) * 100))%", .subSize),
                   ("Colore: \(SubtitleChoices.colorName(st?.color ?? .white))", .subColor),
                   ("Sfondo del testo: \(SubtitleChoices.backgroundName(st?.background ?? .none))", .subBackground)]
            MenuDialog(title: "Sottotitoli", items: entries.map(\.0), onSelect: { i in if let next = entries[i].1 { page = next } }, onDismiss: close)
        }
    }
}

/// Remote-friendly controls for the VLC engine (Android TV overlay layout).
private struct TVCustomPlayer: View {
    @Bindable var vm: PlayerViewModel
    let engine: PlayerEngine
    let close: () -> Void
    @State private var holdScrub = TVHoldScrubber()
    @FocusState private var seekBarFocused: Bool

    var body: some View {
        ZStack(alignment: .bottom) {
            EngineView(engine: engine).id(vm.engineGeneration).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 18) {
                Text(vm.title).font(AppFont.titleLarge).foregroundStyle(.white)
                if !vm.isLive && vm.duration > 0 {
                    TVSeekBar(vm: vm, scrubber: holdScrub, focus: $seekBarFocused)
                }
                HStack(spacing: 30) {
                    if vm.isLive {
                        RoundIconButton(symbol: "chevron.up", label: "Canale successivo", size: 76, tint: .white) { vm.zap(1) }
                        playPause
                        RoundIconButton(symbol: "chevron.down", label: "Canale precedente", size: 76, tint: .white) { vm.zap(-1) }
                        RoundIconButton(symbol: "list.bullet", label: "Canali", size: 76, tint: .white) { vm.showChannelList = true }
                    } else {
                        // Focus order left → right: previous episode, −10, play/pause, +10, next episode.
                        if vm.isEpisode {
                            EpisodeStepButton(forward: false, size: 76, enabled: vm.previousEpisode != nil) { vm.playPreviousEpisode() }
                        }
                        RoundIconButton(symbol: "gobackward.10", label: "Indietro 10 secondi", size: 76, tint: .white) { vm.seek(by: -10) }
                        playPause
                        RoundIconButton(symbol: "goforward.10", label: "Avanti 10 secondi", size: 76, tint: .white) { vm.seek(by: 10) }
                        if vm.isEpisode {
                            EpisodeStepButton(forward: true, size: 76, enabled: vm.nextEpisode != nil) { vm.playNextEpisode() }
                        }
                    }
                    if vm.audioTracks.count > 1 {
                        RoundIconButton(symbol: "music.note", label: "Audio", size: 76, tint: .white) { vm.showAudioPanel = true }
                    }
                    RoundIconButton(symbol: "captions.bubble", label: "Sottotitoli", size: 76, tint: .white) { vm.showSubtitlePanel = true }
                    RoundIconButton(symbol: "waveform", label: "Sincronizzazione audio", size: 76, tint: .white) { vm.showSyncPanel = true }
                    RoundIconButton(symbol: "chart.bar.xaxis", label: "Statistiche", size: 76, tint: .white) { vm.showStats.toggle() }
                    RoundIconButton(symbol: "xmark", label: "Chiudi", size: 76, tint: .white, action: close)
                }
            }
            .padding(60)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
        }
        // VOD: the seek bar has the first focus, as in the system player (held arrows scrub at once).
        .defaultFocus($seekBarFocused, true)
        // Another episode: focus back on the seek bar. The episode button just pressed can turn disabled (first / last
        // episode) and a disabled button must not keep the focus.
        .onChange(of: "\(vm.previousEpisode?.id ?? "-")|\(vm.nextEpisode?.id ?? "-")") { _, _ in
            if !vm.isLive && vm.duration > 0 { seekBarFocused = true }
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

    @ViewBuilder private var playPause: some View {
        if vm.spinnerVisible {
            ProgressView().controlSize(.large).tint(Theme.primary).frame(width: 76, height: 76)
        } else {
            RoundIconButton(symbol: vm.isPlaying ? "pause.fill" : "play.fill", label: "Riproduci", size: 76,
                            background: .white.opacity(0.16), tint: .white) { vm.togglePlay() }
        }
    }
}
#endif
