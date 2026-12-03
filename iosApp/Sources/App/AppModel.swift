import Foundation
import UIKit
import Observation
import Shared

/// Something the user wants to watch. Drives the full-screen player.
enum PlayItem: Identifiable {
    case live(Channel, zapList: [Channel])
    case catchup(Channel, EpgProgram)
    case movie(Movie)
    case episode(Series, Episode, all: [Episode])

    var id: String {
        switch self {
        case let .live(c, _): return "live:\(c.id)"
        case let .catchup(c, p): return "catchup:\(c.id):\(p.startAt)"
        case let .movie(m): return "movie:\(m.id)"
        case let .episode(_, e, _): return "episode:\(e.id)"
        }
    }
}

/// Android-style confirmation dialog shown above everything (RootView).
struct ConfirmDialog: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let confirmTitle: String
    let action: () -> Void
}

/// Blocking "Aggiornamento della lista" popup shown over the whole app (RootView) for user-initiated syncs.
enum SyncPopup: Equatable {
    case running
    case failed(String)
}

/// "Nuova versione disponibile": the version published on the App Store and the app's page there.
struct UpdateOffer: Equatable {
    let version: String
    let storeURL: URL
}

/// An edited list was saved but its re-sync failed: the message is shown in the edit form.
struct ListSyncError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// App-wide state: owns the Kotlin core and the list lifecycle.
@MainActor
@Observable
final class AppModel {
    enum Phase: Equatable { case launching, onboarding, syncing, ready }

    let core: StePlayerCore

    /// Lists, favourites and history stay on this device only (privacy policy): the SQLite folder
    /// (SQLiter's default "Library/Application Support/databases") is kept out of iCloud/computer backups.
    /// Secrets are already Keychain "ThisDeviceOnly", downloads are excluded where they are created.
    private static func excludeDatabaseFromBackup() {
        let fm = FileManager.default
        guard let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        var dir = support.appendingPathComponent("databases", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
    }
    let downloadsDirectory: String

    var phase: Phase = .launching
    var sources: [Source] = []
    var active: Source?
    var syncProgress: Double = 0
    var syncStepText = ""
    var syncError: String?
    var isSyncing = false
    var playing: PlayItem?
    var expiryNotices: [ExpiryNotice] = []
    /// Short message shown over the UI (e.g. "Timer di spegnimento terminato").
    var toast: String?
    var remindersEnabled = true
    /// The user refused notifications to the app in the system settings: the expiry reminders can't be delivered
    /// (Settings says so). Always false on tvOS, which has no notifications.
    var notificationsDenied = false
    /// Selected bottom-bar / rail tab and the pushed full-screen routes (Android nav graph).
    var tab: AppTab = .home
    var path: [Route] = []
    var confirm: ConfirmDialog?
    /// Non-nil while the user-initiated sync popup is on screen (never for background/startup syncs).
    var syncPopup: SyncPopup?
    /// Non-nil while the "Nuova versione disponibile" popup is on screen (iPhone / iPad / Mac; never on tvOS).
    var updateOffer: UpdateOffer?
    @ObservationIgnored private var syncPopupSourceId: Int64 = -1

    #if os(iOS)
    let downloadEngine: BackgroundDownloadEngine
    #endif

    @ObservationIgnored private var subscriptions: [FlowSubscription] = []

    init() {
        #if os(tvOS)
        let isTV = true
        let ua = "StePlayer/1.0 (tvOS)"
        #else
        let isTV = false
        let ua = "StePlayer/1.0 (iOS)"
        #endif
        #if os(iOS)
        // tvOS: no backups, and Application Support can't be created on a real Apple TV (the database lives in Caches there).
        Self.excludeDatabaseFromBackup()
        #endif
        let platform = ApplePlatform(credentialStore: KeychainCredentialStore(), defaultUserAgent: ua, useCachesForDownloads: isTV)
        downloadsDirectory = platform.downloadsDirectory
        core = StePlayerCore(platform: platform)
        #if os(iOS)
        downloadEngine = BackgroundDownloadEngine(downloads: core.downloads, connections: core.playback.connections, directory: platform.downloadsDirectory)
        core.downloads.engine = downloadEngine
        #endif
        start()
    }

    var activeId: Int64 { active?.id ?? -1 }

    #if DEBUG
    /// Development only (never in release builds): `STEPLAYER_DEMO_M3U=<url>` loads a test list
    /// on a fresh install; `STEPLAYER_DEMO_AUTOPLAY=1` then opens the first channel. Used to take
    /// simulator screenshots without typing in the onboarding form.
    private func startDemoIfRequested() {
        let env = ProcessInfo.processInfo.environment
        #if os(iOS)
        // `STEPLAYER_DEMO_LANDSCAPE=1`: iPhone / iPad interface in landscape (layout checks without rotating by hand);
        // `=0` on iPad: back to portrait (the simulator keeps the last orientation). Also without a demo list, for
        // the onboarding screens of a fresh install.
        if let value = env["STEPLAYER_DEMO_LANDSCAPE"] {
            // `STEPLAYER_DEMO_LANDSCAPE_DELAY=<s>`: rotate later (a running screen turning, like a real rotation).
            let delay = env["STEPLAYER_DEMO_LANDSCAPE_DELAY"].flatMap(Double.init) ?? 1
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(delay))
                if UIDevice.current.userInterfaceIdiom == .pad {
                    AppDelegate.demoForcePadOrientation(landscape: value == "1")
                } else if value == "1" || value == "left" {
                    // `=left`: the other landscape side (Dynamic Island / notch on the right instead of the left).
                    AppDelegate.lockOrientation(.allButUpsideDown, rotateTo: value == "left" ? .landscapeLeft : .landscapeRight)
                }
            }
        }
        #endif
        guard let url = env["STEPLAYER_DEMO_M3U"] else { return }
        // `STEPLAYER_DEMO_TAB=home|live|movies|series|downloads|search|settings` opens that screen.
        switch env["STEPLAYER_DEMO_TAB"] {
        case "search": path = [.search]
        case "settings": path = [.settings]
        case let name?: tab = AppTab(rawValue: name) ?? .home
        default: break
        }
        #if os(iOS)
        DemoAutoScroll.runIfRequested()
        #endif
        Task { @MainActor [weak self] in
            guard let self else { return }
            // `STEPLAYER_DEMO_SUBS=always`: subtitles on "Sempre" (checks automatic subtitle selection on a fresh install).
            if env["STEPLAYER_DEMO_SUBS"] == "always", let s = try? await core.playerPreferences.current() {
                let updated = s.doCopy(stillWatchingAfterHours: s.stillWatchingAfterHours, bufferMode: s.bufferMode,
                                       preferredAudioLanguages: s.preferredAudioLanguages, preferredSubtitleLanguage: "it",
                                       subtitleMode: .always, subtitleStyle: s.subtitleStyle, showStatsOverlay: s.showStatsOverlay)
                try? await core.playerPreferences.save(settings: updated)
            }
            let existing = (try? await core.sources.current()) ?? nil
            if existing == nil {
                UserDefaults.standard.set(true, forKey: "legalAccepted")
                // `STEPLAYER_DEMO_XTREAM=1`: the demo URL is an Xtream server (user/password demo/demo): plots, cast,
                // seasons and covers like a real provider, which a plain M3U list lacks.
                if env["STEPLAYER_DEMO_XTREAM"] == "1" {
                    try? await addSource(SourceInputXtream(name: "Server di prova", serverUrl: url, username: "demo", password: "demo", userAgent: nil))
                } else {
                    try? await addSource(SourceInputM3u(name: "Lista di prova", listUrl: url, epgUrl: nil, userAgent: nil))
                }
            }
            if let target = env["STEPLAYER_DEMO_OPEN"] { // movie | series | episode | guide | conntest | sendtv | addsource | editsource | subtitles | categories | pairing
                while phase != .ready { try? await Task.sleep(nanoseconds: 300_000_000) }
                try? await Task.sleep(nanoseconds: 800_000_000)
                guard let id = active?.id else { return }
                switch target {
                case "movie":
                    demoSubscription = observeList(core.catalog.movies(sourceId: id, categoryId: "__all__", limit: 1, offset: 0), as: Movie.self) { [weak self] l in
                        guard let self, let m = l.first, self.demoSubscription != nil else { return }
                        self.demoSubscription = nil
                        self.path = [.movie(sourceId: id, id: m.id)]
                    }
                case "series":
                    demoSubscription = observeList(core.catalog.series(sourceId: id, categoryId: "__all__", limit: 1, offset: 0), as: Series.self) { [weak self] l in
                        guard let self, let s = l.first, self.demoSubscription != nil else { return }
                        self.demoSubscription = nil
                        self.path = [.series(sourceId: id, id: s.id)]
                    }
                case "episode": // the series page opened on an episode, as "i" on a "continue watching" card: the last one
                    demoSubscription = observeList(core.catalog.series(sourceId: id, categoryId: "__all__", limit: 1, offset: 0), as: Series.self) { [weak self] l in
                        guard let self, let s = l.first, self.demoSubscription != nil else { return }
                        self.demoSubscription = nil
                        Task { @MainActor in
                            let last = (try? await self.core.catalog.seriesDetail(series: s))?.episodes.last
                            self.path = [.series(sourceId: id, id: s.id, episode: last?.id)]
                        }
                    }
                case "conntest":
                    path = [.connectionTest(sourceId: id)]
                case "addsource": path = [.settings, .addSource]
                case "editsource": path = [.settings, .editSource(id: id)]
                case "subtitles": path = [.settings, .subtitles]
                case "categories": path = [.settings, .categories(sourceId: id, type: "live")]
                case "pairing": path = [.settings, .pairing]
                case "sendtv":
                    path = [.sendToTv]
                default:
                    path = [.guide(sourceId: id, categoryId: "__all__")]
                }
            }
            if env["STEPLAYER_DEMO_RESYNC"] == "1" { // profiling: a background re-sync while a list is on screen
                while phase != .ready { try? await Task.sleep(nanoseconds: 300_000_000) }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if let id = active?.id { await syncNow(id, blocking: false) }
            }
            // `STEPLAYER_DEMO_DOWNLOAD_MOVIE=<n>` downloads the n-th film (0-based), then plays the downloaded file
            // (seek preview from local frames).
            if let n = env["STEPLAYER_DEMO_DOWNLOAD_MOVIE"].flatMap(Int64.init) {
                while phase != .ready { try? await Task.sleep(nanoseconds: 300_000_000) }
                try? await Task.sleep(nanoseconds: 800_000_000)
                guard let id = active?.id else { return }
                demoSubscription = observeList(core.catalog.movies(sourceId: id, categoryId: "__all__", limit: 1, offset: n), as: Movie.self) { [weak self] l in
                    guard let self, let m = l.first, self.demoSubscription != nil else { return }
                    self.demoSubscription = nil
                    Task { @MainActor in
                        guard let did = try? await self.core.downloads.downloadMovie(movie: m) else { return }
                        for _ in 0..<120 {
                            let d = await firstList(self.core.downloads.observe(id: did), as: Download.self).first
                            if d?.status == .completed { self.play(.movie(m)); return }
                            try? await Task.sleep(nanoseconds: 500_000_000)
                        }
                    }
                }
                return
            }
            // `STEPLAYER_DEMO_AUTOPLAY_MOVIE=<n>` plays the n-th film (0-based): engine routing checks.
            if let n = env["STEPLAYER_DEMO_AUTOPLAY_MOVIE"].flatMap(Int64.init) {
                while phase != .ready { try? await Task.sleep(nanoseconds: 300_000_000) }
                try? await Task.sleep(nanoseconds: 800_000_000)
                guard let id = active?.id else { return }
                demoSubscription = observeList(core.catalog.movies(sourceId: id, categoryId: "__all__", limit: 1, offset: n), as: Movie.self) { [weak self] l in
                    guard let self, let m = l.first, self.demoSubscription != nil else { return }
                    self.demoSubscription = nil
                    self.play(.movie(m))
                }
                return
            }
            guard env["STEPLAYER_DEMO_AUTOPLAY"] == "1" else { return }
            while phase != .ready { try? await Task.sleep(nanoseconds: 300_000_000) }
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard let id = active?.id else { return }
            demoSubscription = observeList(core.catalog.channels(sourceId: id, categoryId: "__all__"), as: Channel.self) { [weak self] list in
                guard let self, let ch = list.first, self.demoSubscription != nil else { return }
                self.demoSubscription = nil
                self.play(.live(ch, zapList: list))
            }
        }
    }

    @ObservationIgnored private var demoSubscription: FlowSubscription?
    #endif

    private func start() {
        #if DEBUG
        startDemoIfRequested()
        #endif
        subscriptions.append(observeList(core.sources.sources, as: Source.self) { [weak self] list in
            guard let self else { return }
            self.sources = list
            #if os(tvOS)
            // The system emptied the database: the lists are being re-created from the Keychain backup.
            if self.mirrorLists(list) { return }
            #endif
            if list.isEmpty {
                self.phase = .onboarding
            } else if self.phase == .launching {
                self.phase = .ready
            }
            // Expiry dates arrive with sync/add/edit/delete: keep reminders in step.
            self.rescheduleReminders()
        })
        subscriptions.append(observe(core.sources.activeSource) { [weak self] (source: Source) in
            guard let self else { return }
            let previous = self.active?.id
            self.active = source.id >= 0 ? source : nil
            if let s = self.active, previous != s.id {
                if s.lastSyncAt == nil {
                    // Never synced: the blocking first sync. It waits for a sync that is already running;
                    // skipping it then left the "Preparazione della libreria" screen up forever.
                    Task { await self.syncNow(s.id, blocking: true) }
                } else {
                    Task { try? await self.core.sync.syncIfStale(sourceId: s.id, maxAgeMs: 12 * 3600 * 1000) }
                }
            }
        })
        subscriptions.append(observe(core.sync.state) { [weak self] state in
            self?.apply(syncState: state)
        })
        subscriptions.append(observeList(core.reminders.notices, as: ExpiryNotice.self) { [weak self] in
            self?.expiryNotices = $0
        })
        subscriptions.append(observe(core.reminders.enabled) { [weak self] (value: KotlinBoolean) in
            self?.remindersEnabled = value.boolValue
        })
        #if os(iOS)
        Task {
            await downloadEngine.restorePending()
            await downloadEngine.sweepOrphans()
        }
        #endif
        startAccountRefresh()
        #if os(iOS)
        Task { await checkForUpdate() }
        #endif
    }

    // MARK: Account refresh (expiry date)

    @ObservationIgnored private var accountTimer: Timer?
    @ObservationIgnored private var lifecycleObservers: [NSObjectProtocol] = []

    /// Keeps the active list's account up to date (expiry date, max connections) while the app is visible: when it
    /// comes back to the foreground and every 15 minutes. One login request, no catalog download; the expiry banner
    /// and the reminders follow the sources flow by themselves.
    private func startAccountRefresh() {
        let nc = NotificationCenter.default
        lifecycleObservers.append(nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.accountRefreshTick()
                self?.armAccountTimer()
                // Back from the system settings: the notification permission may have changed.
                self?.rescheduleReminders()
            }
        })
        lifecycleObservers.append(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.accountTimer?.invalidate(); self?.accountTimer = nil }
        })
        armAccountTimer()
    }

    private func armAccountTimer() {
        accountTimer?.invalidate()
        let t = Timer(timeInterval: 15 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.accountRefreshTick() }
        }
        RunLoop.main.add(t, forMode: .common)
        accountTimer = t
    }

    private func accountRefreshTick() {
        guard let id = active?.id else { return }
        Task { try? await core.sync.refreshAccount(sourceId: id, minIntervalMs: 60_000) }
    }

    private func apply(syncState state: AnyObject) {
        if let running = state as? SyncStateRunning {
            isSyncing = true
            syncProgress = Double(running.progress)
            syncStepText = Self.text(for: running.step)
        } else if let failed = state as? SyncStateFailed {
            isSyncing = false
            syncError = failed.message
        } else {
            isSyncing = false
            if state is SyncStateDone {
                syncProgress = 1
                rescheduleReminders()
            }
        }
    }

    private static func text(for step: SyncStep) -> String {
        switch step {
        case .authenticating: return "Accesso al server…"
        case .live: return "Scarico i canali live…"
        case .movies: return "Scarico i film…"
        case .series: return "Scarico le serie TV…"
        case .epg: return "Scarico la guida TV…"
        default: return "Salvataggio…"
        }
    }

    // MARK: - Lists

    /// Validates, stores and syncs a new list. Throws with a readable message.
    func addSource(_ input: SourceInput) async throws {
        let id = try await core.sources.add(input: input).int64Value
        // The new list becomes active. Its first sync is started here and by the activeSource observer
        // (the second request joins the first): leaving the sync screen must not depend on a flow emission.
        syncError = nil
        syncProgress = 0
        phase = .syncing
        Task { await syncNow(id, blocking: true) }
    }

    /// A list arrived from the phone (QR pairing): show the first-sync screen.
    func pairingCompleted(_ id: Int64) {
        syncError = nil
        syncProgress = 0
        phase = .syncing
        Task {
            await activate(id)
            await syncNow(id, blocking: true) // joins the one started by the activeSource observer, if any
        }
    }

    /// Saves an edited list and syncs it. Throws if the list can't be saved, or (saved) if the sync fails.
    func updateSource(_ id: Int64, _ input: SourceInput) async throws {
        try await core.sources.update(id: id, input: input)
        #if os(tvOS)
        _ = mirrorLists(sources) // a new password alone doesn't change the lists flow
        #endif
        // A sync started before the edit may still be running with the old data: let it end, then sync the
        // edited list (`syncNow` would just return while another sync is running).
        while isSyncing { try? await Task.sleep(for: .milliseconds(200)) }
        await syncNow(id, blocking: false)
        if let error = syncError {
            throw ListSyncError(message: "Lista salvata, ma l'aggiornamento non è riuscito: \(error)")
        }
    }

    func deleteSource(_ id: Int64) async {
        // The list's downloads go away with it in the database: cancel their transfers and delete their
        // files first, or they would stay on the device with nothing left to remove them.
        try? await core.downloads.deleteForSource(sourceId: id)
        try? await core.sources.delete(id: id)
    }

    func activate(_ id: Int64) async {
        _ = try? await core.sources.setActive(sourceId: id)
    }

    /// Lists whose blocking first sync is waiting or running: another request for the same list joins it.
    @ObservationIgnored private var firstSyncs: Set<Int64> = []

    /// Full sync. When `blocking`, the full-screen progress is shown (first sync) and the call always ends
    /// with that screen left (`.ready`) or showing the error with "Riprova" / "Continua comunque": it waits
    /// for a sync that is already running instead of returning with the screen still up.
    func syncNow(_ id: Int64, blocking: Bool) async {
        if blocking {
            phase = .syncing
            guard firstSyncs.insert(id).inserted else { return }
            syncError = nil
            while isSyncing { try? await Task.sleep(for: .milliseconds(200)) }
        } else {
            guard !isSyncing else { return }
        }
        defer { if blocking { firstSyncs.remove(id) } }
        isSyncing = true
        syncError = nil
        do {
            try await core.sync.sync(sourceId: id)
            if blocking { phase = .ready }
        } catch {
            syncError = readableError(error)
        }
        isSyncing = false
    }

    /// "Aggiorna" / "Sincronizza ora": full sync behind the blocking progress popup.
    /// Success closes it with the "Lista aggiornata" toast; failure keeps it open with Riprova / Chiudi.
    func userSync(_ id: Int64) {
        guard id >= 0, syncPopup == nil else { return }
        syncPopupSourceId = id
        runPopupSync()
    }

    /// "Riprova" in the failed popup: same list, same popup.
    func retryPopupSync() {
        guard case .failed = syncPopup else { return }
        runPopupSync()
    }

    /// "Chiudi" in the failed popup.
    // MARK: - New version on the App Store

    #if os(iOS)
    /// "Nuova versione disponibile": asks Apple's public lookup (the App Store of the device's region) for the
    /// latest published version of this app. If it's newer than the installed one, and the device can install it,
    /// the popup offers a button straight to the app's App Store page. At most once a day per version.
    /// tvOS: not checked, the lookup only returns the iPhone / iPad version, which is numbered differently.
    private func checkForUpdate() async {
        #if DEBUG
        // `STEPLAYER_DEMO_UPDATE=<version>`: shows the popup (screenshots, tests).
        if let demo = ProcessInfo.processInfo.environment["STEPLAYER_DEMO_UPDATE"] {
            try? await Task.sleep(for: .seconds(1.5))
            updateOffer = UpdateOffer(version: demo, storeURL: URL(string: "https://apps.apple.com/it/app/steplayer/id6836811388")!)
            return
        }
        #endif
        guard let bundleId = Bundle.main.bundleIdentifier,
              let installed = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
              var lookup = URLComponents(string: "https://itunes.apple.com/lookup") else { return }
        lookup.queryItems = [
            URLQueryItem(name: "bundleId", value: bundleId),
            URLQueryItem(name: "country", value: Locale.current.region?.identifier.lowercased() ?? "it"),
        ]
        guard let url = lookup.url else { return }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let app = (json["results"] as? [[String: Any]])?.first,
              let latest = app["version"] as? String,
              Self.isVersion(latest, newerThan: installed) else { return }
        // The new version needs a newer iOS than this device has: it couldn't install it, so don't ask.
        // (Not on a Mac: there the system version is the macOS one.)
        if !ProcessInfo.processInfo.isiOSAppOnMac, let minimum = app["minimumOsVersion"] as? String,
           Self.isVersion(minimum, newerThan: UIDevice.current.systemVersion) { return }
        let defaults = UserDefaults.standard
        let now = Date().timeIntervalSince1970
        if defaults.string(forKey: "updatePromptVersion") == latest, now - defaults.double(forKey: "updatePromptAt") < 24 * 3600 { return }
        let page = (app["trackViewUrl"] as? String).flatMap(URL.init(string:))
            ?? (app["trackId"] as? Int).flatMap { URL(string: "https://apps.apple.com/app/id\($0)") }
        guard let page else { return }
        defaults.set(latest, forKey: "updatePromptVersion")
        defaults.set(now, forKey: "updatePromptAt")
        updateOffer = UpdateOffer(version: latest, storeURL: page)
    }

    /// Numeric dotted comparison: "1.0.10" is newer than "1.0.9", "1.1" than "1.0.2".
    static func isVersion(_ a: String, newerThan b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }
        let y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    func openUpdatePage() {
        guard let offer = updateOffer else { return }
        updateOffer = nil
        // The App Store page opens in the App Store app (iPhone, iPad and Mac).
        UIApplication.shared.open(offer.storeURL)
    }
    #endif

    func dismissSyncPopup() {
        guard case .failed = syncPopup else { return }
        syncPopup = nil
    }

    private func runPopupSync() {
        let id = syncPopupSourceId
        syncProgress = 0
        syncStepText = ""
        syncPopup = .running
        Task {
            // An automatic sync may already be running: the popup follows it, then runs the requested one.
            while isSyncing { try? await Task.sleep(for: .milliseconds(200)) }
            await syncNow(id, blocking: false)
            if let error = syncError {
                syncPopup = .failed(error)
            } else {
                syncPopup = nil
                showToast("Lista aggiornata")
            }
        }
    }

    func refreshEpg() async throws {
        guard let source = active else { return }
        try await core.epg.refresh(source: source)
    }

    /// Start position for the next player (nil = resume from saved progress). Consumed by PlayerScreen.
    @ObservationIgnored var pendingStartAt: Double?

    func play(_ item: PlayItem, fromStart: Bool = false) {
        pendingStartAt = fromStart ? 0 : nil
        #if os(iOS)
        // iPhone: rotate to landscape first, then present: the player comes up already landscape.
        guard playing == nil, UIDevice.current.userInterfaceIdiom == .phone, !AppDelegate.isLandscape else {
            playing = item
            return
        }
        let token = UUID()
        playToken = token
        Task { @MainActor [weak self] in
            await AppDelegate.rotateForPlayer()
            guard let self, self.playToken == token, self.playing == nil else { return }
            self.playing = item
        }
        #else
        playing = item
        #endif
    }

    /// The latest `play` request (a second tap during the rotation replaces the first).
    @ObservationIgnored private var playToken: UUID?

    // MARK: - Navigation (Android AppActions)

    func open(_ route: Route) { path.append(route) }

    func back() { if !path.isEmpty { path.removeLast() } }

    @ObservationIgnored private var channelListSub: FlowSubscription?

    /// Plays a channel with its category as the zapping list (Android `playChannel(channel, categoryId)`).
    func playChannel(_ channel: Channel, categoryId: String?, list: [Channel]? = nil) {
        if let list, !list.isEmpty { play(.live(channel, zapList: list)); return }
        let category = categoryId ?? channel.categoryId ?? "__all__"
        var delivered = false
        channelListSub = observeList(core.catalog.channels(sourceId: channel.sourceId, categoryId: category), as: Channel.self) { [weak self] list in
            guard let self, !delivered else { return }
            delivered = true
            self.channelListSub = nil
            self.play(.live(channel, zapList: list.contains(where: { $0.id == channel.id }) ? list : [channel]))
        }
    }

    /// Opens an item from "Continua a guardare" / "Canali recenti" (Android `playProgress`).
    /// `fromStart`: "Dall'inizio" instead of resuming at the saved position.
    func playProgress(_ p: WatchProgress, fromStart: Bool = false) async {
        if p.type == ContentType.live {
            if let ch = try? await core.catalog.channel(sourceId: p.sourceId, id: p.itemId) { playChannel(ch, categoryId: nil) }
        } else if p.type == ContentType.movie {
            if let movie = try? await core.catalog.movie(sourceId: p.sourceId, id: p.itemId) { play(.movie(movie), fromStart: fromStart) }
        } else if p.type == ContentType.episode, let seriesId = p.parentId {
            guard let series = try? await core.catalog.seriesById(sourceId: p.sourceId, id: seriesId) else { return }
            let detail = try? await core.catalog.seriesDetail(series: series)
            let all = detail?.episodes ?? []
            if let ep = all.first(where: { $0.id == p.itemId }) {
                play(.episode(series, ep, all: all), fromStart: fromStart)
            } else if let ep = try? await core.catalog.episode(sourceId: p.sourceId, id: p.itemId) {
                play(.episode(series, ep, all: [ep]), fromStart: fromStart)
            }
        } else if p.type == ContentType.series {
            open(.series(sourceId: p.sourceId, id: p.itemId))
        }
    }

    /// "i" on a "Continua a guardare" card: the film's page, or the series page on that episode.
    func openProgressDetails(_ p: WatchProgress) {
        if p.type == ContentType.movie {
            open(.movie(sourceId: p.sourceId, id: p.itemId))
        } else if p.type == ContentType.episode, let seriesId = p.parentId {
            open(.series(sourceId: p.sourceId, id: seriesId, episode: p.itemId))
        } else if p.type == ContentType.series {
            open(.series(sourceId: p.sourceId, id: p.itemId))
        }
    }

    // MARK: - Buffer advisor (one per app session, recreated if the user changes mode)

    @ObservationIgnored private var advisor: BufferAdvisor?
    @ObservationIgnored private var advisorMode: BufferMode?

    func bufferAdvisor(for mode: BufferMode) -> BufferAdvisor {
        if let advisor, advisorMode == mode { return advisor }
        let fresh = BufferAdvisor(mode: mode)
        advisor = fresh
        advisorMode = mode
        return fresh
    }

    func showToast(_ message: String) {
        toast = message
        Task {
            try? await Task.sleep(for: .seconds(3))
            if toast == message { toast = nil }
        }
    }

    // MARK: - Expiry reminders

    @ObservationIgnored private var rescheduleTask: Task<Void, Never>?

    /// Set by a request that may show the system permission prompt, until a reschedule has run with it.
    @ObservationIgnored private var mayAskForNotifications = false

    /// `mayAsk`: the user has just turned the reminders on, a good moment for the permission prompt.
    func rescheduleReminders(mayAsk: Bool = false) {
        if mayAsk { mayAskForNotifications = true }
        rescheduleTask?.cancel()
        rescheduleTask = Task {
            try? await Task.sleep(for: .milliseconds(400)) // coalesce bursts of updates
            guard !Task.isCancelled else { return }
            let ask = mayAskForNotifications
            mayAskForNotifications = false
            notificationsDenied = await ExpiryReminderScheduler.reschedule(core: core, sources: sources, mayAsk: ask)
        }
    }

    func setRemindersEnabled(_ value: Bool) async {
        _ = try? await core.reminders.setEnabled(value: value)
        rescheduleReminders(mayAsk: value)
    }

    // MARK: - Backup of the lists (tvOS)

    #if os(tvOS)
    // tvOS only lets apps write to Library/Caches, which the system may empty when the Apple TV runs short of
    // space: the database (lists, favourites, progress) can vanish between two launches. The list definitions
    // are therefore mirrored in the Keychain, which is not purged (and is the right place for them: the
    // addresses can contain credentials). When the database comes up with no lists and a backup exists, the
    // lists are re-created and the normal first sync runs. Only the lists come back: favourites, watch
    // progress, hidden categories and player settings went with the database.
    private static let listBackupKey = "lists.backup"
    @ObservationIgnored private let backupStore = KeychainCredentialStore()
    @ObservationIgnored private var backupChecked = false
    @ObservationIgnored private var lastBackup: String?
    @ObservationIgnored private var backupTask: Task<Void, Never>?

    /// Called with every emission of the saved lists. Returns true while a restore is running: the caller
    /// then stays on the launch screen until the restored lists arrive.
    private func mirrorLists(_ list: [Source]) -> Bool {
        let first = !backupChecked
        backupChecked = true
        if first, list.isEmpty {
            // Only for an app that was already set up. After a reinstall (the Keychain survives it, the
            // preferences don't) the user starts from the welcome screen and the old backup is dropped.
            guard UserDefaults.standard.bool(forKey: "legalAccepted") else {
                backupStore.delete(key: Self.listBackupKey)
                return false
            }
            guard let backup = backupStore.load(key: Self.listBackupKey), !backup.isEmpty else { return false }
            Task {
                let restored = (try? await core.sources.restoreBackup(json: backup))?.intValue ?? 0
                // Nothing usable in it: onboarding, as without a backup. Otherwise the lists flow emits them.
                if restored == 0, sources.isEmpty { phase = .onboarding }
            }
            return true
        }
        // Keep the backup in step with the lists (added, edited, deleted; no lists left clears it).
        backupTask?.cancel()
        backupTask = Task {
            guard let backup = try? await core.sources.exportBackup(), !Task.isCancelled, backup != lastBackup else { return }
            if backup.isEmpty {
                backupStore.delete(key: Self.listBackupKey)
            } else {
                backupStore.save(key: Self.listBackupKey, value: backup)
            }
            lastBackup = backup
        }
        return false
    }
    #endif
}

/// Development-only switches read from the environment (never active in release builds).
enum DemoHooks {
    #if DEBUG
    /// `STEPLAYER_DEMO_CATEGORY=<id>` (e.g. `__all__`): initial Live / Film / Serie category, to profile big lists.
    static let category = ProcessInfo.processInfo.environment["STEPLAYER_DEMO_CATEGORY"]
    /// `STEPLAYER_DEMO_QUERY=<text>`: initial query of the Live / Film / Serie search bar and of the search screen.
    static let query = ProcessInfo.processInfo.environment["STEPLAYER_DEMO_QUERY"]
    /// `STEPLAYER_DEMO_ONBOARDING_ADD=1` (fresh install, no list): opens the onboarding "add list" form directly.
    static let onboardingAdd = ProcessInfo.processInfo.environment["STEPLAYER_DEMO_ONBOARDING_ADD"] == "1"
    /// `STEPLAYER_DEMO_FOCUS=1`: focuses the Live / Film / Serie search bar (keyboard layout checks).
    static let focusSearch = ProcessInfo.processInfo.environment["STEPLAYER_DEMO_FOCUS"] == "1"
    #else
    static let category: String? = nil
    static let query: String? = nil
    static let onboardingAdd = false
    static let focusSearch = false
    #endif
}
