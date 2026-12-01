package com.steplayer.app.download

import com.steplayer.app.StePlayerApp
import com.steplayer.shared.data.DownloadEngine
import com.steplayer.shared.data.DownloadRequest
import com.steplayer.shared.playback.ConnectionLease
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.job
import kotlinx.coroutines.launch
import okhttp3.ConnectionPool
import okhttp3.OkHttpClient
import java.io.File
import java.io.IOException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit

/**
 * Downloads on Windows (androidApp: WorkManager + DownloadExecutor): one coroutine per download in the app scope,
 * the same segmented transfer, connection leases and error mapping. Downloads run while the app is open and
 * resume on the next start (Main.kt calls [resumePending]).
 */
class DesktopDownloadEngine(private val app: StePlayerApp) : DownloadEngine {
    private val jobs = ConcurrentHashMap<String, Job>()

    override fun start(request: DownloadRequest) {
        jobs[request.id]?.cancel()
        jobs[request.id] = app.appScope.launch {
            var attempt = 0
            while (true) {
                when (execute(request, attempt)) {
                    Outcome.RETRY -> { attempt++; delay((2_000L shl attempt.coerceAtMost(5)).coerceAtMost(60_000)) }
                    else -> break
                }
            }
            jobs.remove(request.id)
        }
    }

    override fun pause(id: String) { jobs.remove(id)?.cancel() }

    override fun cancel(id: String) { jobs.remove(id)?.cancel() }

    /** Re-starts downloads that were queued/running when the app was closed. */
    suspend fun resumePending() {
        runCatching { app.core.downloads.pending().forEach { if (!jobs.containsKey(it.id)) app.core.downloads.resume(it.id) } }
    }

    private enum class Outcome { SUCCESS, RETRY, FAILURE, STOPPED }

    private suspend fun execute(request: DownloadRequest, attempt: Int): Outcome {
        val downloads = app.core.downloads
        val guard = app.core.playback.connections
        val sourceId = request.id.substringBefore(':').toLongOrNull() ?: return Outcome.FAILURE
        val file = File(app.platform.downloadsDirectory, request.fileName)
        val leases = ArrayList<ConnectionLease>()
        val job = currentCoroutineContext().job
        val active = ActiveDownloads.shared
        active.register(request.id, job)
        fun report(block: () -> Unit) { active.whileActive(request.id, job, block) }
        try {
            var first = guard.acquireDownload(sourceId, request.title)
            if (first == null) {
                report { downloads.onQueued(request.id) }
                while (first == null) {
                    guard.active.drop(1).first()
                    first = guard.acquireDownload(sourceId, request.title)
                }
            }
            leases += first
            while (leases.size < DownloadTransfer.MAX_SEGMENTS) leases += guard.acquireDownload(sourceId, request.title) ?: break
            var connections = leases.size
            val meter = SpeedMeter()
            report { downloads.onProgress(request.id, 0, 0) }
            val transfer = DownloadTransfer(client, request.url, request.headers, file)
            transfer.run(connections, { used ->
                while (leases.size > used.coerceAtLeast(1)) leases.removeAt(leases.lastIndex).release()
                connections = used
            }) { bytes, total ->
                val bps = meter.sample(bytes, System.currentTimeMillis())
                val eta = if (bps > 0 && total > bytes) (total - bytes) / bps else null
                report {
                    DownloadSpeeds.set(request.id, SpeedInfo(bps, eta, connections))
                    downloads.onProgress(request.id, bytes, total)
                }
            }
            currentCoroutineContext().ensureActive()
            report { downloads.onCompleted(request.id, request.fileName) }
            return Outcome.SUCCESS
        } catch (e: CancellationException) {
            return Outcome.STOPPED
        } catch (e: NotEnoughSpaceException) {
            if (!job.isActive) return Outcome.STOPPED
            report { downloads.onFailed(request.id, "Spazio insufficiente sul disco") }
            return Outcome.FAILURE
        } catch (e: HttpStatusException) {
            if (!job.isActive) return Outcome.STOPPED
            val retryable = e.code in 500..599 || e.code in setOf(403, 406, 429, 458, 509)
            return if (retryable && attempt < MAX_ATTEMPTS) {
                report { downloads.onQueued(request.id) }
                Outcome.RETRY
            } else {
                report { downloads.onFailed(request.id, httpMessage(e.code)) }
                Outcome.FAILURE
            }
        } catch (e: IOException) {
            if (!job.isActive) return Outcome.STOPPED
            return if (attempt < MAX_ATTEMPTS) {
                report { downloads.onQueued(request.id) }
                Outcome.RETRY
            } else {
                report { downloads.onFailed(request.id, "Connessione interrotta") }
                Outcome.FAILURE
            }
        } finally {
            active.unregister(request.id, job)
            leases.forEach { it.release() }
            DownloadSpeeds.clear(request.id)
        }
    }

    private fun httpMessage(code: Int) = when (code) {
        401 -> "Accesso negato dal provider"
        404, 410 -> "Il contenuto non è più disponibile"
        403, 458, 509 -> "Il provider rifiuta la connessione (limite di connessioni?)"
        else -> "Il server ha risposto con errore $code"
    }

    private companion object {
        const val MAX_ATTEMPTS = 8

        val client: OkHttpClient by lazy {
            OkHttpClient.Builder()
                .connectionPool(ConnectionPool(0, 1, TimeUnit.SECONDS))
                .connectTimeout(15, TimeUnit.SECONDS)
                .readTimeout(45, TimeUnit.SECONDS)
                .retryOnConnectionFailure(true)
                .followRedirects(true)
                .followSslRedirects(true)
                .build()
        }
    }
}
