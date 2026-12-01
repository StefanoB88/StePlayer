package com.steplayer.app.player

import com.steplayer.app.platform.Context

enum class PlayKind { LIVE, MOVIE, EPISODE, CATCHUP }

/** What to play (androidApp PlayRequest, without the Intent plumbing: the player is a screen of the window). */
data class PlayRequest(
    val kind: PlayKind,
    val sourceId: Long,
    val itemId: String,
    val categoryId: String? = null,
    val seriesId: String? = null,
    /** -1 = resume from saved progress, 0 = from start, >0 = explicit position. */
    val startMs: Long = -1,
    val catchupStart: Long = 0,
    val catchupEnd: Long = 0,
    val title: String? = null,
    val subtitle: String? = null,
    val extension: String? = null,
)

/** Same entry points as on Android; the navigator (AppNavHost) opens the player screen. */
object PlayerLauncher {
    internal var open: (PlayRequest) -> Unit = {}

    fun play(req: PlayRequest) = open(req)

    fun live(@Suppress("UNUSED_PARAMETER") context: Context, sourceId: Long, channelId: String, categoryId: String?) =
        open(PlayRequest(PlayKind.LIVE, sourceId, channelId, categoryId = categoryId))

    fun movie(
        @Suppress("UNUSED_PARAMETER") context: Context, sourceId: Long, movieId: String, startMs: Long,
        offlineTitle: String? = null, offlineExt: String? = null,
    ) = open(PlayRequest(PlayKind.MOVIE, sourceId, movieId, startMs = startMs, title = offlineTitle, extension = offlineExt))

    fun episode(
        @Suppress("UNUSED_PARAMETER") context: Context, sourceId: Long, seriesId: String, episodeId: String, startMs: Long,
        offlineTitle: String? = null, offlineSubtitle: String? = null, offlineExt: String? = null,
    ) = open(PlayRequest(PlayKind.EPISODE, sourceId, episodeId, seriesId = seriesId, startMs = startMs, title = offlineTitle, subtitle = offlineSubtitle, extension = offlineExt))

    fun catchup(@Suppress("UNUSED_PARAMETER") context: Context, sourceId: Long, channelId: String, start: Long, end: Long, title: String) =
        open(PlayRequest(PlayKind.CATCHUP, sourceId, channelId, catchupStart = start, catchupEnd = end, title = title))
}
