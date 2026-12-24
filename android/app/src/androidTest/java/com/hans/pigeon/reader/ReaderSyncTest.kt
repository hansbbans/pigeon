package com.hans.pigeon.reader

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import java.io.IOException
import java.security.KeyStore
import java.util.UUID
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.encodeToJsonElement
import kotlinx.serialization.json.jsonObject
import org.junit.After
import org.junit.Assert.*
import org.junit.Test

class ReaderSyncTest {
    private val context = ApplicationProvider.getApplicationContext<Context>()
    private val name = "test-${UUID.randomUUID()}.db"
    private var db = ReaderDatabase(context, name)
    private val first = stories.first()

    @After fun cleanUp() {
        db.close()
        context.deleteDatabase(name)
    }

    private fun restart() {
        db.close()
        db = ReaderDatabase(context, name)
    }

    @Test fun aSessionCanBeUnlockedAfterRestartAndClearedWithoutStoringItAsPlainText() {
        val alias = "pigeon.test." + UUID.randomUUID()
        try {
            val vault = TokenVault(context, alias)
            assertNull(vault.load())
            val token = UUID.randomUUID().toString()
            vault.store(token)
            val stored = context.getSharedPreferences(alias, Context.MODE_PRIVATE).all
            assertTrue(stored.isNotEmpty())
            assertTrue(stored.none { it.value.toString().contains(token) })
            val next = TokenVault(context, alias)
            assertEquals(token, next.load())
            next.clear()
            assertNull(vault.load())
        } finally {
            context.deleteSharedPreferences(alias)
            KeyStore.getInstance("AndroidKeyStore").apply { load(null) }.deleteEntry(alias)
        }
    }

    @Test fun restartsAPinnedSnapshotThenFollowsStatusChangesAndTrimmedBodyPages() = runBlocking {
        val listing = FixtureApi().library(null)
        db.apply(listing.copy(articles = listing.articles.take(3), continuation = "more:9:3"))
        restart()
        val api = object : FixtureApi() {
            var requests = 0
            override fun library(continuation: String?): LibraryPage {
                assertEquals("more:9:3", continuation)
                return listing.copy(feeds = emptyList(), articles = listing.articles.drop(3))
            }
            override fun changes(cursor: String): Changes {
                assertEquals("v1:9", cursor)
                return Changes("v1:10", false, listOf(Change("status", first.id, "upsert",
                    json.encodeToJsonElement(Status(first.id, true, false)).jsonObject)))
            }
            override fun bodies(ids: List<String>): BodyPage {
                requests++
                return super.bodies(ids.take(3))
            }
        }
        assertEquals(SyncStatus.CURRENT, ReaderSync(db, api).refresh())
        assertEquals(4, api.requests)
        assertTrue(db.library().entries.all { it.offline })
        assertTrue(db.story(first.id)!!.isRead)
        assertEquals("v1:10", db.cursor())
        assertEquals(stories.size, db.library().entries.size)
    }

    @Test fun queuedReversalAndSaveSurviveAnOfflineRestartAndRemainDistinctFromStars() = runBlocking {
        val api = FixtureApi()
        assertEquals(SyncStatus.CURRENT, ReaderSync(db, api).refresh())
        api.offline = true
        db.enqueue(first.id, "set_read", true)
        db.enqueue(first.id, "set_read", false)
        db.enqueue(first.id, "set_starred", true)
        db.enqueue(first.id, "save", link = first.saveLink())
        val pending = db.batch().single().uid
        assertEquals(SyncStatus.OFFLINE, ReaderSync(db, api).refresh())
        restart()
        assertEquals(pending, db.batch().single().uid)
        assertFalse(db.story(first.id)!!.isRead)
        assertTrue(db.story(first.id)!!.isStarred)
        assertTrue(db.library().entries.first().saving)
        assertTrue(db.story(first.id)!!.readable)
        api.offline = false
        assertEquals(SyncStatus.CURRENT, ReaderSync(db, api).refresh())
        val save = db.library().entries.single { it.story.saved }
        assertFalse(save.story.isStarred)
        assertTrue(save.offline)
        assertEquals(1, api.saves.size)
        assertEquals(listOf(true, false, true), api.mutations.map { it.value })
        assertEquals(0, db.queued())
        db.enqueue(save.story.id, "remove_saved")
        assertFalse(db.library().entries.any { it.story.saved })
        ReaderSync(db, api).refresh()
        assertNull(db.story(save.story.id))
        assertNotNull(db.story(first.id))
        assertEquals(listOf(save.story.id), api.mutations.last().itemIds)
    }

    @Test fun replayedReceiptsCannotOverwriteNewerChangesFromAnotherReader() = runBlocking {
        val second = stories[1]
        val api = object : FixtureApi() {
            override fun changes(cursor: String): Changes {
                if (cursor != "v1:9" || mutations.isEmpty()) return super.changes(cursor)
                // Both edits committed, the reply was lost, then another reader
                // reversed both before Android pulled the latest server values.
                val changes = listOf(first, second).map {
                    Change("status", it.id, "upsert", json.encodeToJsonElement(Status(it.id, false, false)).jsonObject)
                }
                return Changes("v1:13", false, changes)
            }
            override fun mutate(actions: List<Mutation>): Receipts {
                if (mutations.isEmpty()) {
                    mutations.addAll(actions)
                    throw IOException("Lost reply")
                }
                assertEquals(mutations, actions)
                return Receipts(actions.map { Receipt(it.id, "already_applied") })
            }
        }
        val sync = ReaderSync(db, api)
        sync.refresh()
        db.enqueue(first.id, "set_read", true)
        db.enqueue(second.id, "set_starred", true)
        assertEquals(SyncStatus.OFFLINE, sync.refresh())
        restart()
        assertTrue(db.story(first.id)!!.isRead)
        assertTrue(db.story(second.id)!!.isStarred)
        assertEquals(SyncStatus.CURRENT, ReaderSync(db, api).refresh())
        assertEquals(0, db.queued())
        assertEquals("v1:13", db.cursor())
        assertFalse(db.story(first.id)!!.isRead)
        assertFalse(db.story(second.id)!!.isStarred)
    }

    @Test fun aLostReplyPreservesTheNextTurnAndAPartialReplyCannotClearIt() {
        val api = FixtureApi()
        db.edit(first.positionKey, JsonPrimitive(.35f))
        val sent = db.prepareState()
        api.exchange(sent)
        db.edit(first.positionKey, JsonPrimitive(.52f))
        restart()
        assertEquals(sent, db.prepareState())
        val reply = api.exchange(sent)
        assertThrows(IOException::class.java) { db.apply(sent, reply.copy(current = emptyList())) }
        assertEquals(sent, db.prepareState())
        db.apply(sent, reply)
        val next = db.prepareState()
        assertEquals(Edit(first.positionKey, JsonPrimitive(.52f), 1L), next.edits.single())
        db.apply(next, api.exchange(next))
        assertEquals(.52f, db.position(first.id))
        assertEquals(0, db.queued())
        db.edit(first.positionKey, JsonPrimitive(.2f))
        api.remote(first.positionKey, JsonPrimitive(.9f))
        val conflict = db.prepareState()
        db.apply(conflict, api.exchange(conflict))
        assertEquals(.9f, db.position(first.id))
        assertEquals(0, db.queued())
    }

    @Test fun olderWorkerStillSyncsTheLibraryAndNeverReceivesDefaultSettings() = runBlocking {
        val api = FixtureApi().apply { oldWorker = true }
        db.edit("theme", JsonPrimitive("sepia"))
        val sync = ReaderSync(db, api)
        assertEquals(SyncStatus.LOCAL_SETTINGS, sync.refresh())
        assertEquals(1, db.queued())
        assertEquals("sepia", db.library().settings.theme)
        assertTrue(db.story(first.id)!!.readable)
        db.enqueue(first.id, "set_starred", true)
        api.oldWorker = false
        assertEquals(SyncStatus.CURRENT, sync.refresh())
        assertEquals(setOf("theme"), api.state.keys)
        assertEquals(1, api.mutations.size)
        assertEquals(0, db.queued())
    }

    @Test fun aLocalOnlyIdCannotBlockSharedSettingsOrBeReusedAsAPosition() {
        db.edit("position:" + first.readerId, JsonPrimitive(.8f))
        db.edit("theme", JsonPrimitive("sepia"))
        restart()
        assertEquals(listOf("theme"), db.prepareState().edits.map { it.key })
        assertEquals(0f, db.position(first.readerId))
    }

    @Test fun aFetchedEmptyArticleIsNotAdvertisedAsOfflineOrRequestedOnEveryRefresh() = runBlocking {
        val api = object : FixtureApi() {
            var downloads = 0
            override fun bodies(ids: List<String>): BodyPage {
                if (first.id in ids) downloads++
                return BodyPage(super.bodies(ids).articles.map {
                    if (it.id == first.id) it.copy(html = "", text = null) else it
                }, emptyList())
            }
        }
        val sync = ReaderSync(db, api)
        sync.refresh()
        sync.refresh()
        assertEquals(1, api.downloads)
        assertFalse(db.library().entries.first().offline)
        db.apply(Changes("v1:10", false, listOf(Change("article", first.id, "upsert",
            json.encodeToJsonElement(first.copy(contentVersion = "9")).jsonObject))))
        assertTrue(db.library().entries.first().offline)
        db.apply(BodyPage(listOf(first.copy(contentVersion = "8", html = null)), emptyList()))
        assertEquals(first.html, db.story(first.id)!!.html)
    }

    @Test fun anEmptySyncUpsertCannotEraseTheOnlyReadableOfflineCopy() = runBlocking {
        ReaderSync(db, FixtureApi()).refresh()
        val metadata = first.copy(html = null, text = null, isRead = true, contentVersion = "2")
        db.apply(Changes("v1:10", false, listOf(Change("article", first.id, "upsert",
            json.encodeToJsonElement(metadata).jsonObject))))
        restart()
        assertEquals(first.html, db.story(first.id)!!.html)
        assertTrue(db.story(first.id)!!.isRead)
    }

    @Test fun stateAndEmptySyncPagesReuseTheLibraryIndexButStatusUpdatesRefreshIt() = runBlocking {
        val api = FixtureApi()
        val sync = ReaderSync(db, api)
        sync.refresh()
        val initial = db.library().entries
        db.edit(first.positionKey, JsonPrimitive(.8f))
        db.edit("width", JsonPrimitive(600))
        sync.refresh()
        assertSame(initial, db.library().entries)
        assertEquals(600f, db.library().settings.width)
        db.enqueue(first.id, "set_read", true)
        assertTrue(db.library().entries.first().story.isRead)
    }

    @Test fun unavailableReadingChoicesPreserveLocalOnesWithoutEchoingThem() = runBlocking {
        val api = FixtureApi()
        val sync = ReaderSync(db, api)
        db.edit("font", JsonPrimitive("allo"))
        db.edit("theme", JsonPrimitive("sepia"))
        sync.refresh()
        api.remote("font", JsonPrimitive("bookerly"))
        api.remote("theme", JsonPrimitive("app"))
        sync.refresh()
        restart()
        assertEquals("allo", db.library().settings.font)
        assertEquals("sepia", db.library().settings.theme)
        assertEquals(0, db.queued())
        db.edit("font", JsonPrimitive("geist"))
        assertEquals(api.state["font"]!!.revision, db.prepareState().edits.single().baseRevision)
    }

    @Test fun theLatestPartlyReadStoryIsCachedEvenOutsideTheLibrarySnapshot() = runBlocking {
        val api = object : FixtureApi() {
            override fun library(continuation: String?) = super.library(continuation).let {
                it.copy(articles = it.articles.drop(1))
            }
            override fun bodies(ids: List<String>) = super.bodies(ids).let { page ->
                page.copy(articles = page.articles.map { if (it.id == first.id) it.copy(isRead = true) else it })
            }
        }
        api.remote(first.positionKey, JsonPrimitive(.41f))
        assertEquals(SyncStatus.CURRENT, ReaderSync(db, api).refresh())
        restart()
        assertTrue(db.story(first.id)?.readable == true)
        assertTrue(db.story(first.id)?.isRead == true)
        assertEquals(.41f, db.position(first.id))
        assertEquals(0, db.queued())
    }

    @Test fun editsPaginateAndDeletionsNeverReplayIntoAReplacement() = runBlocking {
        val api = FixtureApi()
        val sync = ReaderSync(db, api)
        sync.refresh()
        repeat(67) { db.edit("position:${UUID.randomUUID()}", JsonPrimitive(.63f)) }
        sync.refresh()
        assertEquals(67, api.state.size)
        assertEquals(0, db.queued())
        db.enqueue(first.id, "set_read", true)
        db.edit(first.positionKey, JsonPrimitive(.95f))
        db.apply(Changes("v1:44", false, listOf(Change("article", first.id, "delete", null))))
        assertEquals(0, db.queued())
        assertNull(db.story(first.id))
        assertEquals(0f, db.position(first.id))
        assertThrows(IOException::class.java) { db.apply(Changes("v1:44", true, emptyList())) }
        assertEquals("v1:44", db.cursor())
    }
}
