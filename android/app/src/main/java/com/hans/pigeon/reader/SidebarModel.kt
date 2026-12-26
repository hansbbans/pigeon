package com.hans.pigeon.reader

import java.time.Instant

internal data class SidebarFolder(val name: String, val feeds: List<Feed>, val unread: Int)

internal data class SidebarData(
    val forYou: Int,
    val unread: Int,
    val starred: Int,
    val saved: Int,
    val today: Int,
    val lastSevenDays: Int,
    val unreadByFeed: Map<String, Int>,
    val folders: List<SidebarFolder>,
    val unfiled: List<Feed>,
)

internal fun sidebarData(library: Library, todayStart: Instant): SidebarData {
    val unreadByFeed = mutableMapOf<String, Int>()
    val week = lastSevenDays(todayStart)
    var unread = 0
    var today = 0
    var lastSevenDays = 0
    var starred = 0
    var saved = 0
    for (entry in library.entries) {
        val story = entry.story
        if (story.isStarred) starred++
        if (SavedTab.SAVED.matches(entry)) saved++
        if (story.saved || story.isRead) continue
        unread++
        unreadByFeed[story.feedKey] = unreadByFeed.getOrDefault(story.feedKey, 0) + 1
        val received = parseTimestamp(story.receivedAt) ?: continue
        if (received >= todayStart) today++
        if (received >= week.start && received < week.end) lastSevenDays++
    }

    // Group the sorted feeds once. A feed may belong to several folders, but
    // contributes to the global unread count only once.
    val feeds = library.sortedFeeds()
    val unfiled = feeds.filter { feed -> feed.folders.all { it.isBlank() } }
    val folders = feeds.groupByFolder().map { (name, members) ->
        SidebarFolder(name, members, members.sumOf { unreadByFeed[it.feedKey] ?: 0 })
    }
    return SidebarData(
        library.rankedEntries().count { !it.story.isRead }, unread, starred, saved, today, lastSevenDays,
        unreadByFeed, folders, unfiled,
    )
}
