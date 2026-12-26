package com.hans.pigeon.reader

import java.io.IOException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.SerializationException

internal enum class SyncStatus { CURRENT, OFFLINE, LOGIN, LOCAL_SETTINGS, RETRY }

internal class ReaderSync(private val db: ReaderDatabase, private val api: ReaderApi) {
    private val gate = Mutex()
    @Volatile var forYouUnavailable = false
        private set

    /** A fetch for the open story can run while the library is downloading. */
    fun download(ids: List<String>) {
        if (ids.isEmpty()) return
        val page = api.bodies(ids)
        if (page.articles.isEmpty() && page.missing.isEmpty()) throw IOException("No articles returned")
        db.apply(page)
    }

    suspend fun refresh(progress: (String) -> Unit = {}): SyncStatus = gate.withLock {
        try {
            // Settings are available before showing the first stories. An old Worker
            // or an outage on this optional route cannot block existing library APIs.
            progress("Checking reading preferences")
            val state = state()
            while (db.cursor() == null) {
                currentCoroutineContext().ensureActive()
                progress("Loading your library")
                db.apply(api.library(db.continuation()))
            }
            if (db.needsFeedsRefresh()) {
                progress("Updating folders")
                db.refreshFeeds(api.library(null).feeds)
            }
            progress("Checking for stories")
            changes()
            if (db.batch().isNotEmpty()) {
                progress("Sending changes")
                sendActions()
                changes()
            }
            currentCoroutineContext().ensureActive()
            progress("Updating For You")
            forYou()
            db.includeRecentStory()
            var missing = db.needed()
            while (missing.isNotEmpty()) {
                currentCoroutineContext().ensureActive()
                download(missing)
                val next = db.needed()
                if (next == missing) throw IOException("Missing articles did not advance")
                missing = next
            }
            val library = db.library()
            val resume = library.resume?.entry?.takeIf { it.needsDownload }?.story?.id
            val forYouIds = library.rankedEntries().asSequence().filter { !it.story.isRead && it.needsDownload }
                .take(20).map { it.story.id }.toList()
            val savedIds = library.entries.asSequence().filter { it.story.saved && !it.story.isRead && it.needsDownload }
                .take(20).map { it.story.id }.toList()
            val recent = library.entries.asSequence().filter { !it.story.saved && it.story.canDownload }
                .take(40).filter { it.needsDownload }.map { it.story.id }.toList()
            downloadAll((listOfNotNull(resume) + forYouIds + savedIds + recent).distinct(), progress)
            db.completed()
            state
        } catch (e: ApiError) {
            if (e.status == 401 || e.status == 403) SyncStatus.LOGIN else SyncStatus.RETRY
        } catch (_: IOException) {
            SyncStatus.OFFLINE
        } catch (_: SerializationException) {
            SyncStatus.RETRY
        }
    }

    private fun forYou() {
        try {
            db.applyForYou(api.forYou().items)
            forYouUnavailable = false
        } catch (e: IOException) {
            if (e is ApiError && (e.status == 401 || e.status == 403)) throw e
            forYouUnavailable = true
        } catch (_: SerializationException) {
            forYouUnavailable = true
        }
    }

    suspend fun downloadAll(ids: List<String>, progress: (String) -> Unit) {
        val remaining = ids.toMutableSet()
        while (remaining.isNotEmpty()) {
            currentCoroutineContext().ensureActive()
            progress("Downloading ${ids.size - remaining.size} of ${ids.size}")
            val requested = remaining.take(20)
            val page = api.bodies(requested)
            val completed = page.missing + page.articles.map { it.id }
            // The Worker trims a page by byte count. Unmentioned IDs are still due.
            if (!remaining.removeAll(completed.toSet())) throw IOException("Empty body page")
            db.apply(page)
        }
    }

    private suspend fun state(): SyncStatus {
        try {
            do {
                currentCoroutineContext().ensureActive()
                val request = db.prepareState()
                val page = api.exchange(request)
                db.apply(request, page)
            } while (page.hasMore || db.hasStateEdits())
            return SyncStatus.CURRENT
        } catch (e: ApiError) {
            if (e.status == 401 || e.status == 403) throw e
            return if (e.status == 404) SyncStatus.LOCAL_SETTINGS else SyncStatus.RETRY
        } catch (_: IOException) {
            return SyncStatus.RETRY
        } catch (_: SerializationException) {
            return SyncStatus.RETRY
        }
    }

    private suspend fun changes() {
        do {
            currentCoroutineContext().ensureActive()
            val page = api.changes(checkNotNull(db.cursor()))
            db.apply(page)
        } while (page.hasMore)
    }

    private suspend fun sendActions() {
        while (true) {
            currentCoroutineContext().ensureActive()
            val batch = db.batch()
            val action = batch.firstOrNull() ?: return
            if (action.kind == "save") {
                db.saved(action, api.save(db.link(action)))
            } else {
                val failed = db.acknowledge(batch, api.mutate(batch.map { it.mutation() }))
                if (failed.isNotEmpty()) {
                    // A deletion may have raced the status edit. Retire only items
                    // that the server explicitly says are missing.
                    val page = api.bodies(failed)
                    db.apply(page)
                    if (!page.missing.containsAll(failed)) throw ApiError(503)
                }
            }
        }
    }
}
