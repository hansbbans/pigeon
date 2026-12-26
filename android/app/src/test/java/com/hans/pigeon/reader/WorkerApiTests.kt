package com.hans.pigeon.reader

import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.decodeFromJsonElement
import kotlinx.serialization.json.encodeToJsonElement
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.*
import org.junit.Test

class WorkerApiTests {
    private fun fixture(name: String) =
        checkNotNull(javaClass.getResourceAsStream("/$name")).bufferedReader().use { it.readText() }

    @Test fun readsTheWorkerAndIosContractFixturesAndWritesMatchingRequests() {
        fun request(name: String) = json.parseToJsonElement(fixture("$name.request.json")).jsonObject

        MockWebServer().use { server ->
            val base = server.url("/")
            server.enqueue(MockResponse().setBody(fixture("client-login.response.txt")))
            val session = WorkerApi(origin = base).login("local fixture")
            server.takeRequest()
            val api = WorkerApi(session, base)
            fun respond(name: String) {
                server.enqueue(MockResponse().setBody(fixture("$name.response.json")))
            }
            respond("library")
            val library = api.library(null)
            assertEquals("/api/v1/library", server.takeRequest().path)
            assertTrue(library.feeds.isNotEmpty() && library.articles.isNotEmpty())
            val design = library.feeds.single { it.feedKey == "design-weekly" }
            assertEquals(listOf("Design"), design.folders)
            assertEquals("rss", design.sourceType)
            assertFalse(design.isSavedFeed)
            respond("sync-saved")
            val savedChanges = api.changes(library.snapshotCursor).changes
            assertEquals(library.snapshotCursor, server.takeRequest().requestUrl?.queryParameter("cursor"))
            val feed = json.decodeFromJsonElement<Feed>(savedChanges.single { it.entityType == "feed" }.payload!!)
            assertTrue(feed.isSavedFeed)
            assertEquals("saved", feed.sourceType)
            val article = json.decodeFromJsonElement<Story>(savedChanges.single {
                it.entityType == "article" && it.operation == "upsert"
            }.payload!!)
            assertEquals("Example Essays", article.siteName)
            assertEquals("2026-10-28T08:30:00.000Z", article.publishedAt)
            assertEquals("Example Essays", article.displaySource())
            respond("library-articles")
            val ids = json.decodeFromJsonElement<List<String>>(request("library-articles").getValue("ids"))
            val bodies = api.bodies(ids)
            assertEquals(request("library-articles"), json.parseToJsonElement(server.takeRequest().body.readUtf8()))
            assertTrue(bodies.articles.any { it.readable })
            assertEquals(ids.toSet(), (bodies.articles.map { it.id } + bodies.missing).toSet())

            for (name in listOf("sync", "sync-after-mutations")) {
                respond(name)
                val changes = api.changes(library.snapshotCursor).changes
                server.takeRequest()
                assertTrue(changes.isNotEmpty())
                for (change in changes) {
                    if (change.operation == "delete") continue
                    val payload = checkNotNull(change.payload)
                    when (change.entityType) {
                        "feed" -> assertEquals(change.entityId, json.decodeFromJsonElement<Feed>(payload).feedKey)
                        "article" -> assertEquals(change.entityId, json.decodeFromJsonElement<Story>(payload).id)
                        "status" -> assertEquals(change.entityId, json.decodeFromJsonElement<Status>(payload).itemId)
                    }
                }
            }
            val kinds = setOf("set_read", "set_starred", "remove_saved")
            for (name in listOf("mutations", "saved-remove")) {
                val supported = request(name).getValue("mutations").jsonArray
                    .filter { it.jsonObject.getValue("kind").jsonPrimitive.content in kinds }
                assertTrue(supported.isNotEmpty())
                for (action in supported) assertEquals(action, json.encodeToJsonElement(json.decodeFromJsonElement<Mutation>(action)))
            }
            val receipts = json.decodeFromString<Receipts>(fixture("mutations.response.json"))
            val replay = json.decodeFromString<Receipts>(fixture("mutations-replay.response.json"))
            assertEquals(receipts.results.map { it.mutationId }, replay.results.map { it.mutationId })
            assertTrue(receipts.results.all { it.status == "applied" })
            assertTrue(replay.results.all { it.status == "already_applied" })
            respond("saved-create")
            val saved = api.save(json.decodeFromJsonElement(request("saved-create")))
            assertEquals(request("saved-create"), json.parseToJsonElement(server.takeRequest().body.readUtf8()))
            assertEquals("pending", saved.state)
        }
    }

    @Test fun recommendationsRequestRankedMetadataOnlyWithTheSameSessionHeaders() {
        MockWebServer().use { server ->
            server.enqueue(MockResponse().setBody(fixture("recommendations-for-you-bodiless.response.json")))
            val page = WorkerApi("fixture", server.url("/")).forYou()
            val request = server.takeRequest()
            assertEquals("GET", request.method)
            assertEquals("/api/v1/recommendations?view=for-you&content=none", request.path)
            assertEquals("GoogleLogin auth=pigeon/fixture", request.getHeader("Authorization"))
            assertEquals("pigeon-android/1", request.getHeader("X-Pigeon-Client"))
            assertEquals("for-you", page.view)
            assertEquals("none", page.content)
            assertEquals(1, page.totalCount)
            val pick = page.items.single()
            assertEquals(90.0, pick.score)
            assertEquals("Matches your monitored topic: typography.", pick.explanation)
            assertEquals(listOf("typography"), pick.matchedTopics)
            val expected = json.decodeFromString<LibraryPage>(fixture("library.response.json")).articles.first()
            assertEquals(expected.copy(contentVersion = "2"), pick.toStory())
        }
    }

    @Test fun cachedVersionOneJsonStillLoadsWithoutFeedOrSiteMetadata() {
        val feed = json.decodeFromString<Feed>("""{"feedKey":"feed","title":"Example","isActive":true}""")
        assertNull(feed.sourceType)
        assertTrue(feed.folders.isEmpty())
        val story = json.decodeFromString<Story>("""{"id":"1","readerId":"2","feedKey":"pigeon:saved",
            "title":"An essay","source":"Read It Later","receivedAt":"2026-01-01T00:00:00Z",
            "isRead":false,"isStarred":false}""")
        assertNull(story.siteName)
        assertNull(story.publishedAt)
        assertEquals(story.source, story.displaySource())
    }

    @Test fun credentialsAreInTheFormAndThenInOnlyTheSessionHeader() {
        MockWebServer().use { server ->
            server.enqueue(MockResponse().setBody("SID=pigeon/unused\nAuth=pigeon/test-session\n"))
            val base = server.url("/")
            val token = WorkerApi(origin = base).login("a +&b")
            val login = server.takeRequest()
            assertEquals("/accounts/ClientLogin", login.path)
            assertEquals("POST", login.method)
            assertNull(login.getHeader("Authorization"))
            assertTrue(login.body.readUtf8().contains("Passwd=a%20%2B%26b"))
            assertEquals("test-session", token)
            val api = WorkerApi(token, base)
            server.enqueue(MockResponse().setBody("""{"snapshotCursor":"v1:9","continuation":null,"feeds":[],"articles":[]}"""))
            assertEquals("v1:9", api.library("list:9:100").snapshotCursor)
            val library = server.takeRequest()
            assertEquals("list:9:100", library.requestUrl?.queryParameter("continuation"))
            assertEquals("GoogleLogin auth=pigeon/test-session", library.getHeader("Authorization"))
            assertEquals("pigeon-android/1", library.getHeader("X-Pigeon-Client"))
            assertFalse(library.path!!.contains(token))
            server.enqueue(MockResponse().setResponseCode(307).addHeader("Location", "/elsewhere"))
            val failure = assertThrows(ApiError::class.java) { api.changes("v1:9") }
            assertEquals(307, failure.status)
            assertEquals(3, server.requestCount)
        }
    }

    @Test fun wireEditsAreTypedAndReceiptsUseStableIds() {
        MockWebServer().use { server ->
            val api = WorkerApi("test-session", server.url("/"))
            server.enqueue(MockResponse().setBody("""{"changes":[],"current":[{"key":"showReadingTime","value":false,"revision":4}],
                "cursor":4,"hasMore":false,"missing":[]}"""))
            val page = api.exchange(StateRequest(3, listOf(Edit("showReadingTime", JsonPrimitive(false), 2))))
            assertEquals(JsonPrimitive(false), page.current.single().value)
            val request = server.takeRequest()
            assertEquals("/api/v1/reader-state", request.path)
            val body = json.parseToJsonElement(request.body.readUtf8()).jsonObject
            assertEquals(JsonPrimitive(3), body["cursor"])
            assertEquals(JsonPrimitive(false), body["edits"]!!.jsonArray[0].jsonObject["value"])
            server.enqueue(MockResponse().setBody("""{"results":[{"mutationId":"m1","status":"already_applied"}]}"""))
            val mutation = Mutation("m1", "set_read", listOf("id"), false)
            assertEquals("already_applied", api.mutate(listOf(mutation)).results.single().status)
            val sent = server.takeRequest()
            assertEquals("/api/v1/mutations", sent.path)
            assertEquals("""{"mutations":[{"id":"m1","kind":"set_read","itemIds":["id"],"value":false}]}""", sent.body.readUtf8())
        }
    }
}
