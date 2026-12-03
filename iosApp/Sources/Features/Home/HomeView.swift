import SwiftUI
import Shared

struct HeroItem: Identifiable, Equatable {
    let sourceId: Int64
    let itemId: String
    let title: String
    let image: String?
    let subtitle: String?
    let isSeries: Bool
    var id: String { (isSeries ? "s:" : "m:") + itemId }
}

private extension WatchProgress {
    /// Identity of a Home card: a film and an episode can carry the same id at the provider.
    var cardId: String { "\(type.name):\(itemId)" }
}

@MainActor
@Observable
final class HomeModel {
    var loaded = false
    var hero: [HeroItem] = []
    var recentMovies: [Movie] = []
    var recentSeries: [Series] = []
    var continueWatching: [WatchProgress] = [] { didSet { if continueWatching != oldValue { loadPosters() } } }
    var recentChannels: [WatchProgress] = []
    /// "Continua a guardare" on iPhone / iPad: the series poster of each episode card (episode stills are 16:9).
    var posters: [String: String] = [:]
    @ObservationIgnored private var seriesPosters: [String: String] = [:]
    @ObservationIgnored private var core: StePlayerCore?
    @ObservationIgnored private var subs: [FlowSubscription] = []
    @ObservationIgnored private var boundSource: Int64 = -2

    var isEmpty: Bool { loaded && continueWatching.isEmpty && recentChannels.isEmpty && recentMovies.isEmpty && recentSeries.isEmpty }

    func bind(_ core: StePlayerCore, sourceId: Int64) {
        self.core = core
        guard boundSource != sourceId else { return }
        boundSource = sourceId
        guard sourceId >= 0 else { subs = []; loaded = true; return }
        // Only publish real changes: the core re-emits these lists on every write to the tables (sync, progress).
        subs = [
            observeList(core.catalog.movies(sourceId: sourceId, categoryId: "__recent__", limit: 30, offset: 0), as: Movie.self) { [weak self] list in
                guard let self else { return }
                if !self.loaded { self.loaded = true }
                guard list != self.recentMovies else { return }
                self.recentMovies = list
                self.rebuildHero()
            },
            observeList(core.catalog.series(sourceId: sourceId, categoryId: "__recent__", limit: 30, offset: 0), as: Series.self) { [weak self] list in
                guard let self, list != self.recentSeries else { return }
                self.recentSeries = list
                self.rebuildHero()
            },
            observeList(core.library.continueWatching(sourceId: sourceId, limit: 20), as: WatchProgress.self) { [weak self] list in
                guard let self, list != self.continueWatching else { return }
                self.continueWatching = list
            },
            observeList(core.library.recentChannels(sourceId: sourceId, limit: 15), as: WatchProgress.self) { [weak self] list in
                guard let self, list != self.recentChannels else { return }
                self.recentChannels = list
            },
        ]
    }

    /// Series covers for the episode cards, looked up once per series ("" = none).
    private func loadPosters() {
        guard let core else { return }
        let items = continueWatching.filter { $0.type == ContentType.episode && $0.parentId != nil }
        Task { @MainActor [weak self] in
            guard let self else { return }
            var out: [String: String] = [:]
            for p in items {
                guard let seriesId = p.parentId else { continue }
                let key = "\(p.sourceId):\(seriesId)"
                var cover = self.seriesPosters[key]
                if cover == nil {
                    cover = self.recentSeries.first(where: { $0.id == seriesId })?.cover
                    if cover == nil, let s = try? await core.catalog.seriesById(sourceId: p.sourceId, id: seriesId) { cover = s.cover }
                    self.seriesPosters[key] = cover ?? ""
                }
                if let cover, !cover.isEmpty { out[p.cardId] = cover }
            }
            if out != self.posters { self.posters = out }
        }
    }

    /// Same mix as Android: 4 recent movies with a poster + 3 series with a cover.
    private func rebuildHero() {
        let movies = recentMovies.filter { !($0.poster ?? "").isEmpty }.prefix(4).map { m in
            HeroItem(sourceId: m.sourceId, itemId: m.id, title: m.name, image: m.poster,
                     subtitle: [m.year.map { String($0.int32Value) }, AFormat.rating(m.rating?.doubleValue).map { "★ \($0)" }]
                        .compactMap { $0 }.joined(separator: "  ·  "),
                     isSeries: false)
        }
        let series = recentSeries.filter { !($0.cover ?? "").isEmpty }.prefix(3).map { s in
            HeroItem(sourceId: s.sourceId, itemId: s.id, title: s.name, image: s.cover,
                     subtitle: [s.year.map { String($0.int32Value) }, s.genre].compactMap { $0 }.joined(separator: "  ·  "),
                     isSeries: true)
        }
        let fresh = Array(movies) + Array(series)
        if fresh != hero { hero = fresh }
    }
}

struct HomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var model = HomeModel()
    @State private var dismissedNotices: Set<String> = []
    /// Apple TV: the focused "Continua a guardare" card, so a removal hands the focus to its neighbour.
    @FocusState private var focusedCard: String?

    private var wide: Bool { Theme.isTV || sizeClass == .regular }

    var body: some View {
        GeometryReader { geo in
            let topInset = geo.safeAreaInsets.top
            Group {
                if model.isEmpty || app.activeId < 0 {
                    VStack(spacing: 0) {
                        HomeTopBar(transparent: false, refresh: refresh)
                        EmptyState(symbol: "list.and.film", text: "La libreria è vuota. Sincronizza la lista dalle impostazioni.") {
                            PrimaryButton(text: "Impostazioni") { app.open(.settings) }
                        }
                    }
                } else {
                    content(topInset: topInset, viewport: geo.size.height)
                }
            }
        }
        .screenBackground()
        .onAppear { model.bind(app.core, sourceId: app.activeId) }
        .onChange(of: app.activeId) { _, id in model.bind(app.core, sourceId: id) }
    }

    private func content(topInset rawInset: CGFloat, viewport: CGFloat) -> some View {
        // With a hero the scroll view runs under the status bar (Android edge-to-edge); without, it respects it.
        let topInset = model.hero.isEmpty ? 0 : rawInset
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .top) {
                    if !model.hero.isEmpty {
                        HeroCarousel(items: model.hero, wide: wide, topInset: topInset, viewport: viewport)
                    } else {
                        Color.clear.frame(height: 64 + topInset)
                    }
                    HomeTopBar(transparent: true, refresh: refresh)
                        .padding(.top, topInset)
                        .background(alignment: .top) {
                            LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom)
                                .frame(height: 64 + topInset)
                                .allowsHitTesting(false)
                        }
                }

                ForEach(app.expiryNotices.filter { !dismissedNotices.contains(noticeKey($0)) }, id: \.sourceId) { n in
                    ExpiryBanner(notice: n) { dismissedNotices.insert(noticeKey(n)) }
                }

                if !model.continueWatching.isEmpty {
                    SectionHeader(title: "Continua a guardare")
                    row {
                        ForEach(model.continueWatching, id: \.cardId) { p in
                            if Theme.isTV {
                                WideCard(title: p.title, imageURL: p.image, subtitle: p.subtitle, progress: Double(p.fraction),
                                         onRemove: { removeFromContinueWatching(p) }, focus: $focusedCard, focusID: p.cardId) {
                                    Task { await app.playProgress(p) }
                                }
                                .frame(width: wide ? 300 : 240)
                                // Apple TV: hold the select button to remove.
                                .contextMenu {
                                    Button("Rimuovi da Continua a guardare", systemImage: "xmark") { removeFromContinueWatching(p) }
                                }
                            } else {
                                // iPhone / iPad: poster with play, progress, "i" (details) and "⋯" (menu).
                                ContinueCard(
                                    progress: p, poster: model.posters[p.cardId] ?? p.image, width: wide ? 150 : 118,
                                    onPlay: { Task { await app.playProgress(p) } },
                                    onDetails: { app.openProgressDetails(p) },
                                    onPlayFromStart: { Task { await app.playProgress(p, fromStart: true) } },
                                    onRemove: { removeFromContinueWatching(p) }
                                )
                            }
                        }
                    }
                }
                if !model.recentChannels.isEmpty {
                    SectionHeader(title: "Canali recenti")
                    row {
                        ForEach(model.recentChannels, id: \.itemId) { p in
                            WideCard(title: p.title, imageURL: p.image, live: true, fitImage: true) {
                                Task { await app.playProgress(p) }
                            }
                            .frame(width: wide ? 220 : 170)
                        }
                    }
                }
                if !model.recentMovies.isEmpty {
                    RowHeader(title: "Film aggiunti di recente") { app.tab = .movies }
                    row {
                        ForEach(model.recentMovies, id: \.id) { m in
                            PosterCard(title: m.name, imageURL: m.poster, subtitle: m.year.map { String($0.int32Value) },
                                       rating: AFormat.rating(m.rating?.doubleValue), width: wide ? 150 : 118) {
                                app.open(.movie(sourceId: m.sourceId, id: m.id))
                            }
                        }
                    }
                }
                if !model.recentSeries.isEmpty {
                    RowHeader(title: "Serie aggiornate di recente") { app.tab = .series }
                    row {
                        ForEach(model.recentSeries, id: \.id) { s in
                            PosterCard(title: s.name, imageURL: s.cover, subtitle: s.year.map { String($0.int32Value) },
                                       rating: AFormat.rating(s.rating?.doubleValue), width: wide ? 150 : 118) {
                                app.open(.series(sourceId: s.sourceId, id: s.id))
                            }
                        }
                    }
                }
            }
            .padding(.bottom, 24)
        }
        .ignoresSafeArea(edges: model.hero.isEmpty ? [] : .top)
        .refreshable { refresh() }
    }

    private func row<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: Theme.isTV ? 28 : 12) { content() }
                .padding(.horizontal, Theme.gutter)
                .padding(.vertical, Theme.isTV ? 20 : 0)
        }
        .scrollClipDisabled()
        #if os(tvOS)
        .focusSection()
        #endif
    }

    private func noticeKey(_ n: ExpiryNotice) -> String { "\(n.sourceId):\(n.daysLeft):\(n.expired)" }

    /// "X" / long press on a "Continua a guardare" card: the saved position goes, the row updates from the flow.
    private func removeFromContinueWatching(_ p: WatchProgress) {
        let list = model.continueWatching
        // The card after it (or before it, at the end of the row) takes the focus on Apple TV. With no card left
        // the focus engine moves on to the nearest row.
        let neighbour = list.firstIndex { $0.cardId == p.cardId }.flatMap { i -> String? in
            if i + 1 < list.count { return list[i + 1].cardId }
            return i > 0 ? list[i - 1].cardId : nil
        }
        withAnimation(.easeOut(duration: 0.2)) {
            model.continueWatching.removeAll { $0.cardId == p.cardId }
        }
        if Theme.isTV, let neighbour {
            // After the context menu has gone (it gives the focus back to the removed card, i.e. to nothing).
            Task { @MainActor in
                for delay in [350, 400, 500] {
                    try? await Task.sleep(for: .milliseconds(delay))
                    if focusedCard == neighbour { return }
                    focusedCard = neighbour
                }
            }
        }
        Task { _ = try? await app.core.library.removeProgress(sourceId: p.sourceId, type: p.type, itemId: p.itemId) }
    }

    /// "Aggiorna": re-downloads channels, movies, series and TV guide of the active list,
    /// behind the blocking progress popup (RootView `SyncProgressOverlay`).
    private func refresh() {
        guard app.activeId >= 0, !app.isSyncing else { return }
        app.userSync(app.activeId)
    }
}

/// "Continua a guardare" on iPhone / iPad: poster with a play button (resumes), the progress under it, then "i"
/// (film or series page) and "⋯" (details, from the start, remove). Apple TV keeps the 16:9 card.
private struct ContinueCard: View {
    let progress: WatchProgress
    let poster: String?
    let width: CGFloat
    let onPlay: () -> Void
    let onDetails: () -> Void
    let onPlayFromStart: () -> Void
    let onRemove: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Button(action: onPlay) {
                AspectBox(ratio: 2.0 / 3.0) {
                    ArtImage(url: poster, title: progress.title, points: width * 1.5)
                }
                .overlay {
                    Image(systemName: "play.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 52, height: 52)
                        .background(.black.opacity(0.45), in: Circle())
                        .overlay(Circle().stroke(.white, lineWidth: 2))
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel([progress.title, progress.subtitle].compactMap { $0 }.joined(separator: " · "))
            .accessibilityHint("Riprendi")
            // Progress right under the artwork, full width.
            ProgressBar(progress: max(0.02, Double(progress.fraction)), height: 3)
            HStack(spacing: 0) {
                Button(action: onDetails) {
                    Image(systemName: "info.circle").font(.system(size: 20)).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .accessibilityLabel("Dettagli")
                Rectangle().fill(Theme.outline).frame(width: 1, height: 22)
                Menu {
                    Button("Dettagli", systemImage: "info.circle", action: onDetails)
                    Button("Dall'inizio", systemImage: "arrow.counterclockwise", action: onPlayFromStart)
                    Button("Rimuovi da Continua a guardare", systemImage: "xmark", role: .destructive, action: onRemove)
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 20, weight: .semibold)).rotationEffect(.degrees(90))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .accessibilityLabel("Opzioni")
            }
            .foregroundStyle(Theme.textPrimary)
            .frame(height: 44)
        }
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: Theme.posterRadius, style: .continuous))
        .frame(width: width)
        // Long press: the same options as "⋯".
        .contextMenu {
            Button("Dettagli", systemImage: "info.circle", action: onDetails)
            Button("Dall'inizio", systemImage: "arrow.counterclockwise", action: onPlayFromStart)
            Button("Rimuovi da Continua a guardare", systemImage: "xmark", role: .destructive, action: onRemove)
        }
    }
}

private struct RowHeader: View {
    let title: String
    let onMore: () -> Void
    var body: some View {
        HStack(spacing: 0) {
            SectionHeader(title: title)
            Button(action: onMore) {
                Text("›").font(AppFont.headlineSmall).foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 12).padding(.vertical, 4)
                    .contentShape(Circle())
            }
            .buttonStyle(PressStyle(radius: 20, scale: 1.1))
            .accessibilityLabel("Mostra tutti")
            .padding(.trailing, Theme.gutter - 8)
        }
    }
}

private struct HomeTopBar: View {
    @Environment(AppModel.self) private var app
    @Environment(\.horizontalSizeClass) private var sizeClass
    let transparent: Bool
    let refresh: () -> Void

    var body: some View {
        // Large text on a small phone: "Aggiorna" becomes icon-only and the name may shrink, so search and
        // settings never slide off screen.
        ViewThatFits(in: .horizontal) {
            bar(compactRefresh: app.sources.count > 1 && !Theme.isTV && sizeClass == .compact, fixedTitle: true)
            bar(compactRefresh: true, fixedTitle: false)
        }
        .frame(height: 64)
        .padding(.horizontal, 12)
    }

    private func bar(compactRefresh: Bool, fixedTitle: Bool) -> some View {
        HStack(spacing: 4) {
            Text("StePlayer")
                .font(AppFont.titleLarge)
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .fixedSize(horizontal: fixedTitle, vertical: false)
                .padding(.leading, 4)
            Spacer(minLength: 8)
            if app.sources.count > 1 {
                Menu {
                    ForEach(app.sources, id: \.id) { s in
                        Button(s.name) { switchSource(s.id) }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.left.arrow.right").font(.system(size: 15, weight: .semibold))
                        Text(app.active?.name ?? "").font(AppFont.labelLarge).lineLimit(1)
                    }
                    .foregroundStyle(Theme.textPrimary)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .frame(maxWidth: Theme.isTV ? 320 : 130)
                    .background(Theme.surfaceElevated, in: Capsule())
                }
                .accessibilityLabel("Cambia lista")
            }
            if app.activeId >= 0 {
                // Phone width with the list switcher too: icon only, or the switcher shrank to one letter.
                RefreshPill(refreshing: app.isSyncing, compact: compactRefresh, action: refresh)
            }
            SearchSettingsActions()
        }
    }

    private func switchSource(_ id: Int64) {
        Task {
            await app.activate(id)
            try? await app.core.sync.syncIfStale(sourceId: id, maxAgeMs: 12 * 3600 * 1000)
        }
    }
}

/// "Aggiorna" — circular-arrows icon + text, understandable by everyone; only the icon spins while refreshing.
private struct RefreshPill: View {
    let refreshing: Bool
    var compact = false
    let action: () -> Void
    @State private var angle: Double = 0

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 16, weight: .semibold))
                    .rotationEffect(.degrees(angle))
                if !compact {
                    // Always "Aggiorna": only the icon spins, so the pill never changes width while refreshing.
                    Text("Aggiorna").font(AppFont.labelLarge).lineLimit(1).fixedSize()
                }
            }
            .foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(Theme.surfaceElevated.opacity(0.85), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(PressStyle(radius: 40, scale: 1.06))
        .disabled(refreshing)
        .accessibilityLabel(refreshing ? "Aggiornamento in corso" : "Aggiorna la lista di canali, film, serie e guida TV")
        .onAppear { spin(refreshing) }
        .onChange(of: refreshing) { _, r in spin(r) }
    }

    private func spin(_ on: Bool) {
        if on {
            angle = 0
            withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) { angle = 360 }
        } else {
            withAnimation(.default) { angle = 0 }
        }
    }
}

private struct HeroCarousel: View {
    @Environment(AppModel.self) private var app
    let items: [HeroItem]
    let wide: Bool
    let topInset: CGFloat
    /// Height of the visible area: in landscape on iPhone a 480 pt hero hid its own title and buttons.
    var viewport: CGFloat = 0
    @State private var index = 0
    @Environment(\.dynamicTypeSize) private var typeSize

    private var height: CGFloat {
        let base: CGFloat = wide ? 420 : 480
        return viewport > 0 ? min(base, max(300, viewport * 0.85)) : base
    }

    var body: some View {
        let item = items[min(index, items.count - 1)]
        VStack(alignment: .leading, spacing: 0) {
            Text(item.title)
                .font(AppFont.displaySmall)
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(typeSize.isAccessibilitySize ? 3 : 2)
            if let sub = item.subtitle, !sub.isEmpty {
                Spacer().frame(height: 6)
                Text(sub).font(AppFont.bodyMedium).foregroundStyle(Theme.textSecondary)
            }
            Spacer().frame(height: 16)
            // Wraps onto two rows when the buttons don't fit side by side (small phone, large text).
            FlowLayout(spacing: 10, lineSpacing: 10) {
                if item.isSeries {
                    // A series has nothing to "play" as a whole: one button, straight to the episodes.
                    PrimaryButton(text: "Episodi", icon: "list.bullet") {
                        app.open(.series(sourceId: item.sourceId, id: item.itemId))
                    }
                } else {
                    PrimaryButton(text: "Guarda ora", icon: "play.fill") {
                        Task {
                            if let m = try? await app.core.catalog.movie(sourceId: item.sourceId, id: item.itemId) { app.play(.movie(m)) }
                        }
                    }
                    SecondaryButton(text: "Dettagli", icon: "info.circle.fill") {
                        app.open(.movie(sourceId: item.sourceId, id: item.itemId))
                    }
                }
            }
            Spacer().frame(height: 14)
            HStack(spacing: 6) {
                ForEach(items.indices, id: \.self) { i in
                    Capsule()
                        .fill(i == index ? Theme.primary : Color.white.opacity(0.3))
                        .frame(width: i == index ? 22 : 8, height: 4)
                }
            }
        }
        .padding(.horizontal, Theme.section)
        .padding(.top, topInset + 64) // room for the top bar drawn over the hero
        .padding(.bottom, 20)
        .frame(maxWidth: wide ? 560 : .infinity, alignment: .leading)
        // Grows with its text (large Dynamic Type) instead of cutting the title off at the top.
        .frame(maxWidth: .infinity, minHeight: height + topInset, alignment: .bottomLeading)
        .background {
            Color.clear
                .overlay {
                    ArtImage(url: item.image, title: item.title, showInitials: false, maxPixel: 1400)
                        .id(item.id)
                        .transition(.opacity)
                }
                .clipped()
                .overlay(Theme.scrimBottom)
                .overlay { if wide { Theme.scrimLeft } }
        }
        .clipped()
        .task(id: items.count) {
            while !Task.isCancelled && items.count > 1 {
                try? await Task.sleep(for: .seconds(7))
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 0.5)) { index = (index + 1) % items.count }
            }
        }
    }
}

private struct ExpiryBanner: View {
    let notice: ExpiryNotice
    let onDismiss: () -> Void

    var body: some View {
        let color = notice.expired ? Theme.live : Theme.warning
        HStack(spacing: 12) {
            Image(systemName: "info.circle.fill").font(.system(size: 18)).foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                Text(notice.sourceName).font(AppFont.labelLarge).foregroundStyle(color)
                Text(notice.message).font(AppFont.bodyMedium).foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            RoundIconButton(symbol: "xmark", label: "Chiudi", tint: Theme.textSecondary, action: onDismiss)
        }
        .padding(.leading, 14).padding(.vertical, 6).padding(.trailing, 4)
        .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, Theme.gutter).padding(.vertical, 8)
    }
}
