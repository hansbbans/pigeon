package com.hans.pigeon.reader

import java.io.IOException
import java.util.UUID
import kotlinx.serialization.json.JsonPrimitive

internal val stories = listOf(
    "A field guide to reading the night sky" to "The Observatory",
    "Why a small island brought back its lighthouse" to "The Coast",
    "What we learn from a slow train" to "Dispatches",
    "The secret maps in a city’s trees" to "Field Notes",
    "When an old book gets a new life" to "The Review",
    "The colors of a quiet morning" to "Field Notes",
    "The case for building smaller things" to "Workshop",
    "A long walk on the summer solstice" to "Dispatches",
    "A river returns to the city" to "The Coast",
    "The first light of winter" to "The Observatory",
).mapIndexed { index, (title, source) ->
    Story(
        id = UUID.nameUUIDFromBytes(title.toByteArray()).toString(),
        readerId = "tag:google.com,2005:reader/item/" + (index + 1).toString(16).padStart(16, '0'),
        feedKey = "source-$source", source = source, title = title, author = "Jordan Lee",
        receivedAt = "2026-12-${24 - index}T10:00:00Z", wordCount = 2900 - 199 * index,
        isRead = false, isStarred = index == 2, originalURL = "https://example.org/story/$index",
        html = if (index == 1) "<p>A short story.</p>" else buildString {
            append("<p>Before you reach for a telescope, give your eyes time to adjust. " +
                "Stand still for a moment and look past the brightest stars. A faint band of light begins to take shape.</p>")
            repeat(30) { n ->
                if (n % 4 == 0) append("<h2>${n / 4 + 1}. Finding your bearings</h2>")
                append("<p>Start with a familiar landmark on the horizon. It helps to have a fixed point " +
                    "against which you can see the slow turn of the sky. Notice the distance between two stars " +
                    "and try measuring it with your hand at arm’s length.</p>" +
                    "<p>Keep a notebook nearby. <strong>Draw what you see</strong> before checking the map. " +
                    "A few careful marks will tell you more about the evening than a perfect photograph.</p>")
            }
        },
    )
}

internal fun Story.recommendation() = RecommendationItem(
    id, readerId, feedKey, title, source, receivedAt, isRead, isStarred, author, originalURL,
    wordCount, mediaKind, durationSeconds, isPaywalled, contentVersion,
)

internal val webSave = Story(
    id = "fb532672-c4bd-47b4-8b15-6fc525af4c10", readerId = "saved-link", feedKey = SAVED,
    title = "A notebook for a long journey", source = "Read It Later", siteName = "Wayfarer Weekly",
    originalURL = "https://www.wayfarer.example/travel", receivedAt = "2025-05-02T09:15:00Z",
    isRead = false, isStarred = false, extractionState = "done", text = "A story saved directly from the web.",
)

internal open class FixtureApi : ReaderApi {
    @Volatile var offline = false
    @Volatile var articles = stories
    @Volatile var forYouItems = emptyList<RecommendationItem>()
    @Volatile var forYouError: Exception? = null
    var oldWorker = false
    val mutations = mutableListOf<Mutation>()
    val saves = mutableListOf<SaveLink>()
    val state = mutableMapOf<String, StateRow>()
    private var revision = 0L

    private fun network() { if (offline) throw IOException("Offline fixture") }

    override fun library(continuation: String?): LibraryPage {
        network()
        val feeds = articles.distinctBy { it.feedKey }.map {
            when {
                it.saved -> Feed(SAVED, "Read It Later", true, "saved")
                it.source == "The Observatory" -> Feed(it.feedKey, it.source, true, "rss", listOf("Science"))
                else -> Feed(it.feedKey, it.source, true, "email", listOf("Essays"))
            }
        }
        return LibraryPage("v1:9", null, feeds, articles.map { it.copy(html = null, text = null) })
    }

    override fun forYou(): RecommendationsPage {
        network()
        forYouError?.let { throw it }
        return RecommendationsPage(totalCount = forYouItems.size, items = forYouItems)
    }

    override fun changes(cursor: String): Changes {
        network()
        return Changes(cursor, false, emptyList())
    }

    val citation = stories.first().copy(id = UUID.randomUUID().toString(), title = "An older issue",
        receivedAt = "2025-04-03T00:00:00Z", isRead = true)
    val followed = FollowedStory("topic", "Space exploration", listOf("orbit"), "material_changes", "active")
    @Volatile var lastBudget: Int? = null

    override fun edition(budget: Int, refresh: Boolean): DailyEdition {
        network()
        lastBudget = budget
        return DailyEdition("2026-12-25", budget, totalNewArticles = 10, totalSources = 4, estimatedMinutes = 4,
            totalCount = 1, completedCount = 0, isCaughtUp = false,
            sections = EditionSections(stories.first().recommendation(), emptyList(), forLater = emptyList()))
    }

    override fun bestLinks(days: Int): BestLinks {
        network()
        val url = "https://example.org/observing"
        return BestLinks(days, listOf(BestLink(url, url, "example.org", "A sky chart", 2,
            FirstLinker(citation.source), false, listOf(LinkCitation(citation.id, citation.source, citation.title)))))
    }

    override fun followedStories(): FollowedStories {
        network()
        return FollowedStories(listOf(followed))
    }

    override fun bodies(ids: List<String>): BodyPage {
        network()
        val found = (articles + citation).filter { it.id in ids }
        return BodyPage(found, ids - found.map { it.id }.toSet())
    }

    override fun mutate(actions: List<Mutation>): Receipts {
        network()
        mutations.addAll(actions)
        return Receipts(actions.map { Receipt(it.id, "applied") })
    }

    override fun save(link: SaveLink): SavedResult {
        network()
        saves.add(link)
        return SavedResult("58ee0240-3ac3-41a2-a7c3-93dd9e71c26f", "saved-100", link.url, "pending")
    }

    override fun exchange(request: StateRequest): StatePage {
        network()
        if (oldWorker) throw ApiError(404)
        for (edit in request.edits) {
            if ((state[edit.key]?.revision ?: 0L) == edit.baseRevision) {
                state[edit.key] = StateRow(edit.key, edit.value, ++revision)
            }
        }
        return StatePage(
            state.values.filter { it.revision > request.cursor }, request.edits.mapNotNull { state[it.key] },
            emptyList(), revision, false,
        )
    }

    fun remote(key: String, value: JsonPrimitive) {
        state[key] = StateRow(key, value, ++revision)
    }
}
