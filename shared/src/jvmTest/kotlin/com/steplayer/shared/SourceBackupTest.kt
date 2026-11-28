package com.steplayer.shared

import com.steplayer.shared.model.SourceInput
import com.steplayer.shared.model.SourceType
import com.steplayer.shared.platform.JvmPlatform
import com.steplayer.shared.platform.stePlayerDefaults
import io.ktor.client.HttpClient
import io.ktor.client.engine.mock.MockEngine
import io.ktor.client.engine.mock.respond
import io.ktor.http.HttpHeaders
import io.ktor.http.HttpStatusCode
import io.ktor.http.headersOf
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

/** tvOS keeps the database in purgeable Caches: the list definitions must survive in a backup. */
class SourceBackupTest {
    private var requests = 0

    private fun server() = HttpClient(MockEngine {
        requests++
        respond(
            """{"user_info":{"username":"u","auth":1,"status":"Active","exp_date":"1900000000","max_connections":"1","allowed_output_formats":["m3u8"]},
               "server_info":{"timezone":"UTC","timestamp_now":1705339800,"time_now":"2024-01-15 17:30:00"}}""",
            HttpStatusCode.OK, headersOf(HttpHeaders.ContentType, "application/json"),
        )
    }) { stePlayerDefaults() }

    @Test fun listsComeBackInAnEmptyDatabaseWithoutNetwork() = runBlocking {
        val old = StePlayerCore(JvmPlatform(server()))
        assertEquals("", old.sources.exportBackup())
        val xtream = old.sources.add(SourceInput.Xtream("Casa", "srv.example:8080", "u", "segreta", "UA/1"))
        old.sources.add(SourceInput.M3u("Lista", "http://lists.example/my.m3u?token=abc", "http://epg.example/g.xml"))
        old.sources.setActive(xtream)
        val backup = old.sources.exportBackup()

        // A fresh database and a fresh secure store (the per-list secrets are gone with the old ids).
        requests = 0
        val fresh = StePlayerCore(JvmPlatform(server()))
        assertEquals(2, fresh.sources.restoreBackup(backup))
        assertEquals(0, requests) // no login: the first sync validates

        val lists = fresh.sources.sources.first()
        assertEquals(listOf("Casa", "Lista"), lists.map { it.name })
        assertEquals(listOf(SourceType.XTREAM, SourceType.M3U), lists.map { it.type })
        assertEquals(old.sources.sources.first().map { it.url }, lists.map { it.url })
        assertEquals("UA/1", lists[0].userAgent)
        assertEquals("http://epg.example/g.xml", lists[1].epgUrl)
        assertNull(lists[0].lastSyncAt) // never synced: the app runs its normal first sync
        assertEquals("segreta", fresh.sources.xtreamCredentials(lists[0])!!.password)
        assertEquals("http://lists.example/my.m3u?token=abc", fresh.sources.m3uUrl(lists[1]))
        assertEquals("Casa", fresh.sources.current()!!.name)
        // Same content as before the wipe.
        assertEquals(backup, fresh.sources.exportBackup())
    }

    @Test fun neverTouchesExistingListsAndIgnoresGarbage() = runBlocking {
        val core = StePlayerCore(JvmPlatform(server()))
        assertEquals(0, core.sources.restoreBackup("non è un backup"))
        assertEquals(0, core.sources.restoreBackup(""))
        assertEquals(0, core.sources.restoreBackup("""{"lists":[{"kind":"xtream","name":"Senza password","serverUrl":"http://x"}]}"""))
        core.sources.add(SourceInput.M3u("Unica", "http://lists.example/a.m3u"))
        val backup = core.sources.exportBackup()
        assertEquals(0, core.sources.restoreBackup(backup))
        assertEquals(listOf("Unica"), core.sources.sources.first().map { it.name })
    }
}
