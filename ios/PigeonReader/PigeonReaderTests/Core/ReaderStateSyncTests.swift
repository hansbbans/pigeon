import Foundation
import Testing
@testable import PigeonReader

@MainActor
struct ReaderStateSyncTests {
	private let id = "ab541cb8-d992-47c7-bb43-0729c08f933f"

	private func article(id: String, nativeId: String? = nil) -> Recommendation {
		Recommendation(
			id: id, readerId: id, feedKey: "feed", source: "Daily", title: "A story", html: "Body",
			text: nil, originalURL: nil, receivedAt: .now, isRead: false, isStarred: false, score: 0,
			confidence: 0, sampleCount: 0, explanation: "", learningState: "", nativeId: nativeId,
		)
	}

	@Test func usesStableIDsAndTheExistingAuthenticatedClient() async throws {
		let story = article(id: "tag:google.com,2005:reader/item/0000000000000001", nativeId: id)
		let key = "position:" + id
		#expect(article(id: story.id).positionKey == nil)
		#expect(story.replacingHTML("New").positionKey == key)
		#expect(article(id: id).positionKey == key)
		let response = Data("""
			{"cursor":9,"changes":[{"key":"showReadingTime","value":false,"revision":8}],
			"current":[{"key":"\(key)","value":0.62,"revision":9}],"missing":[],"hasMore":false}
			""".utf8)
		let mock = MockHTTPClient(responseData: response)
		let session = PigeonSession(baseURL: try #require(URL(string: "https://pigeon.test")), token: "fixture")
		let client = PigeonAPIClient(session: session, httpClient: mock)
		let page = try await client.exchangeReaderState(.init(cursor: 7, edits: [
			.init(key: key, value: .number(0.62), baseRevision: 4),
		]))
		#expect(page.changes.first?.value == .flag(false))
		#expect(page.current.first?.value == .number(0.62))
		let request = try #require(await mock.lastRequest())
		#expect(request.url.path == "/api/v1/reader-state")
		#expect(request.method == "POST")
		#expect(request.authorization == "GoogleLogin auth=pigeon/fixture")
		let data = try #require(request.body)
		let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
		let edits = try #require(json["edits"] as? [[String: Any]])
		#expect(json["cursor"] as? Int == 7)
		#expect(edits.first?["value"] as? Double == 0.62)
		#expect(edits.first?["baseRevision"] as? Int == 4)
	}

	@Test func overlayClampsToLocalRangesAndNeverEchoesOrChangesPrivacy() async throws {
		let suite = UUID().uuidString
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		let settings = ReaderTypographySettings(defaults: defaults)
		settings.remoteImagePolicy = .blocked
		settings.theme = .light
		var requests: [ReaderStateRequest] = []
		let sync = ReaderStateSync(accountID: "a", defaults: defaults, settings: settings) { request in
			requests.append(request)
			let rows: [ReaderStateRow] = [
				.init(key: "theme", value: .text("sepia"), revision: 1),
				.init(key: "font", value: .text("allo"), revision: 2),
				.init(key: "width", value: .number(960), revision: 3),
				.init(key: "lineHeight", value: .number(1.2), revision: 4),
				.init(key: "fontSize", value: .number(28), revision: 5),
				.init(key: "margins", value: .number(0), revision: 6),
				.init(key: "markRead", value: .text("progress"), revision: 7),
				.init(key: "showReadingTime", value: .flag(false), revision: 8),
			]
			return ReaderStatePage(changes: request.cursor == 0 ? rows : [], current: [], missing: [], cursor: 8, hasMore: false)
		}
		await sync.refresh()?.value
		#expect(settings.theme == .sepia && settings.typeface == .allo)
		#expect(settings.columnWidth == 920 && settings.horizontalMargin == 8)
		#expect(settings.lineHeight == 1.25 && settings.textScale == 1.35)
		#expect(settings.markReadBehavior == .onScroll)
		#expect(settings.showsReadingTime == false && settings.remoteImagePolicy == .blocked)
		settings.timelineDensity = .titleOnly
		settings.remoteImagePolicy = .privacyProxied
		await sync.refresh()?.value
		#expect(requests.map(\.cursor) == [0, 8])
		#expect(requests.flatMap(\.edits).isEmpty)
		settings.increaseLineHeight()
		settings.markReadBehavior = .manually
		await sync.refresh()?.value
		#expect(requests.last?.edits.count == 2)
		#expect(requests.last?.edits.contains(.init(key: "markRead", value: .text("manual"), baseRevision: 7)) == true)
		#expect(requests.last?.edits.contains(.init(key: "lineHeight", value: .number(1.3), baseRevision: 4)) == true)
		sync.stop()
		#expect(settings.theme == .light && settings.typeface == .geistSerif)
		#expect(settings.remoteImagePolicy == .privacyProxied)
	}

	@Test func replaysLostRepliesAcrossRestartAndAcceptsTheWinnersRevision() async throws {
		let suite = UUID().uuidString
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		let story = article(id: id)
		let key = "position:" + id
		let settings = ReaderTypographySettings(defaults: defaults)
		var sent: [ReaderStateEdit] = []
		let first = ReaderStateSync(accountID: "a", defaults: defaults, settings: settings) { request in
			sent += request.edits
			throw URLError(.networkConnectionLost)
		}
		first.moved(to: 0.15, in: story)
		first.moved(to: 0.72, in: story)
		await first.refresh()?.value
		first.moved(to: 0.4, in: story)
		first.stop()
		let other = ReaderStateSync(accountID: "b", defaults: defaults, settings: settings) { _ in throw URLError(.badURL) }
		#expect(other.position(for: story) == nil)
		other.stop()
		let next = ReaderStateSync(accountID: "a", defaults: defaults, settings: settings) { request in
			sent += request.edits
			let number = sent.count
			let winner = ReaderStateRow(key: key, value: .number(number == 2 ? 0.72 : 0.39), revision: number)
			return ReaderStatePage(changes: [], current: [winner], missing: [], cursor: number, hasMore: false)
		}
		#expect(next.position(for: story) == 0.4)
		await next.refresh()?.value
		#expect(sent.map(\.baseRevision) == [0, 0, 2])
		#expect(sent.map(\.value) == [.number(0.72), .number(0.72), .number(0.4)])
		#expect(next.position(for: story) == 0.39)
		next.moved(to: 0, in: story)
		await next.refresh()?.value
		#expect(sent.last == .init(key: key, value: .number(0), baseRevision: 3))
		next.stop()
	}

	@Test func acceptsOnlyCompleteRepliesAndIgnoresSignOutDuringARequest() async throws {
		let suite = UUID().uuidString
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		let settings = ReaderTypographySettings(defaults: defaults)
		var requests: [ReaderStateRequest] = []
		weak var reference: ReaderStateSync?
		let sync = ReaderStateSync(accountID: "a", defaults: defaults, settings: settings) { request in
			requests.append(request)
			if requests.count == 2 { reference?.stop() }
			let row = ReaderStateRow(key: "theme", value: .text("dark"), revision: 22)
			return ReaderStatePage(changes: [row], current: requests.count == 1 ? [] : [row], missing: [], cursor: 22, hasMore: false)
		}
		reference = sync
		settings.theme = .sepia
		await sync.refresh()?.value
		#expect(settings.theme == .sepia)
		await sync.refresh()?.value
		#expect(requests.map(\.cursor) == [0, 0])
		#expect(requests.map(\.edits).first == requests.map(\.edits).last)
		#expect(settings.theme == .sepia)
	}

	@Test func aStreamUUIDSurvivesStatusOverlaysAndRepeatedRefreshes() async throws {
		let story = article(id: "tag:google.com,2005:reader/item/000000000000002a", nativeId: id)
		let store = OfflineLibraryStore.inMemory()
		try await store.saveArticles([story], collectionID: "feed/7", accountID: "a")
		try await store.enqueue(
			OfflineMutation(id: "pending-read", kind: .setRead, itemIds: [story.readerId], value: true, scope: .single),
			accountID: "a",
		)
		let cached = try await store.cachedArticle(identifier: story.readerId, accountID: "a")
		#expect(cached?.isRead == true)
		#expect(cached?.positionKey == story.positionKey)
		let model = ReaderAppModel(sessionStore: TestSessionStore(), offlineStore: store, offlineSynchronizationEnabled: false)
		model.setArticles([story], for: ReaderSection.unread)
		model.setArticles([story.replacingHTML("Updated")], for: ReaderSection.unread)
		#expect(model.article(withId: story.id)?.positionKey == story.positionKey)
	}

	@Test func anotherDevicesRewindSupersedesTheLocalAnchorUntilTheNextGesture() async throws {
		let suite = UUID().uuidString
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		let session = PigeonSession(baseURL: try #require(URL(string: "https://pigeon.test")), token: "fixture")
		let settings = ReaderTypographySettings(defaults: defaults)
		let story = article(id: id)
		let seed = ReaderStateSync(accountID: session.storageIdentity, defaults: defaults, settings: settings) { _ in
			ReaderStatePage(changes: [.init(key: "position:" + id, value: .number(0.2), revision: 1)],
				current: [], missing: [], cursor: 1, hasMore: false)
		}
		await seed.refresh()?.value
		seed.stop()
		let model = ReaderAppModel(
			sessionStore: TestSessionStore(session: session), httpClient: MockHTTPClient(responseData: Data()),
			offlineStore: OfflineLibraryStore.inMemory(), readerTypography: settings, savedPreferencesDefaults: defaults,
		)
		model.setArticleScrollOffset(0.8, for: id)
		model.startReaderStateSync()
		#expect(model.articleScrollOffset(for: story) == 0.2)
		#expect(model.canRestoreLocalAnchor(for: story) == false)
		model.recordReaderMovement(0.35, for: story)
		#expect(model.articleScrollOffset(for: story) == 0.35)
		#expect(model.canRestoreLocalAnchor(for: story))
		model.disconnect()
	}
}
