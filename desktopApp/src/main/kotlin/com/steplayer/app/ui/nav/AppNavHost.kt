package com.steplayer.app.ui.nav

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.lifecycle.viewmodel.compose.LocalViewModelStoreOwner
import com.steplayer.app.platform.LocalContext
import com.steplayer.app.player.PlayerLauncher
import com.steplayer.app.player.PlayerScreen
import com.steplayer.app.ui.MainShell
import com.steplayer.app.ui.live.GuideScreen
import com.steplayer.app.ui.onboarding.AddSourceScreen
import com.steplayer.app.ui.onboarding.OnboardingScreen
import com.steplayer.app.ui.onboarding.SyncScreen
import com.steplayer.app.ui.rememberApp
import com.steplayer.app.ui.search.SearchScreen
import com.steplayer.app.ui.settings.CategoriesScreen
import com.steplayer.app.ui.settings.ConnectionTestScreen
import com.steplayer.app.ui.settings.LicensesScreen
import com.steplayer.app.ui.settings.SendToTvScreen
import com.steplayer.app.ui.settings.SettingsScreen
import com.steplayer.app.ui.settings.SubtitleSettingsScreen
import com.steplayer.app.ui.vod.MovieDetailScreen
import com.steplayer.app.ui.vod.SeriesDetailScreen
import kotlinx.coroutines.launch

@Composable
fun AppNavHost(nav: Navigator) {
    val context = LocalContext.current
    val actions = remember(nav) { AppActions(nav, context) }
    val saveable = rememberSaveableStateHolder()
    DisposableEffect(nav) {
        PlayerLauncher.open = { actions.play(it) }
        onDispose { PlayerLauncher.open = {} }
    }

    AnimatedContent(
        targetState = nav.current,
        transitionSpec = { fadeIn(tween(180)) togetherWith fadeOut(tween(120)) },
        contentKey = { it.key },
        label = "nav",
    ) { entry ->
        CompositionLocalProvider(LocalViewModelStoreOwner provides entry) {
            saveable.SaveableStateProvider(entry.key) { Screen(entry.route, nav, actions) }
        }
        DisposableEffect(entry.key) {
            onDispose { if (nav.stack.none { it.key == entry.key }) saveable.removeState(entry.key) }
        }
    }
}

@Composable
private fun Screen(route: Route, nav: Navigator, actions: AppActions) {
    when (route) {
        Route.Onboarding -> {
            val scope = rememberCoroutineScope()
            val app = rememberApp()
            OnboardingScreen(onContinue = {
                scope.launch {
                    if (app.core.sources.current() != null) actions.goToMainClearingStack()
                    else nav.navigate(Route.AddSource(first = true))
                }
            })
        }
        is Route.AddSource -> AddSourceScreen(
            editId = route.editId,
            onBack = if (route.first) null else ({ actions.back() }),
            onSaved = { id, isNew -> if (isNew) actions.goToSync(id) else actions.back() },
            preferPhone = route.phone,
        )
        is Route.Sync -> SyncScreen(sourceId = route.sourceId, onDone = { actions.goToMainClearingStack() })
        Route.Main -> MainShell(actions)
        is Route.MainTab -> MainShell(actions, route.tab)
        Route.Search -> SearchScreen(actions)
        is Route.SearchFor -> SearchScreen(actions, route.query)
        Route.Settings -> SettingsScreen(actions)
        is Route.MovieDetail -> MovieDetailScreen(route.sourceId, route.id, actions)
        is Route.SeriesDetail -> SeriesDetailScreen(route.sourceId, route.id, actions)
        is Route.Guide -> GuideScreen(route.sourceId, route.categoryId, actions)
        is Route.ConnectionTest -> ConnectionTestScreen(route.sourceId, actions)
        Route.Subtitles -> SubtitleSettingsScreen(actions)
        Route.Licenses -> LicensesScreen(actions)
        Route.SendToTv -> SendToTvScreen(actions)
        is Route.Categories -> CategoriesScreen(route.sourceId, route.type, actions)
        is Route.Player -> PlayerScreen(route.request, actions)
    }
}
