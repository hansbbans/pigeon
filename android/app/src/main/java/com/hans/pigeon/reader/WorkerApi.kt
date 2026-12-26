package com.hans.pigeon.reader

import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import okhttp3.FormBody
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody
import okhttp3.RequestBody.Companion.toRequestBody

internal const val PIGEON = "https://pigeon.hanscho.com/"
internal const val SAVED = "pigeon:saved"
internal val json = Json { ignoreUnknownKeys = true }

@Serializable
internal data class Story(
    val id: String,
    val readerId: String,
    val feedKey: String,
    val title: String,
    val source: String,
    val receivedAt: String,
    val isRead: Boolean,
    val isStarred: Boolean,
    val author: String? = null,
    val originalURL: String? = null,
    val html: String? = null,
    val text: String? = null,
    val wordCount: Int? = null,
    val mediaKind: String? = null,
    val durationSeconds: Int? = null,
    val isBodyPruned: Boolean = false,
    val isPaywalled: Boolean = false,
    val extractionState: String? = null,
    val contentVersion: String? = null,
    val publishedAt: String? = null,
    val siteName: String? = null,
) {
    val saved get() = feedKey == SAVED
    val readable get() = !html.isNullOrBlank() || !text.isNullOrBlank()
    val canDownload get() = !isBodyPruned && (!saved || extractionState == "done")
    val positionKey get() = "position:$id"

    fun displaySource(): String {
        if (!saved) return source
        return siteName?.trim()?.takeIf { it.isNotEmpty() }
            ?: originalURL?.toHttpUrlOrNull()?.host?.removePrefix("www.")
            ?: source
    }
}

@Serializable
internal data class Feed(
    val feedKey: String,
    val title: String,
    val isActive: Boolean,
    val sourceType: String? = null,
    val folders: List<String> = emptyList(),
    val iconURL: String? = null,
) {
    val isSavedFeed get() = feedKey == SAVED || sourceType == "saved"
}

@Serializable
internal data class RecommendationItem(
    val id: String,
    val readerId: String,
    val feedKey: String,
    val title: String,
    val source: String,
    val receivedAt: String,
    val isRead: Boolean = false,
    val isStarred: Boolean = false,
    val author: String? = null,
    val originalURL: String? = null,
    val wordCount: Int? = null,
    val mediaKind: String? = null,
    val durationSeconds: Int? = null,
    val isPaywalled: Boolean = false,
    val contentVersion: String? = null,
    val score: Double? = null,
    val explanation: String? = null,
    val matchedTopics: List<String> = emptyList(),
    val estimatedMinutes: Int? = null,
    val discovery: EditorialDiscovery? = null,
) {
    fun toStory() = Story(
        id = id, readerId = readerId, feedKey = feedKey, title = title, source = source,
        receivedAt = receivedAt, isRead = isRead, isStarred = isStarred, author = author,
        originalURL = originalURL, wordCount = wordCount, mediaKind = mediaKind,
        durationSeconds = durationSeconds, isPaywalled = isPaywalled, contentVersion = contentVersion,
    )
}

@Serializable
internal data class RecommendationsPage(
    val generatedAt: String = "",
    val view: String = "for-you",
    val content: String? = null,
    val totalCount: Int = 0,
    val items: List<RecommendationItem> = emptyList(),
)

@Serializable internal data class LibraryPage(
    val snapshotCursor: String, val continuation: String?, val feeds: List<Feed>, val articles: List<Story>,
)
@Serializable internal data class BodyPage(val articles: List<Story>, val missing: List<String>)
@Serializable internal data class Change(
    val entityType: String, val entityId: String, val operation: String, val payload: JsonObject?,
)
@Serializable internal data class Changes(val cursor: String, val hasMore: Boolean, val changes: List<Change>)
@Serializable internal data class Status(val itemId: String, val isRead: Boolean, val isStarred: Boolean)
@Serializable internal data class Mutation(
    val id: String, val kind: String, val itemIds: List<String>, val value: Boolean? = null,
)
@Serializable internal data class Receipt(val mutationId: String, val status: String)
@Serializable internal data class Receipts(val results: List<Receipt>)
@Serializable internal data class SaveBody(val html: String)
@Serializable internal data class SaveLink(val url: String, val title: String, val content: SaveBody? = null)
@Serializable internal data class SavedResult(val id: String, val readerId: String, val url: String, val state: String)
@Serializable internal data class Edit(val key: String, val value: JsonPrimitive, val baseRevision: Long)
@Serializable internal data class StateRow(val key: String, val value: JsonPrimitive, val revision: Long)
@Serializable internal data class StateRequest(val cursor: Long, val edits: List<Edit>)
@Serializable internal data class StatePage(
    val changes: List<StateRow>, val current: List<StateRow>, val missing: List<String>,
    val cursor: Long, val hasMore: Boolean,
)

internal class ApiError(val status: Int) : IOException("Pigeon returned HTTP $status")

/** All calls run on IO threads. Only the API client owns the opaque ClientLogin token. */
internal interface ReaderApi {
    fun library(continuation: String?): LibraryPage
    fun forYou(): RecommendationsPage
    fun changes(cursor: String): Changes
    fun bodies(ids: List<String>): BodyPage
    fun mutate(actions: List<Mutation>): Receipts
    fun save(link: SaveLink): SavedResult
    fun exchange(request: StateRequest): StatePage

    // A library-only client can lack the optional editorial endpoints.
    fun edition(budget: Int, refresh: Boolean = false): DailyEdition = throw ApiError(404)
    fun completeEdition(date: String, budget: Int): DailyEdition = throw ApiError(404)
    fun bestLinks(days: Int): BestLinks = throw ApiError(404)
    fun followedStories(): FollowedStories = throw ApiError(404)
    fun followStory(draft: FollowStory): FollowedStory = throw ApiError(404)
    fun storyTimeline(id: String): StoryTimeline = throw ApiError(404)
    fun updateStory(id: String, change: StoryUpdate): FollowedStory = throw ApiError(404)
    fun deleteStory(id: String): Unit = throw ApiError(404)
}

internal class WorkerApi(
    private val token: String? = null,
    private val origin: HttpUrl = PIGEON.toHttpUrl(),
) : ReaderApi {
    companion object {
        // Never follow a redirect with a password, private story or session header.
        private val client = OkHttpClient.Builder()
            .followRedirects(false)
            .followSslRedirects(false)
            .callTimeout(45, TimeUnit.SECONDS)
            .build()
    }

    fun login(password: String): String {
        val form = FormBody.Builder()
            .add("Email", "pigeon").add("service", "reader").add("Passwd", password).build()
        val prefix = "Auth=pigeon/"
        return fetch("accounts/ClientLogin", form).lineSequence()
            .firstOrNull { it.startsWith(prefix) }?.removePrefix(prefix)
            ?.takeIf { it.isNotBlank() && it.all { c -> c in '!'..'~' } }
            ?: throw IOException("Missing login response")
    }

    override fun library(continuation: String?): LibraryPage =
        json.decodeFromString(fetch("api/v1/library", query = listOf("continuation" to continuation)))

    override fun forYou(): RecommendationsPage =
        json.decodeFromString(fetch("api/v1/recommendations", query = listOf("view" to "for-you", "content" to "none")))

    override fun changes(cursor: String): Changes =
        json.decodeFromString(fetch("api/v1/sync", query = listOf("cursor" to cursor)))

    override fun bodies(ids: List<String>): BodyPage =
        post("library/articles", mapOf("ids" to ids))

    override fun mutate(actions: List<Mutation>): Receipts =
        post("mutations", mapOf("mutations" to actions))

    override fun save(link: SaveLink): SavedResult = post("saved", link)
    override fun exchange(request: StateRequest): StatePage = post("reader-state", request)

    override fun edition(budget: Int, refresh: Boolean): DailyEdition =
        json.decodeFromString(fetch("api/v1/edition", query = listOf(
            "budget" to budget.toString(), "refresh" to if (refresh) "1" else null,
        )))

    override fun completeEdition(date: String, budget: Int): DailyEdition =
        post("edition/complete", EditionCompletion(date, budget, markItemsRead = false))

    override fun bestLinks(days: Int): BestLinks =
        json.decodeFromString(fetch("api/v1/best-links", query = listOf(
            "days" to days.toString(), "limit" to "30", "minSources" to "2",
        )))

    override fun followedStories(): FollowedStories = json.decodeFromString(fetch("api/v1/stories"))
    override fun followStory(draft: FollowStory): FollowedStory = post("stories", draft)

    // The Worker issues UUIDs. Never interpret an ID as a relative path.
    private fun storyPath(id: String): String {
        require(id.matches(Regex("[a-zA-Z0-9_-]+")))
        return "stories/$id"
    }

    override fun storyTimeline(id: String): StoryTimeline =
        json.decodeFromString(fetch("api/v1/${storyPath(id)}/timeline"))

    override fun updateStory(id: String, change: StoryUpdate): FollowedStory =
        post(storyPath(id), change, method = "PATCH")

    override fun deleteStory(id: String) {
        fetch("api/v1/${storyPath(id)}", method = "DELETE")
    }

    private inline fun <reified Body, reified Result> post(path: String, body: Body, method: String = "POST"): Result {
        val data = json.encodeToString(body).toRequestBody("application/json; charset=utf-8".toMediaType())
        return json.decodeFromString(fetch("api/v1/$path", data, method = method))
    }

    private fun fetch(
        path: String, body: RequestBody? = null, query: List<Pair<String, String?>> = emptyList(),
        method: String = if (body == null) "GET" else "POST",
    ): String {
        val url = origin.newBuilder().addPathSegments(path)
        for ((name, value) in query) if (value != null) url.addQueryParameter(name, value)
        val request = Request.Builder().url(url.build()).header("X-Pigeon-Client", "pigeon-android/1")
        if (path != "accounts/ClientLogin") {
            request.header("Authorization", "GoogleLogin auth=pigeon/" + checkNotNull(token))
        }
        request.method(method, body)
        return client.newCall(request.build()).execute().use { response ->
            if (!response.isSuccessful) throw ApiError(response.code)
            response.body?.string() ?: throw IOException("Empty Pigeon response")
        }
    }
}
