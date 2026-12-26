package com.hans.pigeon.reader

import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.*
import org.junit.Test

class EditorialApiTests {
    private fun MockWebServer.reply(body: String) {
        enqueue(MockResponse().setBody(body))
    }

    private fun MockWebServer.expect(method: String, path: String, body: String? = null) {
        val request = takeRequest()
        assertEquals(method, request.method)
        assertEquals("/api/v1/$path", request.path)
        assertEquals("GoogleLogin auth=pigeon/fixture", request.getHeader("Authorization"))
        assertEquals("pigeon-android/1", request.getHeader("X-Pigeon-Client"))
        if (body != null) assertEquals(json.parseToJsonElement(body), json.parseToJsonElement(request.body.readUtf8()))
        else assertEquals(0L, request.bodySize)
    }

    @Test fun libraryFeedIconsUseTheNativeWireNameAndRemainOptional() {
        val fixture = checkNotNull(javaClass.getResourceAsStream("/library.response.json"))
            .bufferedReader().use { it.readText() }
        val feeds = json.decodeFromString<LibraryPage>(fixture).feeds
        assertEquals("https://example.com/icon.png", feeds.single { it.feedKey == "design-weekly" }.iconURL)
        assertNull(feeds.single { it.feedKey == "morning-brief" }.iconURL)
        assertNull(json.decodeFromString<Feed>("""{"feedKey":"a","title":"A","isActive":true}""").iconURL)
    }

    @Test fun finishingUsesTheReturnedDayAndBudgetWithoutMarkingAnythingRead() {
        val pick = """{"id":"lead","readerId":"reader/1","feedKey":"design","title":"Type","source":"Design",
            "receivedAt":"2026-12-24T12:00:00Z","isRead":false,"isStarred":true,"originalURL":null,
            "explanation":"Your topic.","estimatedMinutes":4,"discovery":{"coverage":[{"id":"other","source":"News","url":null}]}}"""
        val later = pick.replace("\"lead\"", "\"long\"")
        val edition = """{"date":"2026-12-25","budgetMinutes":5,"generatedAt":"2026-12-25T01:00:00Z",
            "totalNewArticles":5,"totalSources":3,"estimatedMinutes":4,"totalCount":1,"completedCount":0,
            "completedAt":null,"isCaughtUp":false,
            "sections":{"lead":$pick,"worthKnowing":[],"unexpected":null,"forLater":[$later]}}"""
        MockWebServer().use { server ->
            val api = WorkerApi("fixture", server.url("/"))
            server.reply(edition)
            val page = api.edition(5)
            server.expect("GET", "edition?budget=5")
            val lead = page.sections.core.single()
            assertEquals("lead", lead.id)
            assertEquals("other", lead.discovery?.coverage?.single()?.id)
            assertTrue(lead.toStory().isStarred)
            assertEquals("long", page.sections.forLater.single().id)
            server.reply(edition.replace("\"completedAt\":null", "\"completedAt\":\"2026-12-25T11:00:00Z\"")
                .replace("\"isCaughtUp\":false", "\"isCaughtUp\":true"))
            val finished = api.completeEdition(page.date, page.budgetMinutes)
            server.expect("POST", "edition/complete", """{"date":"2026-12-25","budget":5,"markItemsRead":false}""")
            assertTrue(finished.isCaughtUp)
            assertFalse(finished.sections.core.single().isRead)
            server.reply(edition)
            assertFalse(api.edition(5, refresh = true).isCaughtUp)
            server.expect("GET", "edition?budget=5&refresh=1")
        }
    }

    @Test fun bestLinksPreserveCitationIdentityAndSaveOnlyTheOriginalWebLink() {
        MockWebServer().use { server ->
            val api = WorkerApi("fixture", server.url("/"))
            val url = "https://example.org/essay"
            server.reply("""{"windowDays":30,"minSources":2,"links":[{
                "canonicalUrl":"$url","url":"$url","title":"An essay","domain":"example.org","recommendationCount":2,
                "firstLinkedBy":{"source":"News","itemId":"article"},"isSaved":false,
                "citations":[{"itemId":"article","source":"News","itemTitle":"Our roundup","contextSnippet":null}]}]}""")
            val link = api.bestLinks(30).links.single()
            server.expect("GET", "best-links?days=30&limit=30&minSources=2")
            assertEquals("News", link.firstLinkedBy.source)
            assertEquals("article", link.citations.single().itemId)
            assertNull(link.citations.single().contextSnippet)
            assertFalse(link.isSaved)
            server.reply("""{"id":"copy","readerId":"reader/10","url":"$url","state":"pending"}""")
            assertEquals("copy", api.save(SaveLink(checkNotNull(safeLink(link.url)), link.title)).id)
            server.expect("POST", "saved", """{"url":"$url","title":"An essay"}""")
        }
    }

    @Test fun followOmitsBlankKeywordsAndPatchesOnlyTheChosenField() {
        val story = """{"id":"s-1","title":"Moon landing","keywords":["Moon"],"cadence":"weekly_edition","status":"active"}"""
        MockWebServer().use { server ->
            val api = WorkerApi("fixture", server.url("/"))
            server.reply(story)
            val draft = checkNotNull(FollowStory.from("  Moon   landing ", " , ", "weekly_edition"))
            val created = api.followStory(draft)
            server.expect("POST", "stories", """{"title":"Moon landing","cadence":"weekly_edition"}""")
            assertNull(created.newUpdatesCount)
            server.reply("""{"stories":[${story.dropLast(1)},"newUpdatesCount":1,"totalMatchesCount":2,"weeklyDigestReady":true}]}""")
            val summary = api.followedStories().stories.single()
            server.expect("GET", "stories")
            assertEquals(1, summary.newUpdatesCount)
            assertEquals(true, summary.weeklyDigestReady)
            val event = """{"itemId":"original","title":"Launch","source":"Wire","receivedAt":"2026-12-24 12:00:00",
                "milestoneKind":"origin","keyExcerpt":null,"isMaterial":true,"isNew":true}"""
            val recap = event.replace("original", "repeat").replace("origin", "recap").replace("\"isMaterial\":true", "\"isMaterial\":false")
            server.reply("""{"story":$story,"sourcesCount":1,"recapCount":1,
                "openQuestions":[{"itemId":"original","source":"Wire","text":"What next?"}],"events":[$event,$recap]}""")
            val timeline = api.storyTimeline(summary.id)
            server.expect("GET", "stories/s-1/timeline")
            assertEquals(timeline.openQuestions.single().itemId, timeline.visibleEvents(false).single().itemId)
            assertEquals(listOf("original", "repeat"), timeline.visibleEvents(true).map { it.itemId })
            for ((update, body) in listOf(
                StoryUpdate(markViewed = true) to """{"markViewed":true}""",
                StoryUpdate(cadence = "release_only") to """{"cadence":"release_only"}""",
                StoryUpdate(status = "paused") to """{"status":"paused"}""",
            )) {
                server.reply(story)
                api.updateStory(summary.id, update)
                server.expect("PATCH", "stories/s-1", body)
            }
            server.reply("""{"deleted":"s-1"}""")
            api.deleteStory(summary.id)
            server.expect("DELETE", "stories/s-1")
            assertThrows(IllegalArgumentException::class.java) { api.deleteStory("../edition") }
        }
    }

    @Test fun storyDraftChecksTheWorkerLimitsBeforeSubmitting() {
        fun draft(title: String = "Science", terms: String = "") = FollowStory.from(title, terms, "material_changes")
        assertNull(draft("AI"))
        assertNull(draft("x".repeat(121)))
        assertNull(draft(terms = "science, x"))
        assertNull(draft(terms = "x".repeat(61)))
        assertNull(draft(terms = (1..11).joinToString { "topic $it" }))
        assertEquals(listOf("AI", "space"), draft(terms = " AI,  ,space, ")?.keywords)
        assertNotNull(draft("x".repeat(120), (1..10).joinToString { "topic $it" }))
    }
}
