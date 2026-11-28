import SwiftUI
import Shared

enum CatalogKind {
    case movies, series
    var title: String { self == .movies ? "Film" : "Serie" }
    var type: ContentType { self == .movies ? .movie : .series }
    var emptySymbol: String { self == .movies ? "film" : "play.rectangle.on.rectangle" }
    var emptyText: String { self == .movies ? "Nessun film in questa categoria" : "Nessuna serie in questa categoria" }
    var searchScope: SearchScope { self == .movies ? .movies : .series }
}

/// Grid-ready item shared by movies and series (Android `GridItem`).
struct GridEntry: Identifiable, Equatable, Sendable {
    let sourceId: Int64
    let id: String
    let title: String
    let image: String?
    let subtitle: String?
    let rating: String?
}

@MainActor
@Observable
final class CatalogModel {
    var chips: [ChipItem] = []
    var selected: String?
    var items: ListSnapshot<GridEntry>?

    @ObservationIgnored private var core: StePlayerCore?
    @ObservationIgnored private var kind: CatalogKind = .movies
    @ObservationIgnored private var sourceId: Int64 = -2
    @ObservationIgnored private var catSub: FlowSubscription?
    @ObservationIgnored private var itemsSub: FlowSubscription?

    func bind(_ core: StePlayerCore, kind: CatalogKind, sourceId: Int64) {
        guard self.sourceId != sourceId else { return }
        self.core = core
        self.kind = kind
        self.sourceId = sourceId
        // Another list (e.g. "Usa" in Settings while this tab is alive underneath): nothing of the previous one
        // may stay. The selection goes too: every list has "Recenti", so the same chip would otherwise count as
        // "already loaded" and the grid would keep the old list's titles.
        catSub = nil; itemsSub = nil
        selected = nil; items = nil; hasMore = false; loadingMore = false
        guard sourceId >= 0 else { chips = []; items = ListSnapshot([]); return }
        catSub = observeList(core.catalog.categories(sourceId: sourceId, type: kind.type), as: Shared.Category.self) { [weak self] cats in
            guard let self else { return }
            let chips = [
                ChipItem(id: "__recent__", title: "Recenti"),
                ChipItem(id: "__fav__", title: "Preferiti"),
                ChipItem(id: "__all__", title: "Tutti"),
            ] + cats.map { ChipItem(id: $0.id, title: $0.name) }
            if chips != self.chips { self.chips = chips }
            let current = self.selected.flatMap { s in chips.contains(where: { $0.id == s }) ? s : nil }
            let target = current ?? DemoHooks.category ?? chips.first?.id ?? "__recent__"
            if target != self.selected || self.itemsSub == nil { self.select(target) }
        }
    }

    /// The selected category may hold more than what is loaded: the grid asks for the next page near its end.
    private(set) var hasMore = false
    /// The next page has been asked for and is not there yet (the grid keeps its spinner cell meanwhile).
    private(set) var loadingMore = false
    @ObservationIgnored private var limit: Int64 = 0
    /// Items per page. The query is reactive (it re-runs when the catalog changes), so paging raises its
    /// limit instead of adding offset windows: a sync that inserts or removes titles would shift those
    /// windows one at a time and show the same poster twice until they have all re-emitted.
    private static let page: Int64 = 5000

    func select(_ id: String) {
        selected = id
        items = nil
        hasMore = false
        loadingMore = false
        limit = id == "__recent__" ? 120 : Self.page
        subscribe(id)
    }

    /// Next page of the selected category (it used to stop at the first 5,000 titles, silently).
    func loadMore() {
        guard hasMore, let id = selected else { return }
        hasMore = false // until the bigger query has answered
        loadingMore = true
        limit += Self.page
        subscribe(id)
    }

    private func subscribe(_ id: String) {
        guard let core else { return }
        let limit = limit
        // "Recenti" is a fixed top list and "Preferiti" comes whole: only the other categories are paged.
        let paged = id != "__recent__" && id != "__fav__"
        // A page at a time: Kotlin → Swift conversion and formatting run off the main thread,
        // and identical re-emissions (sync, favourites elsewhere) don't touch the grid.
        let deliver: @MainActor ([GridEntry]) -> Void = { [weak self] entries in
            guard let self, self.selected == id, self.limit == limit else { return }
            self.items = ListSnapshot(entries)
            self.hasMore = paged && Int64(entries.count) >= limit
            self.loadingMore = false
        }
        switch kind {
        case .movies:
            itemsSub = observeListOffMain(core.catalog.movies(sourceId: sourceId, categoryId: id, limit: limit, offset: 0), as: Movie.self,
                                          transform: { list in
                list.map {
                    GridEntry(sourceId: $0.sourceId, id: $0.id, title: $0.name, image: $0.poster,
                              subtitle: $0.year.map { String($0.int32Value) }, rating: AFormat.rating($0.rating?.doubleValue))
                }
            }, deliver)
        case .series:
            itemsSub = observeListOffMain(core.catalog.series(sourceId: sourceId, categoryId: id, limit: limit, offset: 0), as: Series.self,
                                          transform: { list in
                list.map {
                    GridEntry(sourceId: $0.sourceId, id: $0.id, title: $0.name, image: $0.cover,
                              subtitle: $0.year.map { String($0.int32Value) }, rating: AFormat.rating($0.rating?.doubleValue))
                }
            }, deliver)
        }
    }
}

/// Android `VodGridScreen`: top bar, category chips, adaptive poster grid.
/// The section's own search bar searches only films (or only series): while it has text, the results replace the grid.
struct CatalogView: View {
    let kind: CatalogKind
    @Environment(AppModel.self) private var app
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var model = CatalogModel()
    @State private var search = SectionSearchModel()

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: Theme.isTV ? 220 : 112), spacing: Theme.isTV ? 40 : 14, alignment: .top)]
    }

    /// Wide screens (TV, iPad, iPhone in landscape) keep the search field in the top bar; phones in portrait get a
    /// row under it.
    private var inlineSearch: Bool { Theme.isTV || sizeClass == .regular || verticalSizeClass == .compact }

    var body: some View {
        VStack(spacing: 0) {
            AppTopBar(title: kind.title, large: true) {
                if inlineSearch { searchField.frame(width: Theme.isTV ? 520 : 280).padding(.trailing, 4) }
                SearchSettingsActions()
            }
            if !inlineSearch {
                searchField.padding(.horizontal, Theme.gutter).padding(.bottom, 8)
            }
            if search.isActive {
                SectionSearchState(scope: kind.searchScope, model: search) { r in searchResults(r) }
            } else {
                CategoryChips(items: model.chips, selected: model.selected) { model.select($0) }
                    .frame(height: Theme.isTV ? 80 : 40)
                    .padding(.bottom, 8)
                grid
            }
        }
        .screenBackground()
        // Also when the active list changes: the results on screen would be the previous list's.
        .task(id: [String(app.activeId), search.query]) { await search.run(app) }
        #if os(tvOS)
        // Menu with an active search clears it first (back to the category grid).
        .onExitCommand(perform: search.isActive ? { search.clear() } : nil)
        #endif
        .onAppear { model.bind(app.core, kind: kind, sourceId: app.activeId) }
        .onChange(of: app.activeId) { _, id in model.bind(app.core, kind: kind, sourceId: id) }
    }

    private var searchField: some View {
        SectionSearchField(prompt: kind.searchScope.prompt, text: $search.query) { search.remember(app) }
    }

    @ViewBuilder private var grid: some View {
        if let items = model.items?.items {
            if items.isEmpty {
                EmptyState(symbol: kind.emptySymbol, text: kind.emptyText)
            } else {
                // More to load: asked for a few rows before the end, so it is usually there when the user arrives.
                let trigger = model.hasMore && items.count > 40 ? items[items.count - 40].id : nil
                ScrollView {
                    LazyVGrid(columns: columns, spacing: Theme.isTV ? 48 : 18) {
                        ForEach(items) { item in
                            PosterCard(title: item.title, imageURL: item.image, subtitle: item.subtitle, rating: item.rating) {
                                app.open(kind == .movies ? .movie(sourceId: item.sourceId, id: item.id) : .series(sourceId: item.sourceId, id: item.id))
                            }
                            .onAppear { if item.id == trigger { model.loadMore() } }
                        }
                        if model.hasMore || model.loadingMore {
                            // Last cell (lazy: it only exists once the user has scrolled to the end).
                            ProgressView().tint(Theme.primary)
                                .frame(maxWidth: .infinity, minHeight: 80)
                                .onAppear { model.loadMore() }
                        }
                    }
                    .padding(16)
                }
                .id(model.selected)
            }
        } else {
            LoadingBox()
        }
    }

    private func searchResults(_ r: SmartSearchResults) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                if let corrected = r.correctedQuery { CorrectedQueryBanner(corrected: corrected) }
                LazyVGrid(columns: columns, spacing: Theme.isTV ? 48 : 18) {
                    switch kind {
                    case .movies:
                        ForEach(r.movies, id: \.movie.id) { hit in
                            let m = hit.movie
                            PosterCard(title: m.name, imageURL: m.poster, subtitle: m.year.map { String($0.int32Value) },
                                       rating: AFormat.rating(m.rating?.doubleValue)) {
                                search.remember(app)
                                app.open(.movie(sourceId: m.sourceId, id: m.id))
                            }
                        }
                    case .series:
                        ForEach(r.series, id: \.series.id) { hit in
                            let s = hit.series
                            PosterCard(title: s.name, imageURL: s.cover,
                                       subtitle: hit.matchedInPlot ? "nella trama" : s.year.map { String($0.int32Value) },
                                       rating: AFormat.rating(s.rating?.doubleValue)) {
                                search.remember(app)
                                app.open(.series(sourceId: s.sourceId, id: s.id))
                            }
                        }
                    }
                }
                .padding(16)
            }
        }
        .scrollDismissesKeyboard(.immediately)
        #if os(tvOS)
        .focusSection()
        #endif
    }
}
