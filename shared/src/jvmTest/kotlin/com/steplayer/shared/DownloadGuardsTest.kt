package com.steplayer.shared

import com.steplayer.shared.data.DownloadEngine
import com.steplayer.shared.data.DownloadRequest
import com.steplayer.shared.model.DownloadStatus
import com.steplayer.shared.model.Movie
import com.steplayer.shared.model.SourceInput
import com.steplayer.shared.platform.JvmPlatform
import com.steplayer.shared.platform.stePlayerDefaults
import io.ktor.client.HttpClient
import io.ktor.client.engine.mock.MockEngine
import io.ktor.client.engine.mock.respond
import io.ktor.http.HttpHeaders
import io.ktor.http.HttpStatusCode
import io.ktor.http.headersOf
import kotlinx.coroutines.runBlocking
import kotlin.test.Test
import kotlin.test.assertEquals

/** Late callbacks of a platform download engine must never undo what the user asked for. */
class DownloadGuardsTest {
    private class RecordingEngine : DownloadEngine {
        val started = ArrayList<String>()
        val cancelled = ArrayList<String>()
        override fun start(request: DownloadRequest) { started += request.id }
        override fun pause(id: String) {}
        override fun cancel(id: String) { cancelled += id }
    }

    private fun server() = HttpClient(MockEngine {
        respond(
            """{"user_info":{"username":"u","auth":1,"status":"Active","exp_date":"1900000000","max_connections":"1","allowed_output_formats":["m3u8"]},
               "server_info":{"timezone":"UTC","timestamp_now":1705339800,"time_now":"2024-01-15 17:30:00"}}""",
            HttpStatusCode.OK, headersOf(HttpHeaders.ContentType, "application/json"),
        )
    }) { stePlayerDefaults() }

    private fun movie(sourceId: Long, id: String) = Movie(sourceId, id, "Film $id", null, null, null, null, "mp4", null)

    private suspend fun StePlayerCore.status(id: String) = downloads.all().first { it.id == id }.status

    @Test fun lateProgressAndRequeueDoNotUnpause() = runBlocking {
        val core = StePlayerCore(JvmPlatform(server()))
        val engine = RecordingEngine().also { core.downloads.engine = it }
        val source = core.sources.add(SourceInput.Xtream("Test", "srv.example:8080", "u", "p"))
        val id = core.downloads.downloadMovie(movie(source, "7"))
        assertEquals(DownloadStatus.QUEUED, core.status(id))

        core.downloads.onProgress(id, 10, 100)
        assertEquals(DownloadStatus.RUNNING, core.status(id))

        // The user pauses; the engine's last progress tick and "back in the queue" arrive afterwards.
        core.downloads.pause(id)
        core.downloads.onProgress(id, 20, 100)
        core.downloads.onQueued(id)
        assertEquals(DownloadStatus.PAUSED, core.status(id))
        assertEquals(10, core.downloads.all().first { it.id == id }.bytesDownloaded)

        // The automatic retry respects the pause...
        val startsBefore = engine.started.size
        core.downloads.resumeQueued(id)
        assertEquals(DownloadStatus.PAUSED, core.status(id))
        assertEquals(startsBefore, engine.started.size)

        // ...a failed download is not revived by a stray callback either...
        core.downloads.onFailed(id, "errore")
        core.downloads.onProgress(id, 30, 100)
        core.downloads.onQueued(id)
        assertEquals(DownloadStatus.FAILED, core.status(id))

        // ...and a download that is really waiting is retried.
        core.downloads.resume(id)
        core.downloads.onProgress(id, 40, 100)
        core.downloads.onQueued(id)
        assertEquals(DownloadStatus.QUEUED, core.status(id))
        core.downloads.resumeQueued(id)
        assertEquals(startsBefore + 2, engine.started.size)
    }

    @Test fun deletingForSourceCancelsOnlyThatListsDownloads() = runBlocking {
        val core = StePlayerCore(JvmPlatform(server()))
        val engine = RecordingEngine().also { core.downloads.engine = it }
        val a = core.sources.add(SourceInput.Xtream("A", "a.example:8080", "u", "p"))
        val b = core.sources.add(SourceInput.Xtream("B", "b.example:8080", "u", "p"))
        val a1 = core.downloads.downloadMovie(movie(a, "1"))
        val a2 = core.downloads.downloadMovie(movie(a, "2"))
        val b1 = core.downloads.downloadMovie(movie(b, "1"))

        core.downloads.deleteForSource(a)

        assertEquals(setOf(a1, a2), engine.cancelled.toSet())
        assertEquals(listOf(b1), core.downloads.all().map { it.id })
    }
}
