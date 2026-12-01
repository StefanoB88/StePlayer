package com.steplayer.desktop

import app.cash.sqldelight.db.SqlDriver
import app.cash.sqldelight.driver.jdbc.sqlite.JdbcSqliteDriver
import com.steplayer.shared.db.StePlayerDatabase
import com.steplayer.shared.net.NetworkStatus
import com.steplayer.shared.platform.CredentialStore
import com.steplayer.shared.platform.PlatformDependencies
import com.steplayer.shared.platform.stePlayerDefaults
import com.sun.jna.platform.win32.Crypt32Util
import io.ktor.client.HttpClient
import io.ktor.client.engine.okhttp.OkHttp
import java.io.File
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.Socket
import java.security.SecureRandom
import java.util.Base64
import java.util.Properties
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/** Where the app keeps its files: %LOCALAPPDATA%\StePlayer on Windows (per user, not roaming). */
object AppDirs {
    val isWindows: Boolean = System.getProperty("os.name").orEmpty().startsWith("Windows", ignoreCase = true)
    val isMac: Boolean = System.getProperty("os.name").orEmpty().startsWith("Mac", ignoreCase = true)

    val data: File by lazy {
        val home = System.getProperty("user.home")
        val dir = System.getProperty("steplayer.dataDir")?.let(::File) ?: when {
            isWindows -> File(System.getenv("LOCALAPPDATA") ?: "$home\\AppData\\Local", "StePlayer")
            isMac -> File(home, "Library/Application Support/StePlayer")
            else -> File(System.getenv("XDG_DATA_HOME") ?: "$home/.local/share", "steplayer")
        }
        dir.apply { mkdirs() }
    }

    /** Downloaded films and episodes: Videos\StePlayer, where the user expects them. */
    val downloads: File by lazy {
        val home = System.getProperty("user.home")
        File(File(home, if (isMac) "Movies" else "Videos"), "StePlayer").apply { mkdirs() }
    }
}

class DesktopPlatform(override val defaultUserAgent: String) : PlatformDependencies {

    override val credentialStore: CredentialStore = FileCredentialStore(File(AppDirs.data, "credentials.properties"))

    override fun createSqlDriver(): SqlDriver {
        val props = Properties().apply {
            put("foreign_keys", "true")
            put("journal_mode", "WAL")
            put("synchronous", "NORMAL")
            put("cache_size", "-16384") // 16 MiB page cache: big catalogs and guides stay in memory
        }
        val db = File(AppDirs.data, "steplayer.db")
        return JdbcSqliteDriver("jdbc:sqlite:${db.absolutePath}", props, StePlayerDatabase.Schema)
    }

    override fun createHttpClient(): HttpClient = HttpClient(OkHttp) {
        stePlayerDefaults()
        engine {
            config {
                retryOnConnectionFailure(true)
                followSslRedirects(true)
            }
        }
    }

    override val downloadsDirectory: String get() = AppDirs.downloads.absolutePath

    override val prefersHlsLive: Boolean = false

    /** No OS connectivity API worth the JNI: a network interface up + a quick TCP probe to a public DNS. */
    override fun networkStatus(): NetworkStatus = try {
        val up = NetworkInterface.getNetworkInterfaces()?.toList().orEmpty().any { it.isUp && !it.isLoopback && !it.isVirtual }
        if (!up) NetworkStatus.OFFLINE
        else runCatching { Socket().use { it.connect(InetSocketAddress("1.1.1.1", 443), 1500) } }
            .fold({ NetworkStatus.ONLINE }, { NetworkStatus.CONNECTED_NO_INTERNET })
    } catch (e: Exception) {
        NetworkStatus.UNKNOWN
    }
}

/**
 * Secrets (server passwords, M3U URLs with tokens) in a file next to the database, each value encrypted:
 * Windows DPAPI (bound to the Windows user account, like the Android Keystore / Apple Keychain), elsewhere
 * AES-GCM with a per-installation key file (development on macOS / Linux).
 */
private class FileCredentialStore(private val file: File) : CredentialStore {
    private val props = Properties()
    private val cipher: SecretCipher = if (AppDirs.isWindows) DpapiCipher else AesFileCipher(File(file.parentFile, "credentials.key"))

    init {
        if (file.isFile) runCatching { file.inputStream().use(props::load) }
    }

    @Synchronized override fun save(key: String, value: String) {
        props.setProperty(key, Base64.getEncoder().encodeToString(cipher.encrypt(value.toByteArray())))
        persist()
    }

    @Synchronized override fun load(key: String): String? {
        val stored = props.getProperty(key) ?: return null
        return runCatching { String(cipher.decrypt(Base64.getDecoder().decode(stored))) }.getOrNull()
    }

    @Synchronized override fun delete(key: String) {
        if (props.remove(key) != null) persist()
    }

    private fun persist() {
        val tmp = File(file.parentFile, file.name + ".tmp")
        tmp.outputStream().use { props.store(it, null) }
        if (!tmp.renameTo(file)) { file.delete(); tmp.renameTo(file) }
    }
}

private interface SecretCipher {
    fun encrypt(plain: ByteArray): ByteArray
    fun decrypt(data: ByteArray): ByteArray
}

private object DpapiCipher : SecretCipher {
    override fun encrypt(plain: ByteArray): ByteArray = Crypt32Util.cryptProtectData(plain)
    override fun decrypt(data: ByteArray): ByteArray = Crypt32Util.cryptUnprotectData(data)
}

private class AesFileCipher(keyFile: File) : SecretCipher {
    private val key: SecretKeySpec = SecretKeySpec(
        if (keyFile.isFile && keyFile.length() == 32L) keyFile.readBytes()
        else ByteArray(32).also { SecureRandom().nextBytes(it); keyFile.writeBytes(it); keyFile.setReadable(false, false); keyFile.setReadable(true, true) },
        "AES",
    )

    override fun encrypt(plain: ByteArray): ByteArray {
        val iv = ByteArray(12).also { SecureRandom().nextBytes(it) }
        val c = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, key, GCMParameterSpec(128, iv)) }
        return iv + c.doFinal(plain)
    }

    override fun decrypt(data: ByteArray): ByteArray {
        val c = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, data, 0, 12)) }
        return c.doFinal(data, 12, data.size - 12)
    }
}
