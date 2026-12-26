package com.hans.pigeon.reader

import java.text.Normalizer
import java.time.LocalDate
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.time.format.DateTimeParseException
import kotlinx.serialization.Serializable

@Serializable
internal data class EditionCompletion(val date: String, val budget: Int, val markItemsRead: Boolean)

@Serializable
internal data class DailyEdition(
    val date: String,
    val budgetMinutes: Int,
    val completedAt: String? = null,
    val totalNewArticles: Int,
    val totalSources: Int,
    val estimatedMinutes: Int,
    val totalCount: Int,
    val completedCount: Int,
    val isCaughtUp: Boolean,
    val sections: EditionSections,
) {
    // This is a calendar key in UTC. Converting midnight to local time can change the day.
    fun dateline(): String = try {
        LocalDate.parse(date).format(DateTimeFormatter.ofLocalizedDate(FormatStyle.FULL))
    } catch (_: DateTimeParseException) {
        date
    }
}

@Serializable
internal data class EditionSections(
    val lead: RecommendationItem? = null,
    val worthKnowing: List<RecommendationItem>,
    val unexpected: RecommendationItem? = null,
    val forLater: List<RecommendationItem>,
) {
    val core get() = listOfNotNull(lead) + worthKnowing + listOfNotNull(unexpected)
}

@Serializable internal data class EditorialDiscovery(val coverage: List<Coverage>? = null)
@Serializable internal data class Coverage(val id: String, val source: String)

@Serializable internal data class BestLinks(val windowDays: Int, val links: List<BestLink>)
@Serializable internal data class FirstLinker(val source: String)
@Serializable internal data class LinkCitation(
    val itemId: String, val source: String, val itemTitle: String, val contextSnippet: String? = null,
)
@Serializable
internal data class BestLink(
    val canonicalUrl: String,
    val url: String,
    val domain: String,
    val title: String,
    val recommendationCount: Int,
    val firstLinkedBy: FirstLinker,
    val isSaved: Boolean,
    val citations: List<LinkCitation>,
)

internal val storyCadences = mapOf(
    "material_changes" to "Material changes",
    "weekly_edition" to "Weekly edition",
    "release_only" to "Releases only",
    "until_resolved" to "Until resolved",
)

@Serializable
internal data class FollowStory(val title: String, val keywords: List<String>? = null, val cadence: String) {
    companion object {
        fun from(title: String, terms: String, cadence: String): FollowStory? {
            fun clean(value: String) = Normalizer.normalize(value, Normalizer.Form.NFKC)
                .trim().replace(Regex("\\s+"), " ")
            val name = clean(title)
            val keywords = terms.split(',').map(::clean).filter(String::isNotEmpty)
            if (name.length !in 3..120 || cadence !in storyCadences ||
                keywords.size > 10 || keywords.any { it.length !in 2..60 }) return null
            return FollowStory(name, keywords.ifEmpty { null }, cadence)
        }
    }
}

@Serializable
internal data class StoryUpdate(
    val status: String? = null, val cadence: String? = null, val markViewed: Boolean? = null,
)

@Serializable internal data class FollowedStories(val stories: List<FollowedStory>)
@Serializable
internal data class FollowedStory(
    val id: String,
    val title: String,
    val keywords: List<String>,
    val cadence: String,
    val status: String,
    // Summary counts are only present on reads, never on the mutation responses.
    val totalMatchesCount: Int? = null,
    val newUpdatesCount: Int? = null,
    val weeklyDigestReady: Boolean? = null,
)

@Serializable
internal data class StoryTimeline(
    val story: FollowedStory,
    val sourcesCount: Int,
    val recapCount: Int,
    val openQuestions: List<StoryQuestion>,
    val events: List<StoryEvent>,
) {
    fun visibleEvents(showRecaps: Boolean) = if (showRecaps) events else events.filter { it.isMaterial }
}

@Serializable internal data class StoryQuestion(val text: String, val itemId: String, val source: String)
@Serializable
internal data class StoryEvent(
    val itemId: String,
    val title: String,
    val source: String,
    val receivedAt: String,
    val milestoneKind: String,
    val keyExcerpt: String? = null,
    val isMaterial: Boolean,
    val isNew: Boolean,
)
