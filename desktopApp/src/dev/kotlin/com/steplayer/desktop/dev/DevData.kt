package com.steplayer.desktop.dev

import com.steplayer.app.StePlayerApp
import com.steplayer.shared.model.ContentType
import com.steplayer.shared.model.SourceInput
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking

/** The tizenApp dev server as the app's source, synced, with a film and an episode in "Continua a guardare". */
class DemoData(val sourceId: Long, val movieId: String?, val channelId: String?, val seriesId: String?)

fun seedDemo(app: StePlayerApp, server: String, progress: Boolean = true): DemoData = runBlocking(Dispatchers.IO) {
    app.prefs.disclaimerAccepted = true
    val id = app.core.sources.current()?.id ?: app.core.sources.add(SourceInput.Xtream("Demo", server, "demo", "demo"))
    app.core.sync.sync(id)
    val movie = app.core.catalog.categories(id, ContentType.MOVIE).first().firstNotNullOfOrNull { c -> app.core.catalog.movies(id, c.id).first().firstOrNull() }
    val ch = app.core.catalog.categories(id, ContentType.LIVE).first().firstNotNullOfOrNull { c -> app.core.catalog.channels(id, c.id).first().firstOrNull() }
    val series = app.core.catalog.categories(id, ContentType.SERIES).first().firstNotNullOfOrNull { c -> app.core.catalog.series(id, c.id).first().firstOrNull() }
    if (progress) {
        movie?.let { m -> app.core.library.saveProgress(m.sourceId, ContentType.MOVIE, m.id, null, m.name, m.year?.toString(), m.poster, 40 * 60_000L, 90 * 60_000L) }
        series?.let { se ->
            app.core.catalog.seriesDetail(se).episodes.firstOrNull()?.let { ep ->
                app.core.library.saveProgress(ep.sourceId, ContentType.EPISODE, ep.id, se.id, se.name, "S${ep.season} E${ep.number}", ep.image ?: se.cover, 20 * 60_000L, 45 * 60_000L)
            }
        }
    }
    DemoData(id, movie?.id, ch?.id, series?.id)
}
