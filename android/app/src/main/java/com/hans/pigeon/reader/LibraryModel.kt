package com.hans.pigeon.reader

import java.time.Instant
import java.time.LocalDateTime
import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.time.format.DateTimeParseException
import java.time.format.ResolverStyle
import java.util.Locale

private val legacyUtc = DateTimeFormatter.ofPattern("uuuu-MM-dd HH:mm:ss", Locale.ROOT)
    .withResolverStyle(ResolverStyle.STRICT)

internal fun parseTimestamp(raw: String): Instant? = try {
    Instant.parse(raw)
} catch (_: DateTimeParseException) {
    try {
        OffsetDateTime.parse(raw).toInstant()
    } catch (_: DateTimeParseException) {
        try {
            LocalDateTime.parse(raw, legacyUtc).toInstant(ZoneOffset.UTC)
        } catch (_: DateTimeParseException) {
            null
        }
    }
}

internal fun localTodayStart(now: Instant = Instant.now(), zone: ZoneId = ZoneId.systemDefault()): Instant =
    now.atZone(zone).toLocalDate().atStartOfDay(zone).toInstant()

internal fun Story.isFromToday(todayStart: Instant): Boolean =
    !saved && parseTimestamp(receivedAt)?.let { !it.isBefore(todayStart) } == true

internal data class FolderSummary(
    val name: String,
    val feedKeys: Set<String>,
    val unreadCount: Int,
    val totalCount: Int,
    val latestHeadline: String?,
    val feedTitles: List<String>,
)

private val alphabetical = compareBy<String> { it.lowercase(Locale.ROOT) }.thenBy { it }

internal fun Library.activeFeeds(folder: String? = null): List<Feed> = feeds.filter { feed ->
    feed.isActive && !feed.isSavedFeed && (folder == null || feed.folders.any { it.trim() == folder })
}

internal fun buildFolders(library: Library): List<FolderSummary> {
    val groups = mutableMapOf<String, MutableList<Feed>>()
    for (feed in library.activeFeeds()) {
        for (name in feed.folders.map { it.trim() }.filter { it.isNotEmpty() }.distinct()) {
            groups.getOrPut(name) { mutableListOf() }.add(feed)
        }
    }
    if (groups.isEmpty()) return emptyList()
    val byFeed = library.entries.asSequence().map { it.story }.filterNot { it.saved }.groupBy { it.feedKey }
    return groups.keys.sortedWith(alphabetical).map { name ->
        val feeds = groups.getValue(name)
        val keys = feeds.mapTo(mutableSetOf()) { it.feedKey }
        val stories = keys.flatMap { byFeed[it].orEmpty() }
        val latest = stories.asSequence().filter { it.title.isNotBlank() }
            .map { it to parseTimestamp(it.receivedAt) }
            .minWithOrNull(compareByDescending<Pair<Story, Instant?>> { it.second }
                .thenByDescending { it.first.receivedAt }.thenBy { it.first.id })
        FolderSummary(name, keys, stories.count { !it.isRead }, stories.size, latest?.first?.title,
            feeds.map { it.title }.sortedWith(alphabetical).take(3))
    }
}

internal enum class ReadFilter(val label: String) { UNREAD("Unread"), ALL("All") }

internal enum class SavedTab(val label: String) {
    SAVED("Saved"), ARCHIVE("Archive");

    fun matches(entry: Entry) = when (this) {
        SAVED -> entry.saving || (entry.story.saved && !entry.story.isRead)
        ARCHIVE -> entry.story.saved && entry.story.isRead
    }
}

internal sealed interface Destination {
    data object ForYou : Destination
    data object Today : Destination
    data object ReadItLater : Destination
    data object Unread : Destination
    data object Starred : Destination
    data object All : Destination
    data class Folder(val name: String) : Destination
    data class Feed(val feedKey: String) : Destination
    data class Search(val query: String) : Destination
}

internal fun Destination.title(library: Library): String = when (this) {
    Destination.ForYou -> "For You"
    Destination.Today -> "Today"
    Destination.ReadItLater -> "Read It Later"
    Destination.Unread -> "Unread"
    Destination.Starred -> "Starred"
    Destination.All -> "All Stories"
    is Destination.Folder -> name
    is Destination.Feed -> library.feeds.firstOrNull { it.feedKey == feedKey }?.title ?: feedKey
    is Destination.Search -> "Search"
}

internal fun Destination.supportsReadFilter() = this == Destination.Today || this == Destination.ForYou ||
    this is Destination.Feed || this is Destination.Folder

/** The ranking carries only IDs. Always use the current read/star overlay from the library. */
internal fun Library.rankedEntries(): List<Entry> {
    if (forYou.isEmpty()) return emptyList()
    val byId = entries.associateBy { it.story.id }
    return forYou.mapNotNull { byId[it.storyId]?.takeUnless { entry -> entry.story.saved } }
}

internal fun entriesFor(
    library: Library,
    destination: Destination,
    readFilter: ReadFilter,
    savedTab: SavedTab,
    todayStart: Instant,
): List<Entry> {
    fun included(story: Story) = readFilter == ReadFilter.ALL || !story.isRead
    val entries = library.entries
    return when (destination) {
        Destination.ForYou -> library.rankedEntries().filter { included(it.story) }
        Destination.Today -> entries.filter { included(it.story) && it.story.isFromToday(todayStart) }
        Destination.ReadItLater -> entries.filter(savedTab::matches)
        Destination.Unread -> entries.filter { !it.story.saved && !it.story.isRead }
        Destination.Starred -> entries.filter { it.story.isStarred }
        Destination.All -> entries.filterNot { it.story.saved }
        is Destination.Folder -> {
            val keys = library.activeFeeds(destination.name).mapTo(mutableSetOf()) { it.feedKey }
            entries.filter { !it.story.saved && it.story.feedKey in keys && included(it.story) }
        }
        is Destination.Feed -> entries.filter {
            !it.story.saved && it.story.feedKey == destination.feedKey && included(it.story)
        }
        is Destination.Search -> {
            val query = destination.query.trim()
            entries.filter { (story) ->
                story.title.contains(query, true) || story.source.contains(query, true) ||
                    story.siteName?.contains(query, true) == true || story.author?.contains(query, true) == true ||
                    story.displaySource().contains(query, true)
            }
        }
    }
}
