package com.hans.pigeon.reader

import kotlinx.serialization.json.JsonPrimitive
import org.junit.Assert.*
import org.junit.Test

class ReadingTests {
    private val story = Story("ee7764b7-4eda-4daf-9fb0-31a202f3c91c",
        "tag:google.com,2005:reader/item/000000000000000a", "feed", "Title", "Journal",
        "2026-11-16T12:35:04Z", false, false)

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
