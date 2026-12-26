package com.hans.pigeon.reader

import android.content.Context
import android.database.Cursor
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import java.io.IOException
import java.util.UUID
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.decodeFromJsonElement

// Refresh the feed index once for installations that previously discarded iconURL.
private const val FEED_METADATA_VERSION = "3"

// Sync can insert a header while an older citation is being fetched. Fill its
// missing body without rolling back a local status, title or newer version.
internal fun Story.citationUpdate(existing: Story?): Story? {
    if (existing == null) return this
    if (existing.readable || !readable) return null
    val currentVersion = existing.contentVersion?.toLongOrNull() ?: 0
    if (currentVersion > (contentVersion?.toLongOrNull() ?: 0)) return null
    return existing.copy(html = html, text = text, contentVersion = contentVersion ?: existing.contentVersion)
}

internal data class Entry(
    val story: Story,
    val offline: Boolean,
    val saving: Boolean = false,
    val emptyBody: Boolean = false,
) {
    val needsDownload get() = !offline && !emptyBody && story.canDownload
}

private val positionKey = Regex("position:[a-fA-F0-9]{8}-(?:[a-fA-F0-9]{4}-){3}[a-fA-F0-9]{12}")

internal data class ResumeStory(val entry: Entry, val fraction: Float)
internal data class ForYouPick(val storyId: String, val score: Double? = null, val explanation: String? = null)
internal data class Library(
    val entries: List<Entry> = emptyList(),
    val feeds: List<Feed> = emptyList(),
    val settings: ReadingSettings = ReadingSettings(),
    val queued: Int = 0,
    val lastSync: Long? = null,
    val resume: ResumeStory? = null,
    val forYou: List<ForYouPick> = emptyList(),
)
internal data class Outgoing(val uid: String, val id: String, val kind: String, val flag: Boolean?) {
    fun mutation() = Mutation(uid, kind, listOf(id), flag)
}

private fun <T> Cursor.collectRows(transform: Cursor.() -> T): List<T> = use {
    buildList { while (it.moveToNext()) add(it.transform()) }
}

private fun SQLiteDatabase.string(sql: String, vararg args: String): String? =
    rawQuery(sql, args).use { if (it.moveToFirst()) it.getString(0) else null }

private fun SQLiteDatabase.meta(key: String) = string("SELECT value FROM meta WHERE key=?", key)
private fun SQLiteDatabase.meta(key: String, value: String?) {
    execSQL("INSERT OR REPLACE INTO meta VALUES (?,?)", arrayOf(key, value))
}

/** One database per login. All public operations finish before another write can begin.
 * Network requests never run inside a transaction. */
internal class ReaderDatabase(context: Context, name: String) : SQLiteOpenHelper(context, name, null, 2) {
    val updates = MutableStateFlow(0L)
    private var closed = false
    // A page turn only changes state. Keep the immutable, body-free index
    // until a story or its pending read, star or save changes.
    private var index: List<Entry>? = null

    override fun onCreate(db: SQLiteDatabase) = with(db) {
        execSQL("CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT)")
        execSQL("CREATE TABLE feeds(id TEXT PRIMARY KEY, data TEXT NOT NULL)")
        execSQL("""CREATE TABLE stories(id TEXT PRIMARY KEY, received TEXT NOT NULL, data TEXT NOT NULL,
            html TEXT, plain TEXT, downloaded INTEGER NOT NULL)""")
        execSQL("CREATE INDEX by_date ON stories(received DESC)")
        execSQL("CREATE TABLE needed(id TEXT PRIMARY KEY)")
        execSQL("""CREATE TABLE actions(seq INTEGER PRIMARY KEY AUTOINCREMENT, uid TEXT UNIQUE NOT NULL,
            story TEXT NOT NULL, kind TEXT NOT NULL, flag INTEGER, link TEXT)""")
        execSQL("CREATE INDEX by_story ON actions(story)")
        execSQL("CREATE TABLE state(key TEXT PRIMARY KEY, value TEXT NOT NULL, revision INTEGER NOT NULL)")
        execSQL("CREATE INDEX by_revision ON state(revision DESC)")
        execSQL("CREATE TABLE edits(key TEXT PRIMARY KEY, value TEXT NOT NULL, base INTEGER NOT NULL, sent TEXT)")
        createForYou()
    }

    private fun SQLiteDatabase.createForYou() {
        execSQL("CREATE TABLE IF NOT EXISTS for_you(rank INTEGER PRIMARY KEY, story_id TEXT NOT NULL, score REAL, explanation TEXT)")
    }

    override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {
        check(oldVersion < 2 && newVersion == 2) { "No migration from version $oldVersion to $newVersion" }
        db.createForYou()
    }

    @Synchronized override fun close() {
        closed = true
        index = null
        super.close()
    }

    @Synchronized private fun <T> read(block: SQLiteDatabase.() -> T): T {
        if (closed) throw IOException("Signed out")
        return readableDatabase.block()
    }

    private fun <T> write(
        storiesChanged: Boolean = true,
        notify: Boolean = true,
        block: SQLiteDatabase.() -> T,
    ): T = transaction(block) { publish(storiesChanged, notify) }

    @Synchronized private fun <T> transaction(
        block: SQLiteDatabase.() -> T,
        onCommit: (T) -> Unit,
    ): T {
        if (closed) throw IOException("Signed out")
        val db = writableDatabase
        db.beginTransaction()
        val result = try {
            db.block().also { db.setTransactionSuccessful() }
        } finally {
            db.endTransaction()
        }
        onCommit(result)
        return result
    }

    private fun publish(storiesChanged: Boolean, notify: Boolean) {
        if (storiesChanged) index = null
        if (notify) updates.update { it + 1 }
    }

    private fun SQLiteDatabase.entries(): List<Entry> {
        val pending = outgoing().groupBy { it.id }
        return rawQuery("SELECT data,downloaded FROM stories ORDER BY received DESC,id", null).use { cursor ->
            buildList {
                while (cursor.moveToNext()) {
                    val story = json.decodeFromString<Story>(cursor.getString(0))
                    val actions = pending[story.id].orEmpty()
                    if (actions.none { it.kind == "remove_saved" }) {
                        val body = cursor.getInt(1)
                        add(Entry(story.overlay(actions), body == 1, actions.any { it.kind == "save" }, body == -1))
                    }
                }
            }
        }
    }

    fun library(): Library = read {
        val entries = index ?: entries().also { index = it }
        val feeds = rawQuery("SELECT data FROM feeds", null).collectRows { json.decodeFromString<Feed>(getString(0)) }
        val resume = recentPosition()?.let { (id, fraction) ->
            entries.firstOrNull { it.story.id == id && (it.offline || it.needsDownload) &&
                !(it.story.saved && it.story.isRead) }?.let { ResumeStory(it, fraction) }
        }
        Library(entries, feeds, readingSettings(), countQueued(), meta("lastSync")?.toLongOrNull(), resume, picks())
    }

    private fun SQLiteDatabase.picks() =
        rawQuery("SELECT story_id,score,explanation FROM for_you ORDER BY rank ASC", null).collectRows {
            ForYouPick(getString(0), if (isNull(1)) null else getDouble(1), getString(2))
        }

    private fun SQLiteDatabase.readingSettings(): ReadingSettings {
        val settings = rawQuery("""SELECT key,value FROM state WHERE key NOT LIKE 'position:%'
            UNION ALL SELECT key,value FROM edits WHERE key NOT LIKE 'position:%'""", null)
            .collectRows { getString(0) to json.decodeFromString<JsonPrimitive>(getString(1)) }.toMap()
        return ReadingSettings.from(settings, localFont = meta("local:font"), localTheme = meta("local:theme"))
    }

    private fun Story.overlay(actions: List<Outgoing>) = copy(
        isRead = actions.lastOrNull { it.kind == "set_read" }?.flag ?: isRead,
        isStarred = actions.lastOrNull { it.kind == "set_starred" }?.flag ?: isStarred,
    )

    private fun SQLiteDatabase.metadata(id: String) =
        string("SELECT data FROM stories WHERE id=?", id)?.let { json.decodeFromString<Story>(it) }

    private fun SQLiteDatabase.body(id: String): Story? {
        val metadata = metadata(id) ?: return null
        return rawQuery("SELECT html,plain FROM stories WHERE id=?", arrayOf(id)).use {
            if (it.moveToFirst()) metadata.copy(html = it.getString(0), text = it.getString(1)) else null
        }
    }

    fun story(id: String) = read { body(id)?.overlay(outgoing().filter { it.id == id }) }
    fun continuation() = read { meta("continuation") }
    fun cursor() = read { meta("cursor") }
    fun completed() = write(storiesChanged = false) { meta("lastSync", System.currentTimeMillis().toString()) }

    private fun SQLiteDatabase.storeFeed(feed: Feed) {
        execSQL("INSERT OR REPLACE INTO feeds VALUES (?,?)", arrayOf(feed.feedKey, json.encodeToString(feed)))
    }

    fun needsFeedsRefresh(): Boolean = read { meta("cursor") != null && meta("feedsVersion") != FEED_METADATA_VERSION }

    fun refreshFeeds(feeds: List<Feed>) = write(storiesChanged = false) {
        execSQL("DELETE FROM feeds")
        feeds.forEach { storeFeed(it) }
        meta("feedsVersion", FEED_METADATA_VERSION)
    }

    fun applyForYou(items: List<RecommendationItem>) {
        val ranked = items.filter { it.feedKey != SAVED }.distinctBy { it.id }
        val next = ranked.map { ForYouPick(it.id, it.score, it.explanation) }
        var insertedStory = false
        transaction({
            // Rankings can be older than the sync cursor. Only seed missing stories.
            for (item in ranked) {
                if (metadata(item.id) != null) continue
                val story = item.toStory()
                insertMetadata(story, json.encodeToString(story))
                insertedStory = true
            }
            val picksChanged = next != picks()
            if (picksChanged) {
                execSQL("DELETE FROM for_you")
                next.forEachIndexed { rank, pick ->
                    execSQL("INSERT INTO for_you VALUES (?,?,?,?)",
                        arrayOf<Any?>(rank, pick.storyId, pick.score, pick.explanation))
                }
            }
            picksChanged
        }) { picksChanged ->
            publish(storiesChanged = insertedStory, notify = insertedStory || picksChanged)
        }
    }

    private fun SQLiteDatabase.insertMetadata(story: Story, data: String) {
        execSQL("INSERT OR IGNORE INTO stories(id,received,data,downloaded) VALUES (?,?,?,0)",
            arrayOf(story.id, story.receivedAt, data))
    }

    private fun SQLiteDatabase.store(story: Story, withBody: Boolean) {
        val data = json.encodeToString(story.copy(html = null, text = null))
        insertMetadata(story, data)
        execSQL("UPDATE stories SET received=?,data=? WHERE id=?", arrayOf(story.receivedAt, data, story.id))
        // Keep a readable local copy through pruning and pending extractions.
        // Mark an empty response separately so it is neither retried on every
        // page turn nor advertised as available offline.
        if (withBody && story.readable) {
            execSQL("UPDATE stories SET html=?,plain=?,downloaded=1 WHERE id=?", arrayOf(story.html, story.text, story.id))
        } else if (withBody && story.canDownload) {
            execSQL("UPDATE stories SET downloaded=-1 WHERE id=? AND downloaded=0", arrayOf(story.id))
        }
        execSQL("DELETE FROM needed WHERE id=?", arrayOf(story.id))
    }

    private fun SQLiteDatabase.remove(id: String) {
        execSQL("DELETE FROM stories WHERE id=?", arrayOf(id))
        execSQL("DELETE FROM for_you WHERE story_id=?", arrayOf(id))
        execSQL("DELETE FROM needed WHERE id=?", arrayOf(id))
        execSQL("DELETE FROM actions WHERE story=? AND kind<>'save'", arrayOf(id))
        execSQL("DELETE FROM state WHERE key=?", arrayOf("position:$id"))
        execSQL("DELETE FROM edits WHERE key=?", arrayOf("position:$id"))
    }

    fun apply(page: LibraryPage) = write {
        val snapshot = meta("snapshot")
        if (snapshot != null && snapshot != page.snapshotCursor) throw IOException("Snapshot changed")
        if (page.continuation != null && page.continuation == meta("continuation")) throw IOException("Repeated library page")
        if (snapshot == null) meta("feedsVersion", FEED_METADATA_VERSION)
        page.feeds.forEach { storeFeed(it) }
        page.articles.forEach { store(it, false) }
        meta("snapshot", page.snapshotCursor)
        meta("continuation", page.continuation)
        if (page.continuation == null) meta("cursor", page.snapshotCursor)
    }

    fun apply(page: Changes) = write(storiesChanged = page.changes.isNotEmpty(), notify = page.changes.isNotEmpty()) {
        if (page.hasMore && page.cursor == meta("cursor")) throw IOException("Repeated sync page")
        for (change in page.changes) {
            val id = change.entityId
            val payload = change.payload
            if (change.operation == "delete") {
                when (change.entityType) {
                    "article" -> remove(id)
                    "feed" -> execSQL("DELETE FROM feeds WHERE id=?", arrayOf(id))
                }
                continue
            }
            if (payload == null || change.operation != "upsert") throw IOException("Invalid change")
            when (change.entityType) {
                "feed" -> storeFeed(json.decodeFromJsonElement(payload))
                "article" -> store(json.decodeFromJsonElement(payload), true)
                "status" -> {
                    val status = json.decodeFromJsonElement<Status>(payload)
                    val story = metadata(status.itemId)
                    if (story != null) {
                        store(story.copy(isRead = status.isRead, isStarred = status.isStarred), false)
                    } else if (!status.isRead || status.isStarred) {
                        // A previously old, read story has entered the snapshot's scope.
                        execSQL("INSERT OR IGNORE INTO needed VALUES (?)", arrayOf(status.itemId))
                    }
                }
            }
        }
        meta("cursor", page.cursor)
    }

    fun needed() = read { rawQuery("SELECT id FROM needed LIMIT 20", null).collectRows { getString(0) } }

    // A story marked read on another device can be older than the snapshot
    // window. Fetch just the latest one, never the entire reading history.
    fun includeRecentStory() = write(storiesChanged = false, notify = false) {
        val (id, _) = recentPosition() ?: return@write
        if (metadata(id) == null) execSQL("INSERT OR IGNORE INTO needed VALUES (?)", arrayOf(id))
    }

    // A selected editorial citation may be older than the initial library snapshot.
    // Do not replace newer local metadata or extend this exception to background downloads.
    fun includeEditorialStory(story: Story) = write {
        story.citationUpdate(body(story.id))?.let { store(it, true) }
    }

    fun apply(page: BodyPage) = write {
        for (story in page.articles) {
            val prior = metadata(story.id)
            if (prior == null && string("SELECT id FROM needed WHERE id=?", story.id) == null) continue
            // The user can request a body while sync is delivering newer status or content.
            val existingVersion = prior?.contentVersion?.toLongOrNull()
            if (existingVersion != null && existingVersion > (story.contentVersion?.toLongOrNull() ?: 0)) continue
            store(story.copy(isRead = prior?.isRead ?: story.isRead, isStarred = prior?.isStarred ?: story.isStarred), true)
        }
        page.missing.forEach { remove(it) }
    }

    private fun SQLiteDatabase.countQueued() =
        string("SELECT (SELECT COUNT(*) FROM actions) + (SELECT COUNT(*) FROM edits)")!!.toInt()

    fun queued() = read { countQueued() }

    fun enqueue(id: String, kind: String, flag: Boolean? = null, link: SaveLink? = null) = write {
        val story = metadata(id) ?: return@write
        require(when (kind) {
            "save" -> link != null && !story.saved
            "remove_saved" -> story.saved
            "set_read", "set_starred" -> flag != null
            else -> false
        })
        if (kind == "save" && string("SELECT uid FROM actions WHERE story=? AND kind='save'", id) != null) {
            return@write
        }
        execSQL("INSERT INTO actions(uid,story,kind,flag,link) VALUES (?,?,?,?,?)", arrayOf<Any?>(
            UUID.randomUUID().toString(), id, kind, flag?.let { if (it) 1 else 0 }, link?.let { json.encodeToString(it) },
        ))
    }

    private fun SQLiteDatabase.outgoing(limit: Int = -1) =
        rawQuery("SELECT uid,story,kind,flag FROM actions ORDER BY seq LIMIT $limit", null).collectRows {
            Outgoing(getString(0), getString(1), getString(2), if (isNull(3)) null else getInt(3) == 1)
        }

    fun batch() = read {
        // The mutation endpoint budgets six worst-case queries per status. Never
        // send two changes to the same story until we have the first receipt.
        val first = outgoing(6)
        val seen = mutableSetOf<String>()
        if (first.firstOrNull()?.kind == "save") first.take(1)
        else first.takeWhile { it.kind != "save" && seen.add(it.id) }
    }

    fun link(action: Outgoing): SaveLink = read {
        json.decodeFromString(checkNotNull(string("SELECT link FROM actions WHERE uid=?", action.uid)))
    }

    fun saved(action: Outgoing, result: SavedResult) = write {
        val source = body(action.id)
        if (source != null && metadata(result.id) == null) {
            store(source.copy(
                id = result.id, readerId = result.readerId, feedKey = SAVED, originalURL = result.url,
                extractionState = result.state, isRead = false, isStarred = false, contentVersion = null,
                receivedAt = java.time.Instant.now().toString(),
            ), true)
        }
        execSQL("DELETE FROM actions WHERE uid=?", arrayOf(action.uid))
    }

    fun acknowledge(batch: List<Outgoing>, response: Receipts): List<String> = write {
        val outcomes = response.results.associate { it.mutationId to it.status }
        val failed = mutableListOf<String>()
        for (action in batch) {
            val outcome = outcomes[action.uid]
            if (outcome != "applied" && outcome != "already_applied") {
                failed.add(action.id)
                continue
            }
            // A replay confirms an earlier write. The preflight sync may already
            // have pulled a later read or star reversal from another device.
            if (action.kind == "remove_saved") {
                remove(action.id)
            } else if (outcome == "applied") {
                val story = metadata(action.id)
                if (story != null) when (action.kind) {
                    "set_read" -> store(story.copy(isRead = action.flag!!), false)
                    "set_starred" -> store(story.copy(isStarred = action.flag!!), false)
                }
            }
            execSQL("DELETE FROM actions WHERE uid=?", arrayOf(action.uid))
        }
        failed
    }

    private fun SQLiteDatabase.fraction(key: String): Float =
        (string("SELECT value FROM edits WHERE key=?", key) ?: string("SELECT value FROM state WHERE key=?", key))
            ?.toFloatOrNull()?.coerceIn(0f, 1f) ?: 0f

    fun position(id: String): Float = read { fraction("position:$id") }

    private fun SQLiteDatabase.recentPosition(): Pair<String, Float>? {
        val key = string("SELECT key FROM edits WHERE key=(SELECT value FROM meta WHERE key='lastTurn')")
            ?: string("SELECT key FROM state WHERE key LIKE 'position:%' ORDER BY revision DESC LIMIT 1")
            ?: return null
        if (!positionKey.matches(key)) return null
        val depth = fraction(key)
        if (depth <= 0f || depth >= 1f) return null
        return key.removePrefix("position:") to depth
    }

    // Use the last durable value even if several taps precede the next frame.
    @Synchronized fun adjustSetting(key: String, next: (ReadingSettings) -> JsonPrimitive) {
        edit(key, next(read { readingSettings() }))
    }

    fun edit(key: String, value: JsonPrimitive) = write(storiesChanged = false) {
        if (key.startsWith("position:") && !positionKey.matches(key)) return@write
        // A different client can choose a font or theme absent on Android.
        // Remember our own fallback separately from its server revision.
        if (key == "font" || key == "theme") meta("local:$key", value.content)
        val encoded = value.toString()
        val pending = string("SELECT value FROM edits WHERE key=?", key)
        if (encoded == (pending ?: string("SELECT value FROM state WHERE key=?", key))) return@write
        if (key.startsWith("position:")) meta("lastTurn", key)
        if (pending != null) {
            execSQL("UPDATE edits SET value=? WHERE key=?", arrayOf(encoded, key))
        } else {
            execSQL("INSERT INTO edits VALUES (?,?,COALESCE((SELECT revision FROM state WHERE key=?),0),NULL)",
                arrayOf(key, encoded, key))
        }
    }

    fun prepareState() = write(storiesChanged = false, notify = false) {
        // Persist the exact batch *before* sending it. A lost reply and a later
        // page turn must not erase the base revision needed for the second turn.
        execSQL("""UPDATE edits SET sent=value WHERE sent IS NULL AND key IN
            (SELECT key FROM edits ORDER BY rowid LIMIT 32)""")
        val edits = rawQuery("SELECT key,sent,base FROM edits ORDER BY rowid LIMIT 32", null).collectRows {
            Edit(getString(0), json.decodeFromString(getString(1)), getLong(2))
        }
        StateRequest(meta("stateCursor")?.toLong() ?: 0, edits)
    }

    fun apply(request: StateRequest, page: StatePage) = write(
        storiesChanged = false, notify = page.changes.isNotEmpty() || request.edits.isNotEmpty(),
    ) {
        if (page.cursor < request.cursor || (page.hasMore && page.cursor == request.cursor)) {
            throw IOException("Invalid state cursor")
        }
        val replies = page.current.associateBy { it.key }
        for (row in page.changes + page.current) {
            execSQL("""INSERT OR REPLACE INTO state SELECT ?,?,? WHERE
                COALESCE((SELECT revision FROM state WHERE key=?),0) < ?""",
                arrayOf<Any>(row.key, row.value.toString(), row.revision, row.key, row.revision))
        }
        for (edit in request.edits) {
            val reply = replies[edit.key]
            if (reply == null && edit.key !in page.missing) throw IOException("Incomplete state reply")
            val next = string("SELECT value FROM edits WHERE key=? AND base=? AND sent=?",
                edit.key, edit.baseRevision.toString(), edit.value.toString()) ?: continue
            if (reply == null) execSQL("DELETE FROM state WHERE key=?", arrayOf(edit.key))
            if (reply == null || next == edit.value.toString()) {
                execSQL("DELETE FROM edits WHERE key=?", arrayOf(edit.key))
            } else {
                execSQL("UPDATE edits SET base=?,sent=NULL WHERE key=?", arrayOf<Any>(reply.revision, edit.key))
            }
        }
        meta("stateCursor", page.cursor.toString())
    }

    fun hasStateEdits() = read { string("SELECT key FROM edits LIMIT 1") != null }
}
