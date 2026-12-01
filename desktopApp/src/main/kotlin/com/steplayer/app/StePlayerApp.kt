package com.steplayer.app

import com.steplayer.app.download.DesktopDownloadEngine
import com.steplayer.app.platform.Context
import com.steplayer.app.ui.sync.UserSync
import com.steplayer.desktop.DesktopPlatform
import com.steplayer.shared.StePlayerCore
import com.steplayer.shared.settings.BufferMode
import com.steplayer.shared.playback.BufferAdvisor
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import okhttp3.ConnectionPool
import okhttp3.OkHttpClient
import java.util.concurrent.TimeUnit

/** App container (androidApp StePlayerApp): one per process, built in Main.kt. Also the screens' "Context". */
class StePlayerApp : Context() {
    val userAgent: String = "StePlayer/$VERSION (Windows)"

    val platform: DesktopPlatform by lazy { DesktopPlatform(userAgent) }
    val downloadEngine: DesktopDownloadEngine by lazy { DesktopDownloadEngine(this) }
    val core: StePlayerCore by lazy { StePlayerCore(platform).also { it.downloads.engine = downloadEngine } }

    val appScope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

    /** "Aggiorna" / "Sincronizza ora": sync shown in the blocking progress dialog. */
    val userSync: UserSync by lazy { UserSync(this) }

    val prefs: AppPrefs by lazy { AppPrefs() }

    /** Shared OkHttp client for images and downloads. */
    val okHttp: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .connectTimeout(15, TimeUnit.SECONDS)
            .readTimeout(30, TimeUnit.SECONDS)
            .followRedirects(true)
            .followSslRedirects(true)
            .retryOnConnectionFailure(true)
            .build()
    }

    /** Same client without idle keep-alive sockets (a lingering socket can keep a streaming account "busy"). */
    val playbackHttp: OkHttpClient by lazy {
        okHttp.newBuilder()
            .connectionPool(ConnectionPool(0, 1, TimeUnit.SECONDS))
            .connectTimeout(10, TimeUnit.SECONDS)
            .readTimeout(20, TimeUnit.SECONDS)
            .retryOnConnectionFailure(false)
            .build()
    }

    /** The desktop app is never the TV layout. */
    val isTv: Boolean = false

    private var advisor: Pair<BufferMode, BufferAdvisor>? = null

    /** One buffer advisor per app session (re-created only if the user changes the buffer mode). */
    @Synchronized
    fun bufferAdvisor(mode: BufferMode): BufferAdvisor {
        advisor?.let { (m, a) -> if (m == mode) return a }
        return BufferAdvisor(mode).also { advisor = mode to it }
    }

    companion object {
        const val VERSION = "1.1.0"
    }
}

val Context.app: StePlayerApp get() = this as StePlayerApp
