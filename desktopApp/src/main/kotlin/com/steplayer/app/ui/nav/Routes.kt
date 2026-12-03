package com.steplayer.app.ui.nav

import androidx.compose.runtime.Stable
import androidx.compose.runtime.mutableStateListOf
import androidx.lifecycle.ViewModelStore
import androidx.lifecycle.ViewModelStoreOwner
import com.steplayer.app.platform.Context
import com.steplayer.app.player.PlayRequest
import com.steplayer.app.player.PlayerLauncher
import com.steplayer.shared.model.Channel
import com.steplayer.shared.model.ContentType
import com.steplayer.shared.model.Movie
import com.steplayer.shared.model.Series
import com.steplayer.shared.model.WatchProgress

/** The screens of the window (androidApp Routes, as types instead of route strings). */
sealed interface Route {
    data object Onboarding : Route
    data class AddSource(val editId: Long? = null, val first: Boolean = false, val phone: Boolean = false) : Route
    data class Sync(val sourceId: Long) : Route
    data object Main : Route
    /** The main screen opened on a section (store screenshots, links from other screens). */
    data class MainTab(val tab: com.steplayer.app.ui.Tab) : Route
    data object Search : Route
    data class SearchFor(val query: String) : Route
    data object Settings : Route
    data class MovieDetail(val sourceId: Long, val id: String) : Route
    data class SeriesDetail(val sourceId: Long, val id: String) : Route
    data class Guide(val sourceId: Long, val categoryId: String) : Route
    data class Categories(val sourceId: Long, val type: ContentType) : Route
    data class ConnectionTest(val sourceId: Long) : Route
    data object Subtitles : Route
    data object Licenses : Route
    data object SendToTv : Route
    data class Player(val request: PlayRequest) : Route
}

/** One screen on the back stack, with its own ViewModels (cleared when it is popped). */
class BackStackEntry internal constructor(val route: Route, val key: Long) : ViewModelStoreOwner {
    override val viewModelStore = ViewModelStore()
}

/** A plain back stack: the top entry is on screen, the others keep their state for when the user comes back. */
@Stable
class Navigator(start: Route) {
    private var nextKey = 0L
    val stack = mutableStateListOf(BackStackEntry(start, nextKey++))

    val current: BackStackEntry get() = stack.last()

    fun navigate(route: Route) { stack.add(BackStackEntry(route, nextKey++)) }

    /** Replaces the whole stack with [route] (popUpTo(0) inclusive). */
    fun reset(route: Route) {
        val old = stack.toList()
        stack.clear()
        stack.add(BackStackEntry(route, nextKey++))
        old.forEach { it.viewModelStore.clear() }
    }

    /** False when already on the first screen. */
    fun pop(): Boolean {
        if (stack.size <= 1) return false
        stack.removeAt(stack.lastIndex).viewModelStore.clear()
        return true
    }

    fun contains(route: Route) = stack.any { it.route == route }
}

/** All navigation entry points, so screens don't build routes by hand (same API as androidApp). */
@Stable
class AppActions(private val nav: Navigator, @Suppress("unused") private val context: Context) {
    fun back() { nav.pop() }
    fun openSearch() = nav.navigate(Route.Search)
    fun openSettings() = nav.navigate(Route.Settings)
    fun openMovie(sourceId: Long, id: String) = nav.navigate(Route.MovieDetail(sourceId, id))
    fun openSeries(sourceId: Long, id: String) = nav.navigate(Route.SeriesDetail(sourceId, id))
    fun openMovie(m: Movie) = openMovie(m.sourceId, m.id)
    fun openSeries(s: Series) = openSeries(s.sourceId, s.id)
    fun openGuide(sourceId: Long, categoryId: String) = nav.navigate(Route.Guide(sourceId, categoryId))
    fun openCategories(sourceId: Long, type: ContentType) = nav.navigate(Route.Categories(sourceId, type))
    fun openConnectionTest(sourceId: Long) = nav.navigate(Route.ConnectionTest(sourceId))
    fun openSubtitleSettings() = nav.navigate(Route.Subtitles)
    fun openLicenses() = nav.navigate(Route.Licenses)
    fun openSendToTv() = nav.navigate(Route.SendToTv)
    fun addSource() = nav.navigate(Route.AddSource())
    fun addSourceWithPhone() = nav.navigate(Route.AddSource(phone = true))
    fun editSource(id: Long) = nav.navigate(Route.AddSource(editId = id))

    fun play(request: PlayRequest) = nav.navigate(Route.Player(request))

    fun playChannel(channel: Channel, categoryId: String?) =
        PlayerLauncher.live(context, channel.sourceId, channel.id, categoryId)

    fun playMovie(m: Movie, startMs: Long = -1) = PlayerLauncher.movie(context, m.sourceId, m.id, startMs)

    /** Opens an item from "continue watching" / "recent channels". */
    /** [fromStart]: "Dall'inizio" instead of resuming at the saved position. */
    fun playProgress(p: WatchProgress, fromStart: Boolean = false) = when (p.type) {
        ContentType.LIVE -> PlayerLauncher.live(context, p.sourceId, p.itemId, null)
        ContentType.MOVIE -> PlayerLauncher.movie(context, p.sourceId, p.itemId, if (fromStart) 0 else -1)
        ContentType.EPISODE -> PlayerLauncher.episode(context, p.sourceId, p.parentId.orEmpty(), p.itemId, if (fromStart) 0 else -1)
        ContentType.SERIES -> openSeries(p.sourceId, p.itemId)
    }

    /** "i" on a "Continua a guardare" card: the film's page, or the series page for an episode. */
    fun openProgressDetails(p: WatchProgress) = when (p.type) {
        ContentType.MOVIE -> openMovie(p.sourceId, p.itemId)
        ContentType.EPISODE -> p.parentId?.let { openSeries(p.sourceId, it) } ?: Unit
        ContentType.SERIES -> openSeries(p.sourceId, p.itemId)
        ContentType.LIVE -> Unit
    }

    fun goToMainClearingStack() = nav.reset(Route.Main)

    fun goToSync(sourceId: Long) = nav.reset(Route.Sync(sourceId))

    fun goToOnboarding() = nav.reset(Route.Onboarding)
}
