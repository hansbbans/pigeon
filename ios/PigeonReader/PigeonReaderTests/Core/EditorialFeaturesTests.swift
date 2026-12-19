import Foundation
import Testing
@testable import PigeonReader

@MainActor
struct EditorialFeaturesTests {
	private func client(_ http: any HTTPClient) throws -> PigeonAPIClient {
		let url = try #require(URL(string: "https://pigeon.test/base"))
		return PigeonAPIClient(session: PigeonSession(baseURL: url, token: "example"), httpClient: http)
	}

	private func preview() throws -> PigeonAPIClient {
		let url = try #require(URL(string: "https://pigeon.preview"))
		return PigeonAPIClient(session: PigeonSession(baseURL: url, token: "preview"),
			httpClient: PreviewHTTPClient(recommendations: PreviewData.articles))
	}

	private func roundTrip<T: Codable & Equatable & Sendable>(_ value: T) throws {
		let encoded = try JSONEncoder().encode(value)
		let decoded = try JSONDecoder().decode(T.self, from: encoded)
		#expect(value == decoded)
	}

	private func body(_ request: MockHTTPClient.RequestSnapshot) throws -> [String: Any] {
		let data = try #require(request.body)
		return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
	}

	@Test func editionContractAndCompletion() async throws {
		let empty = """
		{"date":"2026-12-19","generatedAt":"2026-12-19T00:00:00Z","budgetMinutes":5,"completedAt":null,
		 "totalNewArticles":0,"totalSources":0,"estimatedMinutes":0,"totalCount":0,"completedCount":0,
		 "isCaughtUp":true,"sections":{"lead":null,"worthKnowing":[],"unexpected":null,"forLater":[]}}
		"""
		let http = MockHTTPClient(responseData: Data(empty.utf8))
		let api = try client(http)
		let page = try await api.fetchDailyEdition(budget: .five, date: "2026-12-19", refresh: true)
		try roundTrip(page)
		#expect(page.sections.lead == nil && page.sections.forLater.isEmpty && page.isCaughtUp)
		#expect(page.dateline != page.date)
		let request = try #require(await http.lastRequest())
		#expect(request.url.path == "/base/api/v1/edition")
		#expect(request.url.query == "budget=5&date=2026-12-19&refresh=1")
		#expect(request.authorization == "GoogleLogin auth=pigeon/example")
		_ = try await api.completeDailyEdition(date: page.date, budget: .five, markItemsRead: true)
		let post = try #require(await http.lastRequest())
		#expect(post.method == "POST" && post.url.path == "/base/api/v1/edition/complete")
		let fields = try body(post)
		#expect(fields["date"] as? String == page.date)
		#expect(fields["budget"] as? Int == 5)
		#expect(fields["markItemsRead"] as? Bool == true)
		let live = try preview()
		let full = try await live.fetchDailyEdition(budget: .thirty)
		try roundTrip(full)
		#expect(full.sections.lead?.discovery.coverage?.first?.id == "preview-2")
		#expect(full.sections.unexpected != nil && !full.sections.worthKnowing.isEmpty)
		let done = try await live.completeDailyEdition(date: full.date, budget: .thirty)
		#expect(done.isCaughtUp && done.completedAt != nil)
		let refreshed = try await live.fetchDailyEdition(budget: .thirty, refresh: true)
		#expect(!refreshed.isCaughtUp)
	}

	@Test func changesMatchOnlyTheVisibleArticle() async throws {
		let api = try preview()
		let delta = try await api.fetchWhatsNew(itemID: "preview-1")
		try roundTrip(delta)
		#expect(delta.shouldShow(for: "preview-1"))
		#expect(!delta.shouldShow(for: "preview-2"))
		#expect(delta.baseline?.source == PreviewData.articles[1].source)
		#expect(delta.newDevelopments.first?.text == "The new edition is available today.")
		#expect(delta.repeatedItems.first?.originalURL == nil)
		let none = try await api.fetchWhatsNew(itemID: "preview-2")
		#expect(!none.shouldShow(for: "preview-2"))
		let batch = try await api.fetchWhatsNewBatch(itemIDs: ["preview-1", "preview-2"])
		try roundTrip(batch)
		#expect(batch.items["preview-1"]?.newDevelopmentsCount == 1)
		#expect(batch.items["preview-2"] == nil)
		let http = MockHTTPClient(responseData: try JSONEncoder().encode(none))
		_ = try await client(http).fetchWhatsNew(itemID: "a/b ?#")
		let get = try #require(await http.lastRequest())
		#expect(get.url.absoluteString == "https://pigeon.test/base/api/v1/items/a%2Fb%20%3F%23/whats-new")
		let batchHTTP = MockHTTPClient(responseData: Data(#"{"items":{}}"#.utf8))
		_ = try await client(batchHTTP).fetchWhatsNewBatch(itemIDs: ["a", "b"])
		let post = try #require(await batchHTTP.lastRequest())
		#expect(post.method == "POST" && post.url.path == "/base/api/v1/whats-new/batch")
		let fields = try body(post)
		#expect(fields["itemIds"] as? [String] == ["a", "b"])
	}

	@Test func bestLinksPreserveCitationsAndWindow() async throws {
		let page = try await preview().fetchBestLinks(days: 7)
		try roundTrip(page)
		let link = try #require(page.links.first)
		#expect(link.citations.first?.itemId == link.firstLinkedBy.itemId)
		#expect(link.citations.last?.anchorText == nil)
		#expect(link.score == 2.5 && page.windowDays == 7)
		let http = MockHTTPClient(responseData: try JSONEncoder().encode(page))
		_ = try await client(http).fetchBestLinks(days: 30, limit: 8, minSources: 3)
		let request = try #require(await http.lastRequest())
		#expect(request.url.path == "/base/api/v1/best-links")
		#expect(request.url.query == "days=30&limit=8&minSources=3")
	}

	@Test func storyMutationBodiesAreSparse() async throws {
		let response = """
		{"id":"s1","title":"Sample","keywords":["sample"],"seedItemId":null,"status":"active",
		"cadence":"new_cadence","resolvedAt":null,"lastViewedAt":null,"createdAt":"2026-12-19","updatedAt":"2026-12-19"}
		"""
		let http = MockHTTPClient(responseData: Data(response.utf8))
		let api = try client(http)
		let story = try await api.createFollowedStory(title: "Sample", keywords: ["sample"], fromItemID: "a", cadence: .releaseOnly)
		try roundTrip(story)
		#expect(story.cadence == .materialChanges && story.newUpdatesCount == nil)
		let post = try #require(await http.lastRequest())
		#expect(post.method == "POST" && post.url.path == "/base/api/v1/stories")
		let creation = try body(post)
		#expect(creation["fromItemId"] as? String == "a")
		#expect(creation["keywords"] as? [String] == ["sample"])
		#expect(creation["cadence"] as? String == "release_only")
		_ = try await api.updateFollowedStory(id: story.id, markViewed: true)
		let patch = try #require(await http.lastRequest())
		#expect(patch.method == "PATCH" && patch.url.path == "/base/api/v1/stories/s1")
		let update = try body(patch)
		#expect(update.count == 1 && update["markViewed"] as? Bool == true)
		try await api.deleteFollowedStory(id: story.id)
		let delete = try #require(await http.lastRequest())
		#expect(delete.method == "DELETE" && delete.url == patch.url && delete.body == nil)
	}

	@Test func timelineRecapsAndLifecycle() async throws {
		let api = try preview()
		let list = try await api.fetchFollowedStories()
		try roundTrip(list)
		let story = try #require(list.stories.first)
		let timeline = try await api.fetchStoryTimeline(id: story.id)
		try roundTrip(timeline)
		#expect(timeline.visibleEvents(showRecaps: false).map(\.milestoneKind) == [.origin])
		#expect(timeline.visibleEvents(showRecaps: true).map(\.milestoneKind) == [.origin, .recap])
		#expect(timeline.events.last?.keyExcerpt == nil && timeline.openQuestions.count == 1)
		let milestone = try JSONDecoder().decode(StoryMilestone.self, from: Data(#""future""#.utf8))
		#expect(milestone == .development)
		let updated = try await api.updateFollowedStory(id: story.id, cadence: .weeklyEdition, status: .paused, markViewed: true)
		#expect(updated.cadence == .weeklyEdition && updated.status == .paused)
		let caughtUp = try await api.fetchStoryTimeline(id: story.id)
		#expect(caughtUp.story.newUpdatesCount == 0 && !caughtUp.events.contains(where: \.isNew))
		try await api.deleteFollowedStory(id: story.id)
		let remaining = try await api.fetchFollowedStories()
		#expect(remaining.stories.isEmpty)
	}

	@Test func draftLimitsAndKeywordParsing() {
		var draft = StoryDraft(title: String(repeating: "a", count: 119) + "𐐀")
		#expect(draft.title.utf16.count == 119)
		draft.terms = " growth, , city planning , "
		#expect(draft.keywords == ["growth", "city planning"] && draft.isValid)
		draft.terms = Array(repeating: "term", count: 11).joined(separator: ",")
		#expect(!draft.isValid)
		draft.terms = "x"
		#expect(!draft.isValid)
		draft.title = "  "
		draft.terms = ""
		#expect(!draft.isValid)
	}

	@Test(arguments: [404, 503])
	func olderServerKeepsLastGoodResult(status: Int) async throws {
		let load = EditorialLoad<BestLinksResponse>()
		await load.run(try preview()) { try await $0.fetchBestLinks() }
		let http = MockHTTPClient(responseData: Data("<html>Unavailable</html>".utf8), statusCode: status)
		await load.run(try client(http)) { try await $0.fetchBestLinks() }
		#expect(load.value?.windowDays == 14 && !load.busy)
		#expect(load.failure?.contains("server") == true)
	}

	@Test func lateResultCannotReplaceNewerSelection() async throws {
		let api = try preview()
		let load = EditorialLoad<Int>()
		for _ in 0..<5 {
			await load.run(api) { _ in
				await load.run(api) { _ in 30 }
				return 7
			}
			#expect(load.value == 30 && !load.busy)
		}
	}
}
