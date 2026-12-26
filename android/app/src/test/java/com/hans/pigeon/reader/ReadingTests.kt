package com.hans.pigeon.reader

import java.time.Instant
import java.time.ZoneId
import kotlinx.serialization.json.JsonPrimitive
import org.junit.Assert.*
import org.junit.Test

class ReadingTests {
    private val story = Story("ee7764b7-4eda-4daf-9fb0-31a202f3c91c",
        "tag:google.com,2005:reader/item/000000000000000a", "feed", "Title", "Journal",
        "2026-11-16T12:35:04Z", false, false)

    private fun Library.ids(
        destination: Destination, filter: ReadFilter = ReadFilter.UNREAD, tab: SavedTab = SavedTab.SAVED,
        today: Instant = Instant.EPOCH,
    ) = entriesFor(this, destination, filter, tab, today).map { it.story.id }

    @Test fun citationFillsTheBodyWhenSyncAddsMetadataWhileOpening() {
        val synced = story.copy(title = "Updated", isRead = true, isStarred = true)
        val fetched = story.copy(html = "<p>Citation</p>", contentVersion = "7")
        assertEquals(synced.copy(html = fetched.html, contentVersion = "7"), fetched.citationUpdate(synced))
    }

    @Test fun citationFillsPlainTextForTheSameVersion() {
        val synced = story.copy(contentVersion = "8", isRead = true)
        val fetched = story.copy(text = "From the archive", contentVersion = "8")
        assertEquals(synced.copy(text = fetched.text), fetched.citationUpdate(synced))
    }

    @Test fun citationFillsAnUnversionedFeedEvenWhenTheServerOmitsAVersion() {
        val fetched = story.copy(text = "An older article")
        assertEquals(fetched, fetched.citationUpdate(story))
    }

    @Test fun citationLeavesNewerContentAndAlreadyDownloadedCopiesAlone() {
        val fetched = story.copy(text = "From the archive", contentVersion = "8")
        assertEquals(fetched, fetched.citationUpdate(null))
        assertNull(fetched.citationUpdate(story.copy(contentVersion = "10")))
        assertNull(fetched.citationUpdate(story.copy(html = "<p>Cached</p>")))
        assertNull(fetched.copy(contentVersion = null).citationUpdate(story.copy(contentVersion = "1")))
    }

    @Test fun todayStartsAtLocalMidnightEvenAcrossDaylightSavingAndIncludesClockSkew() {
        val zone = ZoneId.of("America/New_York")
        val start = localTodayStart(Instant.parse("2026-03-08T23:00:00Z"), zone)
        assertEquals(Instant.parse("2026-03-08T05:00:00Z"), start)
        assertEquals(Instant.parse("2026-03-09T04:00:00Z"),
            localTodayStart(Instant.parse("2026-03-09T13:00:00Z"), zone))
        assertEquals(start, parseTimestamp("2026-03-08 05:00:00"))
        assertEquals(start, parseTimestamp("2026-03-08T00:00-05:00"))
        assertNull(parseTimestamp("bad clock"))
        assertNull(parseTimestamp("2026-02-31 01:00:00"))
        val atMidnight = story.copy(id = "midnight", receivedAt = start.toString())
        val library = Library(entries = listOf(
            atMidnight.copy(id = "ahead", receivedAt = "2026-03-09T04:00:01Z"),
            atMidnight.copy(id = "saved", feedKey = SAVED),
            atMidnight.copy(id = "legacy", receivedAt = "2026-03-08 05:00:00", isRead = true),
            atMidnight,
            atMidnight.copy(id = "old", receivedAt = start.minusMillis(1).toString()),
            atMidnight.copy(id = "broken", receivedAt = "unknown"),
        ).map { Entry(it, false) })
        assertEquals(listOf("ahead", "midnight"), library.ids(Destination.Today, today = start))
        assertEquals(listOf("ahead", "legacy", "midnight"), library.ids(Destination.Today, ReadFilter.ALL, today = start))
    }

    @Test fun portraitBooxSupportsTwoPanesAndSmallWindowsKeepTheWholeWidth() {
        val boox = 1264f * 160 / 300
        val sidebar = checkNotNull(sidebarWidth(boox, 1f))
        assertTrue(sidebar in 250f..270f)
        assertTrue(boox - sidebar > 400f)
        assertEquals(320f, sidebarWidth(1280f, 1f))
        assertNull(sidebarWidth(boox, 1.5f))
        assertNull(sidebarWidth(360f, 1f))
    }

    @Test fun lastSevenDaysCoversSevenCalendarDaysAcrossBothClockChanges() {
        val zone = ZoneId.of("America/New_York")
        for ((today, start, end) in listOf(
            Triple("2026-03-10T04:00:00Z", "2026-03-04T05:00:00Z", "2026-03-11T04:00:00Z"),
            Triple("2026-11-03T05:00:00Z", "2026-10-28T04:00:00Z", "2026-11-04T05:00:00Z"),
        )) {
            val window = lastSevenDays(Instant.parse(today), zone)
            fun inWindow(at: Instant) = window.includes(story.copy(receivedAt = at.toString()))
            assertFalse(inWindow(Instant.parse(start).minusMillis(1)))
            assertTrue(inWindow(Instant.parse(start)))
            assertTrue(inWindow(Instant.parse(end).minusMillis(1)))
            assertFalse(inWindow(Instant.parse(end)))
        }
    }

    @Test fun lastSevenDaysUsesLocalReadStateAndExcludesSavesAndInvalidDates() {
        val today = localTodayStart()
        val recent = story.copy(receivedAt = today.toString())
        val library = Library(entries = listOf(
            recent.copy(id = "first"),
            recent.copy(id = "saved", feedKey = SAVED),
            recent.copy(id = "read", isRead = true),
            recent.copy(id = "bad", receivedAt = "unavailable"),
            recent.copy(id = "old", receivedAt = today.minusSeconds(8 * 86400L).toString()),
        ).map { Entry(it, true) })
        assertTrue(Destination.LastSevenDays.supportsReadFilter())
        assertEquals(listOf("first"), library.ids(Destination.LastSevenDays, today = today))
        assertEquals(listOf("first", "read"), library.ids(Destination.LastSevenDays, ReadFilter.ALL, today = today))
    }

    @Test fun foldersUseOnlyActiveFeedsAndShowEachPublicationOncePerFolder() {
        val library = Library(
            feeds = listOf(
                Feed("one", "Journal", true, folders = listOf("Science", " arts ", "arts", "")),
                Feed("two", "Notes", true, folders = listOf("Science")),
                Feed("off", "Inactive", false, folders = listOf("Science", "Hidden")),
                Feed(SAVED, "Read It Later", true, folders = listOf("Science", "Hidden")),
                Feed("alias", "Saves", true, sourceType = "saved", folders = listOf("Hidden")),
            ) + listOf("Zoo", "Almanac", "Digest", "Bulletin").map { Feed(it, it, true, folders = listOf("Arts")) },
            entries = listOf(
                story.copy(id = "b", feedKey = "one", receivedAt = "2026-11-16T09:00:00-05:00", title = "Later id"),
                story.copy(id = "a", feedKey = "one", receivedAt = "2026-11-16T09:00:00-05:00", title = "Latest"),
                story.copy(id = "old", feedKey = "two", isRead = true),
                story.copy(id = "blank", feedKey = "two", receivedAt = "2026-12-01 00:00:00", title = "  "),
                story.copy(id = "inactive", feedKey = "off"),
                story.copy(id = "save", feedKey = SAVED),
            ).map { Entry(it, true) },
        )
        val folders = library.sortedFeeds().groupByFolder()
        assertEquals(listOf("Arts", "arts", "Science"), folders.keys.toList())
        assertEquals(listOf("Almanac", "Bulletin", "Digest", "Zoo"), folders.getValue("Arts").map { it.title })
        assertEquals(listOf("one"), folders.getValue("arts").map { it.feedKey })
        assertEquals(listOf("one", "two"), folders.getValue("Science").map { it.feedKey })
        assertEquals(listOf("b", "a", "blank"), library.ids(Destination.Folder("Science")))
        assertEquals(listOf("b", "a", "old", "blank"), library.ids(Destination.Folder("Science"), ReadFilter.ALL))
        assertEquals(listOf("blank"), library.ids(Destination.Feed("two")))
        assertEquals(listOf("old", "blank"), library.ids(Destination.Feed("two"), ReadFilter.ALL))
        assertEquals("Notes", Destination.Feed("two").title(library))
    }

    @Test fun forYouUsesTheLatestLocalStatusAndOnlyRanksPresentFeedStories() {
        val library = Library(
            entries = listOf(story.copy(id = "one"), story.copy(id = "two", isRead = true),
                story.copy(id = "three"), story.copy(id = "saved", feedKey = SAVED)).map { Entry(it, false) },
            forYou = listOf("three", "missing", "two", "saved", "one").map { ForYouPick(it) },
        )
        assertEquals(listOf("three", "one"), library.ids(Destination.ForYou))
        assertEquals(listOf("three", "two", "one"), library.ids(Destination.ForYou, ReadFilter.ALL))
    }

    @Test fun savedArticlesShowTheirPublisherAndStaySeparateFromFeedViews() {
        val saved = story.copy(id = "web", feedKey = SAVED, source = "Read It Later", siteName = "  Field Notes  ",
            originalURL = "https://www.photos.example.org/story", isStarred = true)
        assertEquals("Field Notes", saved.displaySource())
        assertEquals("photos.example.org", saved.copy(siteName = "  ").displaySource())
        assertEquals("Read It Later", saved.copy(siteName = null, originalURL = "not a link").displaySource())
        assertEquals("Journal", story.copy(siteName = "Other").displaySource())
        val library = Library(
            entries = listOf(Entry(saved, true), Entry(saved.copy(id = "archived", isRead = true), true),
                Entry(story.copy(id = "queued"), false, saving = true)),
            feeds = listOf(Feed(SAVED, "Read It Later", true, folders = listOf("Journal"))),
            forYou = listOf(ForYouPick(saved.id)),
        )
        assertEquals(listOf("web", "queued"), library.ids(Destination.ReadItLater))
        assertEquals(listOf("archived"), library.ids(Destination.ReadItLater, tab = SavedTab.ARCHIVE))
        assertEquals(listOf("web", "archived"), library.ids(Destination.Starred))
        for (destination in listOf(Destination.Today, Destination.Unread, Destination.All)) {
            assertEquals(listOf("queued"), library.ids(destination, ReadFilter.ALL))
        }
        for (destination in listOf(Destination.ForYou, Destination.Folder("Journal"), Destination.Feed(SAVED))) {
            assertTrue(library.ids(destination, ReadFilter.ALL).isEmpty())
        }
    }

    @Test fun searchSpansFeedAndSavedTitlesSourcesAuthorsSitesAndHosts() {
        val library = Library(entries = listOf(
            Entry(story.copy(id = "feed", title = "The Moon", siteName = "Orbit"), false),
            Entry(story.copy(id = "save", feedKey = SAVED, title = "Moonrise", siteName = "Sky Atlas",
                source = "Read It Later", author = "Jean", isRead = true), true),
            Entry(story.copy(id = "link", feedKey = SAVED, originalURL = "https://www.tides.example/"), false),
        ))
        fun find(query: String) = library.ids(Destination.Search(query))
        assertEquals(listOf("feed", "save"), find(" MOON "))
        assertEquals(listOf("feed"), find("orbit"))
        assertEquals(listOf("save"), find("atlas"))
        assertEquals(listOf("save"), find("later"))
        assertEquals(listOf("save"), find("jean"))
        assertEquals(listOf("link"), find("TIDES.EXAMPLE"))
        assertTrue(find("no such headline").isEmpty())
    }

    @Test fun paginationCoversEveryLineOnceAcrossChangesInMeasure() {
        val tops = listOf(0, 20, 52, 84, 90, 136, 160, 198)
        for (height in listOf(0, 20, 53, 90, 100, 200)) {
            val pages = paginate(tops.lastIndex, height, tops::get)
            assertEquals((0 until tops.lastIndex).toList(), pages.flatMap { it.firstLine until it.endLine })
            for ((i, page) in pages.withIndex()) {
                assertTrue(page.endLine == page.firstLine + 1 || tops[page.endLine] - tops[page.firstLine] <= height)
                if (pages.size > 1) assertEquals(i, pageIndex(pageDepth(i, pages.size)!!, pages.size))
            }
        }
        assertNull(pageDepth(0, 1))
        assertEquals(6, pageIndex(.62f, 11))
        assertEquals(0, pageIndex(Float.NaN, 100))
        assertEquals(1f, pageDepth(7, 8))
        assertEquals(0f, pageDepth(0, 8))
    }

    @Test fun parsesRealTextAndSafeLinksWithoutActiveOrHiddenContent() {
        val html = """<style>secret</style><h1>News &amp; notes</h1>
            <script>alert(1)</script><p style="display: none">Hidden</p>
            <p>Hello <b>world</b>, a <a href="../a">story</a> about
            <a href="javascript:alert(1)">security</a>.</p>
            <iframe src="https://tracker.test"></iframe><img src="https://tracker.test/p">
            <ul><li>One</li><li>Two</li></ul><pre>  pre
formatted</pre>"""
        val article = story.copy(html = html, originalURL = "https://example.org/p/1").articleText()
        assertTrue(article.text.startsWith("News & notes\n\nHello world, a story about security."))
        assertFalse(article.text.contains(Regex("tracker|Hidden|alert|secret")))
        assertTrue(article.text.contains("• One\n• Two"))
        assertTrue(article.text.contains("  pre\nformatted"))
        assertEquals("https://example.org/a", article.styles.single { it.style == Style.LINK }.url)
        assertTrue(article.styles.all { it.end <= article.text.length })
        for (href in listOf("file:///private/key", "data:abc", "intent:open", "https://user:pass@example.org")) {
            assertNull(safeLink(href))
        }
    }

    @Test fun anEmailOnlySaveIncludesItsBodyAndAnOrdinaryUrlDoesNotReplaceFullText() {
        val email = story.copy(text = "<hello>\nbody").saveLink()!!
        assertEquals("https://pigeon.hanscho.com/?article=10", email.url)
        assertEquals("<p>&lt;hello&gt;<br>body</p>", email.content?.html)
        val url = story.copy(originalURL = "https://example.org/story", html = "A teaser").saveLink()!!
        assertNull(url.content)
        assertNull(story.saveLink())
        assertNull(story.copy(html = "a".repeat(900_001)).saveLink())
    }

    @Test fun onlyActualReadingMovementCanArchiveAReadableSavedStory() {
        val settings = ReadingSettings()
        val saved = story.copy(feedKey = SAVED, extractionState = "done")
        assertTrue(settings.markOnOpen(story))
        assertFalse(settings.markOnOpen(saved))
        assertFalse(settings.markAfterMove(saved, .96f))
        assertTrue(settings.markAfterMove(saved, 1f))
        assertFalse(settings.markAfterMove(saved.copy(mediaKind = "video"), 1f))
        assertFalse(settings.markAfterMove(saved.copy(extractionState = "pending"), 1f))
        assertFalse(settings.copy(markRead = "manual").markAfterMove(saved, 1f))
        assertFalse(settings.copy(markRead = "progress").markAfterMove(story, .59f))
        assertTrue(settings.copy(markRead = "progress").markAfterMove(story, .6f))
    }

    @Test fun installingWithNoRemoteSettingsPreservesLocalDefaults() {
        assertEquals(ReadingSettings(), ReadingSettings.from(emptyMap()))
        assertEquals("opened", ReadingSettings.from(mapOf("markRead" to JsonPrimitive("unknown"))).markRead)
    }

    @Test fun unknownFontsAndUnsupportedBoundsNeverCorruptDevicePreferences() {
        val settings = ReadingSettings.from(mapOf("font" to JsonPrimitive("bookerly"), "fontSize" to JsonPrimitive(50),
            "lineHeight" to JsonPrimitive(1.7f), "showReadingTime" to JsonPrimitive(false)))
        assertEquals("geist", settings.font)
        assertEquals(28f, settings.fontSize)
        assertEquals(1.7f, settings.lineHeight)
        assertFalse(settings.showReadingTime)
    }
}
