package com.hans.pigeon.reader

import java.time.Instant
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class SidebarTests {
    private val start = localTodayStart(Instant.parse("2026-12-25T12:00:00Z"))
    private val story = Story("one", "reader:1", "journal", "Dispatch", "The Journal", start.toString(),
        isRead = false, isStarred = false)

    @Test fun badgesMatchEachDestinationWithQueuedSavesAndClockSkew() {
        val week = lastSevenDays(start)
        val entries = listOf(
            Entry(story, false, saving = true),
            Entry(story.copy(id = "first", receivedAt = week.start.toString()), true),
            Entry(story.copy(id = "old", receivedAt = week.start.minusMillis(1).toString()), false),
            Entry(story.copy(id = "future", receivedAt = week.end.toString()), false),
            Entry(story.copy(id = "bad", receivedAt = "invalid"), false),
            Entry(story.copy(id = "read", isRead = true, isStarred = true), false),
            Entry(story.copy(id = "saved", feedKey = SAVED, isStarred = true), false),
            Entry(story.copy(id = "archived", feedKey = SAVED, isRead = true), false),
        )
        val library = Library(entries = entries,
            forYou = listOf("one", "read", "missing", "saved").map { ForYouPick(it) })
        val badges = sidebarData(library, start)
        fun count(target: Destination) = entriesFor(library, target, ReadFilter.UNREAD, SavedTab.SAVED, start).size
        assertEquals(count(Destination.ForYou), badges.forYou)
        assertEquals(count(Destination.Unread), badges.unread)
        assertEquals(count(Destination.Starred), badges.starred)
        assertEquals(count(Destination.ReadItLater), badges.saved)
        assertEquals(count(Destination.Today), badges.today)
        assertEquals(count(Destination.LastSevenDays), badges.lastSevenDays)
        assertEquals(mapOf("journal" to 5), badges.unreadByFeed)
    }

    @Test fun folderCountsUseActiveMembershipAndLeaveUnfiledFeedsReachable() {
        val journal = Feed("journal", "The Journal", true, folders = listOf(" Science ", "Science", "arts"))
        val feeds = listOf(
            journal, journal,
            Feed("almanac", "Almanac", true, folders = listOf("Science")),
            Feed("loose", "A letter", true, folders = listOf("", " ")),
            Feed("daily", "Daily", true),
            Feed("inactive", "Inactive", false, folders = listOf("Hidden")),
            Feed(SAVED, "Saved", true, folders = listOf("Science")),
            Feed("other", "Saved alias", true, sourceType = "saved"),
        )
        val library = Library(feeds = feeds, entries = listOf(
            Entry(story, true), Entry(story.copy(id = "other"), false),
            Entry(story.copy(id = "loose", feedKey = "loose"), false),
            Entry(story.copy(id = "read", feedKey = "almanac", isRead = true), true),
        ))
        val data = sidebarData(library, start)
        assertEquals(listOf("arts", "Science"), data.folders.map { it.name })
        assertEquals(listOf("almanac", "journal"), data.folders.last().feeds.map { it.feedKey })
        assertEquals(listOf(2, 2), data.folders.map { it.unread })
        assertEquals(listOf("loose", "daily"), data.unfiled.map { it.feedKey })
        assertEquals(3, data.unread)
    }

    @Test fun faviconRequestsOnlyUseTheWorkerServiceAndItsImageRedirect() {
        val base = "https://www.google.com/s2/favicons"
        val icon = "$base?domain=example.org&sz=32"
        assertEquals(icon, sidebarIconURL("$icon&tracking=foo").toString())
        val redirect = "https://t2.gstatic.com/faviconV2?size=32"
        assertEquals(redirect, sidebarIconRedirect(redirect).toString())
        for (unsafe in listOf(null, "file:///icon", "data:image/png;base64,abc",
            "https://localhost/icon", "https://www.google.com.evil.example/s2/favicons?domain=example.org",
            "$base?domain=user%40example.org", "$base?domain=127.0.0.1", "$base?domain=example.org%2Ftest",
            icon.replace("https:", "http:"), icon.replace("www.", "name:secret@www."),
            icon.replace(".com/", ".com:8443/"))) {
            assertNull(sidebarIconURL(unsafe))
        }
        assertNull(sidebarIconRedirect("https://t2.gstatic.com/unrelated"))
        assertNull(sidebarIconRedirect("https://t2.gstatic.com.evil.example/faviconV2"))
        assertNull(sidebarIconRedirect("http://t2.gstatic.com/faviconV2"))
    }
}
