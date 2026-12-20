import Foundation
import SQLite3
import SwiftUI
import Testing
@testable import PigeonReader

private struct TestBootstrapProvider: OfflineLibraryBootstrapProviding {
	let snapshots: [String: OfflineLibraryBootstrapSnapshot]

	nonisolated func loadBootstrapSnapshot(accountID: String) -> OfflineLibraryBootstrapSnapshot? {
		snapshots[accountID]
	}
}

@MainActor
struct ReaderAppModelTests {
	@Test func navigatingFromAReadStoryInALargeUnreadListDoesNotRescanVisibleRowsForEveryEarlierStory() throws {
		let model = try makeModel(httpClient: MockHTTPClient(shouldFail: true), offlineSynchronizationEnabled: false)
		let cached = (0..<1_200).map { makeArticle(id: "navigation-\($0)", isRead: $0.isMultiple(of: 2), readerId: "navigation-\($0)") }
		model.setArticles(cached, for: .forYou)
		model.select(article: cached[1_198])
		let clock = ContinuousClock()
		let start = clock.now
		let previous = model.articleTarget(for: .previous, from: cached[1_198])
		let elapsed = clock.now - start
		print("Large filtered previous-story navigation: \(elapsed)")
		#expect(elapsed < .milliseconds(250))
		#expect(previous?.id == "navigation-1197")
		#expect(model.selectedArticleID == "navigation-1198")
	}

	@Test(.timeLimit(.minutes(2))) func largeBulkReadAndUndoKeepTheListResponsiveAndCountsComplete() async throws {
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: MockHTTPClient(shouldFail: true), offlineStore: store, offlineSynchronizationEnabled: false)
		let folder = ReaderNavigationItem(id: "user/-/label/Large", title: "Large", streamID: "user/-/label/Large", kind: .folder, unreadCount: 600, parentID: nil, feedKey: nil, iconURL: nil, smartSection: nil)
		let feed = ReaderNavigationItem(id: "feed/7", title: "Large Feed", streamID: "feed/7", kind: .feed, unreadCount: 600, parentID: folder.id, feedKey: "daily", iconURL: nil, smartSection: nil)
		model.setNavigation(ReaderNavigationState(items: [folder, feed, .smart(.forYou, unreadCount: 600), .smart(.unread, unreadCount: 600), .smart(.today, unreadCount: 600)]))
		let now = ReaderLocalDayBounds.localDay(containing: .now).start.addingTimeInterval(43_200)
		let cached = (0..<600).map { makeArticle(id: "bulk-\($0)", readerId: "bulk-\($0)", receivedDate: now.addingTimeInterval(-Double($0))) }
		model.setArticles(cached, for: feed)
		model.setArticles(cached, for: .unread)
		model.setArticles(cached, for: .forYou)
		model.select(item: feed)
		let clock = ContinuousClock()
		let start = clock.now
		await model.markStoriesAboveAsRead(cached[300], in: feed)
		let elapsed = clock.now - start
		print("Large bulk read: \(elapsed)")
		#expect(elapsed < .seconds(2))
		#expect(model.allArticles(for: feed).count(where: \.isRead) == 300)
		#expect(model.allArticles(for: .unread).count == 300)
		#expect(model.navigation.items.allSatisfy { $0.unreadCount == 300 })
		let undoStart = clock.now
		await model.undoLastBulkRead()
		let undoElapsed = clock.now - undoStart
		print("Large bulk undo: \(undoElapsed)")
		#expect(undoElapsed < .seconds(2))
		#expect(model.allArticles(for: feed).allSatisfy { $0.isRead == false })
		#expect(model.allArticles(for: .unread).count == 600)
		#expect(model.navigation.items.allSatisfy { $0.unreadCount == 600 })
		let pending = try await store.pendingMutations(accountID: try #require(model.session).storageIdentity, limit: 100)
		#expect(pending.count == 4)
		#expect(pending.filter { $0.mutation.value == true }.flatMap { $0.mutation.itemIds }.count == 300)
		#expect(pending.filter { $0.mutation.value == false }.flatMap { $0.mutation.itemIds }.count == 300)
	}

	@Test func bulkReadKeepsAnOpenUnreadStoryAndAliasCopiesConsistentThroughUndo() async throws {
		let model = try makeModel(httpClient: MockHTTPClient(shouldFail: true), offlineSynchronizationEnabled: false)
		let unread = ReaderNavigationItem.smart(.unread, unreadCount: 4)
		let forYou = ReaderNavigationItem.smart(.forYou, unreadCount: 4)
		let first = makeArticle(id: "first", receivedAt: 400, readerId: "reader-first")
		let selected = makeArticle(id: "selected", receivedAt: 300, readerId: "reader-selected")
		let boundary = makeArticle(id: "boundary", receivedAt: 200)
		let last = makeArticle(id: "last", receivedAt: 100)
		let alias = makeArticle(id: "alias-copy", receivedAt: 300, readerId: selected.id)
		model.setNavigation(ReaderNavigationState(items: [unread, forYou]))
		model.setArticles([first, selected, boundary, last], for: unread)
		model.setArticles([first, alias, boundary, last], for: forYou)
		model.select(item: unread)
		model.select(article: selected)

		await model.markStoriesAboveAsRead(boundary, in: unread)

		#expect(model.allArticles(for: unread).map(\.id) == [boundary.id, last.id])
		#expect(model.selectedArticle?.id == selected.id)
		#expect(model.selectedArticle?.isRead == true)
		#expect(model.articleTarget(for: .previous, from: selected) == nil)
		#expect(model.articleTarget(for: .next, from: selected)?.id == boundary.id)
		#expect(model.allArticles(for: forYou).first { $0.id == alias.id }?.isRead == true)
		#expect(model.navigation.item(withID: forYou.id)?.unreadCount == 2)

		await model.undoLastBulkRead()

		let restored = model.allArticles(for: unread)
		#expect(restored.count == 4)
		#expect(zip(restored, [first, selected, boundary, last]).allSatisfy { ReaderArticleIdentity.matches($0.0, $0.1) })
		#expect(model.selectedArticle.map { ReaderArticleIdentity.matches($0, selected) } == true)
		#expect(model.selectedArticle?.isRead == false)
		#expect(model.articleTarget(for: .previous, from: selected)?.id == first.id)
		#expect(model.articleTarget(for: .next, from: selected)?.id == boundary.id)
		#expect(model.allArticles(for: forYou).allSatisfy { $0.isRead == false })
		#expect(model.navigation.item(withID: forYou.id)?.unreadCount == 4)
	}

	@Test func bulkUndoDoesNotLetSkippedUnreadAliasesBridgeUnrelatedRows() async throws {
		let model = try makeModel(httpClient: MockHTTPClient(shouldFail: true), offlineSynchronizationEnabled: false)
		let forYou = ReaderNavigationItem.smart(.forYou, unreadCount: 2)
		let unread = ReaderNavigationItem.smart(.unread, unreadCount: 0)
		let first = makeArticle(id: "restore-first", receivedAt: 500, readerId: "restore-reader-first")
		let second = makeArticle(id: "restore-second", receivedAt: 400, readerId: "restore-reader-second")
		model.setNavigation(ReaderNavigationState(items: [forYou, unread]))
		model.setArticles([first, second], for: forYou)
		model.setArticles([], for: unread)
		await model.markAllStoriesAsRead(in: forYou)
		let accepted = makeArticle(id: "accepted", receivedAt: 300, readerId: "shared")
		let skipped = makeArticle(id: "bridge", receivedAt: 200, readerId: "shared")
		let unrelated = makeArticle(id: "unrelated", receivedAt: 100, readerId: "bridge")
		model.setArticles([accepted, skipped, unrelated], for: unread)

		await model.undoLastBulkRead()

		#expect(model.allArticles(for: unread).map(\.id) == [first.id, second.id, accepted.id, unrelated.id])
		#expect(model.allArticles(for: unread).allSatisfy { $0.isRead == false })
	}

	@Test(.serialized, .timeLimit(.minutes(2)), arguments: [ReaderNavigationKind.feed, .folder, .smart])
	func largeCachedCollectionDisplayPublishesWithoutQuadraticIdentityWork(kind: ReaderNavigationKind) async throws {
		let transport = ControlledHTTPClient()
		let model = try makeModel(httpClient: transport, offlineSynchronizationEnabled: false)
		let collection = kind == .smart ? ReaderNavigationItem.smart(.today, unreadCount: 600) : ReaderNavigationItem(
			id: kind == .feed ? "feed/7" : "user/-/label/Large", title: "Large", streamID: kind == .feed ? "feed/7" : "user/-/label/Large",
			kind: kind, unreadCount: 600, parentID: nil, feedKey: "daily", iconURL: nil, smartSection: nil,
		)
		model.setNavigation(ReaderNavigationState(items: [collection, .smart(.unread, unreadCount: 600), .smart(.forYou, unreadCount: 600)]))
		let now = Date.now
		let cached = (0..<600).map { makeArticle(id: "large-\($0)", readerId: "large-\($0)", receivedDate: now) }
		model.setArticles(cached, for: collection)
		await Task.yield()
		model.setArticles(cached, for: .unread)
		await Task.yield()
		model.setArticles(cached, for: .forYou)
		await Task.yield()
		model.select(item: collection)
		#expect(model.allArticles(for: collection).count == cached.count)
		let load = Task { await model.loadForDisplay(collection: collection, now: now) }
		let ids = await transport.nextRequest()
		#expect(ids.request.url?.path == "/reader/api/0/stream/items/ids")
		let firstPageIDs = Array(cached.prefix(10).map(\.readerId))
		await transport.resolve(ids, data: streamIDsData(ids: firstPageIDs, continuation: "large-next"))
		let contents = await transport.nextRequest()
		#expect(contents.request.url?.path == "/reader/api/0/stream/items/contents")
		let clock = ContinuousClock()
		let start = clock.now
		await transport.resolve(contents, data: streamContentsData(ids: firstPageIDs))
		await load.value
		let elapsed = clock.now - start
		print("Large cached \(kind) display publication: \(elapsed)")
		#expect(elapsed < .seconds(2))
		#expect(model.errorMessage == nil)
		#expect(model.allArticles(for: collection).count == (kind == .smart ? 10 : cached.count))
		#expect(model.canLoadMore(collection: collection))
		if kind == .smart { #expect(model.navigation.item(withID: collection.id)?.unreadCount == 600) }
		#expect(model.allArticles(for: .forYou).count == cached.count)
	}

	@Test func articleLookupPreservesFirstPairwiseAliasMatch() {
		let rows = [
			makeArticle(id: " FIRST ", readerId: "shared"),
			makeArticle(id: "second", readerId: "other"),
			makeArticle(id: "shared", readerId: "other"),
			makeArticle(id: "decimal", readerId: "tag:google.com,2005:reader/item/000000000000002a"),
			makeArticle(id: "", readerId: ""),
		]
		let lookup = ReaderArticleLookup(rows)
		for query in [
			makeArticle(id: "other", readerId: "shared"),
			makeArticle(id: "first", readerId: "missing"),
			makeArticle(id: "42", readerId: "missing"),
			makeArticle(id: "missing", readerId: "missing"),
			makeArticle(id: "", readerId: ""),
		] {
			#expect(lookup.firstIndex(matching: query) == rows.firstIndex { ReaderArticleIdentity.matches($0, query) })
		}
	}

	@Test func widgetDeduplicationDoesNotBridgeAliasesThroughDiscardedRows() throws {
		let model = try makeModel(httpClient: MockHTTPClient(shouldFail: true), offlineSynchronizationEnabled: false)
		let rows = [
			makeArticle(id: "a", receivedAt: 3, readerId: "b"),
			makeArticle(id: "b", receivedAt: 2, readerId: "c"),
			makeArticle(id: "c", receivedAt: 1, readerId: "d"),
		]
		model.setArticles(rows, for: .forYou)
		let snapshot = model.makeWidgetSnapshot()
		#expect(snapshot.forYou.map(\.id) == ["a", "c"])
		#expect(snapshot.recent.map(\.id) == ["a", "c"])
	}

	@Test func explicitOpenDoesNotBannerWhenEngagementItemIsUnknown() async throws {
		let mock = MockHTTPClient(
			responseData: Data(#"{"error":"Unknown item tag:google.com,2005:reader/item/0000000000000001"}"#.utf8),
			statusCode: 404,
		)
		let model = try makeModel(httpClient: mock)
		let article = makeArticle(
			id: "tag:google.com,2005:reader/item/0000000000000001",
			isRead: true,
			readerId: "tag:google.com,2005:reader/item/0000000000000001",
		)
		model.articles = [article]

		await model.recordExplicitOpen(for: article)

		#expect(model.errorMessage == nil)
		let requests = await mock.requests()
		#expect(requests.contains(where: { $0.url.path == "/api/v1/engagement" }))
	}

	@Test(.timeLimit(.minutes(1)), arguments: ["success", "failure", "same-account"])
	func oldExplicitOpenDoesNotMarkTheNextAccountsStoryReadOrPublishAnError(response: String) async throws {
		let original = try makeSession(token: "explicit-original")
		let transport = PausingSubscriptionHTTPClient(
			pausedPath: "/api/v1/engagement",
			pausedStatus: response == "failure" ? 500 : 200,
			loginToken: response == "same-account" ? original.token : "explicit-current",
		)
		let store = OfflineLibraryStore.inMemory()
		let oldPending = OfflineMutation(id: "original-action", kind: .setStarred, itemIds: ["old-star"], value: true, scope: .single)
		try await store.enqueue(oldPending, accountID: original.storageIdentity)
		let model = try makeModel(httpClient: transport, session: original, offlineStore: store, offlineSynchronizationEnabled: false)
		let oldArticle = makeArticle(id: "shared-open-story", feedKey: "old")
		model.setArticles([oldArticle], for: .forYou)
		model.readerTypography.markReadBehavior = .onOpen
		let opening = Task { await model.recordExplicitOpen(for: oldArticle) }
		await transport.waitUntilPaused()
		model.disconnect()
		model.password = "password"
		await model.connect()
		let currentAccount = try #require(model.session).storageIdentity
		let currentArticle = makeArticle(id: oldArticle.id, feedKey: "current")
		model.setArticles([currentArticle], for: .forYou)
		model.select(article: currentArticle)
		model.errorMessage = "Current reader message"
		let countBeforeResume = await transport.requests.count
		await transport.resume()
		await opening.value

		#expect(model.allArticles(for: .forYou).first?.isRead == false)
		#expect(model.selectedArticleID == currentArticle.id)
		#expect(model.errorMessage == "Current reader message")
		#expect(await transport.requests.count == countBeforeResume)
		let originalPending = try await store.pendingMutations(accountID: original.storageIdentity, limit: 100)
		#expect(originalPending.map(\.mutation.id) == [oldPending.id])
		if currentAccount != original.storageIdentity {
			#expect(try await store.pendingMutations(accountID: currentAccount, limit: 100).isEmpty)
		}
	}

	@Test(.timeLimit(.minutes(1))) func oldScrollReadFinishesItsQueuedPersistenceWithoutSendingToTheNextAccount() async throws {
		let original = try makeSession(token: "scroll-original")
		let store = PausingOfflineLibraryStore()
		let transport = PausingSubscriptionHTTPClient(pausedPath: "/unused", loginToken: "scroll-current")
		let model = try makeModel(httpClient: transport, session: original, offlineStore: store, offlineSynchronizationEnabled: false)
		let oldArticle = makeArticle(id: "shared-scroll-story", feedKey: "old")
		model.setArticles([oldArticle], for: .forYou)
		model.readerTypography.markReadBehavior = .onScroll
		await model.monitorActiveReading(for: oldArticle.id, maximumIntervals: 0)
		await store.pauseNextArticleSave()
		let scroll = try #require(model.recordScrollDepth(itemId: oldArticle.id, depth: 0.7))
		await store.waitUntilArticleSaveIsPaused()
		model.disconnect()
		model.password = "password"
		await model.connect()
		let currentAccount = try #require(model.session).storageIdentity
		let currentArticle = makeArticle(id: oldArticle.id, feedKey: "current")
		model.setArticles([currentArticle], for: .forYou)
		await model.setRead(currentArticle, read: true, offersUndo: true)
		let currentUndo = model.articleUndo
		let countBeforeResume = await transport.requests.count
		await store.resumeArticleSave()
		await scroll.value

		#expect(await transport.requests.count == countBeforeResume)
		#expect(model.allArticles(for: .forYou).first?.isRead == true)
		#expect(model.articleUndo?.id == currentUndo?.id)
		#expect(try await store.pendingMutations(accountID: original.storageIdentity, limit: 100).count == 1)
		#expect(try await store.pendingMutations(accountID: currentAccount, limit: 100).count == 1)
		#expect(try await store.loadSnapshot(accountID: original.storageIdentity).articlesByCollection[ReaderSection.forYou.rawValue]?.first?.isRead == true)
	}

	@Test(.timeLimit(.minutes(1))) func currentReadingMonitorStartsWhileThePreviousAccountsResponseIsPending() async throws {
		let original = try makeSession(token: "monitor-original")
		let transport = PausingSubscriptionHTTPClient(pausedPath: "/api/v1/engagement", loginToken: "monitor-current")
		let model = try makeModel(httpClient: transport, session: original, offlineSynchronizationEnabled: false)
		let reading = Task {
			await model.monitorActiveReading(for: "shared-reading-story", interval: .zero, minimumActiveDuration: 0, maximumIntervals: 2)
		}
		await transport.waitUntilPaused()
		model.disconnect()
		model.password = "password"
		await model.connect()
		await model.monitorActiveReading(for: "shared-reading-story", interval: .zero, minimumActiveDuration: 0, maximumIntervals: 1)
		let beforeResume = await transport.requests
		#expect(beforeResume.filter { $0.url?.path == "/api/v1/engagement" }.count == 2)
		#expect(beforeResume.last?.value(forHTTPHeaderField: "Authorization")?.contains("monitor-current") == true)
		await transport.resume()
		await reading.value
		#expect(await transport.requests.count == beforeResume.count)
	}

	@Test(arguments: [false, true])
	func scrollAnalyticsThresholdsRestartForTheNextAccount(recordsExplicitOpen: Bool) async throws {
		let transport = PausingSubscriptionHTTPClient(pausedPath: "/unused", loginToken: "threshold-current")
		let model = try makeModel(httpClient: transport, offlineSynchronizationEnabled: false)
		model.readerTypography.markReadBehavior = .manually
		await model.monitorActiveReading(for: "shared-threshold-story", maximumIntervals: 0)
		let oldScroll = try #require(model.recordScrollDepth(itemId: "shared-threshold-story", depth: 0.8))
		await oldScroll.value
		model.disconnect()
		model.password = "password"
		await model.connect()
		if recordsExplicitOpen {
			await model.recordExplicitOpen(for: makeArticle(id: "shared-threshold-story", isRead: true))
		}
		await model.monitorActiveReading(for: "shared-threshold-story", maximumIntervals: 0)
		let firstScroll = model.recordScrollDepth(itemId: "shared-threshold-story", depth: 0.3)
		#expect(firstScroll != nil)
		await firstScroll?.value
		let secondScroll = model.recordScrollDepth(itemId: "shared-threshold-story", depth: 0.6)
		#expect(secondScroll != nil)
		await secondScroll?.value
		#expect(await transport.requests.filter { $0.url?.path == "/api/v1/engagement" }.count == (recordsExplicitOpen ? 4 : 3))
	}

	@Test func explicitOpenStillBannersWhenEngagementServerFails() async throws {
		let mock = MockHTTPClient(responseData: Data("boom".utf8), statusCode: 500)
		let model = try makeModel(httpClient: mock)
		let article = makeArticle(id: "item-1", isRead: true)
		model.articles = [article]

		await model.recordExplicitOpen(for: article)

		#expect(model.errorMessage != nil)
	}

		@Test func activeReadingMonitorDoesNotBannerWhenEngagementServerFails() async throws {
			let mock = MockHTTPClient(responseData: Data("boom".utf8), statusCode: 500)
			let model = try makeModel(httpClient: mock)
			let article = makeArticle(id: "item-1", isRead: true)
			model.articles = [article]

			await model.monitorActiveReading(
				for: article.id,
				interval: .zero,
				minimumActiveDuration: 0,
				maximumIntervals: 2,
			)

			#expect(model.errorMessage == nil)
			let requests = await mock.requests()
			#expect(requests.contains(where: { $0.url.path == "/api/v1/engagement" }))
			#expect(requests.filter { $0.url.path == "/api/v1/engagement" }.count >= 2)
		}

		@Test func outboundClickDoesNotBannerWhenEngagementServerFails() async throws {
			let mock = MockHTTPClient(responseData: Data("boom".utf8), statusCode: 500)
			let model = try makeModel(httpClient: mock)
			let article = makeArticle(id: "item-1", isRead: true)
			model.articles = [article]

			await model.recordOutboundClick(itemId: article.id, destinationHost: "example.com")

			#expect(model.errorMessage == nil)
			let requests = await mock.requests()
			#expect(requests.contains(where: { $0.url.path == "/api/v1/engagement" }))
		}

		@Test func activeReadingMonitorDoesNotBannerWhenTheNetworkDrops() async throws {
			let mock = MockHTTPClient(shouldFail: true)
			let model = try makeModel(httpClient: mock)
			let article = makeArticle(id: "item-1", isRead: true)
			model.articles = [article]

			await model.monitorActiveReading(
				for: article.id,
				interval: .zero,
				minimumActiveDuration: 0,
				maximumIntervals: 1,
			)

			#expect(model.errorMessage == nil)
		}

		@Test func outboundClickDoesNotBannerWhenTheNetworkDrops() async throws {
			let mock = MockHTTPClient(shouldFail: true)
			let model = try makeModel(httpClient: mock)
			let article = makeArticle(id: "item-1", isRead: true)
			model.articles = [article]

			await model.recordOutboundClick(itemId: article.id, destinationHost: "example.com")

			#expect(model.errorMessage == nil)
		}

		@Test func scrollDepthAnalyticsDoNotBannerWhenEngagementServerFails() async throws {
			let mock = MockHTTPClient(responseData: Data("boom".utf8), statusCode: 500)
			let model = try makeModel(httpClient: mock)
			let article = makeArticle(id: "item-1", isRead: true)
			model.articles = [article]

			await model.monitorActiveReading(
				for: article.id,
				interval: .zero,
				minimumActiveDuration: 0,
				maximumIntervals: 0,
			)
			let send = try #require(model.recordScrollDepth(itemId: article.id, depth: 0.3))
			await send.value

			#expect(model.errorMessage == nil)
			let requests = await mock.requests()
			#expect(requests.contains(where: { $0.url.path == "/api/v1/engagement" }))
		}

		@Test func outboundClickDoesNotReplaceALibraryErrorBanner() async throws {
			let mock = MockHTTPClient(responseData: Data("boom".utf8), statusCode: 500)
			let model = try makeModel(httpClient: mock)
			let article = makeArticle(id: "item-1", isRead: true)
			model.articles = [article]
			model.errorMessage = "Could not load stories"

			await model.recordOutboundClick(itemId: article.id, destinationHost: "example.com")

			#expect(model.errorMessage == "Could not load stories")
			let requests = await mock.requests()
			#expect(requests.contains(where: { $0.url.path == "/api/v1/engagement" }))
		}

	@Test func readerViewReportsASnippetsRealLengthOnceOutsideTheMutationQueue() async throws {
		let store = OfflineLibraryStore.inMemory()
		let mock = MockHTTPClient()
		let extractor = ScriptedReaderViewExtractor(
			urlDocument: try ReaderViewDocument(contentHTML: "<p>Full article</p>", wordCount: 3000, extractor: .defuddle),
			htmlDocument: try ReaderViewDocument(contentHTML: "<p>From feed</p>", wordCount: 4000),
		)
		let model = try makeModel(httpClient: mock, readerViewExtractor: extractor, offlineStore: store, offlineSynchronizationEnabled: false)
		func reports() async throws -> [OfflineMutation] {
			try await mock.requests()
				.filter { $0.url.path == "/api/v1/mutations" }
				.compactMap(\.body)
				.flatMap { try JSONDecoder().decode(OfflineMutationEnvelope.self, from: $0).mutations }
				.filter { $0.kind == .setWordCount }
		}

		let snippet = makeArticle(id: "snippet", html: "<p>Just the first lines.</p>", originalURL: URL(string: "https://example.com/full"))
		model.setArticles([snippet], for: .forYou)
		_ = try await model.loadReaderView(for: snippet)
		for _ in 0..<200 {
			if try await reports().isEmpty == false { break }
			try await Task.sleep(for: .milliseconds(5))
		}
		var sent = try await reports()
		#expect(sent.count == 1)
		#expect(sent.first?.itemIds == [snippet.readerId])
		#expect(sent.first?.wordCount == 3000)
		// The label updates at once, and the hint never enters the durable queue.
		#expect(model.allArticles(for: .forYou).first?.length?.wordCount == 3000)
		let accountID = try #require(model.session).storageIdentity
		#expect(try await store.pendingMutations(accountID: accountID, limit: 100).isEmpty)

		// A second open (even past the document cache) does not report again.
		_ = try await model.loadReaderView(for: makeArticle(id: "snippet", html: "<p>Just the first lines, edited.</p>", originalURL: URL(string: "https://example.com/full")))

		var video = makeArticle(id: "video", html: "<p>Description</p>", originalURL: URL(string: "https://example.com/watch"))
		video.length = ArticleLength(wordCount: nil, mediaKind: "video", durationSeconds: 1100)
		_ = try await model.loadReaderView(for: video)

		extractor.urlError = ReaderViewError.httpStatus(404)
		_ = try await model.loadReaderView(for: makeArticle(id: "expired", html: "<p>Feed body</p>", originalURL: URL(string: "https://example.com/gone")))

		try await Task.sleep(for: .milliseconds(50))
		sent = try await reports()
		#expect(sent.count == 1)
	}

	@Test func loadReaderViewFallsBackToFeedHTMLWhenTheOriginalPageFails() async throws {
		let extractor = ScriptedReaderViewExtractor(
			urlError: ReaderViewError.httpStatus(404),
			htmlDocument: try ReaderViewDocument(contentHTML: "<p>From feed</p>"),
		)
		let model = try makeModel(httpClient: MockHTTPClient(), readerViewExtractor: extractor)
		var article = makeArticle(id: "item-1", isRead: true)
		article = Recommendation(
			id: article.id,
			readerId: article.readerId,
			feedKey: article.feedKey,
			source: article.source,
			title: article.title,
			html: "<p>Newsletter body that still exists in the feed.</p>",
			text: article.text,
			originalURL: URL(string: "https://example.com/expired"),
			receivedAt: article.receivedAt,
			isRead: article.isRead,
			isStarred: article.isStarred,
			score: article.score,
			confidence: article.confidence,
			sampleCount: article.sampleCount,
			explanation: article.explanation,
			learningState: article.learningState,
		)

		let document = try await model.loadReaderView(for: article)

		#expect(document.contentHTML.contains("From feed"))
		#expect(extractor.extractedHTML?.contains("Newsletter body") == true)
	}

	@Test func readerModeResolutionUsesTheGlobalDefaultOnlyForInheritedFeeds() throws {
		let suiteName = "pigeon-reader-mode-model-\(UUID().uuidString)"
		let defaults = try #require(UserDefaults(suiteName: suiteName))
		defer { defaults.removePersistentDomain(forName: suiteName) }
		let session = try makeSession(token: "reader-mode-account")
		let readerModeStore = ReaderModeStore(defaults: defaults)
		readerModeStore.setMode(.website, for: "website-feed", session: session)
		readerModeStore.setMode(.feedContent, for: "explicit-feed", session: session)

		let model = try makeModel(
			httpClient: MockHTTPClient(),
			readerModeStore: readerModeStore,
			session: session,
		)

		#expect(model.defaultArticleView == .feedContent)
		#expect(model.readerMode(for: "inherited-feed") == .feedContent)
		#expect(model.readerMode(for: "website-feed") == .website)
		#expect(model.readerMode(for: "explicit-feed") == .feedContent)

		model.defaultArticleView = .readerView

		#expect(model.readerMode(for: "inherited-feed") == .readerView)
		#expect(model.readerMode(for: "website-feed") == .website)
		#expect(model.readerMode(for: "explicit-feed") == .feedContent)
		#expect(ReaderModeStore(defaults: defaults).defaultArticleView == .readerView)

		let reloadedModel = try makeModel(
			httpClient: MockHTTPClient(),
			readerModeStore: ReaderModeStore(defaults: defaults),
			session: session,
		)
		#expect(reloadedModel.defaultArticleView == .readerView)
		#expect(reloadedModel.readerMode(for: "inherited-feed") == .readerView)
		#expect(reloadedModel.readerMode(for: "website-feed") == .website)
	}

	@Test func loadReaderViewPreservesOriginal404WhenFeedFallbackAlsoFails() async throws {
		let extractor = ScriptedReaderViewExtractor(
			urlError: ReaderViewError.httpStatus(404),
			htmlError: ReaderViewError.extractionFailed,
		)
		let model = try makeModel(httpClient: MockHTTPClient(), readerViewExtractor: extractor)
		var article = makeArticle(id: "item-1", isRead: true)
		article = Recommendation(
			id: article.id,
			readerId: article.readerId,
			feedKey: article.feedKey,
			source: article.source,
			title: article.title,
			html: "<p>Feed content that cannot be extracted either.</p>",
			text: article.text,
			originalURL: URL(string: "https://example.com/expired"),
			receivedAt: article.receivedAt,
			isRead: article.isRead,
			isStarred: article.isStarred,
			score: article.score,
			confidence: article.confidence,
			sampleCount: article.sampleCount,
			explanation: article.explanation,
			learningState: article.learningState,
		)

		await #expect(throws: ReaderViewError.httpStatus(404)) {
			try await model.loadReaderView(for: article)
		}
	}

	@Test func explicitOpenMarksUnreadStoryReadAndDoesNotRepeatDuringActiveMonitoring() async throws {
		let mock = MockHTTPClient()
		let model = try makeModel(httpClient: mock)
		let article = makeArticle(id: "item-1", isRead: false)
		model.articles = [article]

		await model.recordExplicitOpen(for: article)

		#expect(model.allArticles(for: .forYou).first?.isRead == true)
		let requests = await mock.requests()
		#expect(requests.filter { $0.url.path == "/api/v1/engagement" }.count == 1)
		#expect(requests.filter { $0.url.path == "/api/v1/mutations" }.count == 1)
	}

	@Test func navigationAdvancesExplicitlyWithoutSelectingTheFirstStory() throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let forYouArticle = makeArticle(id: "for-you")
		let unreadArticle = makeArticle(id: "unread")
		model.setArticles([forYouArticle], for: .forYou)
		model.setArticles([unreadArticle], for: .unread)

		model.select(section: .forYou)
		#expect(model.selectedArticleID == nil)
		#expect(model.preferredCompactColumn == .content)

		model.select(article: forYouArticle)
		#expect(model.selectedArticleID == forYouArticle.id)
		#expect(model.preferredCompactColumn == .detail)

		model.select(section: .unread)
		#expect(model.selectedArticleID == nil)
		#expect(model.preferredCompactColumn == .content)

		model.select(section: .forYou)
		#expect(model.selectedArticleID == forYouArticle.id)
		#expect(model.preferredCompactColumn == .content)

		model.select(article: forYouArticle)
		#expect(model.preferredCompactColumn == .detail)
		model.showFeedColumn()
		#expect(model.preferredCompactColumn == .content)
		#expect(model.selectedArticleID == forYouArticle.id)
	}

	@Test func refreshKeepsTheOpenArticleWhenTheFetchedPageOmitsIt() throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let openArticle = makeArticle(id: "open")
		let refreshedArticle = makeArticle(id: "refreshed")

		model.setArticles([openArticle], for: .forYou)
		model.select(article: openArticle)
		model.setArticles([refreshedArticle], for: .forYou)

		#expect(model.selectedArticleID == openArticle.id)
		#expect(model.selectedArticle?.id == openArticle.id)
		#expect(model.preferredCompactColumn == .detail)
		#expect(model.allArticles(for: .forYou).map(\.id).contains(openArticle.id))
	}

	@Test func snapshotApplyKeepsTheOpenArticleWhenTheCollectionOmitsIt() async throws {
		let session = try makeSession(token: "keep-open-snapshot")
		let store = OfflineLibraryStore.inMemory()
		let unread = ReaderNavigationItem.smart(.unread, unreadCount: 2)
		let article = makeArticle(id: "reading-now")
		let other = makeArticle(id: "still-unread")
		let accountID = session.storageIdentity
		try await store.saveNavigation(ReaderNavigationState(items: [unread]), accountID: accountID)
		try await store.saveArticles([article, other], collectionID: unread.id, accountID: accountID)
		try await store.saveRestoration(
			ReaderRestorationState(
				selectedNavigationID: unread.id,
				selectedArticleIDs: [:],
				sortOrders: [:],
				articleFilters: [:],
				sidebarFilter: ReaderSidebarFilter.all.rawValue,
				expandedFolderIDs: [],
				compactColumn: .content,
				readerModes: [:],
				articleScrollOffsets: [:],
			),
			accountID: accountID,
		)

		let model = try makeModel(
			httpClient: MockHTTPClient(shouldFail: true),
			session: session,
			offlineStore: store,
		)
		await model.prepareOfflineLibrary()
		model.select(item: unread)
		model.select(article: article)
		#expect(model.preferredCompactColumn == .detail)

		// Incremental sync rebuilds Unread without the story that was just marked read,
		// and a stale restoration would otherwise send the reader back to the feed list.
		try await store.saveArticles([other], collectionID: unread.id, accountID: accountID)
		try await store.saveRestoration(
			ReaderRestorationState(
				selectedNavigationID: unread.id,
				selectedArticleIDs: [:],
				sortOrders: [:],
				articleFilters: [:],
				sidebarFilter: ReaderSidebarFilter.all.rawValue,
				expandedFolderIDs: [],
				compactColumn: .content,
				readerModes: [:],
				articleScrollOffsets: [:],
			),
			accountID: accountID,
		)
		_ = await model.cleanupOfflineBodies()

		#expect(model.selectedArticleID == article.id)
		#expect(model.selectedArticle?.id == article.id)
		#expect(model.preferredCompactColumn == .detail)
		#expect(model.allArticles(for: .unread).map(\.id).contains(article.id))
	}

	@Test func firstSyncWithoutRestorationKeepsAnArticleOpenedWhileSyncIsInFlight() async throws {
		let session = try makeSession(token: "keep-open-first-sync")
		let store = OfflineLibraryStore.inMemory()
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled, session: session, offlineStore: store)
		let preparation = Task { await model.prepareOfflineLibrary() }
		let firstRequest = await controlled.nextRequest()
		let syncRequest: ControlledHTTPClient.PendingRequest
		if firstRequest.request.url?.path == "/api/v1/recommendations" {
			await controlled.resolve(firstRequest, data: try responseData(items: []))
			syncRequest = await controlled.nextRequest()
		} else {
			syncRequest = firstRequest
		}
		#expect(syncRequest.request.url?.path == "/api/v1/sync")

		let collection = ReaderNavigationItem.smart(.forYou)
		let article = makeArticle(id: "opened-during-first-sync")
		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.setArticles([article], for: collection)
		model.select(item: collection)
		model.select(article: article)
		#expect(model.preferredCompactColumn == .detail)

		await controlled.resolve(syncRequest, data: Data(#"{"cursor":"0","hasMore":false,"changes":[]}"#.utf8))
		let firstPostSyncRequest = await controlled.nextRequest()
		#expect(model.selectedArticle?.id == article.id)
		#expect(model.preferredCompactColumn == .detail)

		func postSyncData(for request: ControlledHTTPClient.PendingRequest) throws -> Data {
			let data: Data
			switch request.request.url?.path {
			case "/reader/api/0/subscription/list":
				data = try subscriptionsData([])
			case "/reader/api/0/unread-count":
				data = Data(#"{"unreadcounts":[]}"#.utf8)
			case "/reader/api/0/stream/items/ids":
				data = Data(#"{"itemRefs":[]}"#.utf8)
			case "/api/v1/recommendations":
				data = try responseData(items: [])
			default:
				data = Data()
			}
			return data
		}
		await controlled.resolve(firstPostSyncRequest, data: try postSyncData(for: firstPostSyncRequest))
		for _ in 0..<6 {
			let request = await controlled.nextRequest()
			await controlled.resolve(request, data: try postSyncData(for: request))
		}
		await preparation.value

		#expect(model.selectedArticleID == article.id)
		#expect(model.selectedArticle?.id == article.id)
		#expect(model.preferredCompactColumn == .detail)
		#expect(model.allArticles(for: collection).map(\.id).contains(article.id))
	}

	@Test func reselectingTheOpenCollectionDoesNotLeaveTheArticle() throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let article = makeArticle(id: "open")
		model.setArticles([article], for: .unread)
		model.select(section: .unread)
		model.select(article: article)

		model.select(section: .unread)

		#expect(model.selectedArticleID == article.id)
		#expect(model.preferredCompactColumn == .detail)
	}

	@Test func navigationRefreshDoesNotLeaveAnOpenArticleWhenTheCollectionRowIsMissing() throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let feed = ReaderNavigationItem(
			id: "feed/7",
			title: "Alpha",
			streamID: "feed/7",
			kind: .feed,
			unreadCount: 1,
			parentID: nil,
			feedKey: "alpha",
			iconURL: nil,
			smartSection: nil,
		)
		let article = makeArticle(id: "open-feed-article", feedKey: "alpha")
		model.setNavigation(ReaderNavigationState(items: [feed, .smart(.forYou)]))
		model.select(item: feed)
		model.setArticles([article], for: feed)
		model.select(article: article)

		model.setNavigation(ReaderNavigationState(items: [.smart(.forYou)]), markAsLoaded: true)

		#expect(model.selectedArticleID == article.id)
		#expect(model.selectedArticle?.id == article.id)
		#expect(model.preferredCompactColumn == .detail)
	}

	@Test func navigationRefreshKeepsTheSelectedCollectionUntilItReturnsOrChanges() throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let feed = ReaderNavigationItem(
			id: "feed/7",
			title: "Alpha",
			streamID: "feed/7",
			kind: .feed,
			unreadCount: 1,
			parentID: nil,
			feedKey: "alpha",
			iconURL: nil,
			smartSection: nil,
		)
		let refreshedFeed = ReaderNavigationItem(
			id: feed.id,
			title: "Alpha (refreshed)",
			streamID: feed.streamID,
			kind: feed.kind,
			unreadCount: 4,
			parentID: feed.parentID,
			feedKey: feed.feedKey,
			iconURL: feed.iconURL,
			smartSection: feed.smartSection,
		)
		let forYou = ReaderNavigationItem.smart(.forYou)

		model.setNavigation(ReaderNavigationState(items: [forYou, feed]))
		model.select(item: feed)
		model.setNavigation(ReaderNavigationState(items: [forYou]), markAsLoaded: true)

		#expect(model.selectedNavigationID == feed.id)
		#expect(model.selectedCollection.id == feed.id)
		#expect(model.selectedCollection.title == feed.title)

		model.setNavigation(ReaderNavigationState(items: [forYou, refreshedFeed]), markAsLoaded: true)
		#expect(model.selectedCollection.title == refreshedFeed.title)
		#expect(model.selectedCollection.unreadCount == refreshedFeed.unreadCount)

		model.setNavigation(ReaderNavigationState(items: [forYou]), markAsLoaded: true)
		model.select(section: .forYou)
		#expect(model.selectedNavigationID == forYou.id)
		#expect(model.selectedCollection.id == forYou.id)
	}

	@Test(.timeLimit(.minutes(1))) func openBodyRestoredFromPrunedSnapshotRemainsCompleteOnNextRefresh() async throws {
		let controlled = ControlledHTTPClient()
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: controlled, offlineStore: store, offlineSynchronizationEnabled: false)
		let feed = ReaderNavigationItem(id: "feed/7", title: "Alpha", streamID: "feed/7", kind: .feed, unreadCount: 1, parentID: nil, feedKey: "feed/7", iconURL: nil, smartSection: nil)
		let article = makeArticle(id: "open-complete", score: 80, feedKey: feed.id, readerId: "tag:google.com,2005:reader/item/0000000000000001", html: "<p>The complete newsletter already open.</p>")
		let accountID = try #require(model.session?.storageIdentity)
		try await store.saveNavigation(ReaderNavigationState(items: [feed]), accountID: accountID)
		// Mimic the committed full-sync snapshot losing a feed-only body, while
		// its complete live copy is still open. The SQL column and Codable flag are true.
		try await store.saveArticles([article.replacingBody(html: "", text: "Unavailable body", isBodyPruned: true, isPaywalled: nil)], collectionID: feed.id, accountID: accountID)
		model.setNavigation(ReaderNavigationState(items: [feed]))
		model.setArticles([article], for: feed)
		model.select(item: feed)
		model.select(article: article)
		_ = await model.cleanupOfflineBodies()
		let reopened = try #require(model.selectedArticle)
		#expect(reopened.html == article.html)
		#expect(reopened.text == article.text)
		#expect(reopened.isBodyPruned != true)

		let loading = Task { await model.load(collection: feed, force: true) }
		let ids = await controlled.nextRequest()
		await controlled.resolve(ids, data: streamIDsData(ids: ["1"], continuation: nil))
		let contents = await controlled.nextRequest()
		let response: [String: Any] = ["id": feed.id, "updated": 0, "items": [[
			"id": article.readerId, "title": "Updated title", "published": 1_786_272_100,
			"categories": [], "content": ["content": "<p>This older article is unavailable.</p>"],
			"isBodyPruned": true, "origin": ["streamId": feed.id, "title": "Alpha"],
		]]]
		await controlled.resolve(contents, data: try JSONSerialization.data(withJSONObject: response))
		await loading.value
		#expect(model.selectedArticle?.html == article.html)
		#expect(model.allArticles(for: feed).first?.html == article.html)
		#expect(model.allArticles(for: feed).first?.text == article.text)
		#expect(model.allArticles(for: feed).first?.isBodyPruned != true)
	}

	@Test func cleanupKeepsTheOpenArticleBodyWhenTheCachedCopyIsPruned() async throws {
		let session = try makeSession(token: "keep-open-body")
		let store = OfflineLibraryStore.inMemory()
		let accountID = session.storageIdentity
		let feed = ReaderNavigationItem(
			id: "feed/7",
			title: "Alpha",
			streamID: "feed/7",
			kind: .feed,
			unreadCount: 0,
			parentID: nil,
			feedKey: "alpha",
			iconURL: nil,
			smartSection: nil,
		)
		let newer = makeArticle(
			id: "newer-read",
			isRead: true,
			receivedAt: 400,
			feedKey: "alpha",
			html: "<p>Newer newsletter.</p>",
		)
		let older = makeArticle(
			id: "older-read",
			isRead: true,
			receivedAt: 100,
			feedKey: "alpha",
			html: "<p>Keep reading this newsletter.</p>",
		)
		try await store.beginFullRebuild(accountID: accountID, at: Date(timeIntervalSince1970: 1_000))
		try await store.apply(
			IncrementalSyncPage(cursor: "warm-cursor", hasMore: false, changes: []),
			accountID: accountID,
		)
		try await store.saveNavigation(ReaderNavigationState(items: [feed]), accountID: accountID)
		try await store.finishSynchronization(accountID: accountID, at: Date(timeIntervalSince1970: 1_001))
		try await store.saveArticles([newer, older], collectionID: feed.id, accountID: accountID)
		try await store.saveRestoration(
			ReaderRestorationState(
				selectedNavigationID: feed.id,
				selectedArticleIDs: [:],
				sortOrders: [:],
				articleFilters: [:],
				sidebarFilter: ReaderSidebarFilter.all.rawValue,
				expandedFolderIDs: [],
				compactColumn: ReaderRestoredCompactColumn.content,
				readerModes: [:],
				articleScrollOffsets: [:],
			),
			accountID: accountID,
		)

		let model = try makeModel(
			httpClient: MockHTTPClient(shouldFail: true),
			session: session,
			offlineStore: store,
		)
		await model.prepareOfflineLibrary()
		model.select(item: feed)
		model.select(article: older)
		#expect(model.preferredCompactColumn == .detail)
		#expect(model.selectedArticle?.html.contains("Keep reading this newsletter") == true)

		// Settings → Free space / incremental sync prune older read bodies on disk,
		// then reload the snapshot. The open story must keep the HTML already in memory.
		_ = try await store.cleanupReadBodies(accountID: accountID, keepingNewest: 1)
		let pruned = try #require(
			try await store.loadSnapshot(accountID: accountID)
				.articlesByCollection[feed.id]?
				.first(where: { $0.id == older.id })
		)
		#expect(pruned.html.isEmpty)

		_ = await model.cleanupOfflineBodies()

		#expect(model.selectedArticleID == older.id)
		#expect(model.preferredCompactColumn == .detail)
		#expect(model.selectedArticle?.html.contains("Keep reading this newsletter") == true)
		#expect(model.allArticles(for: feed).first(where: { $0.id == older.id })?.html.contains("Keep reading this newsletter") == true)
	}

	@Test func snapshotApplyKeepsTheSelectedCollectionWhenItsNavigationRowIsMissing() async throws {
		let session = try makeSession(token: "keep-selected-collection")
		let store = OfflineLibraryStore.inMemory()
		let accountID = session.storageIdentity
		let forYou = ReaderNavigationItem.smart(.forYou)
		let feed = ReaderNavigationItem(
			id: "feed/7",
			title: "Alpha",
			streamID: "feed/7",
			kind: .feed,
			unreadCount: 1,
			parentID: nil,
			feedKey: "alpha",
			iconURL: nil,
			smartSection: nil,
		)
		let refreshedFeed = ReaderNavigationItem(
			id: feed.id,
			title: "Alpha (refreshed)",
			streamID: feed.streamID,
			kind: feed.kind,
			unreadCount: 4,
			parentID: feed.parentID,
			feedKey: feed.feedKey,
			iconURL: feed.iconURL,
			smartSection: feed.smartSection,
		)
		let article = makeArticle(id: "open-feed-article", feedKey: "alpha")
		try await store.saveNavigation(ReaderNavigationState(items: [forYou, feed]), accountID: accountID)
		try await store.saveArticles([article], collectionID: feed.id, accountID: accountID)
		try await store.saveRestoration(
			ReaderRestorationState(
				selectedNavigationID: feed.id,
				selectedArticleIDs: [:],
				sortOrders: [:],
				articleFilters: [:],
				sidebarFilter: ReaderSidebarFilter.all.rawValue,
				expandedFolderIDs: [],
				compactColumn: ReaderRestoredCompactColumn.content,
				readerModes: [:],
				articleScrollOffsets: [:],
			),
			accountID: accountID,
		)

		let model = try makeModel(
			httpClient: MockHTTPClient(shouldFail: true),
			session: session,
			offlineStore: store,
		)
		await model.prepareOfflineLibrary()
		model.select(item: feed)
		model.select(article: article)

		try await store.saveNavigation(ReaderNavigationState(items: [forYou]), accountID: accountID)
		_ = await model.cleanupOfflineBodies()
		#expect(model.selectedNavigationID == feed.id)
		#expect(model.selectedCollection.id == feed.id)
		#expect(model.selectedCollection.title == feed.title)
		#expect(model.preferredCompactColumn == .detail)

		try await store.saveNavigation(ReaderNavigationState(items: [forYou, refreshedFeed]), accountID: accountID)
		_ = await model.cleanupOfflineBodies()
		#expect(model.selectedCollection.title == refreshedFeed.title)
		#expect(model.selectedCollection.unreadCount == refreshedFeed.unreadCount)
	}

	@Test func refreshPreservesOpenArticleWhenCollectionRekeysTheSameLogicalArticle() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled)
		let collection = ReaderNavigationItem.smart(.forYou)
		let initiallyLoaded = makeArticle(id: "recommendation-id", readerId: "stable-reader-id")
		let refreshed = makeArticle(id: "stream-id", readerId: initiallyLoaded.readerId)
		model.setNavigation(ReaderNavigationState(items: [collection]))

		let initialLoad = Task { await model.load(collection: collection, force: true) }
		let initialRequest = await controlled.nextRequest()
		await controlled.resolve(initialRequest, data: try responseData(items: [initiallyLoaded]))
		await initialLoad.value
		model.select(item: collection)
		model.select(article: initiallyLoaded)

		let refresh = Task { await model.load(collection: collection, force: true) }
		let refreshRequest = await controlled.nextRequest()
		await controlled.resolve(refreshRequest, data: try responseData(items: [refreshed]))
		await refresh.value

		#expect(model.selectedArticleID == refreshed.id)
		#expect(model.selectedArticle?.id == refreshed.id)
		#expect(model.preferredCompactColumn == .detail)
		#expect(model.allArticles(for: collection).map(\.id) == [refreshed.id])
	}

	@Test func articleShortcutsFollowTheDisplayedCollectionOrderAndStopAtBoundaries() throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let collection = ReaderNavigationItem.smart(.forYou)
		let otherCollection = ReaderNavigationItem.smart(.unread)
		let first = makeArticle(id: "first", receivedAt: 1)
		let middle = makeArticle(id: "middle", receivedAt: 2)
		let last = makeArticle(id: "last", receivedAt: 3)
		let unrelated = makeArticle(id: "unrelated", receivedAt: 4)

		model.setNavigation(ReaderNavigationState(items: [collection, otherCollection]))
		model.setSortOrder(.oldest, for: collection)
		model.setArticles([last, first, middle], for: collection)
		model.setArticles([unrelated], for: otherCollection)
		model.select(item: collection)
		model.select(article: middle)

		#expect(model.navigateArticle(.next)?.id == "last")
		#expect(model.selectedArticleID == "last")
		#expect(model.navigateArticle(.next) == nil)
		#expect(model.selectedArticleID == "last")
		#expect(model.navigateArticle(.previous)?.id == "middle")
		#expect(model.navigateArticle(.previous)?.id == "first")
		#expect(model.navigateArticle(.previous) == nil)
		#expect(model.selectedArticleID == "first")
	}

	@Test func articleShortcutsContinueAfterTheOpenStoryIsMarkedReadInTheUnreadFilter() async throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let collection = ReaderNavigationItem.smart(.unread)
		let first = makeArticle(id: "first", receivedAt: 1)
		let middle = makeArticle(id: "middle", receivedAt: 2)
		let last = makeArticle(id: "last", receivedAt: 3)

		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.setSortOrder(.oldest, for: collection)
		model.setArticles([first, middle, last], for: collection)
		model.select(item: collection)
		model.setArticleFilter(.unread, for: collection)
		model.select(article: first)

		await model.recordExplicitOpen(for: first)

		// The read story stays in place until the list is deliberately re-filtered.
		#expect(model.articles(for: collection).map(\.id) == [first.id, middle.id, last.id])
		#expect(model.articles(for: collection).first?.isRead == true)
		#expect(model.selectedArticleID == first.id)
		#expect(model.canNavigateArticle(.next))
		#expect(model.navigateArticle(.next)?.id == middle.id)
		#expect(model.selectedArticleID == middle.id)

		await model.setRead(middle, read: true)

		#expect(model.articles(for: collection).map(\.id) == [first.id, middle.id, last.id])
		#expect(model.navigateArticle(.next)?.id == last.id)
		#expect(model.navigateArticle(.next) == nil)
		#expect(model.selectedArticleID == last.id)
		#expect(model.navigateArticle(.previous)?.id == middle.id)

		model.setArticleFilter(.all, for: collection)
		model.setArticleFilter(.unread, for: collection)
		#expect(model.articles(for: collection).map(\.id) == [last.id])
	}

	@Test func articleShortcutsSkipAStoryHiddenByTheReadFilter() async throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let collection = ReaderNavigationItem.smart(.today)
		let day = ReaderLocalDayBounds.localDay(containing: .now).start
		let first = makeArticle(id: "first", isRead: true, receivedDate: day.addingTimeInterval(1))
		let middle = makeArticle(id: "middle", isRead: true, receivedDate: day.addingTimeInterval(2))
		let last = makeArticle(id: "last", isRead: true, receivedDate: day.addingTimeInterval(3))

		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.setSortOrder(.oldest, for: collection)
		model.setArticles([first, middle, last], for: collection)
		model.select(item: collection)
		model.setArticleFilter(.read, for: collection)
		model.select(article: middle)

		await model.setRead(middle, read: false)

		// The story marked unread stays in place until the list is re-filtered.
		#expect(model.articles(for: collection).map(\.id) == [first.id, middle.id, last.id])
		#expect(model.navigateArticle(.next)?.id == last.id)
		#expect(model.navigateArticle(.previous)?.id == middle.id)

		model.setArticleFilter(.all, for: collection)
		model.setArticleFilter(.read, for: collection)
		model.select(article: last)

		#expect(model.articles(for: collection).map(\.id) == [first.id, last.id])
		#expect(model.navigateArticle(.previous)?.id == first.id)
	}

	@Test func articleShortcutsFollowVisibleLibrarySearchResultsAcrossCollections() async throws {
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: MockHTTPClient(), offlineStore: store)
		let collection = ReaderNavigationItem.smart(.forYou)
		let otherCollection = ReaderNavigationItem.smart(.unread)
		let current = makeArticle(id: "current", receivedAt: 1)
		let other = makeArticle(id: "other", receivedAt: 2)
		let accountID = try #require(model.session?.storageIdentity)

		model.setNavigation(ReaderNavigationState(items: [collection, otherCollection]))
		model.setSortOrder(.oldest, for: collection)
		model.setArticles([current], for: collection)
		model.setArticles([other], for: otherCollection)
		try await store.saveArticles([current], collectionID: collection.id, accountID: accountID)
		try await store.saveArticles([other], collectionID: otherCollection.id, accountID: accountID)
		model.select(item: collection)
		model.select(article: current)

		await model.searchArticles(query: "Story", scope: .library, in: collection)

		#expect(model.searchResults.map(\.id) == [current.id, other.id])
		model.select(item: otherCollection)
		model.select(article: current)
		#expect(model.navigateArticle(.next)?.id == other.id)
		#expect(model.selectedArticleID == other.id)
	}

		@Test func searchResultsHonorTheCurrentReadFilter() async throws {
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: MockHTTPClient(), offlineStore: store)
		let collection = ReaderNavigationItem.smart(.unread)
		let unreadHit = makeArticle(id: "unread-hit", isRead: false, receivedAt: 1)
		let readHit = makeArticle(id: "read-hit", isRead: true, receivedAt: 2)
		let accountID = try #require(model.session?.storageIdentity)

		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.setSortOrder(.oldest, for: collection)
		model.setArticles([unreadHit, readHit], for: collection)
		try await store.saveArticles([unreadHit, readHit], collectionID: collection.id, accountID: accountID)
		model.select(item: collection)

		#expect(model.articleFilter == .unread)
		await model.searchArticles(query: "Story", scope: .collection, in: collection)

		#expect(model.searchResults.map(\.id) == [unreadHit.id, readHit.id])
		#expect(model.displayedSearchResults.map(\.id) == [unreadHit.id])
		#expect(model.isSearchFilterEmpty == false)

		model.articleFilter = .read
		#expect(model.displayedSearchResults.map(\.id) == [readHit.id])
		#expect(model.isSearchFilterEmpty == false)

		model.articleFilter = .all
		#expect(model.displayedSearchResults.map(\.id) == [unreadHit.id, readHit.id])
		#expect(model.isSearchFilterEmpty == false)
	}

	@Test func searchFilterEmptyWhenEveryHitIsHiddenByTheReadFilter() async throws {
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: MockHTTPClient(), offlineStore: store)
		let collection = ReaderNavigationItem.smart(.today)
		let readHit = makeArticle(id: "read-only-hit", isRead: true)
		let accountID = try #require(model.session?.storageIdentity)

		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.setArticles([readHit], for: collection)
		try await store.saveArticles([readHit], collectionID: collection.id, accountID: accountID)
		model.select(item: collection)
		model.articleFilter = .unread

		await model.searchArticles(query: "Story", scope: .collection, in: collection)

		#expect(model.searchResults.map(\.id) == [readHit.id])
		#expect(model.displayedSearchResults.isEmpty)
		#expect(model.isSearchFilterEmpty)
	}

	@Test func articleShortcutsSkipSearchHitsHiddenByTheReadFilter() async throws {
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: MockHTTPClient(), offlineStore: store)
		let collection = ReaderNavigationItem.smart(.unread)
		let firstUnread = makeArticle(id: "first-unread", isRead: false, receivedAt: 1)
		let readHit = makeArticle(id: "read-hit", isRead: true, receivedAt: 2)
		let nextUnread = makeArticle(id: "next-unread", isRead: false, receivedAt: 3)
		let accountID = try #require(model.session?.storageIdentity)

		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.setSortOrder(.oldest, for: collection)
		model.setArticles([firstUnread, readHit, nextUnread], for: collection)
		try await store.saveArticles(
			[firstUnread, readHit, nextUnread],
			collectionID: collection.id,
			accountID: accountID,
		)
		model.select(item: collection)
		model.articleFilter = .unread
		model.select(article: firstUnread)

		await model.searchArticles(query: "Story", scope: .collection, in: collection)

		#expect(model.displayedSearchResults.map(\.id) == [firstUnread.id, nextUnread.id])
		#expect(model.navigateArticle(.next)?.id == nextUnread.id)
		#expect(model.selectedArticleID == nextUnread.id)
		#expect(model.navigateArticle(.next) == nil)
		#expect(model.selectedArticleID == nextUnread.id)
	}

	@Test func articleShortcutsKeepCrossLibrarySearchOrderAfterTheMiddleStoryIsMarkedRead() async throws {
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: MockHTTPClient(), offlineStore: store)
		let openCollection = ReaderNavigationItem.smart(.forYou)
		let otherCollection = ReaderNavigationItem.smart(.unread)
		let previous = makeArticle(id: "search-previous", receivedAt: 1)
		let middle = makeArticle(id: "search-middle", receivedAt: 2)
		let next = makeArticle(id: "search-next", receivedAt: 3)
		let accountID = try #require(model.session?.storageIdentity)

		model.setNavigation(ReaderNavigationState(items: [openCollection, otherCollection]))
		model.setSortOrder(.oldest, for: openCollection)
		model.setArticles([middle], for: openCollection)
		model.setArticles([previous, next], for: otherCollection)
		try await store.saveArticles([middle], collectionID: openCollection.id, accountID: accountID)
		try await store.saveArticles([previous, next], collectionID: otherCollection.id, accountID: accountID)
		model.select(item: openCollection)
		model.setArticleFilter(.unread, for: openCollection)
		model.select(article: middle)

		await model.searchArticles(query: "Story", scope: .library, in: openCollection)
		#expect(model.searchResults.map(\.id) == [previous.id, middle.id, next.id])

		await model.setRead(middle, read: true)

		// The read result stays in place until the search changes.
		#expect(model.displayedSearchResults.map(\.id) == [previous.id, middle.id, next.id])
		#expect(model.displayedSearchResults[1].isRead)
		#expect(model.navigateArticle(.previous, from: middle)?.id == previous.id)
		#expect(model.navigateArticle(.next, from: middle)?.id == next.id)
	}

	@Test func changingSortReordersActiveSearchResultsAndArticleShortcuts() async throws {
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: MockHTTPClient(), offlineStore: store)
		let collection = ReaderNavigationItem.smart(.today)
		let day = ReaderLocalDayBounds.localDay(containing: .now).start
		let olderHigh = makeArticle(id: "older-high", score: 90, receivedDate: day.addingTimeInterval(1))
		let newerLow = makeArticle(id: "newer-low", score: 10, receivedDate: day.addingTimeInterval(2))
		let accountID = try #require(model.session?.storageIdentity)

		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.setSortOrder(.oldest, for: collection)
		model.setArticles([newerLow, olderHigh], for: collection)
		try await store.saveArticles([olderHigh, newerLow], collectionID: collection.id, accountID: accountID)
		model.select(item: collection)

		await model.searchArticles(query: "Story", scope: .collection, in: collection)

		#expect(model.searchResults.map(\.id) == [olderHigh.id, newerLow.id])
		#expect(model.articles(for: collection).map(\.id) == [olderHigh.id, newerLow.id])

		model.setSortOrder(.newest, for: collection)

		#expect(model.searchResults.map(\.id) == [newerLow.id, olderHigh.id])
		#expect(model.articles(for: collection).map(\.id) == [newerLow.id, olderHigh.id])

		model.select(article: newerLow)
		#expect(model.navigateArticle(.next)?.id == olderHigh.id)
		#expect(model.navigateArticle(.next) == nil)
		#expect(model.navigateArticle(.previous)?.id == newerLow.id)

		model.setSortOrder(.score, for: collection)
		#expect(model.searchResults.map(\.id) == [olderHigh.id, newerLow.id])
		model.select(article: olderHigh)
		#expect(model.navigateArticle(.next)?.id == newerLow.id)
	}

	@Test func changingSortOnAnotherCollectionLeavesSearchOrderAlone() async throws {
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: MockHTTPClient(), offlineStore: store)
		let collection = ReaderNavigationItem.smart(.today)
		let otherCollection = ReaderNavigationItem.smart(.unread)
		let older = makeArticle(id: "older", receivedAt: 1)
		let newer = makeArticle(id: "newer", receivedAt: 2)
		let accountID = try #require(model.session?.storageIdentity)

		model.setNavigation(ReaderNavigationState(items: [collection, otherCollection]))
		model.setSortOrder(.oldest, for: collection)
		model.setSortOrder(.oldest, for: otherCollection)
		model.setArticles([older, newer], for: collection)
		model.setArticles([newer], for: otherCollection)
		try await store.saveArticles([older, newer], collectionID: collection.id, accountID: accountID)
		model.select(item: collection)

		await model.searchArticles(query: "Story", scope: .collection, in: collection)

		#expect(model.searchResults.map(\.id) == [older.id, newer.id])

		model.setSortOrder(.newest, for: otherCollection)

		#expect(model.searchResults.map(\.id) == [older.id, newer.id])
		#expect(model.sortOrder(for: collection) == .oldest)
	}

	@Test func markingReadDuringSearchUpdatesTheVisibleSearchRow() async throws {
		let controlled = ControlledHTTPClient()
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: controlled, offlineStore: store)
		let collection = ReaderNavigationItem.smart(.unread)
		let hit = makeArticle(id: "search-hit", isRead: false)
		let accountID = try #require(model.session?.storageIdentity)

		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.setArticles([hit], for: collection)
		try await store.saveArticles([hit], collectionID: collection.id, accountID: accountID)
		model.select(item: collection)

		await model.searchArticles(query: "Story", scope: .collection, in: collection)
		#expect(model.searchResults.map(\.id) == [hit.id])
		#expect(model.searchResults.first?.isRead == false)

		let mutation = Task { await model.setRead(hit, read: true) }
		let request = await controlled.nextRequest()

		#expect(model.searchResults.first?.isRead == true)
		#expect(model.allArticles(for: collection).isEmpty)

		await controlled.resolve(request)
		await mutation.value
	}

	@Test func starringDuringSearchUpdatesTheVisibleSearchRow() async throws {
		let controlled = ControlledHTTPClient()
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: controlled, offlineStore: store)
		let collection = ReaderNavigationItem.smart(.today)
		let hit = makeArticle(id: "star-hit")
		let accountID = try #require(model.session?.storageIdentity)

		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.setArticles([hit], for: collection)
		try await store.saveArticles([hit], collectionID: collection.id, accountID: accountID)
		model.select(item: collection)

		await model.searchArticles(query: "Story", scope: .collection, in: collection)
		#expect(model.searchResults.first?.isStarred == false)

		let star = Task { await model.setStarred(hit, starred: true) }
		let starRequest = await controlled.nextRequest()
		#expect(model.searchResults.first?.isStarred == true)
		await controlled.resolve(starRequest)
		await star.value

		let starredHit = try #require(model.searchResults.first)
		let unstar = Task { await model.setStarred(starredHit, starred: false) }
		let unstarRequest = await controlled.nextRequest()
		#expect(model.searchResults.first?.isStarred == false)
		await controlled.resolve(unstarRequest)
		await unstar.value
	}

	@Test func markingReadDuringLibrarySearchUpdatesHitsMissingFromTheOpenList() async throws {
		let controlled = ControlledHTTPClient()
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: controlled, offlineStore: store)
		let collection = ReaderNavigationItem.smart(.forYou)
		let otherCollection = ReaderNavigationItem.smart(.unread)
		let openStory = makeArticle(id: "open-story", receivedAt: 1)
		let otherStory = makeArticle(id: "other-story", receivedAt: 2)
		let accountID = try #require(model.session?.storageIdentity)

		model.setNavigation(ReaderNavigationState(items: [collection, otherCollection]))
		model.setSortOrder(.oldest, for: collection)
		model.setArticles([openStory], for: collection)
		model.setArticles([otherStory], for: otherCollection)
		try await store.saveArticles([openStory], collectionID: collection.id, accountID: accountID)
		try await store.saveArticles([otherStory], collectionID: otherCollection.id, accountID: accountID)
		model.select(item: collection)

		await model.searchArticles(query: "Story", scope: .library, in: collection)
		#expect(model.searchResults.map(\.id) == [openStory.id, otherStory.id])

		let mutation = Task { await model.setRead(otherStory, read: true) }
		let request = await controlled.nextRequest()

		#expect(model.searchResults.first { $0.id == otherStory.id }?.isRead == true)
		#expect(model.allArticles(for: otherCollection).isEmpty)
		#expect(model.searchResults.first { $0.id == openStory.id }?.isRead == false)

		await controlled.resolve(request)
		await mutation.value
	}

	@Test func markAllAsReadDuringSearchUpdatesMatchingHits() async throws {
		let controlled = ControlledHTTPClient()
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: controlled, offlineStore: store)
		let collection = ReaderNavigationItem.smart(.unread)
		let first = makeArticle(id: "first-hit", receivedAt: 1)
		let second = makeArticle(id: "second-hit", receivedAt: 2)
		let accountID = try #require(model.session?.storageIdentity)

		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.setArticles([first, second], for: collection)
		try await store.saveArticles([first, second], collectionID: collection.id, accountID: accountID)
		model.select(item: collection)

		await model.searchArticles(query: "Story", scope: .collection, in: collection)
		#expect(model.searchResults.allSatisfy { $0.isRead == false })

		let mutation = Task { await model.markAllStoriesAsRead(in: collection) }
		let request = await controlled.nextRequest()

		#expect(model.searchResults.map(\.isRead) == [true, true])

		await controlled.resolve(request)
		await mutation.value
	}

		@Test func returningFromACompactArticleKeepsTheActiveLibrarySearch() async throws {
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: MockHTTPClient(), offlineStore: store)
		let collection = ReaderNavigationItem.smart(.forYou)
		let hit = makeArticle(id: "search-hit")
		let other = makeArticle(id: "other-story")
		let accountID = try #require(model.session?.storageIdentity)

		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.setArticles([hit, other], for: collection)
		try await store.saveArticles([hit, other], collectionID: collection.id, accountID: accountID)
		model.select(item: collection)
		await model.searchArticles(query: "search-hit", scope: .collection, in: collection)

		#expect(model.searchResults.map(\.id) == [hit.id])
		model.select(article: hit)
		#expect(model.preferredCompactColumn == .detail)
		#expect(model.searchResults.map(\.id) == [hit.id])
		model.showFeedColumn()
		#expect(model.preferredCompactColumn == .content)
		#expect(model.searchResults.map(\.id) == [hit.id])
	}

	@Test func mutingOnlyRemovesThatSourceFromForYou() async throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let feed = ReaderNavigationItem(id: "feed/7", title: "Daily", streamID: "feed/7", kind: .feed,
			unreadCount: 2, parentID: nil, feedKey: "daily", iconURL: nil, smartSection: nil)
		model.setNavigation(ReaderNavigationState(items: [feed, .smart(.forYou, unreadCount: 3), .smart(.unread, unreadCount: 3)]))
		let story = makeArticle(id: "first")
		let other = makeArticle(id: "second")
		let third = makeArticle(id: "third", feedKey: "weekly")
		model.setArticles([story, other, third], for: .forYou)
		model.setArticles([story, other, third], for: .unread)
		model.select(section: .forYou)
		model.select(article: other)

		await model.recordPreference(.muteSource, for: makeArticle(id: "first", feedKey: "feed/7"))

		#expect(model.articles(for: .forYou).map(\.id) == [third.id])
		#expect(model.articles(for: .unread).count == 3)
		#expect(model.selectedArticleID == nil)
	}

	@Test func notInterestedRemovesAndClearsForYouSelectionButKeepsUnread() async throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let article = makeArticle(id: "shared")
		model.setArticles([article], for: .forYou)
		model.setArticles([article], for: .unread)
		model.select(section: .forYou)
		model.select(article: article)

		await model.recordPreference(.notInterested, for: article)

		#expect(model.articles(for: .forYou).isEmpty)
		#expect(model.articles(for: .unread).map(\.id) == [article.id])
		#expect(model.selectedArticleID == nil)
		#expect(model.preferredCompactColumn == .content)
	}

	@Test func markingUnreadInsertsIntoLoadedUnreadCacheInNewestOrder() async throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let dayStart = ReaderLocalDayBounds.localDay(containing: .now).start
		let older = makeArticle(id: "already-unread", receivedDate: dayStart.addingTimeInterval(60))
		let article = makeArticle(id: "from-feed", isRead: true, receivedDate: dayStart.addingTimeInterval(120))
		model.setArticles([older], for: .unread)
		model.setArticles([article], for: .today)

		await model.setRead(article, read: false)

		#expect(model.allArticles(for: .today).first?.isRead == false)
		#expect(model.allArticles(for: .unread).map(\.id) == ["from-feed", "already-unread"])
		#expect(model.allArticles(for: .unread).allSatisfy { $0.isRead == false })
		#expect(model.articles(for: .unread).map(\.id) == ["from-feed", "already-unread"])
	}

	@Test func markingUnreadOnEmptyLoadedUnreadShowsTheStory() async throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let dayStart = ReaderLocalDayBounds.localDay(containing: .now).start
		let article = makeArticle(id: "from-feed", isRead: true, receivedDate: dayStart.addingTimeInterval(60))
		model.setArticles([], for: .unread)
		model.setArticles([article], for: .today)
		model.select(section: .today)

		await model.setRead(article, read: false)
		model.select(section: .unread)

		#expect(model.allArticles(for: .unread).map(\.id) == ["from-feed"])
		#expect(model.articles(for: .unread).map(\.id) == ["from-feed"])
	}

	@Test func markingUnreadDoesNotCreateUnreadCacheBeforeThatCollectionLoads() async throws {
		let mock = PaginationHTTPClient(streamID: "user/-/state/com.google/reading-list")
		let model = try makeModel(httpClient: mock)
		let dayStart = ReaderLocalDayBounds.localDay(containing: .now).start
		let article = makeArticle(id: "from-feed", isRead: true, receivedDate: dayStart.addingTimeInterval(60))
		model.setArticles([article], for: .today)

		await model.setRead(article, read: false)
		await model.load(section: .unread)

		#expect(model.allArticles(for: .today).first?.isRead == false)
		#expect(model.allArticles(for: .unread).map(\.id) == ["newest", "middle"])
	}

	@Test func markingUnreadFromAnotherListKeepsThatListSelected() async throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let dayStart = ReaderLocalDayBounds.localDay(containing: .now).start
		let article = makeArticle(id: "shared", isRead: true, receivedDate: dayStart.addingTimeInterval(60))
		model.setArticles([], for: .unread)
		model.setArticles([article], for: .today)
		model.select(section: .today)
		model.select(article: article)

		await model.setRead(article, read: false)

		#expect(model.allArticles(for: .unread).map(\.id) == ["shared"])
		#expect(model.allArticles(for: .today).first?.isRead == false)
		#expect(model.selectedArticleID == article.id)
		#expect(model.preferredCompactColumn == .detail)
	}

	@Test func markingReadRemovesUnreadAliasesPersistsSelectionAndRestoresOneRowOnUnread() async throws {
		let previousSnapshot = PigeonWidgetSnapshot.load()
		defer { previousSnapshot.save() }
		let store = OfflineLibraryStore.inMemory()
		let session = try makeSession(token: "unread-identity")
		let model = try makeModel(
			httpClient: MockHTTPClient(statusCode: 500),
			session: session,
			offlineStore: store,
		)
		let dayStart = ReaderLocalDayBounds.localDay(containing: .now).start
		let canonical = makeArticle(
			id: "canonical",
			readerId: "reader-canonical",
			receivedDate: dayStart.addingTimeInterval(120),
		)
		let alias = makeArticle(
			id: "greader-copy",
			readerId: canonical.id,
			receivedDate: dayStart.addingTimeInterval(60),
		)
		let unread = ReaderNavigationItem.smart(.unread, unreadCount: 2)
		let today = ReaderNavigationItem.smart(.today, unreadCount: 2)
		model.setNavigation(ReaderNavigationState(items: [unread, today]))
		model.setArticles([canonical, alias], for: unread)
		model.setArticles([canonical], for: today)
		model.select(section: .unread)
		model.select(article: canonical)
		#expect(model.selectedArticleID == canonical.id)
		#expect(model.preferredCompactColumn == .detail)

		await model.setRead(canonical, read: true)

		#expect(model.allArticles(for: .unread).isEmpty)
		#expect(model.selectedArticleID == canonical.id)
		#expect(model.selectedArticle?.isRead == true)
		#expect(model.preferredCompactColumn == .detail)
		let readSnapshot = try await store.loadSnapshot(accountID: session.storageIdentity)
		#expect((readSnapshot.articlesByCollection[unread.id] ?? []).isEmpty)

		await model.setRead(canonical, read: false)
		await model.setRead(canonical, read: false)

		#expect(model.allArticles(for: .unread).map(\.id) == [canonical.id])
		#expect(model.allArticles(for: .unread).allSatisfy { $0.isRead == false })
		let unreadSnapshot = try await store.loadSnapshot(accountID: session.storageIdentity)
		#expect(unreadSnapshot.articlesByCollection[unread.id]?.map(\.id) == [canonical.id])
		#expect(unreadSnapshot.articlesByCollection[unread.id]?.allSatisfy { $0.isRead == false } == true)
	}

	@Test func widgetSnapshotDeduplicatesRecommendationAliasesAcrossRecentForYouAndUnreadFallback() throws {
		let previousSnapshot = PigeonWidgetSnapshot.load()
		defer { previousSnapshot.save() }
		let model = try makeModel(httpClient: MockHTTPClient())
		let dayStart = ReaderLocalDayBounds.localDay(containing: .now).start
		let canonical = makeArticle(
			id: "canonical",
			isStarred: true,
			readerId: "reader-canonical",
			receivedDate: dayStart.addingTimeInterval(120),
		)
		let alias = makeArticle(
			id: "greader-copy",
			isStarred: true,
			readerId: canonical.id,
			receivedDate: dayStart.addingTimeInterval(60),
		)
		model.setNavigation(ReaderNavigationState(items: [
			ReaderNavigationItem.smart(.today),
			ReaderNavigationItem.smart(.forYou),
		]))
		model.setArticles([canonical, alias], for: .today)
		model.setArticles([canonical, alias], for: .forYou)
		model.setArticles([canonical, alias], for: .starred)

		let snapshot = model.makeWidgetSnapshot()

		#expect(snapshot.recent.map(\.id) == [canonical.id])
		#expect(snapshot.forYou.map(\.id) == [canonical.id])
		#expect(snapshot.unreadCount == 1)
		#expect(snapshot.starredCount == 1)
	}

	@Test func undoingMarkAllOnTodayInsertsMissingStoriesIntoLoadedUnread() async throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let dayStart = ReaderLocalDayBounds.localDay(containing: .now).start
		let alreadyUnread = makeArticle(id: "already-unread", receivedDate: dayStart.addingTimeInterval(60))
		let fromToday = makeArticle(id: "from-today", receivedDate: dayStart.addingTimeInterval(120))
		let today = ReaderNavigationItem.smart(.today, unreadCount: 1)
		model.setNavigation(ReaderNavigationState(items: [
			ReaderNavigationItem.smart(.unread, unreadCount: 1),
			today,
		]))
		model.setArticles([alreadyUnread], for: .unread)
		model.setArticles([fromToday], for: today)
		model.select(item: today)

		await model.markAllStoriesAsRead(in: today)
		#expect(model.allArticles(for: .unread).map(\.id) == ["already-unread"])
		#expect(model.allArticles(for: .unread).first?.isRead == false)
		#expect(model.allArticles(for: today).first?.isRead == true)

		await model.undoLastBulkRead()

		#expect(model.allArticles(for: .unread).map(\.id) == ["from-today", "already-unread"])
		#expect(model.allArticles(for: .unread).allSatisfy { $0.isRead == false })
		#expect(model.allArticles(for: today).first?.isRead == false)
	}

	@Test func failedMarkUnreadKeepsUnreadMembershipQueued() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled)
		let dayStart = ReaderLocalDayBounds.localDay(containing: .now).start
		let existing = makeArticle(id: "already-unread", receivedDate: dayStart.addingTimeInterval(60))
		let article = makeArticle(id: "from-feed", isRead: true, receivedDate: dayStart.addingTimeInterval(120))
		model.setArticles([existing], for: .unread)
		model.setArticles([article], for: .today)

		let mutation = Task { await model.setRead(article, read: false) }
		let request = await controlled.nextRequest()
		#expect(model.allArticles(for: .unread).map(\.id) == ["from-feed", "already-unread"])

		await controlled.resolve(request, statusCode: 500)
		await mutation.value

		#expect(model.allArticles(for: .unread).map(\.id) == ["from-feed", "already-unread"])
		#expect(model.allArticles(for: .today).first?.isRead == false)
		#expect(model.offlineStorageStats.pendingMutationCount == 1)
		#expect(model.isOffline == false)
	}

	@Test func starringInsertsIntoLoadedStarredCacheInNewestOrder() async throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let older = makeArticle(id: "already-starred", isStarred: true, receivedAt: 1_786_272_000)
		let article = makeArticle(id: "from-feed", receivedAt: 1_786_272_100)
		model.setArticles([older], for: .starred)
		model.setArticles([article], for: .forYou)

		await model.setStarred(article, starred: true)

		#expect(model.allArticles(for: .forYou).first?.isStarred == true)
		#expect(model.allArticles(for: .starred).map(\.id) == ["from-feed", "already-starred"])
		#expect(model.allArticles(for: .starred).allSatisfy { $0.isStarred })
		#expect(model.articles(for: .starred).map(\.id) == ["from-feed", "already-starred"])
	}

	@Test func starringAnEmptyLoadedStarredCollectionShowsTheNewStory() async throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let article = makeArticle(id: "from-feed")
		model.setArticles([], for: .starred)
		model.setArticles([article], for: .forYou)
		model.select(section: .forYou)

		await model.setStarred(article, starred: true)
		model.select(section: .starred)

		#expect(model.allArticles(for: .starred).map(\.id) == ["from-feed"])
		#expect(model.articles(for: .starred).map(\.id) == ["from-feed"])
	}

	@Test func starringDoesNotCreateStarredCacheBeforeThatCollectionLoads() async throws {
		let mock = PaginationHTTPClient(streamID: "user/-/state/com.google/starred")
		let model = try makeModel(httpClient: mock)
		let article = makeArticle(id: "from-feed")
		model.setArticles([article], for: .forYou)

		await model.setStarred(article, starred: true)
		await model.load(section: .starred)

		#expect(model.allArticles(for: .forYou).first?.isStarred == true)
		#expect(model.allArticles(for: .starred).map(\.id) == ["newest", "middle"])
	}

	@Test func unstarringRemovesTheStoryFromStarredAndClosesItIfOpen() async throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let kept = makeArticle(id: "kept", isStarred: true)
		let removed = makeArticle(id: "removed", isStarred: true)
		model.setArticles([kept, removed], for: .starred)
		model.setArticles([removed], for: .forYou)
		model.select(section: .starred)
		model.select(article: removed)

		await model.setStarred(removed, starred: false)

		#expect(model.allArticles(for: .starred).map(\.id) == ["kept"])
		#expect(model.allArticles(for: .forYou).first?.isStarred == false)
		#expect(model.selectedArticleID == nil)
		#expect(model.preferredCompactColumn == .content)
	}

	@Test func unstarringFromAnotherListDropsTheLoadedStarredRow() async throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let day = ReaderLocalDayBounds.localDay(containing: .now).start
		let article = makeArticle(id: "shared", isStarred: true, receivedDate: day.addingTimeInterval(60))
		model.setArticles([article], for: .starred)
		model.setArticles([article], for: .today)
		model.select(section: .today)
		model.select(article: article)

		await model.setStarred(article, starred: false)

		#expect(model.allArticles(for: .starred).isEmpty)
		#expect(model.allArticles(for: .today).first?.isStarred == false)
		#expect(model.selectedArticleID == article.id)
		#expect(model.preferredCompactColumn == .detail)
	}

	@Test func notInterestedFromTodayDropsTheStoryFromALoadedForYouCache() async throws {
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: MockHTTPClient(), offlineStore: store)
		let day = ReaderLocalDayBounds.localDay(containing: .now).start
		let article = makeArticle(id: "shared", receivedDate: day.addingTimeInterval(60))
		model.setNavigation(
			ReaderNavigationState(items: [
				.smart(.forYou, unreadCount: 1),
				.smart(.today, unreadCount: 1),
			])
		)
		model.setArticles([article], for: .forYou)
		model.setArticles([article], for: .today)
		model.select(section: .today)
		model.select(article: article)

		await model.recordPreference(.notInterested, for: article)

		#expect(model.allArticles(for: .forYou).isEmpty)
		#expect(model.articles(for: .today).map(\.id) == [article.id])
		#expect(model.selectedArticleID == article.id)
		#expect(model.preferredCompactColumn == .detail)
		#expect(model.navigation.item(withID: ReaderSection.forYou.rawValue)?.unreadCount == 0)
		let accountID = try #require(model.session?.storageIdentity)
		let snapshot = try await store.loadSnapshot(accountID: accountID)
		#expect((snapshot.articlesByCollection[ReaderSection.forYou.rawValue] ?? []).isEmpty)
	}

	@Test func failedStarKeepsStarredMembershipQueued() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled)
		let existing = makeArticle(id: "already-starred", isStarred: true, receivedAt: 1_786_272_000)
		let article = makeArticle(id: "from-feed", receivedAt: 1_786_272_100)
		model.setArticles([existing], for: .starred)
		model.setArticles([article], for: .forYou)

		let mutation = Task { await model.setStarred(article, starred: true) }
		let request = await controlled.nextRequest()
		#expect(model.allArticles(for: .starred).map(\.id) == ["from-feed", "already-starred"])

		await controlled.resolve(request, statusCode: 500)
		await mutation.value

		#expect(model.allArticles(for: .starred).map(\.id) == ["from-feed", "already-starred"])
		#expect(model.allArticles(for: .forYou).first?.isStarred == true)
		#expect(model.offlineStorageStats.pendingMutationCount == 1)
		#expect(model.isOffline == false)
	}

	@Test func notInterestedFromAFeedDropsForYouStoryWithADifferentItemID() async throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let readerId = "tag:google.com,2005:reader/item/0000000000000001"
		let forYouArticle = makeArticle(id: "item-uuid", readerId: readerId)
		let feedArticle = makeArticle(id: readerId, feedKey: "feed/7", readerId: readerId)
		let feed = ReaderNavigationItem(
			id: "feed/7",
			title: "Alpha",
			streamID: "feed/7",
			kind: .feed,
			unreadCount: 1,
			parentID: nil,
			feedKey: "alpha",
			iconURL: nil,
			smartSection: nil,
		)
		model.setNavigation(
			ReaderNavigationState(items: [
				.smart(.forYou, unreadCount: 1),
				feed,
			])
		)
		model.setArticles([forYouArticle], for: .forYou)
		model.setArticles([feedArticle], for: feed)
		model.select(item: feed)
		model.select(article: feedArticle)

		await model.recordPreference(.notInterested, for: feedArticle)

		#expect(model.allArticles(for: .forYou).isEmpty)
		#expect(model.articles(for: feed).map(\.id) == [feedArticle.id])
		#expect(model.selectedArticleID == feedArticle.id)
		#expect(model.preferredCompactColumn == .detail)
	}

	@Test func notInterestedDoesNotCreateForYouCacheBeforeThatCollectionLoads() async throws {
		let store = OfflineLibraryStore.inMemory()
		let session = try makeSession(token: "not-interested-no-foryou-cache")
		let persistedForYou = makeArticle(id: "cached-for-you")
		let todayArticle = makeArticle(id: "from-today")
		try await store.saveArticles(
			[persistedForYou],
			collectionID: ReaderSection.forYou.rawValue,
			accountID: session.storageIdentity,
		)
		let model = try makeModel(httpClient: MockHTTPClient(), session: session, offlineStore: store)
		model.setArticles([todayArticle], for: .today)
		model.select(section: .today)

		await model.recordPreference(.notInterested, for: todayArticle)

		#expect(model.allArticles(for: .forYou).isEmpty)
		let snapshot = try await store.loadSnapshot(accountID: session.storageIdentity)
		#expect(snapshot.articlesByCollection[ReaderSection.forYou.rawValue]?.map(\.id) == [persistedForYou.id])
	}

	@Test func failedNotInterestedFromTodayKeepsForYouRemovalQueued() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled)
		let day = ReaderLocalDayBounds.localDay(containing: .now).start
		let article = makeArticle(id: "shared", receivedDate: day.addingTimeInterval(60))
		model.setArticles([article], for: .forYou)
		model.setArticles([article], for: .today)
		model.select(section: .today)
		model.select(article: article)

		let mutation = Task { await model.recordPreference(.notInterested, for: article) }
		let request = await controlled.nextRequest()
		#expect(model.allArticles(for: .forYou).isEmpty)

		await controlled.resolve(request, statusCode: 500)
		await mutation.value

		#expect(model.allArticles(for: .forYou).isEmpty)
		#expect(model.articles(for: .today).map(\.id) == [article.id])
		#expect(model.selectedArticleID == article.id)
		#expect(model.preferredCompactColumn == .detail)
		#expect(model.offlineStorageStats.pendingMutationCount == 1)
	}

	@Test func offlineReadStaysOptimisticAndQueuedWhenRequestFails() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled)
		let article = makeArticle(id: "shared", isRead: false)
		model.setArticles([article], for: .forYou)
		model.setArticles([article], for: .starred)

		let mutation = Task { await model.setRead(article, read: true) }
		let request = await controlled.nextRequest()

		#expect(model.allArticles(for: .forYou).first?.isRead == true)
		#expect(model.allArticles(for: .starred).first?.isRead == true)

		await controlled.resolve(request, statusCode: 500)
		await mutation.value

		#expect(model.allArticles(for: .forYou).first?.isRead == true)
		#expect(model.allArticles(for: .starred).first?.isRead == true)
		#expect(model.offlineStorageStats.pendingMutationCount == 1)
		#expect(model.isOffline == false)
	}

	@Test func cachedLibraryAndReadingPositionRestoreBeforeAnOfflineRefreshFails() async throws {
		let baseURL = try #require(URL(string: "https://pigeon.test"))
		let session = PigeonSession(baseURL: baseURL, token: "offline-account")
		let store = OfflineLibraryStore.inMemory()
		let article = makeArticle(id: "cached-article", isRead: true)
		let navigation = ReaderNavigationState(
			items: [.smart(.forYou, unreadCount: 1)],
			expandedFolderIDs: [],
		)
		let restoration = ReaderRestorationState(
			selectedNavigationID: ReaderSection.forYou.rawValue,
			selectedArticleIDs: [ReaderSection.forYou.rawValue: article.id],
			sortOrders: [ReaderSection.forYou.rawValue: ArticleSortOrder.oldest.rawValue],
			articleFilters: [ReaderSection.forYou.rawValue: ReaderArticleFilter.read.rawValue],
			sidebarFilter: ReaderSidebarFilter.unread.rawValue,
			expandedFolderIDs: [],
			compactColumn: .detail,
			readerModes: [article.feedKey: ReaderMode.readerView.rawValue],
			articleScrollOffsets: [article.id: 0.72],
		)
		try await store.beginFullRebuild(accountID: session.storageIdentity, at: Date(timeIntervalSince1970: 1_000))
		try await store.apply(
			IncrementalSyncPage(cursor: "warm-cursor", hasMore: false, changes: []),
			accountID: session.storageIdentity,
		)
		try await store.saveNavigation(navigation, accountID: session.storageIdentity)
		try await store.finishSynchronization(accountID: session.storageIdentity, at: Date(timeIntervalSince1970: 1_001))
		try await store.saveArticles([article], collectionID: ReaderSection.forYou.rawValue, accountID: session.storageIdentity)
		try await store.saveRestoration(restoration, accountID: session.storageIdentity)
		let model = try makeModel(
			httpClient: MockHTTPClient(shouldFail: true),
			session: session,
			offlineStore: store,
		)

		await model.prepareOfflineLibrary()
		#expect(model.isOffline)
		#expect(model.articles(for: .forYou).map(\.id) == [article.id])
		#expect(model.selectedNavigationID == ReaderSection.forYou.rawValue)
		#expect(model.selectedArticleID == nil)
		#expect(model.readerMode(for: article.feedKey) == .readerView)
		#expect(model.articleScrollOffset(for: article.id) == 0.72)
		#expect(model.sortOrder(for: .forYou) == .oldest)
		#expect(model.articleFilter(for: .forYou) == .read)
		#expect(model.sidebarFilter == .unread)
		#expect(model.preferredCompactColumn == .sidebar)

		model.showFeedColumn()
		#expect(model.preferredCompactColumn == .content)
		#expect(model.selectedArticleID == nil)

		_ = await model.cleanupOfflineBodies()
		#expect(model.preferredCompactColumn == .content)
		#expect(model.selectedArticleID == nil)
	}

	@Test func serverSyncFailureSurfacesAnErrorWithoutShowingOffline() async throws {
		let model = try makeModel(
			httpClient: MockHTTPClient(responseData: Data("server unavailable".utf8), statusCode: 503)
		)

		await model.prepareOfflineLibrary()

		#expect(model.isOffline == false)
		#expect(model.errorMessage != nil)
	}

	@Test func connectivitySyncFailureStillShowsOffline() async throws {
		let model = try makeModel(
			httpClient: MockHTTPClient(failure: URLError(.notConnectedToInternet))
		)

		await model.prepareOfflineLibrary()

		#expect(model.isOffline)
		#expect(model.errorMessage == URLError(.notConnectedToInternet).localizedDescription)
	}

	@Test(.timeLimit(.minutes(1))) func failedMutationReplayStillLoadsTheColdCollectionAndPreservesReadIntent() async throws {
		let session = try makeSession(token: "failed-mutation-replay-launch")
		let store = OfflineLibraryStore.inMemory()
		let mutation = OfflineMutation(
			id: "queued-read",
			kind: .setRead,
			itemIds: ["queued-reader-id"],
			value: true,
			scope: .single,
		)
		try await store.enqueue(mutation, accountID: session.storageIdentity)

		let httpClient = MutationReplayFailureHTTPClient()
		let model = try makeModel(
			httpClient: httpClient,
			session: session,
			offlineStore: store,
		)

		await model.prepareOfflineLibrary()

		#expect(model.allArticles(for: .forYou).map(\.id) == ["launch-article", "launch-visible"])
		#expect(model.allArticles(for: .forYou).first?.isRead == true)
		#expect(model.articles(for: .forYou).map(\.id) == ["launch-visible"])
		#expect(model.offlineStorageStats.pendingMutationCount == 1)
		#expect(model.offlineLibraryStatus == .offline)
		#expect(await httpClient.paths().contains("/api/v1/mutations"))
		#expect(await httpClient.paths().contains("/api/v1/recommendations"))
		#expect(try await store.pendingMutations(accountID: session.storageIdentity, limit: 100).map(\.mutation.id) == [mutation.id])
	}

	@Test(.timeLimit(.minutes(1))) func serverMutationReplayFailureStillLoadsTodayAndPreservesStarIntent() async throws {
		let session = try makeSession(token: "server-failed-mutation-replay-today")
		let store = OfflineLibraryStore.inMemory()
		let mutation = OfflineMutation(
			id: "queued-star",
			kind: .setStarred,
			itemIds: ["today-launch"],
			value: true,
			scope: .single,
		)
		try await store.enqueue(mutation, accountID: session.storageIdentity)
		try await store.saveNavigation(
			ReaderNavigationState(items: [.smart(.today)], expandedFolderIDs: []),
			accountID: session.storageIdentity,
		)
		try await store.saveRestoration(
			ReaderRestorationState(
				selectedNavigationID: ReaderSection.today.rawValue,
				selectedArticleIDs: [:],
				sortOrders: [:],
				articleFilters: [:],
				sidebarFilter: ReaderSidebarFilter.all.rawValue,
				expandedFolderIDs: [],
				compactColumn: .content,
				readerModes: [:],
				articleScrollOffsets: [:],
			),
			accountID: session.storageIdentity,
		)

		let httpClient = MutationReplayFailureHTTPClient(
			replayFailureStatusCode: 503,
			selectedSection: .today,
		)
		let model = try makeModel(
			httpClient: httpClient,
			session: session,
			offlineStore: store,
		)
		await httpClient.pauseNextMutationReplay()
		let preparation = Task { await model.prepareOfflineLibrary() }
		await httpClient.waitUntilMutationReplayIsPaused()
		// The launch destination is Home. Selecting Today while replay is held
		// exercises the in-session selection path and its cold-page fallback.
		model.select(section: .today)
		await httpClient.resumeMutationReplay()
		await preparation.value

		#expect(model.allArticles(for: .today).map(\.id) == ["today-launch"])
		#expect(model.allArticles(for: .today).first?.isStarred == true)
		#expect(model.offlineStorageStats.pendingMutationCount == 1)
		#expect(model.offlineLibraryStatus == .waitingToSync)
		#expect(await httpClient.paths().contains("/api/v1/mutations"))
		#expect(await httpClient.paths().contains("/reader/api/0/stream/items/ids"))
	}

	@Test(.timeLimit(.minutes(1))) func queuedIntentUsesAllActionsLatestStateAndNormalizedItemIDs() async throws {
		let session = try makeSession(token: "queued-intent-order-and-id-normalization")
		let store = OfflineLibraryStore.inMemory()
		let normalizedItemID = "tag:google.com,2005:reader/item/000000000000000a"
		let readActions = (0..<100).map { index in
			OfflineMutation(
				id: "queued-read-\(index)",
				kind: .setRead,
				itemIds: ["10"],
				value: false,
				scope: .single,
			)
		}
		let starActions = (0..<100).map { index in
			OfflineMutation(
				id: "queued-star-\(index)",
				kind: .setStarred,
				itemIds: ["10"],
				value: false,
				scope: .single,
			)
		}
		for mutation in readActions + starActions + [
			OfflineMutation(
				id: "queued-read-latest",
				kind: .setRead,
				itemIds: [normalizedItemID],
				value: true,
				scope: .single,
			),
			OfflineMutation(
				id: "queued-star-latest",
				kind: .setStarred,
				itemIds: [normalizedItemID],
				value: true,
				scope: .single,
			),
		] {
			try await store.enqueue(mutation, accountID: session.storageIdentity)
		}

		let httpClient = MutationReplayFailureHTTPClient(useNormalizedItemFixture: true)
		let model = try makeModel(
			httpClient: httpClient,
			session: session,
			offlineStore: store,
		)

		await model.prepareOfflineLibrary()

		let article = try #require(model.allArticles(for: .forYou).first)
		#expect(article.id == "10")
		#expect(article.isRead)
		#expect(article.isStarred)
		#expect(model.offlineStorageStats.pendingMutationCount == 202)
		#expect(try await store.pendingMutations(accountID: session.storageIdentity, limit: Int.max).count == 202)
	}

	@Test(.timeLimit(.minutes(1))) func cancelledMutationReplayDoesNotFallbackToCollectionLoad() async throws {
		let session = try makeSession(token: "cancelled-mutation-replay-launch")
		let store = OfflineLibraryStore.inMemory()
		let mutation = OfflineMutation(
			id: "queued-cancelled-read",
			kind: .setRead,
			itemIds: ["queued-reader-id"],
			value: true,
			scope: .single,
		)
		try await store.enqueue(mutation, accountID: session.storageIdentity)
		let httpClient = MutationReplayFailureHTTPClient(replayCancellation: true)
		let model = try makeModel(
			httpClient: httpClient,
			session: session,
			offlineStore: store,
		)

		await model.prepareOfflineLibrary()

		#expect(await httpClient.paths() == ["/api/v1/recommendations", "/api/v1/mutations"])
		#expect(model.allArticles(for: .forYou).isEmpty == false)
		#expect(model.errorMessage == nil)
		#expect(model.isInitialLibraryLoading == false)
		#expect(try await store.pendingMutations(accountID: session.storageIdentity, limit: Int.max).map(\.mutation.id) == [mutation.id])
	}

	@Test(.timeLimit(.minutes(1))) func coldPagePublishesBeforePendingReplayFinishes() async throws {
		let session = try makeSession(token: "cold-page-before-replay")
		let store = OfflineLibraryStore.inMemory()
		let mutation = OfflineMutation(
			id: "queued-read-before-page",
			kind: .setRead,
			itemIds: ["queued-reader-id"],
			value: true,
			scope: .single,
		)
		try await store.enqueue(mutation, accountID: session.storageIdentity)

		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled, session: session, offlineStore: store)
		let preparation = Task { await model.prepareOfflineLibrary() }
		let firstRequest = await controlled.nextRequest()
		#expect(firstRequest.request.url?.path == "/api/v1/recommendations")
		guard firstRequest.request.url?.path == "/api/v1/recommendations" else {
			await controlled.fail(firstRequest, with: URLError(.notConnectedToInternet))
			let pageRequest = await controlled.nextRequest()
			await controlled.resolve(pageRequest, data: try responseData(items: [makeArticle(id: "launch-article", readerId: "queued-reader-id")]))
			await preparation.value
			return
		}

		await controlled.resolve(
			firstRequest,
			data: try responseData(items: [makeArticle(id: "launch-article", readerId: "queued-reader-id")]),
		)
		let replayRequest = await controlled.nextRequest()
		#expect(replayRequest.request.url?.path == "/api/v1/mutations")
		#expect(model.allArticles(for: .forYou).map(\.id) == ["launch-article"])
		#expect(model.allArticles(for: .forYou).first?.isRead == true)

		let replayResponse = Data(#"{"results":[{"mutationId":"queued-read-before-page","status":"applied","appliedAt":"2026-09-06T12:00:00Z","error":null}]}"#.utf8)
		await controlled.resolve(replayRequest, data: replayResponse)
		let refreshedPage = await controlled.nextRequest()
		#expect(refreshedPage.request.url?.path == "/api/v1/recommendations")
		await controlled.resolve(
			refreshedPage,
			data: try responseData(items: [makeArticle(id: "launch-visible")]),
		)
		let syncRequest = await controlled.nextRequest()
		#expect(syncRequest.request.url?.path == "/api/v1/sync")
		await controlled.fail(syncRequest, with: URLError(.notConnectedToInternet))
		await preparation.value
		#expect(model.allArticles(for: .forYou).map(\.id) == ["launch-visible"])
	}

	@Test(.timeLimit(.minutes(1))) func automaticDisplayLoadSkipsOnlyLaunchPreparationResult() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled)
		let preparation = Task { await model.prepareOfflineLibrary() }

		let firstPage = await controlled.nextRequest()
		#expect(firstPage.request.url?.path == "/api/v1/recommendations")
		await controlled.resolve(firstPage, data: try responseData(items: [makeArticle(id: "single-cold-page")]))
		let sync = await controlled.nextRequest()
		#expect(sync.request.url?.path == "/api/v1/sync")
		let displayLoad = Task { await model.loadForDisplay(collection: .smart(.forYou)) }
		await Task.yield()
		await controlled.fail(sync, with: URLError(.notConnectedToInternet))
		await preparation.value
		await displayLoad.value

		#expect(await controlled.requestCount() == 2)
		#expect(model.allArticles(for: .forYou).map(\.id) == ["single-cold-page"])

		let revisit = Task { await model.loadForDisplay(collection: .smart(.forYou)) }
		let revisitRequest = await controlled.nextRequest()
		#expect(revisitRequest.request.url?.path == "/api/v1/recommendations")
		await controlled.resolve(revisitRequest, data: try responseData(items: [makeArticle(id: "revisited-page")]))
		await revisit.value
		#expect(model.allArticles(for: .forYou).map(\.id) == ["revisited-page"])
	}

	@Test(.timeLimit(.minutes(1))) func selectedUncachedCollectionLoadsWhileInitialSyncIsHeld() async throws {
		let session = try makeSession(token: "selected-collection-during-initial-sync")
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled, session: session)
		let preparation = Task { await model.prepareOfflineLibrary() }

		let firstPage = await controlled.nextRequest()
		#expect(firstPage.request.url?.path == "/api/v1/recommendations")
		await controlled.resolve(firstPage, data: try responseData(items: [makeArticle(id: "initial-for-you")]))
		let sync = await controlled.nextRequest()
		#expect(sync.request.url?.path == "/api/v1/sync")

		let feed = ReaderNavigationItem(
			id: "feed/7",
			title: "Alpha",
			streamID: "feed/7",
			kind: .feed,
			unreadCount: 1,
			parentID: nil,
			feedKey: "alpha",
			iconURL: nil,
			smartSection: nil,
		)
		model.setNavigation(ReaderNavigationState(items: [.smart(.forYou), feed]))
		model.select(item: feed)
		let displayLoad = Task { await model.loadForDisplay(collection: feed) }

		let itemIDs = await controlled.nextRequest()
		#expect(itemIDs.request.url?.path == "/reader/api/0/stream/items/ids")
		await controlled.resolve(itemIDs, data: Data(#"{"itemRefs":[{"id":"feed-live"}]}"#.utf8))
		let contents = await controlled.nextRequest()
		#expect(contents.request.url?.path == "/reader/api/0/stream/items/contents")
		await controlled.resolve(
			contents,
			data: Data(#"{"id":"feed/7","updated":0,"items":[{"id":"feed-live","categories":[],"title":"Live feed","published":1786272000,"summary":{"content":"<p>Body</p>"},"content":{"content":"<p>Body</p>"},"alternate":[],"origin":{"streamId":"feed/7","title":"Alpha","htmlUrl":"https://example.com"}}]}"#.utf8),
		)
		await displayLoad.value

		#expect(model.allArticles(for: feed).map(\.id) == ["feed-live"])
		await controlled.fail(sync, with: URLError(.notConnectedToInternet))
		await preparation.value
	}

	@Test(.timeLimit(.minutes(1))) func replayProgressRefetchesPersonalizedPageWhenQueuedReadsHidePrefetch() async throws {
		let session = try makeSession(token: "replay-refreshes-hidden-personalized-page")
		let store = OfflineLibraryStore.inMemory()
		let prefetchedArticles = (0..<30).map { index in
			makeArticle(id: "prefetched-\(index)", readerId: "prefetched-reader-\(index)")
		}
		for article in prefetchedArticles {
			try await store.enqueue(
				OfflineMutation(
					kind: .setRead,
					itemIds: [article.id],
					value: true,
					scope: .single,
				),
				accountID: session.storageIdentity,
			)
		}

		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled, session: session, offlineStore: store)
		let preparation = Task { await model.prepareOfflineLibrary() }

		let firstPage = await controlled.nextRequest()
		#expect(firstPage.request.url?.path == "/api/v1/recommendations")
		await controlled.resolve(firstPage, data: try responseData(items: prefetchedArticles))

		var replayedItemIDs: [String] = []
		while replayedItemIDs.count < prefetchedArticles.count {
			let replay = await controlled.nextRequest()
			#expect(replay.request.url?.path == "/api/v1/mutations")
			#expect(model.allArticles(for: .forYou).count == prefetchedArticles.count)
			#expect(model.articles(for: .forYou).isEmpty)
			let body = try #require(replay.request.httpBody)
			let envelope = try JSONDecoder().decode(OfflineMutationEnvelope.self, from: body)
			#expect(envelope.mutations.isEmpty == false)
			#expect(envelope.mutations.count <= 7)
			replayedItemIDs.append(contentsOf: envelope.mutations.flatMap(\.itemIds))
			await controlled.resolve(replay, data: try appliedMutationResponse(for: replay))
		}
		#expect(replayedItemIDs == prefetchedArticles.map(\.id))

		let refreshedPage = await controlled.nextRequest()
		#expect(refreshedPage.request.url?.path == "/api/v1/recommendations")
		await controlled.resolve(
			refreshedPage,
			data: try responseData(items: [makeArticle(id: "replenished-after-replay")]),
		)

		let sync = await controlled.nextRequest()
		#expect(sync.request.url?.path == "/api/v1/sync")
		#expect(model.articles(for: .forYou).map(\.id) == ["replenished-after-replay"])
		await controlled.fail(sync, with: URLError(.notConnectedToInternet))
		await preparation.value

		#expect(model.articles(for: .forYou).map(\.id) == ["replenished-after-replay"])
		#expect(model.allArticles(for: .forYou).map(\.id) == ["replenished-after-replay"])
	}

	@Test(.timeLimit(.minutes(1))) func coldPagePublishesBeforePersistenceCompletes() async throws {
		let controlled = ControlledHTTPClient()
		let store = PausingOfflineLibraryStore()
		await store.pauseNextArticleSave()
		let model = try makeModel(httpClient: controlled, offlineStore: store)
		let preparation = Task { await model.prepareOfflineLibrary() }

		let pageRequest = await controlled.nextRequest()
		#expect(pageRequest.request.url?.path == "/api/v1/recommendations")
		await controlled.resolve(pageRequest, data: try responseData(items: [makeArticle(id: "published-before-save")]))
		await store.waitUntilArticleSaveIsPaused()
		#expect(model.allArticles(for: .forYou).map(\.id) == ["published-before-save"])

		await store.resumeArticleSave()
		let syncRequest = await controlled.nextRequest()
		#expect(syncRequest.request.url?.path == "/api/v1/sync")
		await controlled.fail(syncRequest, with: URLError(.notConnectedToInternet))
		await preparation.value
	}

	@Test(.timeLimit(.minutes(1))) func snapshotPersistenceDoesNotBlockTheColdPage() async throws {
		let session = try makeSession(token: "snapshot-persistence-before-page")
		let store = PausingOfflineLibraryStore()
		let today = ReaderSection.today.rawValue
		let forYou = ReaderSection.forYou.rawValue
		try await store.saveNavigation(
			ReaderNavigationState(items: [.smart(.forYou), .smart(.today)], expandedFolderIDs: []),
			accountID: session.storageIdentity,
		)
		try await store.saveRestoration(
			ReaderRestorationState(
				selectedNavigationID: forYou,
				selectedArticleIDs: [:],
				sortOrders: [:],
				articleFilters: [:],
				sidebarFilter: ReaderSidebarFilter.all.rawValue,
				expandedFolderIDs: [],
				compactColumn: .content,
				readerModes: [:],
				articleScrollOffsets: [:],
			),
			accountID: session.storageIdentity,
		)
		try await store.saveArticles(
			[makeArticle(id: "yesterday", receivedDate: Date(timeIntervalSince1970: 1_700_000_000))],
			collectionID: today,
			accountID: session.storageIdentity,
		)
		await store.pauseNextArticleSave(for: today)

		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled, session: session, offlineStore: store)
		let preparation = Task { await model.prepareOfflineLibrary() }
		for _ in 0..<100 {
			if await controlled.requestCount() > 0 { break }
			try await Task.sleep(for: .milliseconds(1))
		}
		if await controlled.requestCount() == 0 {
			#expect(Bool(false), "Snapshot cleanup blocked the first live page")
			await store.resumeArticleSave()
		}

		let pageRequest = await controlled.nextRequest()
		#expect(pageRequest.request.url?.path == "/api/v1/recommendations")
		await controlled.resolve(pageRequest, data: try responseData(items: [makeArticle(id: "page-before-snapshot-save")]))
		for _ in 0..<100 {
			if await store.articleSavePauseCount() > 0 { break }
			try await Task.sleep(for: .milliseconds(1))
		}
		#expect(model.allArticles(for: .forYou).map(\.id) == ["page-before-snapshot-save"])
		await store.resumeArticleSave()
		let syncRequest = await controlled.nextRequest()
		#expect(syncRequest.request.url?.path == "/api/v1/sync")
		await controlled.fail(syncRequest, with: URLError(.notConnectedToInternet))
		await preparation.value
	}

	@Test(.timeLimit(.minutes(1))) func failedInitialPageSaveSurvivesIntermediateFullSyncSnapshot() async throws {
		let session = try makeSession(token: "failed-page-save-full-sync")
		let store = PausingOfflineLibraryStore()
		let collection = ReaderNavigationItem.smart(.forYou)
		await store.failNextArticleSave(for: collection.id)
		let controlled = ControlledHTTPClient()
		let model = try makeModel(
			httpClient: controlled,
			session: session,
			offlineStore: store,
		)

		let preparation = Task { await model.prepareOfflineLibrary() }
		let firstPage = await controlled.nextRequest()
		#expect(firstPage.request.url?.path == "/api/v1/recommendations")
		let liveArticle = makeArticle(id: "live-before-full-sync")
		await controlled.resolve(firstPage, data: try responseData(items: [liveArticle]))

		let sync = await controlled.nextRequest()
		#expect(sync.request.url?.path == "/api/v1/sync")
		#expect(model.allArticles(for: collection).map(\.id) == [liveArticle.id])
		#expect(model.errorMessage == LaunchStoreError.articleSaveUnavailable.localizedDescription)
		await controlled.resolve(sync, data: emptySyncPage(cursor: "full-sync-after-live-page"))

		// A full rebuild must be allowed to refresh the navigation and subscription
		// data without replacing the just-published page with an empty snapshot.
		for _ in 0..<5 {
			let request = await controlled.nextRequest()
			switch request.request.url?.path {
			case "/reader/api/0/subscription/list":
				await controlled.resolve(request, data: Data(#"{"subscriptions":[]}"#.utf8))
			case "/reader/api/0/unread-count":
				await controlled.resolve(request, data: Data(#"{"unreadcounts":[]}"#.utf8))
			case "/api/v1/browser/articles/count":
				await controlled.resolve(request, data: Data(#"{"count":0}"#.utf8))
			case "/reader/api/0/stream/items/ids":
				await controlled.resolve(request, data: Data(#"{"itemRefs":[]}"#.utf8))
			default:
				Issue.record("Unexpected full-sync navigation request: \(request.request.url?.absoluteString ?? "missing URL")")
				await controlled.resolve(request)
			}
		}
		let library = await controlled.nextRequest()
		#expect(library.request.url?.path == "/reader/api/0/subscription/list")
		await controlled.resolve(library, data: Data(#"{"subscriptions":[]}"#.utf8))

		let finalPage = await controlled.nextRequest()
		#expect(finalPage.request.url?.path == "/api/v1/recommendations")
		#expect(model.allArticles(for: collection).map(\.id) == [liveArticle.id])
		await controlled.fail(finalPage, with: URLError(.notConnectedToInternet))
		await preparation.value

		#expect(model.allArticles(for: collection).map(\.id) == [liveArticle.id])
	}

	@Test(.timeLimit(.minutes(1))) func livePageKeepsLatestReadAndStarredStateDuringFullSync() async throws {
		let session = try makeSession(token: "live-page-latest-state-full-sync")
		let store = PausingOfflineLibraryStore()
		let controlled = ControlledHTTPClient()
		let model = try makeModel(
			httpClient: controlled,
			session: session,
			offlineStore: store,
		)
		let collection = ReaderNavigationItem.smart(.forYou)
		let liveArticle = makeArticle(id: "live-page-latest-state")

		let preparation = Task { await model.prepareOfflineLibrary() }
		let firstPage = await controlled.nextRequest()
		#expect(firstPage.request.url?.path == "/api/v1/recommendations")
		await controlled.resolve(firstPage, data: try responseData(items: [liveArticle]))
		let sync = await controlled.nextRequest()
		#expect(sync.request.url?.path == "/api/v1/sync")

		let markRead = Task { await model.setRead(liveArticle, read: true) }
		let readMutation = await controlled.nextRequest()
		#expect(readMutation.request.url?.path == "/api/v1/mutations")
		await controlled.resolve(readMutation, data: try appliedMutationResponse(for: readMutation))
		await markRead.value

		let markStarred = Task {
			if let currentArticle = model.allArticles(for: collection).first {
				await model.setStarred(currentArticle, starred: true)
			}
		}
		let starredMutation = await controlled.nextRequest()
		#expect(starredMutation.request.url?.path == "/api/v1/mutations")
		await controlled.resolve(starredMutation, data: try appliedMutationResponse(for: starredMutation))
		await markStarred.value
		#expect(model.allArticles(for: collection).first?.isRead == true)
		#expect(model.allArticles(for: collection).first?.isStarred == true)

		await controlled.resolve(sync, data: emptySyncPage(cursor: "latest-state-full-sync"))
		for _ in 0..<5 {
			let request = await controlled.nextRequest()
			switch request.request.url?.path {
			case "/reader/api/0/subscription/list":
				await controlled.resolve(request, data: Data(#"{"subscriptions":[]}"#.utf8))
			case "/reader/api/0/unread-count":
				await controlled.resolve(request, data: Data(#"{"unreadcounts":[]}"#.utf8))
			case "/api/v1/browser/articles/count":
				await controlled.resolve(request, data: Data(#"{"count":0}"#.utf8))
			case "/reader/api/0/stream/items/ids":
				await controlled.resolve(request, data: Data(#"{"itemRefs":[]}"#.utf8))
			default:
				Issue.record("Unexpected full-sync state request: \(request.request.url?.absoluteString ?? "missing URL")")
				await controlled.resolve(request)
			}
		}
		let library = await controlled.nextRequest()
		#expect(library.request.url?.path == "/reader/api/0/subscription/list")
		await controlled.resolve(library, data: Data(#"{"subscriptions":[]}"#.utf8))

		let finalPage = await controlled.nextRequest()
		#expect(finalPage.request.url?.path == "/api/v1/recommendations")
		let latest = try #require(model.allArticles(for: collection).first)
		#expect(latest.isRead)
		#expect(latest.isStarred)
		await controlled.fail(finalPage, with: URLError(.notConnectedToInternet))
		await preparation.value
		#expect(model.allArticles(for: collection).first?.isRead == true)
		#expect(model.allArticles(for: collection).first?.isStarred == true)
	}

	@Test(.timeLimit(.minutes(1))) func snapshotReadFailureDoesNotBlockAHealthyColdPage() async throws {
		let session = try makeSession(token: "snapshot-read-before-page")
		let store = PausingOfflineLibraryStore()
		await store.failNextSnapshot()
		let model = try makeModel(
			httpClient: MutationReplayFailureHTTPClient(),
			session: session,
			offlineStore: store,
		)

		await model.prepareOfflineLibrary()

		#expect(model.allArticles(for: .forYou).isEmpty == false)
		#expect(model.errorMessage == LaunchStoreError.snapshotUnavailable.localizedDescription)
		#expect(model.isInitialLibraryLoading == false)
	}

	@Test(.timeLimit(.minutes(1))) func slowSnapshotReadShowsLoadingInsteadOfConfirmedEmpty() async throws {
		let session = try makeSession(token: "slow-snapshot-loading-state")
		let store = PausingOfflineLibraryStore()
		await store.pauseNextSnapshot()
		let controlled = ControlledHTTPClient()
		let model = try makeModel(
			httpClient: controlled,
			session: session,
			offlineStore: store,
		)

		let preparation = Task { await model.prepareOfflineLibrary() }
		await store.waitUntilSnapshotIsPaused()

		let collection = ReaderNavigationItem.smart(.forYou)
		#expect(model.allArticles(for: collection).isEmpty)
		#expect(model.isInitialLoadPending(for: collection))
		#expect(model.hasFailedInitialLoad(for: collection) == false)
		#expect(model.isInitialLibraryLoading)

		await store.resumeSnapshot()
		let pageRequest = await controlled.nextRequest()
		#expect(pageRequest.request.url?.path == "/api/v1/recommendations")
		await controlled.resolve(pageRequest, data: try responseData(items: [makeArticle(id: "after-snapshot-read")]))
		let syncRequest = await controlled.nextRequest()
		#expect(syncRequest.request.url?.path == "/api/v1/sync")
		await controlled.fail(syncRequest, with: URLError(.notConnectedToInternet))
		await preparation.value
		#expect(model.allArticles(for: collection).map(\.id) == ["after-snapshot-read"])
		#expect(model.isInitialLibraryLoading == false)
	}

	@Test(.timeLimit(.minutes(1))) func metadataBootstrapShowsHomeBeforeFullHydrationAndPreservesEarlyFeedSelection() async throws {
		let session = try makeSession(token: "metadata-bootstrap-home")
		let accountID = session.storageIdentity
		let store = PausingOfflineLibraryStore()
		let folder = ReaderNavigationItem(
			id: "user/-/label/News",
			title: "News",
			streamID: "user/-/label/News",
			kind: .folder,
			unreadCount: 6,
			parentID: nil,
			feedKey: nil,
			iconURL: nil,
			smartSection: nil,
		)
		let feed = ReaderNavigationItem(
			id: "feed/alpha",
			title: "Alpha",
			streamID: "feed/alpha",
			kind: .feed,
			unreadCount: 6,
			parentID: folder.id,
			feedKey: "alpha",
			iconURL: nil,
			smartSection: nil,
		)
		let navigation = ReaderNavigationState(
			items: [.smart(.forYou, unreadCount: 6), folder, feed],
			expandedFolderIDs: [],
		)
		let subscription = makeSubscription(id: feed.id, key: "alpha", title: "Alpha", folder: "News")
		let article = makeArticle(id: "metadata-bootstrap-story", feedKey: "alpha")
		try await store.seed(
			navigation: navigation,
			subscriptions: [subscription],
			articlesByCollection: [feed.id: [article]],
			restoration: ReaderRestorationState.initial,
			accountID: accountID,
		)
		let provider = TestBootstrapProvider(snapshots: [
			accountID: OfflineLibraryBootstrapSnapshot(
				accountID: accountID,
				navigation: navigation,
				subscriptions: [subscription],
				preferences: OfflineLibraryBootstrapPreferences(expandedFolderIDs: [folder.id]),
			),
		])
		let model = try makeModel(
			httpClient: MockHTTPClient(shouldFail: true),
			session: session,
			offlineStore: store,
			bootstrapProvider: provider,
		)

		#expect(model.isShowingBootstrapSnapshot)
		#expect(model.isInitialLibraryLoading == false)
		#expect(model.navigation.item(withID: ReaderSection.forYou.rawValue)?.unreadCount == 6)
		#expect(model.allArticles(for: feed).isEmpty)

		// This is a user action before the actor begins its full snapshot read.
		model.select(item: feed)
		#expect(model.selectedNavigationID == feed.id)
		await store.pauseNextSnapshot()
		let preparation = Task { await model.prepareOfflineLibrary() }
		// If an assertion or the test time limit cancels this test while the
		// canonical read is paused, release the actor so the preparation task
		// cannot remain suspended after the test exits.
		defer { Task { await store.resumeSnapshot() } }
		await store.waitUntilSnapshotIsPaused()

		// The whole library is still being read, but the selected list already
		// shows its own cached rows instead of a loading state.
		#expect(model.isShowingBootstrapSnapshot)
		#expect(model.selectedNavigationID == feed.id)
		#expect(model.isInitialLoadPending(for: feed) == false)
		#expect(model.allArticles(for: feed).map(\.id) == [article.id])

		await store.resumeSnapshot()
		await preparation.value

		#expect(model.isShowingBootstrapSnapshot == false)
		#expect(model.selectedNavigationID == feed.id)
		#expect(model.navigation.item(withID: feed.id)?.unreadCount == 6)
		#expect(model.isFolderExpanded(folder))
		#expect(model.allArticles(for: feed).map(\.id) == [article.id])
	}

	@Test(.timeLimit(.minutes(1))) func offlineBodyCleanupDoesNotRestoreThePreviousAccountAfterSwitching() async throws {
		let firstSession = try makeSession(token: "cleanup-first-account")
		let secondSession = try makeSession(token: "cleanup-second-account")
		let store = PausingOfflineLibraryStore()
		let oldArticle = makeArticle(id: "previous-account-story")
		let newArticle = makeArticle(id: "current-account-story")
		let firstNavigation = ReaderNavigationState(items: [.smart(.forYou, unreadCount: 1)])
		try await store.saveNavigation(firstNavigation, accountID: firstSession.storageIdentity)
		try await store.saveArticles([oldArticle], collectionID: ReaderSection.forYou.rawValue, accountID: firstSession.storageIdentity)
		let model = try makeModel(httpClient: MockHTTPClient(shouldFail: true), session: firstSession, offlineStore: store)
		model.articles = [oldArticle]
		await store.pauseNextSnapshot()

		let cleanup = Task { await model.cleanupOfflineBodies() }
		await store.waitUntilSnapshotIsPaused()
		model.disconnect()
		model.session = secondSession
		model.articles = [newArticle]
		model.select(article: newArticle)
		await store.resumeSnapshot()
		_ = await cleanup.value

		#expect(model.allArticles(for: .forYou).map(\.id) == [newArticle.id])
		#expect(model.selectedArticleID == newArticle.id)
		#expect(model.session == secondSession)
	}

	@Test(.timeLimit(.minutes(1)), arguments: [false, true])
	func offlineCacheClearDoesNotClearTheNextAccountsReader(reconnectSameAccount: Bool) async throws {
		let firstSession = try makeSession(token: "clear-first-account")
		let secondSession = try makeSession(token: reconnectSameAccount ? "clear-first-account" : "clear-second-account")
		let store = PausingOfflineLibraryStore()
		let model = try makeModel(httpClient: MockHTTPClient(shouldFail: true), session: firstSession, offlineStore: store)
		await store.pauseNextClear()
		let clear = Task { await model.clearOfflineArticles() }
		await store.waitUntilClearIsPaused()
		model.disconnect()
		model.session = secondSession
		let newArticle = makeArticle(id: "current-account-after-clear")
		model.articles = [newArticle]
		model.select(article: newArticle)
		await store.resumeClear()
		await clear.value

		#expect(model.allArticles(for: .forYou).map(\.id) == [newArticle.id])
		#expect(model.selectedArticleID == newArticle.id)
		#expect(model.preferredCompactColumn == .detail)
	}

	@Test(.timeLimit(.minutes(1))) func articlePersistenceDoesNotSaveTheNextAccountsNavigationToThePreviousAccount() async throws {
		let firstSession = try makeSession(token: "persist-first-account")
		let secondSession = try makeSession(token: "persist-second-account")
		let store = PausingOfflineLibraryStore()
		let model = try makeModel(httpClient: MockHTTPClient(shouldFail: true), session: firstSession, offlineStore: store)
		let firstNavigation = ReaderNavigationState(items: [.smart(.forYou, unreadCount: 1)])
		model.setNavigation(firstNavigation)
		try await store.saveNavigation(firstNavigation, accountID: firstSession.storageIdentity)
		let oldArticle = makeArticle(id: "persist-old-story")
		model.articles = [oldArticle]
		await store.pauseNextArticleSave()
		let mutation = Task { await model.setRead(oldArticle, read: true) }
		await store.waitUntilArticleSaveIsPaused()
		model.disconnect()
		model.session = secondSession
		let nextNavigation = ReaderNavigationState(items: [.smart(.forYou, unreadCount: 9)])
		model.setNavigation(nextNavigation)
		model.articles = [makeArticle(id: "persist-next-story")]
		await store.resumeArticleSave()
		await mutation.value

		let snapshot = try await store.loadSnapshot(accountID: firstSession.storageIdentity)
		#expect(snapshot.navigation?.item(withID: ReaderSection.forYou.rawValue)?.unreadCount == 0)
		#expect(model.navigation == nextNavigation)
		#expect(snapshot.articlesByCollection[ReaderSection.forYou.rawValue]?.first?.isRead == true)
		#expect(try await store.pendingMutations(accountID: firstSession.storageIdentity, limit: Int.max).count == 1)
		#expect(try await store.pendingMutations(accountID: secondSession.storageIdentity, limit: Int.max).isEmpty)
	}

	@Test(.timeLimit(.minutes(1)), arguments: ["move", "rename", "unsubscribe", "delete"])
	func folderHydrationDoesNotModifyTheNextAccount(action: String) async throws {
		let firstSession = try makeSession(token: "folder-first-\(action)")
		let secondSession = try makeSession(token: "folder-second-\(action)")
		let store = PausingOfflineLibraryStore()
		let model = try makeModel(httpClient: MockHTTPClient(shouldFail: true), session: firstSession, offlineStore: store)
		let original = makeSubscription(id: "feed/1", key: "daily", title: "Original account", folder: "Design")
		installSubscriptions([original], on: model)
		let oldFolderID = "user/-/label/Design"
		let oldArticle = makeArticle(id: "old-folder-story", feedKey: original.feedKey)
		try await store.saveArticles([oldArticle], collectionID: oldFolderID, accountID: firstSession.storageIdentity)
		await store.pauseNextSnapshot()
		let change = Task {
			switch action {
			case "move": await model.moveFeed(original, toFolderNames: ["Moved"])
			case "rename": await model.renameFolder("Design", to: "Renamed")
			case "unsubscribe": await model.unsubscribe(original)
			default: await model.deleteFolder("Design")
			}
		}
		await store.waitUntilSnapshotIsPaused()
		model.disconnect()
		model.session = secondSession
		let current = makeSubscription(id: "feed/1", key: "current", title: "Current account", folder: "Design")
		installSubscriptions([current], on: model)
		let currentFolder = try #require(model.folderNavigationItems.first)
		await store.resumeSnapshot()
		_ = await change.value

		#expect(model.subscriptions == [current])
		#expect(model.allArticles(for: currentFolder).isEmpty)
		#expect(try await store.pendingMutations(accountID: secondSession.storageIdentity, limit: Int.max).isEmpty)
		let previousPending = try await store.pendingMutations(accountID: firstSession.storageIdentity, limit: Int.max)
		// Moves and unsubscribe are durable before hydration. Account switching must
		// preserve those original-account actions while blocking subsequent work.
		#expect(previousPending.count == (action == "move" || action == "unsubscribe" || action == "delete" ? 1 : 0))
	}

	@Test(.timeLimit(.minutes(1)), arguments: ["archive-success", "archive-failure", "unarchive-success", "unarchive-failure"])
	func staleFeedArchiveCompletionDoesNotPublishToTheNextAccount(action: String) async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled, offlineSynchronizationEnabled: false)
		let subscription = makeSubscription(id: "feed/old", key: "old", title: "Old", folder: nil)
		let stale = makeStaleFeed(subscription)
		let change = Task {
			if action.hasPrefix("unarchive") { return await model.unarchiveStaleFeeds([stale]) }
			return await model.archiveStaleFeeds([stale])
		}
		let request = await controlled.nextRequest()
		model.disconnect()
		model.session = try makeSession(token: "archive-next-\(action)")
		model.settingsErrorMessage = "Current account message"
		await controlled.resolve(request, statusCode: action.hasSuffix("failure") ? 500 : 200)
		_ = await change.value

		#expect(model.staleFeedUndoTitle == nil)
		#expect(model.settingsErrorMessage == "Current account message")
	}

	@Test(.timeLimit(.minutes(1)), arguments: [false, true])
	func staleFeedUndoDoesNotDismissTheNextAccountsUndo(fails: Bool) async throws {
		let controlled = ControlledHTTPClient()
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: controlled, offlineStore: store, offlineSynchronizationEnabled: false)
		let original = makeSubscription(id: "feed/old", key: "old", title: "Old", folder: nil)
		let archive = Task { await model.archiveStaleFeeds([makeStaleFeed(original)]) }
		await controlled.resolve(await controlled.nextRequest())
		await controlled.resolve(await controlled.nextRequest(), data: Data(#"{"cutoff":"2026-07-01T00:00:00Z","feeds":[]}"#.utf8))
		#expect(await archive.value)
		let undo = Task { await model.undoStaleFeedAction() }
		let request = await controlled.nextRequest()
		model.disconnect()
		model.session = try makeSession(token: "stale-undo-next-\(fails)")
		let current = makeSubscription(id: "feed/current", key: "current", title: "Current", folder: nil)
		installSubscriptions([current], on: model)
		#expect(await model.unsubscribeStaleFeeds([makeStaleFeed(current)]))
		let currentUndo = model.staleFeedUndoTitle
		model.settingsErrorMessage = "Current undo message"
		await controlled.resolve(request, statusCode: fails ? 500 : 200)
		await undo.value

		#expect(model.staleFeedUndoTitle == currentUndo)
		#expect(model.settingsErrorMessage == "Current undo message")
	}

	@Test(.timeLimit(.minutes(1))) func staleFeedRestorePersistsItsOriginalAccountSnapshotAfterSwitching() async throws {
		let store = PausingOfflineLibraryStore()
		let originalSession = try makeSession(token: "restore-original")
		let model = try makeModel(httpClient: MockHTTPClient(shouldFail: true), session: originalSession, offlineStore: store, offlineSynchronizationEnabled: false)
		let original = makeSubscription(id: "feed/old", key: "old", title: "Old", folder: nil)
		installSubscriptions([original], on: model)
		#expect(await model.unsubscribeStaleFeeds([makeStaleFeed(original)]))
		await store.pauseNextSubscriptionSave()
		let restore = Task { await model.undoStaleFeedAction() }
		await store.waitUntilSubscriptionSaveIsPaused()
		model.disconnect()
		model.session = try makeSession(token: "restore-next")
		let current = makeSubscription(id: "feed/current", key: "current", title: "Current", folder: nil)
		installSubscriptions([current], on: model)
		#expect(await model.unsubscribeStaleFeeds([makeStaleFeed(current)]))
		let currentUndo = model.staleFeedUndoTitle
		await store.resumeSubscriptionSave()
		await restore.value

		let oldSnapshot = try await store.loadSnapshot(accountID: originalSession.storageIdentity)
		#expect(oldSnapshot.subscriptions.map(\.id) == [original.id])
		#expect(oldSnapshot.navigation?.item(withID: original.id) != nil)
		#expect(model.staleFeedUndoTitle == currentUndo)
		#expect(try await store.pendingMutations(accountID: originalSession.storageIdentity, limit: Int.max).map(\.mutation.kind) == [.unsubscribeFeed, .restoreFeed])
	}

	@Test(.timeLimit(.minutes(1))) func oldFeedRenameDoesNotReplayTheNextAccountsQueuedActions() async throws {
		let store = PausingOfflineLibraryStore()
		let httpClient = MockHTTPClient(responseData: Data("Auth=pigeon/rename-current".utf8))
		let originalSession = try makeSession(token: "rename-original")
		let model = try makeModel(httpClient: httpClient, session: originalSession, offlineStore: store, offlineSynchronizationEnabled: false)
		let original = makeSubscription(id: "feed/old", key: "old", title: "Old", folder: nil)
		installSubscriptions([original], on: model)
		await store.pauseNextSubscriptionSave()
		let rename = Task { await model.renameFeed(original, to: "Renamed") }
		await store.waitUntilSubscriptionSaveIsPaused()
		model.disconnect()
		model.password = "test-password"
		await model.connect()
		let currentAccountID = try #require(model.session).storageIdentity
		try await store.enqueue(OfflineMutation(kind: .setRead, itemIds: ["current-story"], value: true, scope: .single), accountID: currentAccountID)
		await store.resumeSubscriptionSave()
		_ = await rename.value

		#expect(await httpClient.requests().filter { $0.url.path == "/api/v1/mutations" }.isEmpty)
		#expect(try await store.pendingMutations(accountID: originalSession.storageIdentity, limit: Int.max).count == 1)
		#expect(try await store.pendingMutations(accountID: currentAccountID, limit: Int.max).count == 1)
	}

	@Test(.timeLimit(.minutes(1)), arguments: [false, true])
	func staleFeedLoadDoesNotPublishAfterAnAccountSwitch(fails: Bool) async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled, offlineSynchronizationEnabled: false)
		let load = Task { await model.loadStaleFeeds() }
		let request = await controlled.nextRequest()
		model.disconnect()
		model.session = try makeSession(token: "stale-load-current-\(fails)")
		model.settingsErrorMessage = "Current stale-feed message"
		let subscription = makeSubscription(id: "feed/old", key: "old", title: "Old", folder: nil)
		let encoder = JSONEncoder()
		encoder.dateEncodingStrategy = .iso8601
		let data = try encoder.encode(StaleFeedSnapshot(cutoff: Date(timeIntervalSince1970: 0), feeds: [makeStaleFeed(subscription)]))
		await controlled.resolve(request, data: data, statusCode: fails ? 500 : 200)
		await load.value

		#expect(model.staleFeedSnapshot == nil)
		#expect(model.settingsErrorMessage == "Current stale-feed message")
	}

	@Test(.timeLimit(.minutes(1)), arguments: ["success", "failure", "same-account"])
	func oldRefreshDoesNotStartNavigationRequestsForTheNextSession(response: String) async throws {
		let original = try makeSession(token: "refresh-original")
		let transport = PausingSubscriptionHTTPClient(
			pausedPath: "/api/v1/recommendations",
			pausedStatus: response == "failure" ? 500 : 200,
			loginToken: response == "same-account" ? original.token : "refresh-current",
			responses: ["/api/v1/recommendations": try responseData(items: [makeArticle(id: "old-refresh-story")])],
		)
		let model = try makeModel(httpClient: transport, session: original, offlineSynchronizationEnabled: false)
		let refresh = Task { await model.refresh(collection: .smart(.forYou)) }
		await transport.waitUntilPaused()
		model.disconnect()
		model.password = "password"
		await model.connect()
		let current = makeSubscription(id: "feed/current", key: "current", title: "Current", folder: nil)
		installSubscriptions([current], on: model)
		let currentArticle = makeArticle(id: "current-refresh-story")
		model.setArticles([currentArticle], for: .forYou)
		model.errorMessage = "Current reader message"
		let countBeforeResume = await transport.requests.count
		await transport.resume()
		await refresh.value

		#expect(await transport.requests.count == countBeforeResume)
		#expect(model.errorMessage == "Current reader message")
		#expect(model.allArticles(for: .forYou).map(\.id) == [currentArticle.id])
		#expect(model.subscriptions == [current])
	}

	@Test(.timeLimit(.minutes(1)), arguments: ["success", "failure", "same-account"])
	func oldPersonalizationExportDoesNotReturnDataOrErrorsAfterTheSessionChanges(response: String) async throws {
		let original = try makeSession(token: "export-original")
		let transport = PausingSubscriptionHTTPClient(
			pausedPath: "/api/v1/personalization",
			pausedStatus: response == "failure" ? 500 : 200,
			loginToken: response == "same-account" ? original.token : "export-current",
			responses: ["/api/v1/personalization": Data(#"{"account":"original","preferences":[]}"#.utf8)],
		)
		let model = try makeModel(httpClient: transport, session: original, offlineSynchronizationEnabled: false)
		let exporting = Task { await model.exportPersonalization() }
		await transport.waitUntilPaused()
		model.disconnect()
		model.password = "password"
		await model.connect()
		model.settingsErrorMessage = "Current settings message"
		await transport.resume()
		let exported = await exporting.value

		#expect(exported == nil)
		#expect(model.settingsErrorMessage == "Current settings message")
	}

	@Test(.timeLimit(.minutes(1)), arguments: ["mark", "undo", "mark-same-account", "undo-same-account"])
	func oldBulkReadCompletionDoesNotReplayTheNextSessionsQueue(action: String) async throws {
		let original = try makeSession(token: "bulk-original")
		let sameAccount = action.hasSuffix("same-account")
		let undoing = action.hasPrefix("undo")
		let transport = PausingSubscriptionHTTPClient(pausedPath: "/unused", loginToken: sameAccount ? original.token : "bulk-current")
		let store = PausingOfflineLibraryStore()
		let model = try makeModel(httpClient: transport, session: original, offlineStore: store, offlineSynchronizationEnabled: false)
		let collection = ReaderNavigationItem.smart(.forYou, unreadCount: 2)
		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.setSortOrder(.newest, for: collection)
		let oldAbove = makeArticle(id: "old-above", receivedAt: 200)
		let oldBoundary = makeArticle(id: "old-boundary", receivedAt: 100)
		model.setArticles([oldAbove, oldBoundary], for: collection)
		if undoing { await model.markStoriesAboveAsRead(oldBoundary, in: collection) }
		await store.pauseNextArticleSave()
		let operation = Task {
			if undoing { await model.undoLastBulkRead() }
			else { await model.markStoriesAboveAsRead(oldBoundary, in: collection) }
		}
		await store.waitUntilArticleSaveIsPaused()
		model.disconnect()
		model.password = "password"
		await model.connect()
		let currentAccount = try #require(model.session).storageIdentity
		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.setSortOrder(.newest, for: collection)
		let currentAbove = makeArticle(id: "current-above", receivedAt: 400)
		let currentBoundary = makeArticle(id: "current-boundary", receivedAt: 300)
		model.setArticles([currentAbove, currentBoundary], for: collection)
		model.select(article: currentBoundary)
		await model.markStoriesAboveAsRead(currentBoundary, in: collection)
		let currentUndo = model.bulkReadUndoTitle
		model.errorMessage = "Current reader message"
		let queuedBeforeResume = try await store.pendingMutations(accountID: currentAccount, limit: 100)
		let countBeforeResume = await transport.requests.count
		await store.resumeArticleSave()
		await operation.value

		#expect(await transport.requests.count == countBeforeResume)
		#expect(model.errorMessage == "Current reader message")
		#expect(model.bulkReadUndoTitle == currentUndo)
		#expect(model.selectedArticleID == currentBoundary.id)
		#expect(model.allArticles(for: collection).first(where: { $0.id == currentAbove.id })?.isRead == true)
		let queuedAfterResume = try await store.pendingMutations(accountID: currentAccount, limit: 100)
		#expect(queuedAfterResume.map(\.mutation.id) == queuedBeforeResume.map(\.mutation.id))
		#expect(queuedAfterResume.map(\.attempts) == queuedBeforeResume.map(\.attempts))
		if sameAccount == false {
			#expect(try await store.pendingMutations(accountID: original.storageIdentity, limit: 100).count == (undoing ? 2 : 1))
			#expect(try await store.loadSnapshot(accountID: original.storageIdentity).articlesByCollection[collection.id]?.first(where: { $0.id == oldAbove.id })?.isRead == !undoing)
		}
	}

	@Test(.timeLimit(.minutes(1)), arguments: [false, true])
	func oldNotInterestedCompletionDoesNotReplayTheNextSessionsQueue(sameAccount: Bool) async throws {
		let original = try makeSession(token: "feedback-original")
		let transport = PausingSubscriptionHTTPClient(pausedPath: "/unused", loginToken: sameAccount ? original.token : "feedback-current")
		let store = PausingOfflineLibraryStore()
		let model = try makeModel(httpClient: transport, session: original, offlineStore: store, offlineSynchronizationEnabled: false)
		let collection = ReaderNavigationItem.smart(.forYou, unreadCount: 2)
		model.setNavigation(ReaderNavigationState(items: [collection]))
		let oldArticle = makeArticle(id: "old-feedback")
		model.setArticles([oldArticle], for: collection)
		await store.pauseNextArticleSave()
		let feedback = Task { await model.recordPreference(.notInterested, for: oldArticle) }
		await store.waitUntilArticleSaveIsPaused()
		model.disconnect()
		model.password = "password"
		await model.connect()
		let currentAccount = try #require(model.session).storageIdentity
		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.setSortOrder(.newest, for: collection)
		let above = makeArticle(id: "current-feedback-above", receivedAt: 200)
		let boundary = makeArticle(id: "current-feedback-boundary", receivedAt: 100)
		model.setArticles([above, boundary], for: collection)
		model.select(article: boundary)
		await model.markStoriesAboveAsRead(boundary, in: collection)
		let currentUndo = model.bulkReadUndoTitle
		model.errorMessage = "Current feedback message"
		let queuedBefore = try await store.pendingMutations(accountID: currentAccount, limit: 100)
		let requestCountBefore = await transport.requests.count
		await store.resumeArticleSave()
		await feedback.value

		#expect(await transport.requests.count == requestCountBefore)
		#expect(model.errorMessage == "Current feedback message")
		#expect(model.bulkReadUndoTitle == currentUndo)
		#expect(model.selectedArticleID == boundary.id)
		#expect(model.allArticles(for: collection).map(\.id) == [above.id, boundary.id])
		let queuedAfter = try await store.pendingMutations(accountID: currentAccount, limit: 100)
		#expect(queuedAfter.map(\.mutation.id) == queuedBefore.map(\.mutation.id))
		#expect(queuedAfter.map(\.attempts) == queuedBefore.map(\.attempts))
		if sameAccount == false {
			let originalQueue = try await store.pendingMutations(accountID: original.storageIdentity, limit: 100)
			#expect(originalQueue.count == 1)
			#expect(originalQueue.first?.mutation.kind == .feedback)
			let originalSnapshot = try await store.loadSnapshot(accountID: original.storageIdentity)
			#expect((originalSnapshot.articlesByCollection[collection.id] ?? []).isEmpty)
			#expect(originalSnapshot.navigation?.items.map(\.id) == [collection.id])
		}
	}

	@Test(.timeLimit(.minutes(1)), arguments: [false, true])
	func oldMidnightRefreshDoesNotPersistTheNextSessionsLibrary(sameAccount: Bool) async throws {
		let original = try makeSession(token: "midnight-original")
		let transport = PausingSubscriptionHTTPClient(
			pausedPath: "/reader/api/0/stream/items/ids",
			loginToken: sameAccount ? original.token : "midnight-current",
			responses: ["/reader/api/0/stream/items/ids": streamIDsData(ids: [], continuation: nil)],
		)
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: transport, session: original, offlineStore: store, offlineSynchronizationEnabled: false)
		let today = ReaderNavigationItem.smart(.today, unreadCount: 1)
		model.setNavigation(ReaderNavigationState(items: [today]))
		model.select(section: .today)
		let day = ReaderLocalDayBounds.localDay(containing: .now)
		model.setArticles([makeArticle(id: "old-yesterday", receivedDate: day.start.addingTimeInterval(-60))], for: today)
		let refresh = Task { await model.handleLocalDayChange(now: day.start.addingTimeInterval(60)) }
		await transport.waitUntilPaused()
		model.disconnect()
		model.password = "password"
		await model.connect()
		let currentAccount = try #require(model.session).storageIdentity
		model.setNavigation(ReaderNavigationState(items: [today]))
		let current = makeArticle(id: "current-midnight", receivedDate: day.start.addingTimeInterval(120))
		model.setArticles([current], for: today)
		model.select(section: .today)
		model.select(article: current)
		model.errorMessage = "Current midnight message"
		let persisted = makeArticle(id: "persisted-current-midnight", receivedDate: day.start.addingTimeInterval(180))
		let persistedNavigation = ReaderNavigationState(items: [.smart(.today, unreadCount: 83)])
		try await store.saveArticles([persisted], collectionID: today.id, accountID: currentAccount)
		try await store.saveNavigation(persistedNavigation, accountID: currentAccount)
		let requestCountBefore = await transport.requests.count
		await transport.resume()
		#expect(await refresh.value)

		#expect(await transport.requests.count == requestCountBefore)
		#expect(model.errorMessage == "Current midnight message")
		#expect(model.selectedArticleID == current.id)
		#expect(model.allArticles(for: today).map(\.id) == [current.id])
		let snapshot = try await store.loadSnapshot(accountID: currentAccount)
		#expect(snapshot.articlesByCollection[today.id]?.map(\.id) == [persisted.id])
		#expect(snapshot.navigation == persistedNavigation)
	}

	@Test(.timeLimit(.minutes(1)), arguments: [false, true])
	func oldDisplayPreparationDoesNotStartARequestInTheNextSession(sameAccount: Bool) async throws {
		let original = try makeSession(token: "display-original")
		let transport = PausingSubscriptionHTTPClient(
			pausedPath: "/unused",
			loginToken: sameAccount ? original.token : "display-current",
			responses: ["/api/v1/recommendations": try responseData(items: [makeArticle(id: "network-display-story")])],
		)
		let store = PausingOfflineLibraryStore()
		let model = try makeModel(httpClient: transport, session: original, offlineStore: store)
		await store.pauseNextSnapshot()
		let preparation = Task { await model.prepareOfflineLibrary() }
		await store.waitUntilSnapshotIsPaused()
		var displayStarted = false
		let display = Task {
			displayStarted = true
			await model.loadForDisplay(collection: .smart(.forYou))
		}
		while displayStarted == false { await Task.yield() }
		model.disconnect()
		model.password = "password"
		await model.connect()
		let current = makeArticle(id: "current-display-story")
		model.setArticles([current], for: .forYou)
		model.errorMessage = "Current display message"
		let requestCountBefore = await transport.requests.count
		await store.resumeSnapshot()
		await preparation.value
		await display.value

		#expect(await transport.requests.count == requestCountBefore)
		#expect(model.errorMessage == "Current display message")
		#expect(model.allArticles(for: .forYou).map(\.id) == [current.id])
		// Only the new session's display may consume its launch-result suppression.
		await model.loadForDisplay(collection: .smart(.forYou))
		#expect(await transport.requests.count == requestCountBefore)
		#expect(model.allArticles(for: .forYou).map(\.id) == [current.id])
	}

	@Test(.timeLimit(.minutes(1)), arguments: [false, true])
	func oldTodayPruningDoesNotStartARecursiveLoadInTheNextSession(sameAccount: Bool) async throws {
		let original = try makeSession(token: "today-pruning-original")
		let transport = PausingSubscriptionHTTPClient(pausedPath: "/unused", loginToken: sameAccount ? original.token : "today-pruning-current")
		let store = PausingOfflineLibraryStore()
		let model = try makeModel(httpClient: transport, session: original, offlineStore: store, offlineSynchronizationEnabled: false)
		let today = ReaderNavigationItem.smart(.today, unreadCount: 1)
		model.setNavigation(ReaderNavigationState(items: [today]))
		model.select(section: .today)
		let day = ReaderLocalDayBounds.localDay(containing: .now)
		model.setArticles([makeArticle(id: "old-pruned-today", receivedDate: day.start.addingTimeInterval(-60))], for: today)
		await store.pauseNextArticleSave(for: today.id)
		let load = Task { await model.load(collection: today, now: day.start.addingTimeInterval(60)) }
		await store.waitUntilArticleSaveIsPaused()
		model.disconnect()
		model.password = "password"
		await model.connect()
		model.setNavigation(ReaderNavigationState(items: [today]))
		let current = makeArticle(id: "current-pruned-today", receivedDate: day.start.addingTimeInterval(120))
		model.setArticles([current], for: today)
		model.select(section: .today)
		model.select(article: current)
		model.errorMessage = "Current pruning message"
		let requestCountBefore = await transport.requests.count
		await store.resumeArticleSave()
		await load.value

		#expect(await transport.requests.count == requestCountBefore)
		#expect(model.errorMessage == "Current pruning message")
		#expect(model.selectedArticleID == current.id)
		#expect(model.allArticles(for: today).map(\.id) == [current.id])
		if sameAccount == false {
			let originalSnapshot = try await store.loadSnapshot(accountID: original.storageIdentity)
			#expect((originalSnapshot.articlesByCollection[today.id] ?? []).isEmpty)
			#expect(originalSnapshot.navigation?.items.map(\.id) == [today.id])
		}
	}

	@Test(.timeLimit(.minutes(1)), arguments: ["open", "read", "star"], [false, true])
	func oldNotificationPreparationDoesNotApplyAnActionToTheNextSession(actionName: String, sameAccount: Bool) async throws {
		let original = try makeSession(token: "notification-original")
		let target = makeArticle(id: "shared-notification-story")
		let transport = PausingSubscriptionHTTPClient(
			pausedPath: "/unused", loginToken: sameAccount ? original.token : "notification-current",
			responses: ["/api/v1/recommendations": try responseData(items: [target])],
		)
		let store = PausingOfflineLibraryStore()
		let durable = OfflineMutation(id: "original-notification-read", kind: .setRead, itemIds: ["old-durable-read"], value: true, scope: .single)
		try await store.enqueue(durable, accountID: original.storageIdentity)
		let model = try makeModel(httpClient: transport, session: original, offlineStore: store)
		let action: ReaderNotificationAction = actionName == "open" ? .open(articleID: target.id) : actionName == "read" ? .markRead(articleID: target.id) : .star(articleID: target.id)
		await store.pauseNextSnapshot()
		let notification = Task { await model.handleNotificationAction(action) }
		await store.waitUntilSnapshotIsPaused()
		model.disconnect()
		model.password = "password"
		await model.connect()
		let currentAccount = try #require(model.session).storageIdentity
		let selected = makeArticle(id: "current-notification-selection")
		model.setArticles([target, selected], for: .forYou)
		model.select(section: .forYou)
		model.select(article: selected)
		model.errorMessage = "Current notification message"
		let queuedBefore = try await store.pendingMutations(accountID: currentAccount, limit: 100)
		let requestsBefore = await transport.requests.count
		await store.resumeSnapshot()
		await notification.value

		#expect(await transport.requests.count == requestsBefore)
		#expect(model.selectedArticleID == selected.id)
		#expect(model.errorMessage == "Current notification message")
		let unchanged = try #require(model.allArticles(for: .forYou).first(where: { $0.id == target.id }))
		#expect(unchanged.isRead == false && unchanged.isStarred == false)
		let queuedAfter = try await store.pendingMutations(accountID: currentAccount, limit: 100)
		#expect(queuedAfter.map(\.mutation.id) == queuedBefore.map(\.mutation.id))
		#expect(queuedAfter.map(\.attempts) == queuedBefore.map(\.attempts))
		#expect(try await store.pendingMutations(accountID: original.storageIdentity, limit: 100).contains(where: { $0.mutation.id == durable.id }))

		await model.handleNotificationAction(action)
		let updated = try #require(model.allArticles(for: .forYou).first(where: { $0.id == target.id }))
		if actionName == "open" { #expect(model.selectedArticleID == target.id) }
		else if actionName == "read" { #expect(updated.isRead) }
		else { #expect(updated.isStarred) }
		let currentQueue = try await store.pendingMutations(accountID: currentAccount, limit: 100)
		#expect(currentQueue.count == queuedBefore.count + (actionName == "open" ? 0 : 1))
	}

	@Test(.timeLimit(.minutes(1)), arguments: ["feed", "folder", "article"], [false, true])
	func oldDeepLinkPreparationDoesNotNavigateTheNextSession(destination: String, sameAccount: Bool) async throws {
		let original = try makeSession(token: "deep-link-original")
		let target = makeArticle(id: "shared-deep-link-story", feedKey: "shared")
		let transport = PausingSubscriptionHTTPClient(
			pausedPath: "/unused", loginToken: sameAccount ? original.token : "deep-link-current",
			responses: ["/api/v1/recommendations": try responseData(items: [target])],
		)
		let store = PausingOfflineLibraryStore()
		let durable = OfflineMutation(id: "original-deep-link-read", kind: .setRead, itemIds: ["old-durable-read"], value: true, scope: .single)
		try await store.enqueue(durable, accountID: original.storageIdentity)
		let model = try makeModel(httpClient: transport, session: original, offlineStore: store)
		let link: PigeonDeepLink = destination == "feed" ? .feed("feed/shared") : destination == "folder" ? .folder("Shared Folder") : .article(target.id, collection: "feed/shared")
		await store.pauseNextSnapshot()
		let navigation = Task { await model.handleDeepLink(link.url) }
		await store.waitUntilSnapshotIsPaused()
		model.disconnect()
		model.password = "password"
		await model.connect()
		let currentAccount = try #require(model.session).storageIdentity
		installSubscriptions([makeSubscription(id: "feed/shared", key: "shared", title: "Shared", folder: "Shared Folder")], on: model)
		let feed = try #require(model.navigation.items.first(where: { $0.kind == .feed }))
		let folder = try #require(model.folderNavigationItems.first)
		model.setArticles([target], for: feed)
		model.setArticles([target], for: folder)
		let selected = makeArticle(id: "current-deep-link-selection")
		model.setArticles([selected], for: .forYou)
		model.select(section: .forYou)
		model.select(article: selected)
		model.errorMessage = "Current deep-link message"
		let queuedBefore = try await store.pendingMutations(accountID: currentAccount, limit: 100)
		let requestsBefore = await transport.requests.count
		await store.resumeSnapshot()
		await navigation.value

		#expect(await transport.requests.count == requestsBefore)
		#expect(model.selectedNavigationID == ReaderSection.forYou.rawValue)
		#expect(model.selectedArticleID == selected.id)
		#expect(model.errorMessage == "Current deep-link message")
		#expect(model.isFolderExpanded(folder) == false)
		let queuedAfter = try await store.pendingMutations(accountID: currentAccount, limit: 100)
		#expect(queuedAfter.map(\.mutation.id) == queuedBefore.map(\.mutation.id))
		#expect(queuedAfter.map(\.attempts) == queuedBefore.map(\.attempts))
		#expect(try await store.pendingMutations(accountID: original.storageIdentity, limit: 100).contains(where: { $0.mutation.id == durable.id }))

		await model.handleDeepLink(link.url)
		#expect(model.selectedNavigationID == (destination == "folder" ? folder.id : feed.id))
		if destination == "article" { #expect(model.selectedArticleID == target.id) }
	}

	@Test(.timeLimit(.minutes(1)), arguments: [false, true])
	func oldArticleDeepLinkDoesNotSelectAnArticleAfterItsLoadCrossesSessions(sameAccount: Bool) async throws {
		let original = try makeSession(token: "article-link-original")
		let transport = PausingSubscriptionHTTPClient(
			pausedPath: "/reader/api/0/stream/items/ids", loginToken: sameAccount ? original.token : "article-link-current",
			responses: ["/reader/api/0/stream/items/ids": streamIDsData(ids: [], continuation: nil)],
		)
		let model = try makeModel(httpClient: transport, session: original, offlineSynchronizationEnabled: false)
		installSubscriptions([makeSubscription(id: "feed/shared", key: "shared", title: "Shared", folder: nil)], on: model)
		let target = makeArticle(id: "old-article-deep-link", feedKey: "shared")
		model.setArticles([target], for: .forYou)
		let link = Task { await model.handleDeepLink(PigeonDeepLink.article(target.id, collection: "feed/shared").url) }
		await transport.waitUntilPaused()
		model.disconnect()
		model.password = "password"
		await model.connect()
		let current = makeArticle(id: "current-article-deep-link")
		let currentTarget = makeArticle(id: target.id, title: "The current account’s linked story")
		model.setArticles([current, currentTarget], for: .forYou)
		model.select(section: .forYou)
		model.select(article: current)
		model.errorMessage = "Current article-link message"
		let requestsBefore = await transport.requests.count
		await transport.resume()
		await link.value

		#expect(await transport.requests.count == requestsBefore)
		#expect(model.selectedNavigationID == ReaderSection.forYou.rawValue)
		#expect(model.selectedArticleID == current.id)
		#expect(model.errorMessage == "Current article-link message")
	}

	@Test(.timeLimit(.minutes(1)), arguments: [false, true])
	func oldBackgroundSnapshotDoesNotRefreshOrReportSuccessForTheNextSession(sameAccount: Bool) async throws {
		let background = BackgroundRefreshManager.shared
		try #require(BackgroundRefreshPolicy.shouldRefresh(pathIsSatisfied: background.pathIsSatisfied, isConstrained: background.pathIsConstrained, allowsLowDataMode: true))
		let original = try makeSession(token: "background-original")
		let transport = PausingSubscriptionHTTPClient(
			pausedPath: "/unused", loginToken: sameAccount ? original.token : "background-current",
			responses: ["/api/v1/recommendations": try responseData(items: [])],
		)
		let store = PausingOfflineLibraryStore()
		let durable = OfflineMutation(id: "original-background-read", kind: .setRead, itemIds: ["old-durable-read"], value: true, scope: .single)
		try await store.enqueue(durable, accountID: original.storageIdentity)
		let model = try makeModel(httpClient: transport, session: original, offlineStore: store)
		model.allowsLowDataBackgroundRefresh = true
		await store.pauseNextSnapshot()
		let refresh = Task { await model.performBackgroundRefresh() }
		await store.waitUntilSnapshotIsPaused()
		model.disconnect()
		model.password = "password"
		await model.connect()
		let currentAccount = try #require(model.session).storageIdentity
		let currentMutation = OfflineMutation(id: "current-background-read", kind: .setRead, itemIds: ["current-durable-read"], value: true, scope: .single)
		try await store.enqueue(currentMutation, accountID: currentAccount)
		let queuedBefore = try await store.pendingMutations(accountID: currentAccount, limit: 100)
		let requestsBefore = await transport.requests.count
		await store.resumeSnapshot()
		#expect(await refresh.value == false)

		#expect(await transport.requests.count == requestsBefore)
		#expect(model.lastBackgroundRefreshAt == nil)
		#expect(model.allArticles(for: .forYou).isEmpty)
		let queuedAfter = try await store.pendingMutations(accountID: currentAccount, limit: 100)
		#expect(queuedAfter.map(\.mutation.id) == queuedBefore.map(\.mutation.id))
		#expect(queuedAfter.map(\.attempts) == queuedBefore.map(\.attempts))
		#expect(try await store.pendingMutations(accountID: original.storageIdentity, limit: 100).contains(where: { $0.mutation.id == durable.id }))
	}

	@Test(.timeLimit(.minutes(1)), arguments: ["read", "star"])
	func oldPendingStateSnapshotCannotRevertANewerActionAfterSameAccountReconnect(field: String) async throws {
		let original = try makeSession(token: "pending-state-reconnect")
		let target = makeArticle(id: "pending-state-target")
		let transport = PausingSubscriptionHTTPClient(
			pausedPath: "/unused", loginToken: original.token,
			responses: ["/api/v1/recommendations": try responseData(items: [target])],
		)
		let store = PausingOfflineLibraryStore()
		let model = try makeModel(httpClient: transport, session: original, offlineStore: store, offlineSynchronizationEnabled: false)
		let collection = ReaderNavigationItem.smart(.forYou)
		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.setArticles([target], for: collection)
		if field == "read" { await model.setRead(target, read: true) }
		else { await model.setStarred(target, starred: true) }
		await store.pauseNextPendingStateSnapshot()
		let oldLoad = Task { await model.load(collection: collection, force: true) }
		await store.waitUntilPendingStateSnapshotIsPaused()

		model.disconnect()
		model.password = "password"
		await model.connect()
		#expect(model.session?.storageIdentity == original.storageIdentity)
		model.setNavigation(ReaderNavigationState(items: [collection]))
		var current = target
		current.isRead = field == "read"
		current.isStarred = field == "star"
		model.setArticles([current], for: collection)
		if field == "read" { await model.setRead(current, read: false) }
		else { await model.setStarred(current, starred: false) }
		let queueBefore = try await store.pendingMutations(accountID: original.storageIdentity, limit: 100)
		let requestsBefore = await transport.requests.count
		await store.resumePendingStateSnapshot()
		await oldLoad.value

		// This is the real reader's explicit-row action merge, after a bounded
		// refresh has removed a row that is still presented on screen.
		let retained = makeArticle(id: "still-presented-row")
		model.retainPresentedArticles([retained], in: collection)
		let restored = try #require(model.allArticles(for: collection).first { $0.id == target.id })
		if field == "read" { #expect(restored.isRead == false) }
		else { #expect(restored.isStarred == false) }
		#expect(model.allArticles(for: collection).contains { $0.id == retained.id })
		#expect(await transport.requests.count == requestsBefore)
		let queueAfter = try await store.pendingMutations(accountID: original.storageIdentity, limit: 100)
		#expect(queueAfter.map(\.mutation) == queueBefore.map(\.mutation))
		#expect(queueAfter.map(\.attempts) == queueBefore.map(\.attempts))
	}

	@Test(.timeLimit(.minutes(2)), arguments: ["read", "star"])
	func longOfflineQueuePreservesTheLatestActionBeyondTheFirstTenThousand(field: String) async throws {
		let session = try makeSession(token: "long-pending-queue-\(field)")
		let directory = FileManager.default.temporaryDirectory.appendingPathComponent("PigeonLongQueue-\(UUID().uuidString)", isDirectory: true)
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: directory) }
		let databaseURL = directory.appendingPathComponent("library.sqlite")
		let store = OfflineLibraryStore(databaseURL: databaseURL)
		var target = makeArticle(id: "77", readerId: "tag:google.com,2005:reader/item/000000000000004d")
		target.isRead = field == "read"
		target.isStarred = field == "star"
		let kind: OfflineMutationKind = field == "read" ? .setRead : .setStarred
		_ = try await store.pendingMutations(accountID: session.storageIdentity, limit: 1)
		try seedLongOfflineQueue(databaseURL: databaseURL, accountID: session.storageIdentity, targetID: target.id, targetKind: kind)
		let transport = PausingSubscriptionHTTPClient(
			pausedPath: "/unused", loginToken: session.token,
			responses: ["/api/v1/recommendations": try responseData(items: [target])],
		)
		let model = try makeModel(httpClient: transport, session: session, offlineStore: store, offlineSynchronizationEnabled: false)
		let collection = ReaderNavigationItem.smart(.forYou)
		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.setArticles([target], for: collection)
		if field == "read" { await model.setRead(target, read: false) }
		else { await model.setStarred(target, starred: false) }
		let queryStartedAt = ContinuousClock.now
		let queueBefore = try await store.pendingMutations(accountID: session.storageIdentity, limit: Int.max)
		let queryDuration = queryStartedAt.duration(to: .now)
		let payloadBytes = try queueBefore.reduce(0) { $0 + (try JSONEncoder().encode($1.mutation)).count }
		print("Long queue fixture \(field): \(queueBefore.count) actions, \(payloadBytes) encoded bytes, complete FIFO read \(queryDuration).")
		#expect(queueBefore.count == 10_001)
		#expect(queueBefore.last?.mutation.kind == kind)
		#expect(queueBefore.last?.mutation.value == false)
		let beforeRefresh = try #require(model.allArticles(for: collection).first { $0.id == target.id })
		if field == "read" { #expect(beforeRefresh.isRead == false) }
		else { #expect(beforeRefresh.isStarred == false) }

		await model.load(collection: collection, force: true)
		let refreshed = try #require(model.allArticles(for: collection).first { $0.id == target.id })
		if field == "read" { #expect(refreshed.isRead == false) }
		else { #expect(refreshed.isStarred == false) }
		let queueAfter = try await store.pendingMutations(accountID: session.storageIdentity, limit: Int.max)
		#expect(queueAfter.map(\.mutation) == queueBefore.map(\.mutation))
		#expect(queueAfter.map(\.attempts) == queueBefore.map(\.attempts))
	}

	@Test func addFeedDeepLinkStillPresentsAndConsumesThePendingRequestBeforeSignIn() async throws {
		let model = try makeModel(httpClient: MockHTTPClient(), offlineSynchronizationEnabled: false)
		model.disconnect()
		let suiteName = "pigeon-unauthenticated-deep-link-\(UUID().uuidString)"
		let defaults = try #require(UserDefaults(suiteName: suiteName))
		defer { defaults.removePersistentDomain(forName: suiteName) }
		let feedURL = try #require(URL(string: "https://example.com/new-feed.xml"))
		PendingFeedStore.save(feedURL, defaults: defaults)
		await model.handleDeepLink(PigeonDeepLink.add(feedURL).url, pendingFeedDefaults: defaults)

		#expect(model.session == nil)
		#expect(model.pendingFeedRequest?.url == feedURL)
		#expect(PendingFeedStore.consume(defaults: defaults) == nil)
	}

	@Test(.timeLimit(.minutes(1))) func accountSwitchDoesNotCarryBootstrapSelectionIntoTheNextAccount() async throws {
		let firstSession = try makeSession(token: "bootstrap-first-account")
		let secondSession = try makeSession(token: "bootstrap-second-account")
		let firstFeed = ReaderNavigationItem(
			id: "feed/first",
			title: "First account feed",
			streamID: "feed/first",
			kind: .feed,
			unreadCount: 2,
			parentID: nil,
			feedKey: "first",
			iconURL: nil,
			smartSection: nil,
		)
		let secondFeed = ReaderNavigationItem(
			id: "feed/second",
			title: "Second account feed",
			streamID: "feed/second",
			kind: .feed,
			unreadCount: 8,
			parentID: nil,
			feedKey: "second",
			iconURL: nil,
			smartSection: nil,
		)
		let firstNavigation = ReaderNavigationState(items: [.smart(.forYou, unreadCount: 2), firstFeed])
		let secondNavigation = ReaderNavigationState(items: [.smart(.forYou, unreadCount: 8), secondFeed])
		let provider = TestBootstrapProvider(snapshots: [
			firstSession.storageIdentity: OfflineLibraryBootstrapSnapshot(
				accountID: firstSession.storageIdentity,
				navigation: firstNavigation,
			),
			secondSession.storageIdentity: OfflineLibraryBootstrapSnapshot(
				accountID: secondSession.storageIdentity,
				navigation: secondNavigation,
			),
		])
		let store = PausingOfflineLibraryStore()
		let model = try makeModel(
			httpClient: MockHTTPClient(shouldFail: true),
			session: firstSession,
			offlineStore: store,
			bootstrapProvider: provider,
		)
		model.select(item: firstFeed)
		#expect(model.selectedNavigationID == firstFeed.id)

		model.session = secondSession
		await store.pauseNextSnapshot()
		let preparation = Task { await model.prepareOfflineLibrary() }
		await store.waitUntilSnapshotIsPaused()

		#expect(model.selectedNavigationID == ReaderSection.forYou.rawValue)
		#expect(model.navigation.item(withID: firstFeed.id) == nil)
		#expect(model.navigation.item(withID: secondFeed.id)?.unreadCount == 8)

		await store.resumeSnapshot()
		await preparation.value
	}

	@Test(.timeLimit(.minutes(1))) func presentationChangesDuringBootstrapSurviveCanonicalRestoration() async throws {
		let session = try makeSession(token: "bootstrap-presentation-changes")
		let accountID = session.storageIdentity
		let feed = ReaderNavigationItem(
			id: "feed/presentation",
			title: "Presentation feed",
			streamID: "feed/presentation",
			kind: .feed,
			unreadCount: 3,
			parentID: nil,
			feedKey: "presentation",
			iconURL: nil,
			smartSection: nil,
		)
		let navigation = ReaderNavigationState(items: [.smart(.forYou, unreadCount: 3), feed])
		let subscription = makeSubscription(id: feed.id, key: "presentation", title: feed.title, folder: nil)
		let store = PausingOfflineLibraryStore()
		try await store.seed(
			navigation: navigation,
			subscriptions: [subscription],
			articlesByCollection: [:],
			restoration: ReaderRestorationState(
				selectedNavigationID: ReaderSection.forYou.rawValue,
				selectedArticleIDs: [:],
				sortOrders: [feed.id: ArticleSortOrder.oldest.rawValue],
				articleFilters: [feed.id: ReaderArticleFilter.read.rawValue],
				sidebarFilter: ReaderSidebarFilter.all.rawValue,
				expandedFolderIDs: [],
				compactColumn: .sidebar,
				readerModes: [:],
				articleScrollOffsets: [:],
			),
			accountID: accountID,
		)
		let provider = TestBootstrapProvider(snapshots: [
			accountID: OfflineLibraryBootstrapSnapshot(
				accountID: accountID,
				navigation: navigation,
				subscriptions: [subscription],
				// Omitted preferences are valid for Home, but must not permit
				// canonical restoration to overwrite edits made during hydration.
			),
		])
		let model = try makeModel(
			httpClient: MockHTTPClient(shouldFail: true),
			session: session,
			offlineStore: store,
			bootstrapProvider: provider,
		)

		await store.pauseNextSnapshot()
		let preparation = Task { await model.prepareOfflineLibrary() }
		defer { Task { await store.resumeSnapshot() } }
		await store.waitUntilSnapshotIsPaused()

		model.setSortOrder(.score, for: feed)
		model.setArticleFilter(.all, for: feed)
		model.sidebarFilter = .unread

		await store.resumeSnapshot()
		await preparation.value

		#expect(model.sortOrder(for: feed) == .score)
		#expect(model.articleFilter(for: feed) == .all)
		#expect(model.sidebarFilter == .unread)
	}

	@Test(.timeLimit(.minutes(1))) func persistedEmptyNavigationReleasesInitialLoadingBeforeSyncFinishes() async throws {
		let session = try makeSession(token: "known-empty-library")
		let store = OfflineLibraryStore.inMemory()
		try await store.saveNavigation(
			ReaderNavigationState(items: [.smart(.forYou)], expandedFolderIDs: []),
			accountID: session.storageIdentity,
		)
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled, session: session, offlineStore: store)
		let preparation = Task { await model.prepareOfflineLibrary() }

		let page = await controlled.nextRequest()
		#expect(page.request.url?.path == "/api/v1/recommendations")
		#expect(model.isInitialLibraryLoading == false)
		await controlled.resolve(page, data: try responseData(items: []))
		let sync = await controlled.nextRequest()
		#expect(sync.request.url?.path == "/api/v1/sync")
		await controlled.fail(sync, with: URLError(.notConnectedToInternet))
		await preparation.value

		#expect(model.allArticles(for: .forYou).isEmpty)
		#expect(model.isInitialLibraryLoading == false)
	}

	@Test(.timeLimit(.minutes(1))) func coldInitialLoadingWaitsForNavigationResolutionWhileSyncIsHeld() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled)
		#expect(model.isInitialLibraryLoading)
		let preparation = Task { await model.prepareOfflineLibrary() }

		let page = await controlled.nextRequest()
		#expect(page.request.url?.path == "/api/v1/recommendations")
		await controlled.resolve(page, data: try responseData(items: []))
		let sync = await controlled.nextRequest()
		#expect(sync.request.url?.path == "/api/v1/sync")

		let navigation = Task {
			await model.loadNavigation(force: true, reportError: false)
		}
		for _ in 0..<5 {
			let request = await controlled.nextRequest()
			switch request.request.url?.path {
			case "/reader/api/0/subscription/list":
				await controlled.resolve(request, data: Data(#"{"subscriptions":[]}"#.utf8))
			case "/reader/api/0/unread-count":
				await controlled.resolve(request, data: Data(#"{"unreadcounts":[]}"#.utf8))
			case "/api/v1/browser/articles/count":
				await controlled.resolve(request, data: Data(#"{"count":0}"#.utf8))
			case "/reader/api/0/stream/items/ids":
				await controlled.resolve(request, data: Data(#"{"itemRefs":[]}"#.utf8))
			default:
				Issue.record("Unexpected navigation request: \(request.request.url?.absoluteString ?? "missing URL")")
				await controlled.resolve(request)
			}
		}
		#expect(await navigation.value)
		#expect(model.navigation.items.isEmpty == false)
		#expect(model.isInitialLibraryLoading == false)

		await controlled.fail(sync, with: URLError(.notConnectedToInternet))
		await preparation.value
	}

	@Test(.timeLimit(.minutes(1))) func pendingMutationReadFailureDoesNotHideHealthyColdPage() async throws {
		let session = try makeSession(token: "pending-read-before-page")
		let store = PausingOfflineLibraryStore()
		let mutation = OfflineMutation(
			id: "pending-read-failure",
			kind: .setRead,
			itemIds: ["pending-reader-id"],
			value: true,
			scope: .single,
		)
		try await store.enqueue(mutation, accountID: session.storageIdentity)
		await store.failNextPendingMutations()
		let controlled = ControlledHTTPClient()
		let model = try makeModel(
			httpClient: controlled,
			session: session,
			offlineStore: store,
			offlineSynchronizationEnabled: false,
		)

		let load = Task { await model.load(section: .forYou, force: true) }
		let request = await controlled.nextRequest()
		#expect(request.request.url?.path == "/api/v1/recommendations")
		await controlled.resolve(
			request,
			data: try responseData(items: [makeArticle(id: "pending-read-page", readerId: "pending-reader-id")]),
		)
		await load.value

		#expect(model.allArticles(for: .forYou).map(\.id) == ["pending-read-page"])
		#expect(model.allArticles(for: .forYou).first?.isRead == false)
		#expect(model.errorMessage == LaunchStoreError.pendingMutationsUnavailable.localizedDescription)
		#expect(try await store.pendingMutations(accountID: session.storageIdentity, limit: Int.max).map(\.mutation.id) == [mutation.id])
	}

	@Test(.timeLimit(.minutes(1))) func pendingMutationReadFailurePreservesKnownOptimisticState() async throws {
		let session = try makeSession(token: "pending-read-known-state")
		let store = PausingOfflineLibraryStore()
		let mutation = OfflineMutation(
			id: "pending-known-state",
			kind: .setRead,
			itemIds: ["10"],
			value: true,
			scope: .single,
		)
		try await store.enqueue(mutation, accountID: session.storageIdentity)
		await store.failNextPendingMutations()
		let legacyID = "tag:google.com,2005:reader/item/000000000000000a"
		let known = makeArticle(id: legacyID, isRead: true, isStarred: true, readerId: legacyID)
		let live = makeArticle(id: "10", isRead: false, isStarred: false, readerId: "10")
		let controlled = ControlledHTTPClient()
		let model = try makeModel(
			httpClient: controlled,
			session: session,
			offlineStore: store,
			offlineSynchronizationEnabled: false,
		)
		model.setArticles([known], for: .forYou)

		let load = Task { await model.load(section: .forYou, force: true) }
		let request = await controlled.nextRequest()
		await controlled.resolve(request, data: try responseData(items: [live]))
		await load.value

		let displayed = try #require(model.allArticles(for: .forYou).first)
		#expect(displayed.id == live.id)
		#expect(displayed.isRead)
		#expect(displayed.isStarred)
		#expect(model.errorMessage == LaunchStoreError.pendingMutationsUnavailable.localizedDescription)
	}

	@Test(arguments: [500, 504]) func coldPageRetriesTransientServerStatus(statusCode: Int) async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled)
		let preparation = Task { await model.prepareOfflineLibrary() }

		let failedPage = await controlled.nextRequest()
		#expect(failedPage.request.url?.path == "/api/v1/recommendations")
		await controlled.resolve(failedPage, data: Data("temporary failure".utf8), statusCode: statusCode)

		let retryPage = await controlled.nextRequest()
		#expect(retryPage.request.url?.path == "/api/v1/recommendations")
		await controlled.resolve(
			retryPage,
			data: try responseData(items: [makeArticle(id: "server-retry-\(statusCode)")]),
		)
		let syncRequest = await controlled.nextRequest()
		#expect(syncRequest.request.url?.path == "/api/v1/sync")
		await controlled.fail(syncRequest, with: URLError(.notConnectedToInternet))
		await preparation.value

		#expect(model.allArticles(for: .forYou).map(\.id) == ["server-retry-\(statusCode)"])
		#expect(await controlled.requestCount() == 3)
	}

	@Test(.timeLimit(.minutes(1))) func coldPageRetriesOneTransientFailure() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled)
		let preparation = Task { await model.prepareOfflineLibrary() }

		let failedPage = await controlled.nextRequest()
		#expect(failedPage.request.url?.path == "/api/v1/recommendations")
		await controlled.fail(failedPage, with: URLError(.notConnectedToInternet))

		let retryPage = await controlled.nextRequest()
		#expect(retryPage.request.url?.path == "/api/v1/recommendations")
		guard retryPage.request.url?.path == "/api/v1/recommendations" else {
			await controlled.fail(retryPage, with: URLError(.notConnectedToInternet))
			await preparation.value
			return
		}
		await controlled.resolve(retryPage, data: try responseData(items: [makeArticle(id: "retried-launch-page")]))
		let syncRequest = await controlled.nextRequest()
		#expect(syncRequest.request.url?.path == "/api/v1/sync")
		await controlled.fail(syncRequest, with: URLError(.notConnectedToInternet))
		await preparation.value

		#expect(model.allArticles(for: .forYou).map(\.id) == ["retried-launch-page"])
		#expect(await controlled.requestCount() == 3)
	}

	@Test(.timeLimit(.minutes(1))) func sceneActivationRecoversColdPageWhileSyncIsSuspended() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled)
		let preparation = Task { await model.prepareOfflineLibrary() }
		let firstPage = await controlled.nextRequest()
		await controlled.fail(firstPage, with: PigeonError.server(statusCode: 500, message: "launch page failed"))
		let exhaustedRetry = await controlled.nextRequest()
		#expect(exhaustedRetry.request.url?.path == "/api/v1/recommendations")
		await controlled.resolve(exhaustedRetry, data: Data("launch page still unavailable".utf8), statusCode: 504)
		let suspendedSync = await controlled.nextRequest()
		#expect(suspendedSync.request.url?.path == "/api/v1/sync")

		let recovery = Task { await model.handleLocalDayChange() }
		let recoveryPage = await controlled.nextRequest()
		#expect(recoveryPage.request.url?.path == "/api/v1/recommendations")
		await controlled.resolve(
				recoveryPage,
				data: try responseData(items: [makeArticle(id: "foreground-recovery")]),
		)
		_ = await recovery.value
		#expect(model.allArticles(for: .forYou).map(\.id) == ["foreground-recovery"])

		await controlled.fail(suspendedSync, with: URLError(.notConnectedToInternet))
		await preparation.value
		#expect(model.allArticles(for: .forYou).map(\.id) == ["foreground-recovery"])
	}

	@Test(.timeLimit(.minutes(1))) func successfulEmptyColdPageDoesNotRetryOnActivation() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled)
		let preparation = Task { await model.prepareOfflineLibrary() }
		let page = await controlled.nextRequest()
		#expect(page.request.url?.path == "/api/v1/recommendations")
		await controlled.resolve(page, data: try responseData(items: []))
		let sync = await controlled.nextRequest()
		#expect(sync.request.url?.path == "/api/v1/sync")
		await controlled.fail(sync, with: URLError(.notConnectedToInternet))
		await preparation.value

		let requestCount = await controlled.requestCount()
		await model.handleLocalDayChange()
		#expect(await controlled.requestCount() == requestCount)
		#expect(model.allArticles(for: .forYou).isEmpty)
	}

	@Test(.timeLimit(.minutes(1))) func cancelledColdPageWaitsForReactivationBeforeRetrying() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled)
		let preparation = Task { await model.prepareOfflineLibrary() }
		let cancelledPage = await controlled.nextRequest()
		#expect(cancelledPage.request.url?.path == "/api/v1/recommendations")
		await controlled.fail(cancelledPage, with: URLError(.cancelled))
		let sync = await controlled.nextRequest()
		#expect(sync.request.url?.path == "/api/v1/sync")
		await controlled.fail(sync, with: URLError(.notConnectedToInternet))
		await preparation.value

		let recovery = Task { await model.handleLocalDayChange() }
		let retryPage = await controlled.nextRequest()
		#expect(retryPage.request.url?.path == "/api/v1/recommendations")
		await controlled.resolve(retryPage, data: try responseData(items: [makeArticle(id: "cancelled-page-recovery")]))
		_ = await recovery.value

		#expect(model.allArticles(for: .forYou).map(\.id) == ["cancelled-page-recovery"])
		#expect(model.isInitialLibraryLoading == false)
		#expect(await controlled.requestCount() == 3)
	}

	@Test(.timeLimit(.minutes(1))) func cancelledTodayRefreshAfterMidnightRetriesOnReactivation() async throws {
		let session = try makeSession(token: "today-midnight-cancelled-refresh")
		let store = OfflineLibraryStore.inMemory()
		let today = ReaderNavigationItem.smart(.today, unreadCount: 1)
		let accountID = session.storageIdentity
		try await store.saveNavigation(
			ReaderNavigationState(items: [today]),
			accountID: accountID,
		)
		try await store.saveRestoration(
			ReaderRestorationState(
				selectedNavigationID: today.id,
				selectedArticleIDs: [:],
				sortOrders: [:],
				articleFilters: [:],
				sidebarFilter: ReaderSidebarFilter.all.rawValue,
				expandedFolderIDs: [],
				compactColumn: .content,
				readerModes: [:],
				articleScrollOffsets: [:],
			),
			accountID: accountID,
		)

		let controlled = ControlledHTTPClient()
		let model = try makeModel(
			httpClient: controlled,
			session: session,
			offlineStore: store,
		)
		let initialDay = ReaderLocalDayBounds.localDay(containing: .now)
		let nextDay = initialDay.end.addingTimeInterval(60)
		let published = Int(initialDay.start.addingTimeInterval(60).timeIntervalSince1970)
		let todayContentsData: (String, Int) -> Data = { id, published in
			Data(
				"{\"id\":\"user/-/state/com.google/reading-list\",\"updated\":0,\"items\":[{\"id\":\"\(id)\",\"categories\":[],\"title\":\"\(id)\",\"published\":\(published),\"summary\":{\"content\":\"<p>Body</p>\"},\"content\":{\"content\":\"<p>Body</p>\"},\"alternate\":[],\"origin\":{\"streamId\":\"user/-/state/com.google/reading-list\",\"title\":\"Today\",\"htmlUrl\":\"https://example.com\"}}]}".utf8,
			)
		}

		let preparation = Task { await model.prepareOfflineLibrary() }
		let launchForYou = await controlled.nextRequest()
		#expect(launchForYou.request.url?.path == "/api/v1/recommendations")
		await controlled.resolve(launchForYou, data: try responseData(items: []))
		let warmSync = await controlled.nextRequest()
		#expect(warmSync.request.url?.path == "/api/v1/sync")
		await controlled.fail(warmSync, with: URLError(.notConnectedToInternet))
		await preparation.value

		// Finish launch preparation before testing the midnight transition. Home
		// is the launch destination; the user then explicitly opens Today.
		model.select(section: .today)
		let warmTodayLoad = Task {
			await model.load(
				collection: today,
				force: true,
				now: initialDay.start.addingTimeInterval(60),
			)
		}
		let warmIDs = await controlled.nextRequest()
		#expect(warmIDs.request.url?.path == "/reader/api/0/stream/items/ids")
		await controlled.resolve(warmIDs, data: streamIDsData(ids: ["warm-today"], continuation: nil))
		let warmContents = await controlled.nextRequest()
		#expect(warmContents.request.url?.path == "/reader/api/0/stream/items/contents")
		await controlled.resolve(
			warmContents,
			data: todayContentsData("warm-today", published),
		)
		await warmTodayLoad.value
		#expect(model.allArticles(for: today).map(\.id) == ["warm-today"])

		let midnightRefresh = Task { await model.handleLocalDayChange(now: nextDay) }
		let cancelledIDs = await controlled.nextRequest()
		#expect(cancelledIDs.request.url?.path == "/reader/api/0/stream/items/ids")
		await controlled.fail(cancelledIDs, with: URLError(.cancelled))
		#expect(await midnightRefresh.value)
		#expect(model.allArticles(for: today).isEmpty)

		let requestCountBeforeReactivation = await controlled.requestCount()
		let reactivation = Task { await model.handleLocalDayChange(now: nextDay) }
		for _ in 0..<500 {
			if await controlled.requestCount() > requestCountBeforeReactivation { break }
			try await Task.sleep(for: .milliseconds(1))
		}
		let didStartRetry = await controlled.requestCount() > requestCountBeforeReactivation
		#expect(didStartRetry)
		guard didStartRetry else {
			// Keep the pre-fix failure bounded and release any preparation task that
			// the failed assertion may have started before returning.
			model.disconnect()
		_ = await reactivation.value
			return
		}
		let retryIDs = await controlled.nextRequest()
		#expect(retryIDs.request.url?.path == "/reader/api/0/stream/items/ids")
		await controlled.resolve(retryIDs, data: streamIDsData(ids: ["recovered-today"], continuation: nil))
		let retryContents = await controlled.nextRequest()
		#expect(retryContents.request.url?.path == "/reader/api/0/stream/items/contents")
		await controlled.resolve(
			retryContents,
			data: todayContentsData(
				"recovered-today",
				Int(nextDay.timeIntervalSince1970),
			),
		)
		_ = await reactivation.value

		// The test advances the request's day while the simulator clock stays on
		// the original day. Verify the recovered page and badge, not the display
		// accessor that intentionally filters against the actual system clock.
		let recoveredSnapshot = try await store.loadSnapshot(accountID: accountID)
		#expect(recoveredSnapshot.articlesByCollection[today.id]?.map(\.id) == ["recovered-today"])
		#expect(model.navigation.item(withID: today.id)?.unreadCount == 1)
		let retryQuery = URLComponents(url: try #require(retryIDs.request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
		let retryLowerBound = retryQuery.first(where: { $0.name == "ot" })?.value
		#expect(retryLowerBound == String(Int(ReaderLocalDayBounds.localDay(containing: nextDay).start.timeIntervalSince1970) - 1))
	}

	@Test func successfulCollectionLoadClearsStaleOfflineState() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled)

		let preparation = Task { await model.prepareOfflineLibrary() }
		let firstRequest = await controlled.nextRequest()
		#expect(firstRequest.request.url?.path == "/api/v1/recommendations")
		await controlled.resolve(firstRequest, data: try responseData(items: []))
		let syncRequest = await controlled.nextRequest()
		await controlled.fail(syncRequest, with: URLError(.notConnectedToInternet))
		await preparation.value
		#expect(model.isOffline)

		let load = Task { await model.load(section: .forYou, force: true) }
		let collectionRequest = await controlled.nextRequest()
		await controlled.resolve(collectionRequest, data: try responseData(items: [makeArticle(id: "live")]))
		await load.value

		#expect(model.isOffline == false)
		#expect(model.articles(for: .forYou).map(\.id) == ["live"])
	}

	@Test(.timeLimit(.minutes(1))) func initialHydrationPreservesACollectionSelectedWhileSyncIsInFlight() async throws {
		let session = try makeSession(token: "launch-selection-during-sync")
		let store = PausingOfflineLibraryStore()
		let cachedArticle = makeArticle(id: "cached-for-you")
		let navigation = ReaderNavigationState(
			items: ReaderSection.allCases.map { section in
				ReaderNavigationItem.smart(
					section,
					unreadCount: section == .today ? 100 : section == .forYou ? 1 : 0,
				)
			},
			expandedFolderIDs: [],
		)
		try await store.beginFullRebuild(accountID: session.storageIdentity, at: Date(timeIntervalSince1970: 1_000))
		try await store.apply(
			IncrementalSyncPage(cursor: "launch-cursor", hasMore: false, changes: []),
			accountID: session.storageIdentity,
		)
		try await store.saveNavigation(navigation, accountID: session.storageIdentity)
		try await store.finishSynchronization(accountID: session.storageIdentity, at: Date(timeIntervalSince1970: 1_001))
		try await store.saveArticles(
			[cachedArticle],
			collectionID: ReaderSection.forYou.rawValue,
			accountID: session.storageIdentity,
		)
		try await store.saveRestoration(
			ReaderRestorationState(
				selectedNavigationID: ReaderSection.forYou.rawValue,
				selectedArticleIDs: [ReaderSection.forYou.rawValue: cachedArticle.id],
				sortOrders: [:],
				articleFilters: [:],
				sidebarFilter: ReaderSidebarFilter.all.rawValue,
				expandedFolderIDs: [],
				compactColumn: .detail,
				readerModes: [:],
				articleScrollOffsets: [:],
			),
			accountID: session.storageIdentity,
		)
		try await store.markCacheRepairNeeded(
			accountID: session.storageIdentity,
			message: "controlled launch repair",
			at: Date(timeIntervalSince1970: 1_002),
		)

		let controlled = ControlledHTTPClient()
		let model = try makeModel(
			httpClient: controlled,
			session: session,
			offlineStore: store,
		)
		let preparation = Task { await model.prepareOfflineLibrary() }
		let sync = await controlled.nextRequest()
		#expect(sync.request.url?.path == "/api/v1/sync")

		// This selection is a live user action while the full rebuild is waiting on
		// its sync response. The later staged and committed snapshot reads must not
		// re-import the old For You/article destination.
		model.select(section: .today)
		#expect(model.selectedNavigationID == ReaderSection.today.rawValue)
		#expect(model.preferredCompactColumn == .content)

		// The full rebuild reads one staged snapshot before navigation refresh and a
		// second committed snapshot afterward. Pause both so the test observes the
		// selection across each hydration boundary.
		await store.pauseNextSnapshot()
		await controlled.resolve(sync, data: Data(#"{"cursor":"repaired-cursor","hasMore":false,"changes":[]}"#.utf8))
		await store.waitUntilSnapshotPauseCount(1)
		await store.pauseNextSnapshot()
		await store.resumeSnapshot()

		for _ in 0..<5 {
			let request = await controlled.nextRequest()
			switch request.request.url?.path {
			case "/reader/api/0/subscription/list":
				await controlled.resolve(request, data: Data(#"{"subscriptions":[]}"#.utf8))
			case "/reader/api/0/unread-count":
				await controlled.resolve(
					request,
					data: Data(#"{"unreadcounts":[{"id":"user/-/state/com.google/reading-list","count":100}]}"#.utf8),
				)
			case "/api/v1/browser/articles/count":
				await controlled.resolve(request, data: Data(#"{"count":0}"#.utf8))
			case "/reader/api/0/stream/items/ids":
				await controlled.resolve(request, data: Data(#"{"itemRefs":[]}"#.utf8))
			default:
				Issue.record("Unexpected navigation request: \(request.request.url?.absoluteString ?? "missing URL")")
				await controlled.resolve(request)
			}
		}
		let library = await controlled.nextRequest()
		#expect(library.request.url?.path == "/reader/api/0/subscription/list")
		await controlled.resolve(library, data: Data(#"{"subscriptions":[]}"#.utf8))
		await store.waitUntilSnapshotPauseCount(2)

		#expect(model.selectedNavigationID == ReaderSection.today.rawValue)
		#expect(model.selectedArticleID == nil)
		#expect(model.preferredCompactColumn == .content)
		#expect(model.navigation.item(withID: ReaderSection.unread.rawValue)?.unreadCount == 100)

		await store.resumeSnapshot()
		let finalTodayIDs = await controlled.nextRequest()
		#expect(finalTodayIDs.request.url?.path == "/reader/api/0/stream/items/ids")
		await controlled.resolve(finalTodayIDs, data: Data(#"{"itemRefs":[]}"#.utf8))
		await preparation.value
		#expect(model.selectedNavigationID == ReaderSection.today.rawValue)
		#expect(model.selectedArticleID == nil)
		#expect(model.preferredCompactColumn == .content)
		#expect(model.navigation.item(withID: ReaderSection.unread.rawValue)?.unreadCount == 100)
	}

	@Test(.timeLimit(.minutes(1))) func todayInitialLoadAdvancesPastAReadOnlyFirstPage() async throws {
		let httpClient = TodayFilteredPageHTTPClient()
		let model = try makeModel(
			httpClient: httpClient,
			offlineSynchronizationEnabled: false,
		)
		let collection = ReaderNavigationItem.smart(.today)
		model.select(section: .today)

		await model.load(collection: collection)

		#expect(model.allArticles(for: collection).count == 51)
		#expect(model.articles(for: collection).map(\.id) == ["today-unread"])
		#expect(model.canLoadMore(collection: collection) == false)
		#expect(await httpClient.todayPageContinuations() == [nil, "today-page-2"])
		#expect(await httpClient.todayPageLimits() == ["50", "50"])
	}

	@Test func cachedSelectedFolderArticlesAreAvailableBeforeOfflinePreparationSyncFinishes() async throws {
		let session = try makeSession(token: "cached-folder-preparation")
		let store = OfflineLibraryStore.inMemory()
		let subscription = makeSubscription(id: "feed/7", key: "alpha", title: "Alpha", folder: "News")
		let readerSubscription = ReaderSubscription(
			id: subscription.id,
			title: subscription.title,
			categories: [ReaderSubscriptionCategory(id: "user/-/label/News", label: "News")],
			url: subscription.url.absoluteString,
		)
		let folderID = "user/-/label/News"
		let cachedArticles = (0..<5).map { makeArticle(id: "cached-folder-\($0)", feedKey: "alpha") }
		let navigation = ReaderNavigationCatalog.make(
			subscriptions: [readerSubscription],
			unreadCounts: [],
			smartCounts: ReaderNavigationSmartCounts(forYou: 0, today: 0, unread: 0, starred: 0),
		)
		let restoration = ReaderRestorationState(
			selectedNavigationID: folderID,
			selectedArticleIDs: [folderID: cachedArticles[0].id],
			sortOrders: [:],
			articleFilters: [:],
			sidebarFilter: ReaderSidebarFilter.all.rawValue,
			expandedFolderIDs: [],
			compactColumn: .content,
			readerModes: [:],
			articleScrollOffsets: [:],
		)
		let accountID = session.storageIdentity
		try await store.saveNavigation(navigation, accountID: accountID)
		try await store.saveSubscriptions([subscription], accountID: accountID)
		try await store.saveArticles(cachedArticles, collectionID: folderID, accountID: accountID)
		try await store.saveArticles(
			[makeArticle(id: "cached-for-you", feedKey: "alpha")],
			collectionID: ReaderSection.forYou.rawValue,
			accountID: accountID,
		)
		try await store.saveRestoration(restoration, accountID: accountID)

		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled, session: session, offlineStore: store)
		let started = DispatchTime.now().uptimeNanoseconds
		let preparation = Task { await model.prepareOfflineLibrary() }
		let syncRequest = await controlled.nextRequest()
		let elapsed = DispatchTime.now().uptimeNanoseconds - started
		let folder = try #require(model.folderNavigationItems.first)
		#expect(syncRequest.request.url?.path == "/api/v1/sync")
		#expect(model.articles(for: folder).map(\.id) == cachedArticles.map(\.id))
		#expect(model.isInitialLibraryLoading == false)
		print("ReaderAppModel cached selected-folder availability: \(String(format: "%.1f", Double(elapsed) / 1_000_000)) ms before sync response")

		await controlled.fail(syncRequest, with: URLError(.notConnectedToInternet))
		await preparation.value
		#expect(model.isOffline)
	}

	@Test(.timeLimit(.minutes(1))) func coldSelectedCollectionPublishesItsFirstPageBeforeOfflineSyncFinishes() async throws {
		for section in [ReaderSection.forYou, .today] {
			let session = try makeSession(token: "cold-\(section.rawValue)-first-page")
			let store = OfflineLibraryStore.inMemory()
			let collection = ReaderNavigationItem.smart(section)
			let accountID = session.storageIdentity
			try await store.saveNavigation(
				ReaderNavigationState(items: [collection], expandedFolderIDs: []),
				accountID: accountID,
			)
			try await store.saveRestoration(
				ReaderRestorationState(
					selectedNavigationID: collection.id,
					selectedArticleIDs: [:],
					sortOrders: [:],
					articleFilters: [:],
					sidebarFilter: ReaderSidebarFilter.all.rawValue,
					expandedFolderIDs: [],
					compactColumn: .content,
					readerModes: [:],
					articleScrollOffsets: [:],
				),
				accountID: accountID,
			)

			let controlled = ControlledHTTPClient()
			let model = try makeModel(httpClient: controlled, session: session, offlineStore: store)
			let preparation = Task { await model.prepareOfflineLibrary() }

			// A cold visible collection must get its bounded first page while the
			// full offline sync remains gated. This covers both endpoint shapes used
			// by the initial For You and Today views.
			let sync: ControlledHTTPClient.PendingRequest
			if section == .today {
				// Home is the launch destination. Selecting Today while the sync is
				// held must still start its first page independently.
				let launchPage = await controlled.nextRequest()
				#expect(launchPage.request.url?.path == "/api/v1/recommendations")
				await controlled.resolve(launchPage, data: try responseData(items: []))
				let syncRequest = await controlled.nextRequest()
				#expect(syncRequest.request.url?.path == "/api/v1/sync")
				model.select(item: collection)
				let firstPageLoad = Task {
					await model.load(collection: collection, force: true)
				}
				let firstRequest = await controlled.nextRequest()
				#expect(firstRequest.request.url?.path == "/reader/api/0/stream/items/ids")
				await controlled.resolve(firstRequest, data: streamIDsData(ids: ["cold-today"], continuation: nil))
				let contents = await controlled.nextRequest()
				#expect(contents.request.url?.path == "/reader/api/0/stream/items/contents")
				await controlled.resolve(contents, data: streamContentsData(ids: ["cold-today"]))
				await firstPageLoad.value
				sync = syncRequest
			} else {
				let firstRequest = await controlled.nextRequest()
				#expect(firstRequest.request.url?.path == "/api/v1/recommendations")
				await controlled.resolve(firstRequest, data: try responseData(items: [makeArticle(id: "cold-for-you")]))
				let syncRequest = await controlled.nextRequest()
				#expect(syncRequest.request.url?.path == "/api/v1/sync")
				sync = syncRequest
			}

			// Reaching the sync request proves the first page finished publishing,
			// while leaving this response gated proves the library sync is not done.
			let firstPageID = section == .today ? "cold-today" : "cold-for-you"
			#expect(model.articles(for: collection).map(\.id) == [firstPageID])
			#expect(model.isLoading(collection: collection) == false)
			await controlled.resolve(sync, data: Data(#"{"cursor":"cold-cursor","hasMore":false,"changes":[]}"#.utf8))
			for _ in 0..<5 {
				let request = await controlled.nextRequest()
				switch request.request.url?.path {
				case "/reader/api/0/subscription/list":
					await controlled.resolve(request, data: Data(#"{"subscriptions":[]}"#.utf8))
				case "/reader/api/0/unread-count":
					await controlled.resolve(request, data: Data(#"{"unreadcounts":[]}"#.utf8))
				case "/api/v1/browser/articles/count":
					await controlled.resolve(request, data: Data(#"{"count":0}"#.utf8))
				case "/reader/api/0/stream/items/ids":
					await controlled.resolve(request, data: Data(#"{"itemRefs":[]}"#.utf8))
				default:
					Issue.record("Unexpected navigation request: \(request.request.url?.absoluteString ?? "missing URL")")
					await controlled.resolve(request)
				}
			}

			let library = await controlled.nextRequest()
			#expect(library.request.url?.path == "/reader/api/0/subscription/list")
			await controlled.resolve(library, data: Data(#"{"subscriptions":[]}"#.utf8))

			if section == .today {
				let finalIDs = await controlled.nextRequest()
				#expect(finalIDs.request.url?.path == "/reader/api/0/stream/items/ids")
				await controlled.resolve(finalIDs, data: streamIDsData(ids: ["cold-today", "cold-today-final"], continuation: nil))
				let finalContents = await controlled.nextRequest()
				#expect(finalContents.request.url?.path == "/reader/api/0/stream/items/contents")
				await controlled.resolve(finalContents, data: streamContentsData(ids: ["cold-today", "cold-today-final"]))
			} else {
				let finalRecommendations = await controlled.nextRequest()
				#expect(finalRecommendations.request.url?.path == "/api/v1/recommendations")
				await controlled.resolve(finalRecommendations, data: try responseData(items: [makeArticle(id: "cold-for-you-final")]))
			}

			await preparation.value
			let expectedIDs = section == .today
				? ["cold-today", "cold-today-final"]
				: ["cold-for-you-final"]
			#expect(model.articles(for: collection).map(\.id) == expectedIDs)
		}
	}

	@Test func overlappingPreparationsShareOneSuccessfulSync() async throws {
		let controlled = ControlledHTTPClient()
		let model = try await makeWarmPreparationModel(httpClient: controlled)
		let syncData = Data(#"{"cursor":"0","hasMore":false,"changes":[]}"#.utf8)

		let first = Task { await model.prepareOfflineLibrary() }
		let sync = await controlled.nextRequest()
		#expect(sync.request.url?.path == "/api/v1/sync")
		let second = Task { await model.prepareOfflineLibrary() }
		await controlled.resolve(sync, data: syncData)
		await first.value
		await second.value

		#expect(model.isOffline == false)
		#expect(await controlled.requestCount() == 1)
	}

	@Test func overlappingPreparationsShareOneConnectivityFailure() async throws {
		let controlled = ControlledHTTPClient()
		let model = try await makeWarmPreparationModel(httpClient: controlled)

		let first = Task { await model.prepareOfflineLibrary() }
		let sync = await controlled.nextRequest()
		#expect(sync.request.url?.path == "/api/v1/sync")
		let second = Task { await model.prepareOfflineLibrary() }
		await controlled.fail(sync, with: URLError(.notConnectedToInternet))
		await first.value
		await second.value

		#expect(model.isOffline)
		#expect(await controlled.requestCount() == 1)
	}

	@Test func legacyCacheAutomaticallyRebuildsOnceThenUsesTheWarmCursor() async throws {
		let session = try makeSession(token: "legacy-repair-token")
		let store = OfflineLibraryStore.inMemory()
		try await store.saveNavigation(
			ReaderNavigationState(items: [.smart(.forYou, unreadCount: 1)], expandedFolderIDs: []),
			accountID: session.storageIdentity,
		)
		try await store.saveArticles(
			[makeArticle(id: "legacy-article")],
			collectionID: ReaderSection.forYou.rawValue,
			accountID: session.storageIdentity,
		)
		let client = IntegritySyncHTTPClient(
			syncResponses: [
				.init(data: emptySyncPage(cursor: "repaired-cursor"), statusCode: 200),
				.init(data: emptySyncPage(cursor: "repaired-cursor"), statusCode: 200),
			],
		)
		let model = try makeModel(httpClient: client, session: session, offlineStore: store)

		await model.prepareOfflineLibrary()
		#expect(model.offlineStorageStats.cacheState == .complete)
		#expect(model.offlineStorageStats.navigationFreshness == .authoritative)
		#expect(model.allArticles(for: .forYou).isEmpty)

		await model.prepareOfflineLibrary()
		let syncRequests = await client.syncRequests()
		#expect(syncRequests.count == 2)
		#expect(syncRequests[0].query["cursor"] == nil)
		#expect(syncRequests[0].query["limit"] == "50")
		#expect(syncRequests[1].query["cursor"] == "repaired-cursor")
		#expect(syncRequests[1].query["limit"] == "200")
	}

	@Test func rebuildUsesTheLibraryListingInsteadOfReplayingTheChangeLog() async throws {
		let session = try makeSession(token: "listing-rebuild-token")
		let store = try await makeLegacyCacheStore(session: session)
		let client = IntegritySyncHTTPClient(
			syncResponses: [.init(data: emptySyncPage(cursor: "v1:12"), statusCode: 200)],
			libraryResponses: [
				.init(data: libraryListingPage(continuation: "l1:9:1", articleIDs: ["listed-1"]), statusCode: 200),
				.init(data: libraryListingPage(continuation: nil, articleIDs: ["listed-2"], withFeed: false), statusCode: 200),
			],
		)
		let model = try makeModel(httpClient: client, session: session, offlineStore: store)

		await model.prepareOfflineLibrary()

		// One catch-up request from the listing's snapshot cursor, not a replay.
		#expect(await client.syncRequests().map { $0.query["cursor"] } == ["v1:9"])
		#expect(await client.libraryRequests().map { $0.query["continuation"] } == [nil, "l1:9:1"])
		#expect(model.offlineStorageStats.cacheState == .complete)
		#expect(try await store.loadSnapshot(accountID: session.storageIdentity).cursor == "v1:12")
		let committed = try await store.searchArticles(query: "Story", collectionID: nil, accountID: session.storageIdentity, limit: 10)
		#expect(Set(committed.map(\.id)) == ["listed-1", "listed-2"])

		await model.prepareOfflineLibrary()

		let syncRequests = await client.syncRequests()
		#expect(syncRequests.map { $0.query["cursor"] } == ["v1:9", "v1:12"])
	}

	@Test func listingRebuildCatchesUpFromItsSnapshotCursorBeforeItPromotes() async throws {
		// Marked read elsewhere after the listing was taken: the swap must not
		// bring it back as unread.
		let session = try makeSession(token: "listing-catch-up-token")
		let store = try await makeLegacyCacheStore(session: session)
		let client = IntegritySyncHTTPClient(
			syncResponses: [.init(data: statusSyncPage(itemID: "listed-1"), statusCode: 200)],
			libraryResponses: [
				.init(data: libraryListingPage(continuation: nil, articleIDs: ["listed-1", "listed-2"]), statusCode: 200),
			],
		)
		let model = try makeModel(httpClient: client, session: session, offlineStore: store)

		await model.prepareOfflineLibrary()

		#expect(await client.syncRequests().map { $0.query["cursor"] } == ["v1:9"])
		#expect(model.offlineStorageStats.cacheState == .complete)
		let committed = try await store.searchArticles(query: "Story", collectionID: nil, accountID: session.storageIdentity, limit: 10)
		#expect(committed.first { $0.id == "listed-1" }?.isRead == true)
		#expect(committed.first { $0.id == "listed-2" }?.isRead == false)
		#expect(try await store.loadSnapshot(accountID: session.storageIdentity).cursor == "status-cursor")
	}

	@Test func aRejectedSavedContinuationStartsTheListingOver() async throws {
		// A continuation the server no longer accepts (400) must not pin every
		// preparation to it until the stage expires.
		let session = try makeSession(token: "listing-rejected-token")
		let store = try await makeLegacyCacheStore(session: session)
		let client = IntegritySyncHTTPClient(
			syncResponses: [],
			libraryResponses: [
				.init(data: libraryListingPage(continuation: "l1:9:1", articleIDs: ["stale-1"]), statusCode: 200),
				.init(data: Data(#"{"error":"boom"}"#.utf8), statusCode: 500),
				.init(data: Data(#"{"error":"Invalid library continuation"}"#.utf8), statusCode: 400),
				.init(data: libraryListingPage(continuation: nil, articleIDs: ["fresh-1"]), statusCode: 200),
			],
		)
		let model = try makeModel(httpClient: client, session: session, offlineStore: store)
		await model.prepareOfflineLibrary()
		#expect(model.offlineStorageStats.cacheState != .complete)

		await model.prepareOfflineLibrary(force: true)

		#expect(await client.libraryRequests().map { $0.query["continuation"] } == [nil, "l1:9:1", "l1:9:1", nil])
		#expect(model.offlineStorageStats.cacheState == .complete)
		let committed = try await store.searchArticles(query: "Story", collectionID: nil, accountID: session.storageIdentity, limit: 10)
		#expect(committed.map(\.id) == ["fresh-1"])
	}

	@Test func missingArticleBodiesDownloadNewestUnreadFirst() async throws {
		let session = try makeSession(token: "body-order-token")
		let store = try await makeLegacyCacheStore(session: session)
		let client = IntegritySyncHTTPClient(
			syncResponses: [],
			libraryResponses: [
				.init(data: libraryListingPage(continuation: nil, articleIDs: ["older", "newest", "middle"], receivedAt: [
					"older": "2026-08-15T10:00:00.000Z",
					"newest": "2026-08-15T12:00:00.000Z",
					"middle": "2026-08-15T11:00:00.000Z",
				]), statusCode: 200),
			],
		)
		let model = try makeModel(httpClient: client, session: session, offlineStore: store)
		await model.prepareOfflineLibrary()
		#expect(await client.articleBatches().isEmpty)

		await model.downloadMissingArticles()

		#expect(await client.articleBatches() == [["newest", "middle", "older"]])
		let stored = try await store.searchArticles(query: "Story", collectionID: nil, accountID: session.storageIdentity, limit: 10)
		#expect(stored.count == 3)
		#expect(stored.allSatisfy { $0.html == "<p>Body of \($0.id)</p>" })
	}

	@Test func missingArticlesAreNotRequestedTwice() async throws {
		let session = try makeSession(token: "body-missing-token")
		let store = try await makeLegacyCacheStore(session: session)
		let client = IntegritySyncHTTPClient(
			syncResponses: [],
			libraryResponses: [
				.init(data: libraryListingPage(continuation: nil, articleIDs: ["kept", "gone"]), statusCode: 200),
			],
			missingArticleIDs: ["gone"],
		)
		let model = try makeModel(httpClient: client, session: session, offlineStore: store)
		await model.prepareOfflineLibrary()

		await model.downloadMissingArticles()
		await model.downloadMissingArticles()

		let batches = await client.articleBatches()
		#expect(batches.count == 1)
		#expect(Set(batches.first ?? []) == ["kept", "gone"])
	}

	@Test(.timeLimit(.minutes(1)))
	func articleDownloadsStopWhenCancelled() async throws {
		let session = try makeSession(token: "body-cancel-token")
		let store = try await makeLegacyCacheStore(session: session)
		let client = IntegritySyncHTTPClient(
			syncResponses: [],
			libraryResponses: [
				.init(data: libraryListingPage(continuation: nil, articleIDs: (1...25).map { "story-\($0)" }), statusCode: 200),
			],
		)
		let model = try makeModel(httpClient: client, session: session, offlineStore: store)
		await model.prepareOfflineLibrary()
		await client.holdArticleRequests()

		let downloads = Task { await model.downloadMissingArticles() }
		await client.waitForHeldArticleRequest()
		downloads.cancel()
		await client.releaseArticleRequests()
		await downloads.value

		#expect(await client.articleBatches().count == 1)
	}

	@Test func bodiesTheServerCannotFillDoNotStallTheQueue() async throws {
		// Twenty bodies that sanitize to nothing head the queue; the five
		// behind them still download.
		let session = try makeSession(token: "body-stall-token")
		let store = try await makeLegacyCacheStore(session: session)
		let blank = (1...20).map { "blank-\($0)" }
		let real = (1...5).map { "real-\($0)" }
		var receivedAt: [String: String] = [:]
		for id in blank { receivedAt[id] = "2026-08-15T12:00:00.000Z" }
		for id in real { receivedAt[id] = "2026-08-15T10:00:00.000Z" }
		let client = IntegritySyncHTTPClient(
			syncResponses: [],
			libraryResponses: [
				.init(data: libraryListingPage(continuation: nil, articleIDs: blank + real, receivedAt: receivedAt), statusCode: 200),
			],
			blankBodyArticleIDs: Set(blank),
		)
		let model = try makeModel(httpClient: client, session: session, offlineStore: store)
		await model.prepareOfflineLibrary()

		await model.downloadMissingArticles()

		let batches = await client.articleBatches()
		#expect(batches.count == 2)
		#expect(Set(batches.last ?? []) == Set(real))
	}

	@Test func aBodyFetchedOnOpenReachesTheCopyKeptInAnUnreadList() async throws {
		// Opening marks the story read; the Unread list keeps a copy of it so
		// it does not jump away. That copy is the one the reader shows.
		let session = try makeSession(token: "body-kept-token")
		let store = try await makeLegacyCacheStore(session: session)
		let client = IntegritySyncHTTPClient(
			syncResponses: [],
			libraryResponses: [
				.init(data: libraryListingPage(continuation: nil, articleIDs: ["first", "opened"]), statusCode: 200),
			],
		)
		let model = try makeModel(httpClient: client, session: session, offlineStore: store)
		await model.prepareOfflineLibrary()
		let listed = try await store.searchArticles(query: "Story", collectionID: nil, accountID: session.storageIdentity, limit: 10)
		let unread = ReaderNavigationItem.smart(.unread, unreadCount: 2)
		model.setArticles(listed, for: unread)
		model.select(item: unread)
		let opened = try #require(listed.first { $0.id == "opened" })
		model.select(article: opened)
		await model.setRead(opened, read: true)
		#expect(model.articles(for: unread).contains { $0.id == "opened" && $0.isRead })

		await model.ensureArticleBody(for: opened)

		#expect(model.articles(for: unread).first { $0.id == "opened" }?.html == "<p>Body of opened</p>")
		#expect(model.article(withId: "opened")?.html == "<p>Body of opened</p>")
		#expect(model.selectedArticle?.html == "<p>Body of opened</p>")
	}

	@Test func openingAnArticleWithoutABodyFetchesItFirst() async throws {
		let session = try makeSession(token: "body-open-token")
		let store = try await makeLegacyCacheStore(session: session)
		let client = IntegritySyncHTTPClient(
			syncResponses: [],
			libraryResponses: [
				.init(data: libraryListingPage(continuation: nil, articleIDs: ["first", "opened"]), statusCode: 200),
			],
		)
		let model = try makeModel(httpClient: client, session: session, offlineStore: store)
		await model.prepareOfflineLibrary()
		let listed = try await store.searchArticles(query: "Story", collectionID: nil, accountID: session.storageIdentity, limit: 10)
		let opened = try #require(listed.first { $0.id == "opened" })
		#expect(opened.hasReadableHTML == false)
		model.setArticles(listed, for: .smart(.forYou, unreadCount: 2))

		await model.ensureArticleBody(for: opened)

		#expect(await client.articleBatches() == [["opened"]])
		#expect(model.article(withId: "opened")?.html == "<p>Body of opened</p>")
		#expect(model.article(withId: "first")?.hasReadableHTML == false)
		#expect(model.articleIDsLoadingBody.isEmpty)
		let stored = try await store.searchArticles(query: "Story opened", collectionID: nil, accountID: session.storageIdentity, limit: 10)
		#expect(stored.first { $0.id == "opened" }?.html == "<p>Body of opened</p>")
	}

	@Test func rebuildFallsBackToTheChangeLogWhenTheServerHasNoListing() async throws {
		let session = try makeSession(token: "listing-fallback-token")
		let store = try await makeLegacyCacheStore(session: session)
		let client = IntegritySyncHTTPClient(
			syncResponses: [.init(data: emptySyncPage(cursor: "replayed-cursor"), statusCode: 200)],
		)
		let model = try makeModel(httpClient: client, session: session, offlineStore: store)

		await model.prepareOfflineLibrary()

		#expect(await client.libraryRequests().count == 1)
		let syncRequests = await client.syncRequests()
		#expect(syncRequests.map { $0.query["cursor"] } == [nil])
		#expect(syncRequests.map { $0.query["limit"] } == ["50"])
		#expect(model.offlineStorageStats.cacheState == .complete)
	}

	@Test func interruptedListingRebuildResumesFromItsContinuation() async throws {
		let session = try makeSession(token: "listing-resume-token")
		let store = try await makeLegacyCacheStore(session: session)
		let client = IntegritySyncHTTPClient(
			syncResponses: [],
			libraryResponses: [
				.init(data: libraryListingPage(continuation: "l1:9:1", articleIDs: ["listed-1"]), statusCode: 200),
				.init(data: Data(#"{"error":"boom"}"#.utf8), statusCode: 500),
				.init(data: libraryListingPage(continuation: nil, articleIDs: ["listed-2"], withFeed: false), statusCode: 200),
			],
		)
		let model = try makeModel(httpClient: client, session: session, offlineStore: store)

		await model.prepareOfflineLibrary()
		#expect(model.offlineStorageStats.cacheState != .complete)

		await model.prepareOfflineLibrary(force: true)

		#expect(await client.libraryRequests().map { $0.query["continuation"] } == [nil, "l1:9:1", "l1:9:1"])
		#expect(await client.syncRequests().map { $0.query["cursor"] } == ["v1:9"])
		#expect(model.offlineStorageStats.cacheState == .complete)
		// The test server lists no subscriptions, so look at the committed rows.
		let committed = try await store.searchArticles(query: "Story", collectionID: nil, accountID: session.storageIdentity, limit: 10)
		#expect(Set(committed.map(\.id)) == ["listed-1", "listed-2"])
	}

	@Test(.timeLimit(.minutes(1))) func pullToRefreshReturnsWhileARebuildIsStillListing() async throws {
		// Pull-to-refresh used to await the whole rebuild: an endless spinner.
		let session = try makeSession(token: "refresh-during-rebuild")
		let store = try await makeLegacyCacheStore(session: session)
		let client = IntegritySyncHTTPClient(
			syncResponses: [],
			libraryResponses: [
				.init(data: libraryListingPage(continuation: nil, articleIDs: ["listed-1"]), statusCode: 200),
			],
		)
		await client.holdLibraryRequests()
		let model = try makeModel(httpClient: client, session: session, offlineStore: store)
		let preparation = Task { await model.prepareOfflineLibrary() }
		await client.waitForHeldLibraryRequest()
		let recommendationRequestsBefore = await client.requests().filter { $0.path == "/api/v1/recommendations" }.count

		await model.refresh(collection: .smart(.forYou))

		let recommendationRequestsAfter = await client.requests().filter { $0.path == "/api/v1/recommendations" }.count
		#expect(recommendationRequestsAfter > recommendationRequestsBefore)
		#expect(model.offlineStorageStats.cacheState != .complete)
		await client.releaseLibraryRequests()
		await preparation.value
		#expect(model.offlineStorageStats.cacheState == .complete)
	}

	@Test(.timeLimit(.minutes(1))) func libraryRefreshReturnsWhileARebuildIsStillListing() async throws {
		// The sidebar and Home pull-to-refresh awaited the whole rebuild.
		let session = try makeSession(token: "library-refresh-during-rebuild")
		let store = try await makeLegacyCacheStore(session: session)
		let client = IntegritySyncHTTPClient(
			syncResponses: [],
			libraryResponses: [
				.init(data: libraryListingPage(continuation: nil, articleIDs: ["listed-1"]), statusCode: 200),
			],
		)
		await client.holdLibraryRequests()
		let model = try makeModel(httpClient: client, session: session, offlineStore: store)
		let preparation = Task { await model.prepareOfflineLibrary() }
		await client.waitForHeldLibraryRequest()

		await model.refreshLibrary()

		#expect(model.offlineStorageStats.cacheState != .complete)
		await client.releaseLibraryRequests()
		await preparation.value
		#expect(model.offlineStorageStats.cacheState == .complete)
		#expect(await client.libraryRequests().count == 1)
	}

	@Test func libraryRefreshWaitsForAnIncrementalSync() async throws {
		let client = IntegritySyncHTTPClient(
			syncResponses: [.init(data: emptySyncPage(cursor: "warm-cursor"), statusCode: 200)],
		)
		let model = try await makeWarmPreparationModel(httpClient: client)
		// The app reads the cache at launch; until then it cannot tell a warm
		// cache from one that needs a rebuild.
		await model.prepareOfflineLibrary()

		await model.refreshLibrary()

		#expect(await client.syncRequests().count == 2)
	}

	@Test func verifiedWarmCacheUsesOneIncrementalRequestWithoutNavigationRefetch() async throws {
		let client = IntegritySyncHTTPClient(
			syncResponses: [.init(data: emptySyncPage(cursor: "warm-cursor"), statusCode: 200)],
		)
		let model = try await makeWarmPreparationModel(httpClient: client)

		await model.prepareOfflineLibrary()

		let requests = await client.requests()
		#expect(requests.filter { $0.path == "/api/v1/sync" }.count == 1)
		#expect(requests.contains(where: { $0.path == "/reader/api/0/subscription/list" }) == false)
		#expect(model.offlineLibraryStatus == .upToDate)
		#expect(model.offlineLibraryStatusTitle == "Up to date")
	}

	@Test func transientSyncFailuresRetryTheSameCursorWithASmallerLimit() async throws {
		let failures: [(Int, Data)] = [
			(502, Data()),
			(503, Data()),
			(500, Data(#"{"error_code":1102,"error_name":"worker_exceeded_resources"}"#.utf8)),
		]
		for (statusCode, data) in failures {
			let client = IntegritySyncHTTPClient(
				syncResponses: [
					.init(data: data, statusCode: statusCode),
					.init(data: emptySyncPage(cursor: "warm-cursor"), statusCode: 200),
				],
			)
			let model = try await makeWarmPreparationModel(httpClient: client)

			await model.prepareOfflineLibrary()
			let syncRequests = await client.syncRequests()
			#expect(syncRequests.count == 2)
			#expect(syncRequests.map { $0.query["cursor"] } == ["warm-cursor", "warm-cursor"])
			#expect(syncRequests.map { $0.query["limit"] } == ["200", "100"])
			#expect(model.offlineStorageStats.cacheState == .complete)
		}
	}

	@Test func interruptedWarmSyncResumesFromItsCursorInsteadOfRebuilding() async throws {
		// A sync that stopped part-way used to mark the cache for a full rebuild,
		// so the next attempt downloaded the whole library again from an empty
		// cursor, fifty changes at a time.
		let client = IntegritySyncHTTPClient(
			syncResponses: [
				.init(data: continuingSyncPage(cursor: "page-2"), statusCode: 200),
				.init(data: Data(#"{"error":"boom"}"#.utf8), statusCode: 500),
				.init(data: emptySyncPage(cursor: "page-3"), statusCode: 200),
			],
		)
		let model = try await makeWarmPreparationModel(httpClient: client)

		await model.prepareOfflineLibrary()
		await model.prepareOfflineLibrary(force: true)

		let syncRequests = await client.syncRequests()
		#expect(syncRequests.map { $0.query["cursor"] } == ["warm-cursor", "page-2", "page-2"])
		#expect(syncRequests.map { $0.query["limit"] } == ["200", "200", "200"])
		#expect(model.offlineStorageStats.cacheState == .complete)
	}

	@Test func syncLimitGrowsBackAfterATransientFailure() async throws {
		// One heavy page used to shrink every later request for the rest of the
		// sync: a 75,000-change rebuild crawled three changes at a time.
		let cpuLimit = Data(#"{"error_code":1102,"error_name":"worker_exceeded_resources"}"#.utf8)
		let client = IntegritySyncHTTPClient(
			syncResponses: [
				.init(data: cpuLimit, statusCode: 503),
				.init(data: cpuLimit, statusCode: 503),
				.init(data: continuingSyncPage(cursor: "page-2"), statusCode: 200),
				.init(data: continuingSyncPage(cursor: "page-3"), statusCode: 200),
				.init(data: continuingSyncPage(cursor: "page-4"), statusCode: 200),
				.init(data: emptySyncPage(cursor: "page-5"), statusCode: 200),
			],
		)
		let model = try await makeWarmPreparationModel(httpClient: client)

		await model.prepareOfflineLibrary()

		let syncRequests = await client.syncRequests()
		#expect(syncRequests.map { $0.query["cursor"] } == ["warm-cursor", "warm-cursor", "warm-cursor", "page-2", "page-3", "page-4"])
		#expect(syncRequests.map { $0.query["limit"] } == ["200", "100", "50", "100", "200", "200"])
		#expect(model.offlineStorageStats.cacheState == .complete)
	}

	@Test func collectionStatusSaysSyncFailedInsteadOfCachedAfterAFailedSync() async throws {
		// A failed sync left an iPad showing "Cached · updated 3 months ago" for
		// months, which read like an old article rather than a broken sync.
		let starred = ReaderNavigationItem.smart(.starred)
		let client = IntegritySyncHTTPClient(
			syncResponses: [.init(data: Data(#"{"error":"boom"}"#.utf8), statusCode: 500)],
		)
		let model = try await makeWarmPreparationModel(httpClient: client, alsoCached: [starred])

		await model.prepareOfflineLibrary()

		#expect(model.offlineLibraryStatus == .syncFailed)
		#expect(model.collectionStatusText(for: starred).hasPrefix("Sync failed · updated"))
		#expect(model.offlineStorageStats.lastError?.isEmpty == false)
	}

	@Test func completeCacheWithoutAuthoritativeNavigationIsNotShownAsUpToDate() async throws {
		let session = try makeSession(token: "unverified-navigation-token")
		let store = OfflineLibraryStore.inMemory()
		let navigation = ReaderNavigationState(
			items: [ReaderNavigationItem.smart(.forYou)],
			expandedFolderIDs: [],
		)
		try await store.beginFullRebuild(accountID: session.storageIdentity, at: Date(timeIntervalSince1970: 1_000))
		try await store.apply(
			IncrementalSyncPage(cursor: "warm-cursor", hasMore: false, changes: []),
			accountID: session.storageIdentity,
		)
		try await store.saveNavigation(navigation, accountID: session.storageIdentity)
		try await store.finishSynchronization(
			accountID: session.storageIdentity,
			at: Date(timeIntervalSince1970: 1_001),
		)
		try await store.markDataSynchronizedWithoutNavigation(
			accountID: session.storageIdentity,
			at: Date(timeIntervalSince1970: 1_002),
		)
		let client = IntegritySyncHTTPClient(
			syncResponses: [.init(data: emptySyncPage(cursor: "warm-cursor"), statusCode: 200)],
			subscriptionStatusCode: 503,
		)
		let model = try makeModel(httpClient: client, session: session, offlineStore: store)

		await model.prepareOfflineLibrary()

		#expect(model.offlineStorageStats.cacheState == .complete)
		#expect(model.offlineStorageStats.navigationFreshness == .unverified)
		#expect(model.offlineLibraryStatus == .syncFailed)
		#expect(model.offlineLibraryStatusTitle == "Sync failed")
	}

	@Test func warmLaunchStillRefreshesPersonalizedForYouContent() async throws {
		let controlled = ControlledHTTPClient()
		let model = try await makeWarmPreparationModel(httpClient: controlled)

		let load = Task { await model.load(section: .forYou) }
		let sync = await controlled.nextRequest()
		#expect(sync.request.url?.path == "/api/v1/sync")
		await controlled.resolve(
			sync,
			data: Data(#"{"cursor":"warm-cursor","hasMore":false,"changes":[]}"#.utf8),
		)
		let recommendations = await controlled.nextRequest()
		#expect(recommendations.request.url?.path == "/api/v1/recommendations")
		await controlled.resolve(
			recommendations,
			data: try responseData(items: [makeArticle(id: "fresh-for-you")]),
		)
		await load.value

		#expect(model.articles(for: .forYou).map(\.id) == ["fresh-for-you"])
		#expect(await controlled.requestCount() == 2)
	}

	@Test(.timeLimit(.minutes(1))) func collectionLoadSurvivesAChangedSyncThatInvalidatesItsCapturedGeneration() async throws {
		let controlled = ControlledHTTPClient()
		let model = try await makeWarmPreparationModel(httpClient: controlled)
		let preparation = Task { await model.prepareOfflineLibrary() }
		let sync = await controlled.nextRequest()
		#expect(sync.request.url?.path == "/api/v1/sync")

		// The snapshot has been applied and the account marked prepared before the
		// sync request finishes. This is the same window in which ArticleListView's
		// task can start its collection load without joining preparation.
		let load = Task { await model.load(section: .forYou) }
		let staleRecommendations = await controlled.nextRequest()
		#expect(staleRecommendations.request.url?.path == "/api/v1/recommendations")

		await controlled.resolve(
			sync,
			data: Data(
				"""
				{
				  "cursor": "after-status",
				  "hasMore": false,
				  "changes": [{
				    "sequence": 1,
				    "entityType": "status",
				    "entityId": "cached-for-you",
				    "operation": "upsert",
				    "changedAt": "2026-08-21T12:00:00.000Z",
				    "payload": {"itemId": "cached-for-you", "isRead": true}
				  }]
				}
				""".utf8,
			),
		)

		// A scoped status change updates the cached collection and generation in
		// place. It does not refetch unrelated navigation; the old request must
		// finish before the coordinator retries it against the new generation.
		await preparation.value
		await controlled.resolve(staleRecommendations, data: try responseData(items: [makeArticle(id: "stale-before-sync")]))
		let retry = await controlled.nextRequest()
		#expect(retry.request.url?.path == "/api/v1/recommendations")
		#expect(model.articles(for: .forYou).map(\.id) != ["stale-before-sync"])
		await controlled.resolve(retry, data: try responseData(items: [makeArticle(id: "fresh-after-sync")]))
		await load.value

		#expect(model.articles(for: .forYou).map(\.id) == ["fresh-after-sync"])
	}

	@Test func postPreparationForYouLoadStillRefreshesPersonalizedContent() async throws {
		let controlled = ControlledHTTPClient()
		let model = try await makeWarmPreparationModel(httpClient: controlled)

		let preparation = Task { await model.prepareOfflineLibrary() }
		let sync = await controlled.nextRequest()
		await controlled.resolve(
			sync,
			data: Data(#"{"cursor":"warm-cursor","hasMore":false,"changes":[]}"#.utf8),
		)
		await preparation.value

		let load = Task { await model.load(section: .forYou) }
		let recommendations = await controlled.nextRequest()
		#expect(recommendations.request.url?.path == "/api/v1/recommendations")
		await controlled.resolve(
			recommendations,
			data: try responseData(items: [makeArticle(id: "post-prepare-for-you")]),
		)
		await load.value

		#expect(model.articles(for: .forYou).map(\.id) == ["post-prepare-for-you"])
		#expect(await controlled.requestCount() == 2)
	}

	@Test func postPreparationFeedLoadRecoversAnEmptyCachedBody() async throws {
		let client = WarmFeedRecoveryHTTPClient()
		let fixture = try await makeWarmFeedModel(httpClient: client, cachedHTML: "")

		await fixture.model.prepareOfflineLibrary()
		fixture.model.select(item: fixture.collection)
		await fixture.model.load(collection: fixture.collection)

		let article = try #require(fixture.model.articles(for: fixture.collection).first)
		#expect(article.id == "cached-feed-article")
		#expect(article.html == "<p>Recovered body</p>")
		#expect(await client.paths() == [
			"/api/v1/sync",
			"/reader/api/0/stream/items/ids",
			"/reader/api/0/stream/items/contents",
		])
	}

	@Test func loadForDisplayRevalidatesPreparedCachedFeedWithoutRefetchingBodies() async throws {
		let client = WarmFeedRecoveryHTTPClient()
		let fixture = try await makeWarmFeedModel(httpClient: client, continuation: "cached-next-page")

		await fixture.model.prepareOfflineLibrary()
		fixture.model.select(section: .forYou)
		fixture.model.select(item: fixture.collection)
		await fixture.model.loadForDisplay(collection: fixture.collection)
		fixture.model.select(section: .forYou)
		fixture.model.select(item: fixture.collection)
		await fixture.model.loadForDisplay(collection: fixture.collection)

		let paths = await client.paths()
		#expect(paths.filter { $0 == "/reader/api/0/stream/items/ids" }.isEmpty)
		#expect(paths.filter { $0 == "/reader/api/0/stream/items/contents" }.isEmpty)
		#expect(paths.filter { $0 == "/api/v1/sync" }.count == 3)
	}

	@Test func warmFeedLaunchAndRefreshUseAuthoritativeSyncWithoutRefetchingCachedBodies() async throws {
		let client = MockHTTPClient(
			responseData: Data(#"{"cursor":"warm-cursor","hasMore":false,"changes":[]}"#.utf8)
		)
		let fixture = try await makeWarmFeedModel(httpClient: client, continuation: "page-2")

		await fixture.model.prepareOfflineLibrary()
		#expect(fixture.model.isInitialLibraryLoading == false)
		fixture.model.select(item: fixture.collection)
		await fixture.model.load(collection: fixture.collection)
		await fixture.model.refresh(collection: fixture.collection)
		#expect(fixture.model.isInitialLibraryLoading == false)

		#expect(fixture.model.articles(for: fixture.collection).map(\.id) == ["cached-feed-article"])
		#expect(await client.requests().map(\.url.path) == ["/api/v1/sync", "/api/v1/sync"])
	}

	@Test func warmStatusRefreshClearsUnreadMembershipButKeepsTheOpenArticleDetail() async throws {
		let client = IntegritySyncHTTPClient(
			syncResponses: [
				.init(data: emptySyncPage(cursor: "warm-cursor"), statusCode: 200),
				.init(data: statusSyncPage(itemID: "cached-feed-article"), statusCode: 200),
			],
		)
		let fixture = try await makeWarmFeedModel(httpClient: client)
		let accountID = try #require(fixture.model.session?.storageIdentity)
		let unread = ReaderNavigationItem.smart(.unread)
		let article = makeArticle(id: "cached-feed-article", feedKey: "daily")
		try await fixture.store.saveArticles([article], collectionID: unread.id, accountID: accountID)
		try await fixture.store.saveRestoration(
			ReaderRestorationState(
				selectedNavigationID: unread.id,
				selectedArticleIDs: [:],
				sortOrders: [:],
				articleFilters: [unread.id: ReaderArticleFilter.unread.rawValue],
				sidebarFilter: ReaderSidebarFilter.all.rawValue,
				expandedFolderIDs: [],
				compactColumn: .detail,
				readerModes: [:],
				articleScrollOffsets: [:],
			),
			accountID: accountID,
		)

		await fixture.model.prepareOfflineLibrary()
		fixture.model.select(item: unread)
		let cached = try #require(fixture.model.allArticles(for: unread).first)
		fixture.model.select(article: cached)
		fixture.model.articleFilter = .unread
		#expect(fixture.model.selectedArticleID == cached.id)

		await fixture.model.prepareOfflineLibrary(force: true)

		#expect(fixture.model.articles(for: unread).isEmpty)
		#expect(fixture.model.selectedArticleID == cached.id)
		#expect(fixture.model.selectedArticle?.isRead == true)
		#expect(fixture.model.preferredCompactColumn == .detail)
	}

	@Test func successfulFeedRefreshClearsAStaleLoadErrorBanner() async throws {
		let client = FailThenSucceedSyncHTTPClient(failingSyncAttempt: 2)
		let fixture = try await makeWarmFeedModel(httpClient: client, continuation: "page-2")

		await fixture.model.prepareOfflineLibrary()
		fixture.model.select(item: fixture.collection)
		#expect(fixture.model.errorMessage == nil)
		#expect(fixture.model.articles(for: fixture.collection).map(\.id) == ["cached-feed-article"])

		await fixture.model.refresh(collection: fixture.collection)
		#expect(fixture.model.errorMessage == "Sync failed")
		#expect(fixture.model.articles(for: fixture.collection).map(\.id) == ["cached-feed-article"])

		await fixture.model.refresh(collection: fixture.collection)
		#expect(fixture.model.errorMessage == nil)
		#expect(fixture.model.articles(for: fixture.collection).map(\.id) == ["cached-feed-article"])
		#expect(await client.syncAttempts() == 3)
	}

	@Test func cachedFeedRestoresContinuationAndLoadsMoreAfterSyncOnlyPreparation() async throws {
		let client = PaginationHTTPClient(streamID: "feed/7")
		let fixture = try await makeWarmFeedModel(httpClient: client, continuation: "page-2")

		await fixture.model.prepareOfflineLibrary()
		fixture.model.select(item: fixture.collection)
		await fixture.model.load(collection: fixture.collection)

		#expect(fixture.model.canLoadMore(collection: fixture.collection))
		#expect(await client.requests().map(\.path) == ["/api/v1/sync"])

		await fixture.model.loadMore(collection: fixture.collection)

		#expect(fixture.model.allArticles(for: fixture.collection).contains(where: { $0.id == "older" }))
		#expect(fixture.model.canLoadMore(collection: fixture.collection) == false)
		let pageRequests = await client.requests().filter { $0.path == "/reader/api/0/stream/items/ids" }
		#expect(pageRequests.map { $0.query["c"] } == ["page-2"])
	}

	@Test func cachedFeedWithoutPersistedContinuationResolvesPaginationOnceAfterUpgrade() async throws {
		let client = PaginationHTTPClient(streamID: "feed/7")
		let fixture = try await makeWarmFeedModel(httpClient: client)

		await fixture.model.prepareOfflineLibrary()
		fixture.model.select(item: fixture.collection)
		await fixture.model.load(collection: fixture.collection)

		#expect(fixture.model.canLoadMore(collection: fixture.collection))
		let requests = await client.requests()
		#expect(requests.map(\.path) == [
			"/api/v1/sync",
			"/reader/api/0/stream/items/ids",
			"/reader/api/0/stream/items/contents",
		])
		let pageRequests = requests.filter { $0.path == "/reader/api/0/stream/items/ids" }
		#expect(pageRequests.map { $0.query["c"] } == [nil])
	}

	@Test func deletingTheLastFeedDuringSyncClearsItsNavigationAndSelection() async throws {
		let deletion = Data(
			#"{"cursor":"warm-cursor-2","hasMore":false,"changes":[{"sequence":2,"entityType":"feed","entityId":"daily","operation":"delete","changedAt":"2026-08-21T12:00:00.000Z","payload":null}]}"#.utf8
		)
		let client = MockHTTPClient(responseData: deletion)
		let fixture = try await makeWarmFeedModel(httpClient: client)

		await fixture.model.prepareOfflineLibrary()

		#expect(fixture.model.subscriptions.isEmpty)
		#expect(fixture.model.navigation.items.contains(where: { $0.kind == .feed }) == false)
		#expect(fixture.model.selectedNavigationID == ReaderSection.forYou.rawValue)
	}

	@Test func failedNavigationRefreshStillShowsConnectedFeedNavigationWhenForYouLoads() async throws {
		let subscriptions = [makeSubscription(id: "feed/7", key: "alpha", title: "Alpha", folder: "Newsletters")]
		let client = StartupHTTPClient(
			subscriptionsData: try subscriptionsData(subscriptions),
			recommendationsData: try responseData(items: (0..<30).map { makeArticle(id: "recommendation-\($0)") }),
		)
		let model = try makeModel(httpClient: client)

		await model.prepareOfflineLibrary()

		#expect(model.articles(for: .forYou).count == 30)
		#expect(model.subscriptions == subscriptions)
		#expect(model.folderNavigationItems.map(\.title) == ["Newsletters"])
		if let folder = model.folderNavigationItems.first {
			#expect(model.feedNavigationItems(in: folder).map(\.title) == ["Alpha"])
		}
	}

	@Test func forYouSidebarCountUsesTheCompleteRecommendationSet() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled, offlineSynchronizationEnabled: false)
		let collection = ReaderNavigationItem.smart(.forYou, unreadCount: 0)
		model.setNavigation(ReaderNavigationState(items: [collection]))
		let articles = (0..<73).map { makeArticle(id: "qualified-\($0)") }
		let loading = Task { await model.load(collection: collection, force: true) }
		let first = await controlled.nextRequest()
		#expect(first.request.url?.path == "/api/v1/recommendations")
		await controlled.resolve(first, data: try responseData(items: Array(articles.prefix(50)), continuation: "page-two"))
		let second = await controlled.nextRequest()
		#expect(second.request.url?.query?.contains("continuation=page-two") == true)
		await controlled.resolve(second, data: try responseData(items: Array(articles.dropFirst(50))))
		await loading.value
		#expect(model.articles(for: .forYou).count == 73)
		#expect(model.navigation.item(withID: ReaderSection.forYou.rawValue)?.unreadCount == 73)
	}

	@Test(.timeLimit(.minutes(1)), arguments: [false, true]) func notInterestedDuringForYouPaginationStaysRemoved(feedbackApplied: Bool) async throws {
		let controlled = ControlledHTTPClient()
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: controlled, offlineStore: store, offlineSynchronizationEnabled: false)
		let collection = ReaderNavigationItem.smart(.forYou, unreadCount: 1)
		let rejected = makeArticle(id: "rejected", score: 80)
		let retained = makeArticle(id: "retained", score: 75)
		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.setArticles([rejected], for: collection)
		model.setArticles([rejected], for: .unread)

		let loading = Task { await model.load(collection: collection, force: true) }
		let first = await controlled.nextRequest()
		await controlled.resolve(first, data: try responseData(items: [rejected, retained], continuation: "next"))
		let second = await controlled.nextRequest()
		let feedback = Task { await model.recordPreference(.notInterested, for: rejected) }
		let mutation = await controlled.nextRequest()
		#expect(mutation.request.url?.path == "/api/v1/mutations")
		#expect(model.allArticles(for: .forYou).isEmpty)
		if feedbackApplied {
			await controlled.resolve(mutation, data: try appliedMutationResponse(for: mutation))
		} else {
			await controlled.resolve(mutation, statusCode: 500)
		}
		await feedback.value
		await controlled.resolve(second, data: try responseData(items: []))
		await loading.value
		#expect(model.allArticles(for: .forYou).map(\.id) == [retained.id])
		#expect(model.navigation.item(withID: collection.id)?.unreadCount == 1)
		#expect(model.allArticles(for: .unread).map(\.id) == [rejected.id])
		let snapshot = try await store.loadSnapshot(accountID: try #require(model.session?.storageIdentity))
		#expect(snapshot.articlesByCollection[collection.id]?.map(\.id) == [retained.id])

		if feedbackApplied == false {
			let refreshing = Task { await model.load(collection: collection, force: true) }
			let request = await controlled.nextRequest()
			await controlled.resolve(request, data: try responseData(items: [rejected, retained]))
			await refreshing.value
			#expect(model.allArticles(for: .forYou).map(\.id) == [retained.id])
		}
	}

	@Test func emptyAccountKeepsSmartNavigationWhenForYouLoads() async throws {
		let client = StartupHTTPClient(
			subscriptionsData: try subscriptionsData([]),
			recommendationsData: try responseData(items: (0..<30).map { makeArticle(id: "recommendation-\($0)") }),
		)
		let model = try makeModel(httpClient: client)

		await model.prepareOfflineLibrary()

		#expect(model.articles(for: .forYou).count == 30)
		#expect(model.folderNavigationItems.isEmpty)
		#expect(model.uncategorizedFeedNavigationItems.isEmpty)
	}

	@Test func cancelledReadMutationDoesNotSetErrorMessage() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled)
		let article = makeArticle(id: "shared", isRead: false)
		model.setArticles([article], for: .forYou)

		let mutation = Task { await model.setRead(article, read: true) }
		let request = await controlled.nextRequest()
		await controlled.fail(request, with: URLError(.cancelled))
		await mutation.value

		#expect(model.allArticles(for: .forYou).first?.isRead == true)
		#expect(model.errorMessage == nil)
		#expect(model.offlineStorageStats.pendingMutationCount == 1)
	}

	@Test func cancelledURLSessionLoadDoesNotSetErrorMessage() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled)

		for section in [ReaderSection.forYou, .today] {
			model.select(section: section)
			let collection = ReaderNavigationItem.smart(section)
			let load = Task { await model.load(collection: collection, force: true) }
			let request = await controlled.nextRequest()
			await controlled.fail(request, with: URLError(.cancelled))
			await load.value

			#expect(model.errorMessage == nil)
			#expect(model.articles(for: collection).isEmpty)
			#expect(model.isLoading(collection: collection) == false)
		}
	}

	@Test func cancelledNSURLErrorLoadDoesNotSetErrorMessage() async throws {
		let model = try makeModel(
			httpClient: MockHTTPClient(failure: NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)),
		)

		await model.load(section: .forYou, force: true)

		#expect(model.errorMessage == nil)
	}

	@Test func realLoadFailureStillSetsErrorMessage() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled)

		for section in [ReaderSection.forYou, .today] {
			model.select(section: section)
			let collection = ReaderNavigationItem.smart(section)
			let load = Task { await model.load(collection: collection, force: true) }
			let request = await controlled.nextRequest()
			await controlled.fail(request, with: URLError(.notConnectedToInternet))
			let retry = await controlled.nextRequest()
			let expectedRetryPath = section == .today
				? "/reader/api/0/stream/items/ids"
				: "/api/v1/recommendations"
			#expect(retry.request.url?.path == expectedRetryPath)
			await controlled.fail(retry, with: URLError(.notConnectedToInternet))
			await load.value

			#expect(model.errorMessage == URLError(.notConnectedToInternet).localizedDescription)
			#expect(model.isLoading(collection: collection) == false)
		}
	}

	@Test func switchingCollectionsClearsStaleLoadErrorBanner() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled)
		model.select(section: .forYou)

		let load = Task { await model.load(section: .forYou, force: true) }
		let request = await controlled.nextRequest()
		await controlled.fail(request, with: URLError(.notConnectedToInternet))
		let retry = await controlled.nextRequest()
		#expect(retry.request.url?.path == "/api/v1/recommendations")
		await controlled.fail(retry, with: URLError(.notConnectedToInternet))
		await load.value
		#expect(model.errorMessage == URLError(.notConnectedToInternet).localizedDescription)

		model.select(section: .today)

		#expect(model.errorMessage == nil)
	}

	@Test func reselectingFailedCollectionKeepsLoadErrorBanner() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled)
		model.select(section: .forYou)

		let load = Task { await model.load(section: .forYou, force: true) }
		let request = await controlled.nextRequest()
		await controlled.fail(request, with: URLError(.notConnectedToInternet))
		let retry = await controlled.nextRequest()
		#expect(retry.request.url?.path == "/api/v1/recommendations")
		await controlled.fail(retry, with: URLError(.notConnectedToInternet))
		await load.value
		#expect(model.errorMessage == URLError(.notConnectedToInternet).localizedDescription)

		model.select(section: .forYou)
		model.clearArticleSearch()

		#expect(model.errorMessage == URLError(.notConnectedToInternet).localizedDescription)
	}

	@Test func startingSearchClearsStaleLoadErrorBanner() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled)
		let collection = ReaderNavigationItem.smart(.forYou)
		model.select(item: collection)

		let load = Task { await model.load(section: .forYou, force: true) }
		let request = await controlled.nextRequest()
		await controlled.fail(request, with: URLError(.notConnectedToInternet))
		let retry = await controlled.nextRequest()
		#expect(retry.request.url?.path == "/api/v1/recommendations")
		await controlled.fail(retry, with: URLError(.notConnectedToInternet))
		await load.value
		#expect(model.errorMessage == URLError(.notConnectedToInternet).localizedDescription)

		await model.searchArticles(query: "Story", scope: .collection, in: collection)

		#expect(model.errorMessage == nil)
	}

	@Test func clearingFailedSearchClearsErrorBanner() async throws {
		let store = ScriptedSearchOfflineLibraryStore()
		await store.failNextSearch(with: URLError(.notConnectedToInternet))
		let model = try makeModel(httpClient: MockHTTPClient(), offlineStore: store)
		let collection = ReaderNavigationItem.smart(.forYou)
		model.select(item: collection)

		await model.searchArticles(query: "Story", scope: .collection, in: collection)

		#expect(model.errorMessage == URLError(.notConnectedToInternet).localizedDescription)

		model.clearArticleSearch()

		#expect(model.errorMessage == nil)
	}

	@Test func starredListPaginatesOnExplicitLoadMoreInsteadOfTheRecommendationCap() async throws {
		let httpClient = PaginationHTTPClient(streamID: "user/-/state/com.google/starred")
		let model = try makeModel(httpClient: httpClient, offlineSynchronizationEnabled: false)
		let collection = ReaderNavigationItem.smart(.starred)
		model.select(section: .starred)

		await model.load(collection: collection)

		#expect(model.allArticles(for: collection).map(\.id) == ["newest", "middle"])
		#expect(model.canLoadMore(collection: collection))
		let initialRequests = await httpClient.requests()
		#expect(initialRequests.contains(where: { $0.path == "/api/v1/recommendations" }) == false)
		let initialIDRequests = initialRequests.filter { $0.path == "/reader/api/0/stream/items/ids" }
		#expect(initialIDRequests.map { $0.query["s"] } == ["user/-/state/com.google/starred"])
		#expect(initialIDRequests.allSatisfy { $0.query["xt"] == nil })

		await model.loadMore(collection: collection)

		#expect(model.allArticles(for: collection).map(\.id) == ["newest", "middle", "older"])
		#expect(model.canLoadMore(collection: collection) == false)
		let laterIDRequests = await httpClient.requests().filter { $0.path == "/reader/api/0/stream/items/ids" }
		#expect(laterIDRequests.map { $0.query["c"] } == [nil, "page-2"])
	}

	@Test func unreadListPaginatesAndExcludesReadStories() async throws {
		let httpClient = PaginationHTTPClient(streamID: "user/-/state/com.google/reading-list")
		let model = try makeModel(httpClient: httpClient, offlineSynchronizationEnabled: false)
		let collection = ReaderNavigationItem.smart(.unread)
		model.select(section: .unread)

		await model.load(collection: collection)
		await model.loadMore(collection: collection)

		#expect(model.allArticles(for: collection).map(\.id) == ["newest", "middle", "older"])
		#expect(model.canLoadMore(collection: collection) == false)
		let idRequests = await httpClient.requests().filter { $0.path == "/reader/api/0/stream/items/ids" }
		#expect(idRequests.map { $0.query["s"] } == [
			"user/-/state/com.google/reading-list",
			"user/-/state/com.google/reading-list",
		])
		#expect(idRequests.allSatisfy { $0.query["xt"] == "user/-/state/com.google/read" })
		#expect(await httpClient.requests().contains(where: { $0.path == "/api/v1/recommendations" }) == false)
	}

	@Test func staleFeedLoadFailureStaysOffTheReaderBanner() async throws {
		let model = try makeModel(
			httpClient: MockHTTPClient(failure: URLError(.notConnectedToInternet)),
		)

		await model.loadStaleFeeds()

		#expect(model.settingsErrorMessage == URLError(.notConnectedToInternet).localizedDescription)
		#expect(model.errorMessage == nil)
	}

	@Test func personalizationLoadFailureStaysOffTheReaderBanner() async throws {
		let model = try makeModel(
			httpClient: MockHTTPClient(failure: URLError(.notConnectedToInternet)),
		)

		await model.loadPersonalization()

		#expect(model.settingsErrorMessage == URLError(.notConnectedToInternet).localizedDescription)
		#expect(model.errorMessage == nil)
	}

	@Test(.timeLimit(.minutes(1)), arguments: ["quickadd", "quickadd-failure", "folder", "refresh", "same-account"])
	func addFeedCompletionDoesNotContinueAfterTheAccountChanges(phase: String) async throws {
		let oldSession = try makeSession(token: "add-feed-original")
		let pausedPath = phase == "folder" ? "/reader/api/0/subscription/edit" : phase == "refresh" ? "/reader/api/0/subscription/list" : "/reader/api/0/subscription/quickadd"
		let transport = PausingSubscriptionHTTPClient(
			pausedPath: pausedPath,
			pausedStatus: phase == "quickadd-failure" ? 503 : 200,
			loginToken: phase == "same-account" ? oldSession.token : "add-feed-current",
		)
		let model = try makeModel(httpClient: transport, session: oldSession, offlineSynchronizationEnabled: false)
		let add = Task { await model.addFeed(urlText: "https://example.com/feed.xml", folderName: "Imported") }
		await transport.waitUntilPaused()
		model.disconnect()
		model.password = "password"
		await model.connect()
		let current = makeSubscription(id: "feed/current", key: "current", title: "Current", folder: "Current")
		installSubscriptions([current], on: model)
		let currentNavigation = model.navigation
		model.settingsErrorMessage = "Current settings message"
		model.errorMessage = "Current reader message"
		let countBeforeResume = await transport.requests.count
		await transport.resume()
		let added = await add.value

		#expect(added == false)
		#expect(model.subscriptions == [current])
		#expect(model.navigation == currentNavigation)
		#expect(model.settingsErrorMessage == "Current settings message")
		#expect(model.errorMessage == "Current reader message")
		#expect(await transport.requests.count == countBeforeResume)
	}

	@Test(.timeLimit(.minutes(1)), arguments: ["quickadd", "folder", "merge", "refresh"])
	func opmlImportStopsAndRollsBackOnlyItsOriginalAccountWhenTheSessionChanges(phase: String) async throws {
		let oldSession = try makeSession(token: "import-original-\(phase)")
		let pausedPath = phase == "folder" || phase == "merge" ? "/reader/api/0/subscription/edit" : phase == "refresh" ? "/reader/api/0/subscription/list" : "/reader/api/0/subscription/quickadd"
		let transport = PausingSubscriptionHTTPClient(pausedPath: pausedPath, loginToken: "import-current-\(phase)")
		let model = try makeModel(httpClient: transport, session: oldSession, offlineSynchronizationEnabled: false)
		let entries = [
			OPMLFeedEntry(title: "One", url: try #require(URL(string: "https://one.example/feed")), folders: ["Imported"]),
			OPMLFeedEntry(title: "Two", url: try #require(URL(string: "https://two.example/feed")), folders: []),
		]
		let preview = OPMLImportPreview(
			entries: entries,
			duplicateIDs: [],
			folderMerges: phase == "merge" ? [OPMLFolderMerge(subscriptionID: "feed/existing", addingFolders: ["Imported"])] : [],
		)
		let operation = Task { try await model.importOPML(preview) }
		await transport.waitUntilPaused()
		model.disconnect()
		model.password = "password"
		await model.connect()
		let current = makeSubscription(id: "feed/current", key: "current", title: "Current", folder: "Current")
		installSubscriptions([current], on: model)
		let currentNavigation = model.navigation
		model.settingsErrorMessage = "Current settings message"
		model.errorMessage = "Current reader message"
		let countBeforeResume = await transport.requests.count
		await transport.resume()
		do {
			_ = try await operation.value
			Issue.record("The previous account's import must finish as cancellation")
		} catch {
			#expect(error is CancellationError)
		}

		#expect(model.subscriptions == [current])
		#expect(model.navigation == currentNavigation)
		#expect(model.settingsErrorMessage == "Current settings message")
		#expect(model.errorMessage == "Current reader message")
		let followups = await transport.requests.dropFirst(countBeforeResume)
		if phase == "refresh" {
			// The import completed before the account changed; its finished server
			// work stays valid, but its subsequent refresh cannot touch this account.
			#expect(followups.isEmpty)
		} else {
			#expect(followups.count == 1)
			#expect(followups.allSatisfy { $0.url?.path == "/reader/api/0/subscription/edit" })
			#expect(followups.allSatisfy { $0.value(forHTTPHeaderField: "Authorization")?.contains(oldSession.token) == true })
			let body = String(decoding: followups.first?.httpBody ?? Data(), as: UTF8.self)
			#expect(body.contains(phase == "merge" ? "r=" : "ac=unsubscribe"))
			#expect(body.contains("a=") == false)
		}
	}

	@Test func invalidAddFeedURLStaysOffTheReaderBanner() async throws {
		let model = try makeModel(httpClient: MockHTTPClient())

		let added = await model.addFeed(urlText: "not-a-url", folderName: nil)

		#expect(added == false)
		#expect(model.settingsErrorMessage == "Enter a complete HTTP or HTTPS feed URL.")
		#expect(model.errorMessage == nil)
	}

	@Test func addFeedAPIFailureStaysOffTheReaderBanner() async throws {
		let model = try makeModel(
			httpClient: MockHTTPClient(responseData: Data("boom".utf8), statusCode: 500),
		)

		let added = await model.addFeed(urlText: "https://example.com/feed.xml", folderName: nil)

		#expect(added == false)
		#expect(model.settingsErrorMessage != nil)
		#expect(model.errorMessage == nil)
	}

	@Test func successfulAddFeedWithFailedLibraryRefreshStaysOffTheReaderBanner() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled)
		let quickAddData = try JSONEncoder().encode(
			QuickAddResponse(
				query: "https://example.com/feed.xml",
				numResults: 1,
				streamId: "feed/1",
				streamName: "Example",
			),
		)
		model.setNavigation(
			ReaderNavigationState(items: [.smart(.forYou)]),
			markAsLoaded: true,
		)
		let addTask = Task {
			await model.addFeed(urlText: "https://example.com/feed.xml", folderName: nil)
		}

		let quickAdd = await controlled.nextRequest()
		#expect(quickAdd.request.url?.path == "/reader/api/0/subscription/quickadd")
		await controlled.resolve(quickAdd, data: quickAddData)

		let refresh = await controlled.nextRequest()
		#expect(refresh.request.url?.path == "/reader/api/0/subscription/list")
		await controlled.resolve(refresh, data: Data("temporary failure".utf8), statusCode: 503)
		// Let every concurrent request start before failing one. Otherwise the
		// failed request can cancel a sibling before it reaches the HTTP client.
		var navigationRefreshes: [ControlledHTTPClient.PendingRequest] = []
		for _ in 0..<5 {
			navigationRefreshes.append(await controlled.nextRequest())
		}
		for navigationRefresh in navigationRefreshes {
			await controlled.resolve(
				navigationRefresh,
				data: Data("temporary failure".utf8),
				statusCode: 503,
			)
		}

		#expect(await addTask.value)
		#expect(model.settingsErrorMessage == nil)
		#expect(model.errorMessage == nil)
	}

	@Test func dismissingSettingsClearsTheSettingsErrorWithoutTouchingTheReaderBanner() async throws {
		let model = try makeModel(
			httpClient: MockHTTPClient(failure: URLError(.notConnectedToInternet)),
		)
		model.errorMessage = "Feed failed to load"

		await model.loadStaleFeeds()
		#expect(model.settingsErrorMessage != nil)

		model.clearSettingsError()

		#expect(model.settingsErrorMessage == nil)
		#expect(model.errorMessage == "Feed failed to load")
	}

	@Test func folderLoadPaginatesOnlyOnExplicitLoadMoreAndRefreshPreservesLoadedTail() async throws {
		let httpClient = PaginationHTTPClient()
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: httpClient, offlineStore: store)
		let collection = makePaginationCollection()
		let accountID = try #require(model.session?.storageIdentity)

		await model.load(collection: collection)

		#expect(model.allArticles(for: collection).map(\.id) == ["newest", "middle"])
		#expect(model.canLoadMore(collection: collection))
		let initialRequests = await httpClient.requests()
		#expect(initialRequests.filter { $0.path == "/reader/api/0/stream/items/ids" }.count == 1)
		#expect(initialRequests.filter { $0.path == "/reader/api/0/stream/items/contents" }.count == 1)

		await model.loadMore(collection: collection)

		#expect(model.allArticles(for: collection).map(\.id) == ["newest", "middle", "older"])
		#expect(model.canLoadMore(collection: collection) == false)
		let persisted = try await store.loadSnapshot(accountID: accountID)
		#expect(persisted.articlesByCollection[collection.id]?.map(\.id) == ["newest", "middle", "older"])

		await model.refresh(collection: collection)
		// This server never syncs, so the library still needs a rebuild, which
		// refresh leaves running in the background. Let it finish before counting.
		await model.prepareOfflineLibrary()

		#expect(model.allArticles(for: collection).map(\.id) == ["newest", "middle", "older"])
		#expect(model.canLoadMore(collection: collection) == false)
		let requests = await httpClient.requests()
		let itemIDRequests = requests.filter { $0.path == "/reader/api/0/stream/items/ids" }
		#expect(itemIDRequests.map { $0.query["c"] } == [nil, "page-2", nil])
		#expect(requests.filter { $0.path == "/reader/api/0/stream/items/contents" }.count == 3)
	}

	@Test func repeatedFolderContinuationStopsWithoutAppendingDuplicateArticlesOrRequestingAgain() async throws {
		let httpClient = PaginationHTTPClient(repeatsContinuation: true)
		let model = try makeModel(httpClient: httpClient)
		let collection = makePaginationCollection()

		await model.load(collection: collection)
		await model.loadMore(collection: collection)

		#expect(model.allArticles(for: collection).map(\.id) == ["newest", "middle", "older"])
		#expect(model.canLoadMore(collection: collection) == false)
		let requestCount = await httpClient.requests().count

		await model.loadMore(collection: collection)

		#expect(await httpClient.requests().count == requestCount)
		#expect(model.allArticles(for: collection).map(\.id) == ["newest", "middle", "older"])
	}

	@Test func failedFolderRefreshKeepsThePreviousContinuationAvailable() async throws {
		let httpClient = PaginationHTTPClient()
		let model = try makeModel(httpClient: httpClient)
		let collection = makePaginationCollection()

		await model.load(collection: collection)
		await httpClient.failNextItemIDRequest()
		await model.refresh(collection: collection)

		#expect(model.allArticles(for: collection).map(\.id) == ["newest", "middle"])
		#expect(model.canLoadMore(collection: collection))
	}

	@Test func supersededLoadMoreCannotOverwriteRefreshOrOfflineState() async throws {
		let controlled = ControlledHTTPClient()
		let store = PausingOfflineLibraryStore()
		let model = try makeModel(httpClient: controlled, offlineStore: store, offlineSynchronizationEnabled: false)
		let collection = ReaderNavigationItem.smart(.today)
		let accountID = try #require(model.session?.storageIdentity)

		let initialLoad = Task { await model.load(collection: collection, force: true) }
		let initialIDs = await controlled.nextRequest()
		await controlled.resolve(initialIDs, data: streamIDsData(ids: ["initial"], continuation: "old-next"))
		let initialContents = await controlled.nextRequest()
		await controlled.resolve(initialContents, data: streamContentsData(ids: ["initial"]))
		await initialLoad.value
		#expect(model.errorMessage == nil)
		#expect(model.allArticles(for: collection).map(\.id) == ["initial"])
		#expect(model.canLoadMore(collection: collection))

		await store.pauseNextArticleSave()
		let loadMore = Task { await model.loadMore(collection: collection) }
		let staleIDs = await controlled.nextRequest()
		await controlled.resolve(staleIDs, data: streamIDsData(ids: ["stale"], continuation: nil))
		let staleContents = await controlled.nextRequest()
		await controlled.resolve(staleContents, data: streamContentsData(ids: ["stale"]))
		await store.waitUntilArticleSaveIsPaused()

		let refresh = Task { await model.refresh(collection: collection) }
		let freshIDs = await controlled.nextRequest()
		await controlled.resolve(freshIDs, data: streamIDsData(ids: ["fresh"], continuation: "fresh-next"))
		let freshContents = await controlled.nextRequest()
		await controlled.resolve(freshContents, data: streamContentsData(ids: ["fresh"]))

		// Let the superseded write finish only after the refresh has invalidated it and
		// received its newer page. The current refresh must be the final durable writer.
		await store.resumeArticleSave()
		await loadMore.value
		await refresh.value

		#expect(model.allArticles(for: collection).map(\.id) == ["fresh"])
		#expect(model.canLoadMore(collection: collection))
		// The earlier page was already visible before its disk write. A new partial
		// Today page retains that known total until pagination supplies a final page.
		#expect(model.navigation.item(withID: collection.id)?.unreadCount == 2)
		let snapshot = try await store.loadSnapshot(accountID: accountID)
		#expect(snapshot.articlesByCollection[collection.id]?.map(\.id) == ["fresh"])
		#expect(snapshot.navigation?.item(withID: collection.id)?.unreadCount == 2)
	}

	@Test func cachedFolderLoadsLatestArticlesWhileInitialPreparationIsPending() async throws {
		let fixture = try await makeCachedFolderFixture(
			token: "cached-folder-cold-account",
			selectedNavigationID: "user/-/label/News",
		)
		let client = StartupHTTPClient(
			subscriptionsData: try subscriptionsData([fixture.subscription]),
			recommendationsData: try responseData(items: [makeArticle(id: "for-you")]),
			folderItemIDs: ["cold-live-folder"],
		)
		let model = try makeModel(httpClient: client, session: fixture.session, offlineStore: fixture.store)
		model.select(item: fixture.folder)
		await model.load(collection: fixture.folder)

		#expect(await client.folderPageRequestCount() == 1)
		#expect(model.articles(for: fixture.folder).map(\.id) == ["cached-folder", "cold-live-folder"])
	}

	@Test func cachedFolderKeepsItsOfflineArticlesWhenInitialPreparationFails() async throws {
		let fixture = try await makeCachedFolderFixture(
			token: "cached-folder-offline-account",
			selectedNavigationID: "user/-/label/News",
		)
		let client = MockHTTPClient(failure: URLError(.notConnectedToInternet))
		let model = try makeModel(httpClient: client, session: fixture.session, offlineStore: fixture.store)

		model.select(item: fixture.folder)
		await model.load(collection: fixture.folder)

		#expect(model.isOffline)
		#expect(model.articles(for: fixture.folder).map(\.id) == [fixture.cachedArticle.id])
		#expect(model.errorMessage != nil)
	}

	@Test func cachedFolderRefreshRecoversAfterAnOfflinePreparationFailure() async throws {
		let fixture = try await makeCachedFolderFixture(token: "cached-folder-recovery-account")
		let client = StartupHTTPClient(
			subscriptionsData: try subscriptionsData([fixture.subscription]),
			recommendationsData: try responseData(items: [makeArticle(id: "for-you")]),
			folderItemIDs: ["recovered-live-folder"],
			syncFailures: 1,
		)
		let model = try makeModel(httpClient: client, session: fixture.session, offlineStore: fixture.store)

		await model.prepareOfflineLibrary()
		#expect(model.isOffline)
		#expect(model.articles(for: fixture.folder).map(\.id) == [fixture.cachedArticle.id])

		model.select(item: fixture.folder)
		await model.prepareOfflineLibrary(force: true)

		#expect(model.isOffline == false)
		#expect(await client.folderPageRequestCount() == 1)
		#expect(model.articles(for: fixture.folder).map(\.id) == [fixture.cachedArticle.id, "recovered-live-folder"])
	}

	@Test func restoredCachedFolderRefreshesOnEverySelectedLoadOnline() async throws {
		let fixture = try await makeCachedFolderFixture()
		let client = StartupHTTPClient(
			subscriptionsData: try subscriptionsData([fixture.subscription]),
			recommendationsData: try responseData(items: [makeArticle(id: "for-you")]),
			folderItemIDs: ["live-folder-first", "live-folder-second"],
		)
		let model = try makeModel(httpClient: client, session: fixture.session, offlineStore: fixture.store)

		await model.prepareOfflineLibrary()
		#expect(model.articles(for: fixture.folder).map(\.id) == [fixture.cachedArticle.id])

		model.select(item: fixture.folder)
		await model.load(collection: fixture.folder)
		#expect(await client.folderPageRequestCount() == 1)
		#expect(model.articles(for: fixture.folder).map(\.id) == ["cached-folder", "live-folder-first"])

		await model.load(collection: fixture.folder)
		#expect(await client.folderPageRequestCount() == 2)
		#expect(model.articles(for: fixture.folder).map(\.id) == ["cached-folder", "live-folder-first", "live-folder-second"])
	}

	@Test func cloudflareResourceLimitStillSurfacesOnLoad() async throws {
		let payload = Data(
			"""
			{"title":"Error 1102: Worker exceeded resource limits","status":503,"error_code":1102,"error_name":"worker_exceeded_resources","ray_id":"a2aacd260d7a1c3f"}
			""".utf8,
		)
		let model = try makeModel(httpClient: MockHTTPClient(responseData: payload, statusCode: 503))

		await model.load(section: .forYou, force: true)

		#expect(model.errorMessage?.contains("Cloudflare 1102") == true)
		#expect(model.errorMessage?.contains("a2aacd260d7a1c3f") == true)
	}

	@Test func cancelledURLSessionNavigationLoadDoesNotSetErrorMessage() async throws {
		let model = try makeModel(httpClient: MockHTTPClient(failure: URLError(.cancelled)))

		_ = await model.loadNavigation(force: true)

		#expect(model.errorMessage == nil)
	}

	@Test func initialLibraryLoadingIsDisabledForPreviewModeAndDisconnect() throws {
		let connected = try makeModel(httpClient: MockHTTPClient())
		#expect(connected.isInitialLibraryLoading)

		let preview = try makeModel(
			httpClient: MockHTTPClient(),
			offlineSynchronizationEnabled: false,
		)
		#expect(preview.isInitialLibraryLoading == false)

		connected.disconnect()
		#expect(connected.isInitialLibraryLoading == false)
	}

	@Test func realNavigationFailureStillSetsErrorMessage() async throws {
		let model = try makeModel(httpClient: MockHTTPClient(failure: URLError(.notConnectedToInternet)))

		_ = await model.loadNavigation(force: true)

		#expect(model.errorMessage == URLError(.notConnectedToInternet).localizedDescription)
	}

	@Test func cancelledURLSessionLibraryLoadDoesNotSetErrorMessage() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled)

		let load = Task { await model.loadLibrary(force: true) }
		let request = await controlled.nextRequest()
		await controlled.fail(request, with: URLError(.cancelled))
		_ = await load.value

		#expect(model.errorMessage == nil)
		#expect(model.subscriptions.isEmpty)
	}

	@Test func cancelledURLSessionConnectDoesNotSetErrorMessage() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled)
		model.serverURLText = "https://pigeon.test"
		model.password = "secret"

		let connect = Task { await model.connect() }
		let request = await controlled.nextRequest()
		await controlled.fail(request, with: URLError(.cancelled))
		await connect.value

		#expect(model.errorMessage == nil)
	}

	@Test func isCancellationMatchesTaskAndURLSessionCancellationOnly() {
		#expect(isCancellation(CancellationError()))
		#expect(isCancellation(URLError(.cancelled)))
		#expect(isCancellation(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)))
		#expect(isCancellation(URLError(.notConnectedToInternet)) == false)
		#expect(isCancellation(PigeonError.invalidResponse) == false)
		#expect(isCancellation(PigeonError.server(statusCode: 503, message: "down")) == false)
	}

	@Test func isConnectivityFailureMatchesReachabilityErrorsButNotServerOrDecodeErrors() {
		let connectivityCodes: [URLError.Code] = [
			.notConnectedToInternet,
			.networkConnectionLost,
			.timedOut,
			.cannotFindHost,
			.cannotConnectToHost,
			.dnsLookupFailed,
			.internationalRoamingOff,
			.callIsActive,
			.dataNotAllowed,
		]
		for code in connectivityCodes {
			#expect(isConnectivityFailure(URLError(code)))
		}
		#expect(isConnectivityFailure(NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotConnectToHost)))
		#expect(isConnectivityFailure(URLError(.badServerResponse)) == false)
		#expect(isConnectivityFailure(PigeonError.server(statusCode: 503, message: "down")) == false)
		#expect(isConnectivityFailure(PigeonError.authenticationFailed) == false)
		#expect(isConnectivityFailure(PigeonError.invalidResponse) == false)
		let decodingError = DecodingError.dataCorrupted(
			.init(codingPath: [], debugDescription: "bad payload")
		)
		#expect(isConnectivityFailure(decodingError) == false)
	}

	@Test func overlappingForcedLoadsShareTheSameFreshResult() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled)
		let first = Task { await model.load(section: .forYou, force: true) }
		let request = await controlled.nextRequest()
		let second = Task { await model.load(section: .forYou, force: true) }
		await Task.yield()
		await controlled.resolve(request, data: try responseData(items: [makeArticle(id: "fresh")]))
		await first.value
		await second.value
		#expect(await controlled.requestCount() == 1)
		#expect(model.articles(for: .forYou).map(\.id) == ["fresh"])
	}

	@Test(.timeLimit(.minutes(1)), arguments: ["topics", "reset", "history"])
	func personalizationChangesReplaceAnInFlightForYouSnapshot(operation: String) async throws {
		let controlled = ControlledHTTPClient()
		let fresh = makeArticle(id: "fresh-after-change", score: 80)
		let stale = makeArticle(id: "stale-before-change", score: 80)
		let client = PersonalizationRaceHTTPClient(controlled: controlled, freshData: try responseData(items: [fresh]))
		let model = try makeModel(httpClient: client, offlineSynchronizationEnabled: false)
		let oldLoad = Task { await model.load(section: .forYou, force: true) }
		let first = await controlled.nextRequest()
		await controlled.resolve(first, data: try responseData(items: [stale], continuation: "old-next"))
		let second = await controlled.nextRequest()
		let mutation = Task {
			switch operation {
			case "topics": await model.saveMonitoredTopics(["Swift"])
			case "reset": await model.resetPersonalization()
			default: await model.deletePersonalizationHistory(id: "feedback-id")
			}
		}
		let change = await controlled.nextRequest()
		if operation == "topics" {
			await controlled.resolve(change, data: try personalizationData(topics: ["Swift"]))
		} else {
			await controlled.resolve(change)
			let snapshot = await controlled.nextRequest()
			await controlled.resolve(snapshot, data: try personalizationData(topics: []))
		}
		// This assignment and the subsequent refresh run on the same actor.
		// Observing it means the mutation has entered its awaited refresh.
		while model.personalization == nil { await Task.yield() }
		await controlled.resolve(second, data: try responseData(items: []))
		#expect(await mutation.value)
		await oldLoad.value
		#expect(await client.recommendationRequests() == 3)
		#expect(model.allArticles(for: .forYou).map(\.id) == [fresh.id])
	}

	@Test func savingTopicsRefreshesForYouWithoutChangingTheCurrentSelection() async throws {
		let client = TopicMutationHTTPClient(snapshotData: try personalizationData(topics: ["Swift UI"]))
		let model = try makeModel(httpClient: client)
		model.setNavigation(try makeNavigationState(unreadCount: 1))
		model.select(section: .unread)

		let saved = await model.saveMonitoredTopics(["  Swift  UI "])

		#expect(saved)
		#expect(model.personalization?.monitoredTopics == ["Swift UI"])
		#expect(model.selectedNavigationID == ReaderSection.unread.rawValue)
		#expect(await client.paths() == ["/api/v1/personalization", "/api/v1/recommendations"])
	}

	@Test func failedTopicSaveKeepsTheExistingModelStateAndShowsAnError() async throws {
		let client = TopicMutationHTTPClient(
			snapshotData: try personalizationData(topics: ["Swift UI"]),
			updateStatusCode: 503,
		)
		let model = try makeModel(httpClient: client)

		#expect(await model.saveMonitoredTopics(["Swift UI"]) == false)
		#expect(model.personalization == nil)
		#expect(model.personalizationErrorMessage != nil)
		#expect(await client.paths() == ["/api/v1/personalization"])
	}

	@Test func resettingPersonalizationClearsTopicsAndRefreshesForYou() async throws {
		let client = TopicMutationHTTPClient(
			snapshotData: try personalizationData(topics: ["Swift UI"]),
			resetSnapshotData: try personalizationData(topics: []),
		)
		let model = try makeModel(httpClient: client)

		#expect(await model.resetPersonalization())
		#expect(model.personalization?.monitoredTopics.isEmpty == true)
		#expect(await client.paths() == [
			"/api/v1/personalization",
			"/api/v1/personalization",
			"/api/v1/recommendations",
		])
	}

	@Test func stalePersonalizationLoadCannotOverwriteACompletedTopicSave() async throws {
		let client = ControlledHTTPClient()
		let model = try makeModel(httpClient: client)

		let load = Task { await model.loadPersonalization() }
		let staleGet = await client.nextRequest()
		let save = Task { await model.saveMonitoredTopics(["Swift UI"]) }
		let put = await client.nextRequest()
		await client.resolve(put, data: try personalizationData(topics: ["Swift UI"]))
		let refresh = await client.nextRequest()
		#expect(refresh.request.url?.path == "/api/v1/recommendations")
		await client.resolve(refresh, data: try responseData(items: []))
		#expect(await save.value)

		await client.resolve(staleGet, data: try personalizationData(topics: ["Old Topic"]))
		await load.value

		#expect(model.personalization?.monitoredTopics == ["Swift UI"])
	}

	@Test func personalizationLoadIsIgnoredAfterTheAccountIsDisconnected() async throws {
		let client = ControlledHTTPClient()
		let model = try makeModel(httpClient: client)

		let load = Task { await model.loadPersonalization() }
		let request = await client.nextRequest()
		model.disconnect()
		await client.resolve(request, data: try personalizationData(topics: ["Old Topic"]))
		await load.value

		#expect(model.personalization == nil)
		#expect(model.personalizationErrorMessage == nil)
	}

	// Read It Later sorts by saved time and length, never by score.
	@Test(arguments: ReaderSection.allCases.filter { $0 != .saved })
	func everySectionSortsByNewestOrScoreWithoutLosingSelection(section: ReaderSection) throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let day = ReaderLocalDayBounds.localDay(containing: .now).start
		let olderHighScore = makeArticle(id: "older-high", score: 90, receivedDate: day.addingTimeInterval(1_000))
		let newerHighScore = makeArticle(id: "newer-high", score: 90, receivedDate: day.addingTimeInterval(2_000))
		let newestLowScore = makeArticle(id: "newest-low", score: 10, receivedDate: day.addingTimeInterval(3_000))
		model.setArticles([olderHighScore, newestLowScore, newerHighScore], for: section)
		model.select(section: section)
		model.select(article: newerHighScore)

		model.setSortOrder(.newest, for: section)
		#expect(model.articles(for: section).map(\.id) == ["newest-low", "newer-high", "older-high"])
		#expect(model.selectedArticleID == newerHighScore.id)

		model.setSortOrder(.score, for: section)
		#expect(model.articles(for: section).map(\.id) == ["newer-high", "older-high", "newest-low"])
		#expect(model.selectedArticleID == newerHighScore.id)

		model.setSortOrder(.oldest, for: section)
		#expect(model.articles(for: section).map(\.id) == ["older-high", "newer-high", "newest-low"])
		#expect(model.selectedArticleID == newerHighScore.id)
	}

	@Test func recommendedKeepsServerOrderAfterExplicitSortToggles() throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let collection = ReaderNavigationItem.smart(.forYou)
		let serverFirst = makeArticle(id: "server-first", receivedAt: 1, score: 10)
		let serverSecond = makeArticle(id: "server-second", receivedAt: 2, score: 90)

		model.setArticles([serverFirst, serverSecond], for: collection)
		#expect(model.sortOrder(for: collection) == .recommended)
		#expect(model.allArticles(for: collection).map(\.id) == [serverFirst.id, serverSecond.id])

		model.setSortOrder(.score, for: collection)
		#expect(model.allArticles(for: collection).map(\.id) == [serverSecond.id, serverFirst.id])

		model.setSortOrder(.recommended, for: collection)
		#expect(model.allArticles(for: collection).map(\.id) == [serverFirst.id, serverSecond.id])
	}

	@Test func sortDefaultsPreserveExistingServerOrdering() throws {
		let model = try makeModel(httpClient: MockHTTPClient())

		#expect(model.sortOrder(for: .forYou) == .recommended)
		#expect(model.sortOrder(for: .unread) == .newest)
		#expect(model.sortOrder(for: .starred) == .newest)
	}

	@Test(.timeLimit(.minutes(1)))
	func cachedHydrationUsesRestoredSortAndRepreparesAfterAUserSortChange() async throws {
		let session = try makeSession(token: "cached-sort-race")
		let store = OfflineLibraryStore.inMemory()
		let older = makeArticle(id: "older", receivedAt: 1)
		let newer = makeArticle(id: "newer", receivedAt: 2)
		try await store.saveNavigation(ReaderNavigationState(items: [.smart(.unread, unreadCount: 2)]), accountID: session.storageIdentity)
		try await store.saveArticles([newer, older], collectionID: ReaderSection.unread.rawValue, accountID: session.storageIdentity)
		var restoration = ReaderRestorationState.initial
		restoration.sortOrders = [ReaderSection.unread.rawValue: ArticleSortOrder.oldest.rawValue]
		try await store.saveRestoration(restoration, accountID: session.storageIdentity)
		let gate = TestPreparationGate()
		let model = try makeModel(
			httpClient: MockHTTPClient(shouldFail: true), session: session, offlineStore: store,
			prepareCachedSnapshot: { articles, ordering in
				let prepared = await CachedLibrarySnapshotPreparation.prepare(articles, ordering: ordering)
				await gate.pauseFirst()
				return prepared
			},
		)
		let preparation = Task { await model.prepareOfflineLibrary() }
		await gate.waitUntilPaused()
		// The saved Oldest preference must be passed to the first preparation;
		// changing to Score during its suspension must supersede that result.
		model.setSortOrder(.score, for: .unread)
		await gate.release()
		await preparation.value
		#expect(model.sortOrder(for: .unread) == .score)
		#expect(model.allArticles(for: .unread).map(\.id) == [newer.id, older.id])
	}

	@Test func cachedHydrationUsesPersistedOldestOrderBeforePublishing() async throws {
		let session = try makeSession(token: "cached-oldest")
		let store = OfflineLibraryStore.inMemory()
		let older = makeArticle(id: "older", receivedAt: 1)
		let newer = makeArticle(id: "newer", receivedAt: 2)
		try await store.saveNavigation(ReaderNavigationState(items: [.smart(.unread, unreadCount: 2)]), accountID: session.storageIdentity)
		try await store.saveArticles([newer, older], collectionID: ReaderSection.unread.rawValue, accountID: session.storageIdentity)
		var restoration = ReaderRestorationState.initial
		restoration.sortOrders = [ReaderSection.unread.rawValue: ArticleSortOrder.oldest.rawValue]
		try await store.saveRestoration(restoration, accountID: session.storageIdentity)
		let model = try makeModel(httpClient: MockHTTPClient(shouldFail: true), session: session, offlineStore: store)
		await model.prepareOfflineLibrary()
		#expect(model.sortOrder(for: .unread) == .oldest)
		#expect(model.allArticles(for: .unread).map(\.id) == [older.id, newer.id])
	}

	@Test(.timeLimit(.minutes(1)))
	func markingReadShowsOnScreenBeforeTheStoreHasTakenIt() async throws {
		let session = try makeSession(token: "optimistic-read")
		let store = PausingOfflineLibraryStore()
		let story = makeArticle(id: "optimistic-story", receivedAt: 1)
		let navigation = ReaderNavigationState(items: [.smart(.forYou, unreadCount: 1), .smart(.unread, unreadCount: 1)])
		try await store.seed(
			navigation: navigation, subscriptions: [],
			articlesByCollection: [ReaderSection.forYou.rawValue: [story]],
			restoration: ReaderRestorationState.initial, accountID: session.storageIdentity,
		)
		let model = try makeModel(httpClient: MockHTTPClient(shouldFail: true), session: session, offlineStore: store)
		await model.prepareOfflineLibrary()
		#expect(model.allArticles(for: .forYou).first?.isRead == false)

		await store.pauseNextEnqueue()
		let toggle = Task { await model.setRead(story, read: true) }
		defer { Task { await store.resumeEnqueue() } }
		await store.waitUntilEnqueueIsPaused()

		// The store is still busy, as it is during a sync, and the row has changed.
		#expect(model.allArticles(for: .forYou).first?.isRead == true)
		#expect(try await store.pendingMutations(accountID: session.storageIdentity, limit: 10).isEmpty)

		await store.resumeEnqueue()
		await toggle.value
		#expect(model.allArticles(for: .forYou).first?.isRead == true)
		let pending = try await store.pendingMutations(accountID: session.storageIdentity, limit: 10)
		#expect(pending.map(\.mutation.kind) == [.setRead])
	}

	@Test(.timeLimit(.minutes(1)))
	func aLibraryReadWhileAReadIsUnsettledDoesNotPutTheOldStateBack() async throws {
		let session = try makeSession(token: "optimistic-snapshot")
		let store = PausingOfflineLibraryStore()
		let story = makeArticle(id: "unsettled-story", receivedAt: 1)
		let navigation = ReaderNavigationState(items: [.smart(.forYou, unreadCount: 1), .smart(.unread, unreadCount: 1)])
		try await store.seed(
			navigation: navigation, subscriptions: [],
			articlesByCollection: [ReaderSection.forYou.rawValue: [story]],
			restoration: ReaderRestorationState.initial, accountID: session.storageIdentity,
		)
		let model = try makeModel(httpClient: MockHTTPClient(shouldFail: true), session: session, offlineStore: store)
		await model.prepareOfflineLibrary()

		await store.pauseNextEnqueue()
		let toggle = Task { await model.setRead(story, read: true) }
		defer { Task { await store.resumeEnqueue() } }
		await store.waitUntilEnqueueIsPaused()

		// The store does not hold the change yet, so a library read now would
		// still say unread, and applying it would undo what the reader just did.
		// The reload waits for the store to take the change first.
		let reload = Task { await model.cleanupOfflineBodies() }
		for _ in 0..<200 { await Task.yield() }
		#expect(model.allArticles(for: .forYou).first?.isRead == true)

		await store.resumeEnqueue()
		await toggle.value
		_ = await reload.value
		#expect(model.allArticles(for: .forYou).first?.isRead == true)
		await model.cleanupOfflineBodies()
		#expect(model.allArticles(for: .forYou).first?.isRead == true)
	}

	@Test(.timeLimit(.minutes(1)))
	func aNewerChoiceSurvivesAnOlderOneTheStoreRefuses() async throws {
		let session = try makeSession(token: "optimistic-newer-choice")
		let store = PausingOfflineLibraryStore()
		let story = makeArticle(id: "twice-toggled-story", receivedAt: 1)
		let navigation = ReaderNavigationState(items: [.smart(.forYou, unreadCount: 1), .smart(.unread, unreadCount: 1)])
		try await store.seed(
			navigation: navigation, subscriptions: [],
			articlesByCollection: [ReaderSection.forYou.rawValue: [story]],
			restoration: ReaderRestorationState.initial, accountID: session.storageIdentity,
		)
		let model = try makeModel(httpClient: MockHTTPClient(shouldFail: true), session: session, offlineStore: store)
		await model.prepareOfflineLibrary()

		await store.pauseNextEnqueue()
		let first = Task { await model.setRead(story, read: true) }
		defer { Task { await store.resumeEnqueue() } }
		await store.waitUntilEnqueueIsPaused()
		#expect(model.allArticles(for: .forYou).first?.isRead == true)
		// Read, then unread again before the store has answered for the first.
		// The second change shows at once; only its store write waits its turn.
		let second = Task { await model.setRead(story, read: false) }
		while model.allArticles(for: .forYou).first?.isRead != false {
			await Task.yield()
		}

		await store.resumeEnqueue(failing: true)
		await first.value
		await second.value
		// Undoing the refused "read" must not flip the newer "unread".
		#expect(model.allArticles(for: .forYou).first?.isRead == false)
		let pending = try await store.pendingMutations(accountID: session.storageIdentity, limit: 10)
		#expect(pending.map(\.mutation.value) == [false])
		await model.prepareOfflineLibrary()
		#expect(model.allArticles(for: .forYou).first?.isRead == false)
	}

	@Test(.timeLimit(.minutes(1)))
	func twoRefusedChangesInARowReturnToWhatTheStoreHolds() async throws {
		let session = try makeSession(token: "optimistic-two-refusals")
		let store = PausingOfflineLibraryStore()
		let story = makeArticle(id: "twice-refused-story", receivedAt: 1)
		let navigation = ReaderNavigationState(items: [.smart(.forYou, unreadCount: 1), .smart(.unread, unreadCount: 1), .smart(.starred)])
		try await store.seed(
			navigation: navigation, subscriptions: [],
			articlesByCollection: [ReaderSection.forYou.rawValue: [story]],
			restoration: ReaderRestorationState.initial, accountID: session.storageIdentity,
		)
		let model = try makeModel(httpClient: MockHTTPClient(shouldFail: true), session: session, offlineStore: store)
		await model.prepareOfflineLibrary()
		#expect(model.allArticles(for: .forYou).first?.isStarred == false)

		await store.pauseNextEnqueue()
		let first = Task { await model.setStarred(story, starred: true) }
		defer { Task { await store.resumeEnqueue() } }
		await store.waitUntilEnqueueIsPaused()
		let second = Task { await model.setStarred(story, starred: false) }
		while model.allArticles(for: .forYou).first?.isStarred != false {
			await Task.yield()
		}

		// The store refuses both: the star, then the removal of a star it never held.
		await store.failNextEnqueue()
		await store.resumeEnqueue(failing: true)
		await first.value
		await second.value
		#expect(model.allArticles(for: .forYou).first?.isStarred == false)
		#expect(try await store.pendingMutations(accountID: session.storageIdentity, limit: 10).isEmpty)

		// Nothing is left pending in memory: a fresh read of the library agrees.
		await model.cleanupOfflineBodies()
		#expect(model.allArticles(for: .forYou).first?.isStarred == false)
		await model.setStarred(story, starred: true)
		#expect(model.allArticles(for: .forYou).first?.isStarred == true)
	}

	@Test(.timeLimit(.minutes(1)))
	func aReadOrStarTheStoreRefusesIsPutBack() async throws {
		let session = try makeSession(token: "optimistic-rollback")
		let store = PausingOfflineLibraryStore()
		let story = makeArticle(id: "rollback-story", receivedAt: 1)
		let navigation = ReaderNavigationState(items: [.smart(.forYou, unreadCount: 1), .smart(.unread, unreadCount: 1), .smart(.starred)])
		try await store.seed(
			navigation: navigation, subscriptions: [],
			articlesByCollection: [ReaderSection.forYou.rawValue: [story]],
			restoration: ReaderRestorationState.initial, accountID: session.storageIdentity,
		)
		let model = try makeModel(httpClient: MockHTTPClient(shouldFail: true), session: session, offlineStore: store)
		await model.prepareOfflineLibrary()
		let unreadBefore = model.navigation.item(withID: ReaderSection.forYou.rawValue)?.unreadCount

		await store.failNextEnqueue()
		await model.setRead(story, read: true)
		#expect(model.allArticles(for: .forYou).first?.isRead == false)
		#expect(model.navigation.item(withID: ReaderSection.forYou.rawValue)?.unreadCount == unreadBefore)
		#expect(model.errorMessage != nil)

		await store.failNextEnqueue()
		await model.setStarred(story, starred: true)
		#expect(model.allArticles(for: .forYou).first?.isStarred == false)
		#expect(try await store.pendingMutations(accountID: session.storageIdentity, limit: 10).isEmpty)

		// The store works again: the same story can still be changed and it sticks.
		await model.setRead(story, read: true)
		#expect(model.allArticles(for: .forYou).first?.isRead == true)
		await model.prepareOfflineLibrary()
		#expect(model.allArticles(for: .forYou).first?.isRead == true)
	}

	@Test(.timeLimit(.minutes(1)))
	func mutationDuringCachedPreparationKeepsVisibleEditsAndAllowsFreshHydration() async throws {
		let session = try makeSession(token: "cached-mutation-race")
		let store = OfflineLibraryStore.inMemory()
		let story = makeArticle(id: "editable-story", receivedAt: 1)
		try await store.saveNavigation(ReaderNavigationState(items: [.smart(.forYou, unreadCount: 1), .smart(.unread, unreadCount: 1), .smart(.starred)]), accountID: session.storageIdentity)
		try await store.saveArticles([story], collectionID: ReaderSection.forYou.rawValue, accountID: session.storageIdentity)
		let gate = TestPreparationGate()
		let model = try makeModel(
			httpClient: MockHTTPClient(shouldFail: true), session: session, offlineStore: store,
			prepareCachedSnapshot: { articles, ordering in
				let prepared = await CachedLibrarySnapshotPreparation.prepare(articles, ordering: ordering)
				await gate.pauseFirst()
				return prepared
			},
		)
		let preparation = Task { await model.prepareOfflineLibrary() }
		await gate.waitUntilPaused()
		// A visible live page may arrive while disk hydration is being prepared.
		model.setArticles([story], for: .forYou)
		await model.setRead(story, read: true)
		await model.setStarred(story, starred: true)
		let edited = try #require(model.allArticles(for: .forYou).first)
		#expect(edited.isRead && edited.isStarred)
		// The edits invalidate the snapshot being prepared. The same preparation
		// reads the store again instead of waiting for a later one, so it also
		// sees what was stored in the meantime.
		let fresh = makeArticle(id: "fresh-hydration-story", receivedAt: 2)
		try await store.saveArticles([edited, fresh], collectionID: ReaderSection.forYou.rawValue, accountID: session.storageIdentity)
		await gate.release()
		await preparation.value
		#expect(model.allArticles(for: .forYou).contains { $0.id == fresh.id })
		let restored = try #require(model.allArticles(for: .forYou).first { $0.id == story.id })
		#expect(restored.isRead && restored.isStarred)
	}

	@Test func cachedForYouRestorationUsesTheSavedCanonicalServerOrder() async throws {
		let session = try makeSession(token: "cached-recommendations-token")
		let store = OfflineLibraryStore.inMemory()
		let first = makeArticle(id: "server-first")
		let second = makeArticle(id: "server-second")
		try await store.saveNavigation(
			ReaderNavigationState(items: [.smart(.forYou, unreadCount: 2)], expandedFolderIDs: []),
			accountID: session.storageIdentity,
		)
		try await store.saveArticles(
			[first, second],
			collectionID: ReaderSection.forYou.rawValue,
			accountID: session.storageIdentity,
		)
		try await store.saveRestoration(
			ReaderRestorationState(
				selectedNavigationID: ReaderSection.forYou.rawValue,
				selectedArticleIDs: [:],
				sortOrders: [:],
				articleFilters: [:],
				sidebarFilter: ReaderSidebarFilter.all.rawValue,
				expandedFolderIDs: [],
				compactColumn: .content,
				readerModes: [:],
				articleScrollOffsets: [:],
				canonicalArticleOrder: [ReaderSection.forYou.rawValue: [second.id, first.id]],
			),
			accountID: session.storageIdentity,
		)
		let model = try makeModel(
			httpClient: MockHTTPClient(shouldFail: true),
			session: session,
			offlineStore: store,
		)

		await model.prepareOfflineLibrary()

		#expect(model.sortOrder(for: .forYou) == .recommended)
		#expect(model.articles(for: .forYou).map(\.id) == [second.id, first.id])
	}

	@Test(arguments: [ReaderNavigationKind.smart, ReaderNavigationKind.folder, ReaderNavigationKind.feed])
	func articleFilterShowsAllUnreadAndReadForEveryCollection(kind: ReaderNavigationKind) throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let state = try makeNavigationState(unreadCount: 2)
		model.setNavigation(state)

		let collection: ReaderNavigationItem
		switch kind {
		case .smart:
			collection = try #require(model.smartNavigationItems.first(where: { $0.smartSection == .forYou }))
		case .folder:
			collection = try #require(model.folderNavigationItems.first)
		case .feed:
			let folder = try #require(model.folderNavigationItems.first)
			collection = try #require(model.feedNavigationItems(in: folder).first)
		}

		model.setSortOrder(.newest, for: collection)
		let newestUnread = makeArticle(id: "newest-unread", receivedAt: 1_786_272_200)
		let olderRead = makeArticle(id: "older-read", isRead: true, receivedAt: 1_786_272_100)
		model.setArticles([olderRead, newestUnread], for: collection)
		model.select(item: collection)

		#expect(model.articleFilter == .unread)
		#expect(model.articles(for: collection).map(\.id) == [newestUnread.id])
		#expect(model.allArticles(for: collection).map(\.id) == [newestUnread.id, olderRead.id])

		model.articleFilter = .unread
		#expect(model.articles(for: collection).map(\.id) == [newestUnread.id])
		#expect(model.allArticles(for: collection).map(\.id) == [newestUnread.id, olderRead.id])

		model.articleFilter = .read
		#expect(model.articles(for: collection).map(\.id) == [olderRead.id])

		model.articleFilter = .all
		#expect(model.articles(for: collection).map(\.id) == [newestUnread.id, olderRead.id])
	}

	@Test func articleFilterPreservesTheCachedSortOrder() throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let collection = ReaderNavigationItem.smart(.forYou)
		let highRead = makeArticle(id: "high-read", isRead: true, receivedAt: 1_786_272_100, score: 90)
		let lowUnread = makeArticle(id: "low-unread", receivedAt: 1_786_272_200, score: 10)
		let highUnread = makeArticle(id: "high-unread", receivedAt: 1_786_272_000, score: 80)
		model.setArticles([lowUnread, highRead, highUnread], for: collection)
		model.setSortOrder(.score, for: collection)

		#expect(model.articles(for: collection).map(\.id) == [highUnread.id, lowUnread.id])

		model.articleFilter = .unread
		#expect(model.articles(for: collection).map(\.id) == [highUnread.id, lowUnread.id])
		model.articleFilter = .read
		#expect(model.articles(for: collection).map(\.id) == [highRead.id])
		model.articleFilter = .all
		#expect(model.articles(for: collection).map(\.id) == [highRead.id, highUnread.id, lowUnread.id])
	}

	@Test(arguments: [ReaderArticleFilter.unread, ReaderArticleFilter.read])
	func articleFilterDistinguishesFilteredAndGenuinelyEmptyCollections(filter: ReaderArticleFilter) throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let filteredCollection = ReaderNavigationItem.smart(.today)
		let article = makeArticle(
			id: "opposite-state",
			isRead: filter == .unread,
			receivedDate: ReaderLocalDayBounds.localDay(containing: .now).start.addingTimeInterval(3_600),
		)
		model.setArticles([article], for: filteredCollection)
		model.setArticleFilter(filter, for: filteredCollection)

		#expect(model.articles(for: filteredCollection).isEmpty)
		#expect(model.isArticleFilterEmpty(for: filteredCollection))

		let genuinelyEmptyCollection = ReaderNavigationItem.smart(.starred)
		#expect(model.articles(for: genuinelyEmptyCollection).isEmpty)
		#expect(model.isArticleFilterEmpty(for: genuinelyEmptyCollection) == false)

		model.setArticleFilter(.all, for: filteredCollection)
		#expect(model.isArticleFilterEmpty(for: filteredCollection) == false)
	}

	@Test func articleFilterPreservesOpenDetailAndCacheWhenItsRowIsHidden() throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let collection = ReaderNavigationItem.smart(.forYou)
		let unread = makeArticle(id: "selected-unread", receivedAt: 1_786_272_100)
		let read = makeArticle(id: "read", isRead: true, receivedAt: 1_786_272_000)
		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.setSortOrder(.newest, for: collection)
		model.setArticles([unread, read], for: collection)
		model.select(item: collection)
		model.select(article: unread)

		model.articleFilter = .read

		#expect(model.selectedArticleID == unread.id)
		#expect(model.selectedArticle?.id == unread.id)
		#expect(model.preferredCompactColumn == .detail)
		#expect(model.allArticles(for: collection).map(\.id) == [unread.id, read.id])

		model.articleFilter = .all

		#expect(model.selectedArticleID == unread.id)
		#expect(model.selectedArticle?.id == unread.id)
		#expect(model.allArticles(for: collection).map(\.id) == [unread.id, read.id])
	}

	@Test func articleFilterDefaultsToUnreadExceptStarredWhichDefaultsToAll() throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let state = try makeNavigationState(unreadCount: 1)
		model.setNavigation(state)
		let folder = try #require(model.folderNavigationItems.first)
		let feed = try #require(model.feedNavigationItems(in: folder).first)
		let forYou = try #require(model.smartNavigationItems.first(where: { $0.smartSection == .forYou }))
		let starred = try #require(model.smartNavigationItems.first(where: { $0.smartSection == .starred }))

		#expect(model.articleFilter == .unread)
		#expect(model.articleFilter(for: forYou) == .unread)
		#expect(model.articleFilter(for: folder) == .unread)
		#expect(model.articleFilter(for: feed) == .unread)
		#expect(model.articleFilter(for: starred) == .all)
		#expect(model.articleFilter(for: .starred) == .all)

		model.select(section: .starred)
		#expect(model.articleFilter == .all)
	}

	@Test func openingAStarredStoryKeepsItVisibleAfterItIsMarkedRead() async throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let unreadStarred = makeArticle(id: "keep-me", isRead: false, receivedAt: 1_786_272_200)
		let alreadyReadStarred = makeArticle(id: "already-read", isRead: true, receivedAt: 1_786_272_100)
		model.setArticles([unreadStarred, alreadyReadStarred], for: .starred)
		model.select(section: .starred)
		model.select(article: unreadStarred)

		#expect(model.articleFilter == .all)
		#expect(model.articles(for: .starred).map(\.id) == [unreadStarred.id, alreadyReadStarred.id])

		await model.recordExplicitOpen(for: unreadStarred)

		#expect(model.allArticles(for: .starred).first(where: { $0.id == unreadStarred.id })?.isRead == true)
		#expect(model.articles(for: .starred).map(\.id) == [unreadStarred.id, alreadyReadStarred.id])
		#expect(model.selectedArticleID == unreadStarred.id)
	}

	@Test func articleFilterDefaultsToUnreadAndStaysPerCollection() throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let state = try makeNavigationState(unreadCount: 1)
		model.setNavigation(state)
		let folder = try #require(model.folderNavigationItems.first)
		let feed = try #require(model.feedNavigationItems(in: folder).first)
		let forYou = try #require(model.smartNavigationItems.first(where: { $0.smartSection == .forYou }))

		#expect(model.articleFilter == .unread)
		#expect(model.articleFilter(for: forYou) == .unread)
		#expect(model.articleFilter(for: folder) == .unread)
		#expect(model.articleFilter(for: feed) == .unread)

		model.select(item: feed)
		model.articleFilter = .all
		model.select(item: folder)
		model.articleFilter = .read
		model.select(item: forYou)

		#expect(model.articleFilter == .unread)
		#expect(model.articleFilter(for: feed) == .all)
		#expect(model.articleFilter(for: folder) == .read)
		#expect(model.articleFilter(for: forYou) == .unread)
	}

	@Test func articleFilterPersistsPerCollectionAcrossModelInstances() throws {
		let suiteName = "pigeon-article-filter-\(UUID().uuidString)"
		let defaults = try #require(UserDefaults(suiteName: suiteName))
		defer { defaults.removePersistentDomain(forName: suiteName) }
		let store = ReaderArticleFilterStore(defaults: defaults)
		let state = try makeNavigationState(unreadCount: 1)
		let firstModel = try makeModel(httpClient: MockHTTPClient(), articleFilterStore: store)
		firstModel.setNavigation(state)
		let folder = try #require(firstModel.folderNavigationItems.first)
		let feed = try #require(firstModel.feedNavigationItems(in: folder).first)
		let forYou = try #require(firstModel.smartNavigationItems.first(where: { $0.smartSection == .forYou }))
		let starred = try #require(firstModel.smartNavigationItems.first(where: { $0.smartSection == .starred }))

		firstModel.select(item: feed)
		firstModel.articleFilter = .all
		firstModel.articleFilter = .unread
		firstModel.select(item: folder)
		firstModel.articleFilter = .read

		let session = try #require(firstModel.session)
		let sessionKeyPrefix = ReaderArticleFilterStore.keyPrefix + session.articleFilterStorageIdentity + "."
		#expect(defaults.string(forKey: sessionKeyPrefix + feed.id) == "unread")
		#expect(defaults.string(forKey: sessionKeyPrefix + folder.id) == "read")
		#expect(defaults.string(forKey: sessionKeyPrefix + forYou.id) == nil)
		#expect(defaults.string(forKey: sessionKeyPrefix + starred.id) == nil)
		#expect(firstModel.articleFilter(for: starred) == .all)

		let restoredModel = try makeModel(httpClient: MockHTTPClient(), articleFilterStore: ReaderArticleFilterStore(defaults: defaults))
		restoredModel.setNavigation(state)
		let restoredFolder = try #require(restoredModel.folderNavigationItems.first)
		let restoredFeed = try #require(restoredModel.feedNavigationItems(in: restoredFolder).first)
		let restoredForYou = try #require(restoredModel.smartNavigationItems.first(where: { $0.smartSection == .forYou }))
		let restoredStarred = try #require(restoredModel.smartNavigationItems.first(where: { $0.smartSection == .starred }))

		restoredModel.select(item: restoredFeed)
		#expect(restoredModel.articleFilter == .unread)
		restoredModel.select(item: restoredFolder)
		#expect(restoredModel.articleFilter == .read)
		restoredModel.select(item: restoredForYou)
		#expect(restoredModel.articleFilter == .unread)
		restoredModel.select(item: restoredStarred)
		#expect(restoredModel.articleFilter == .all)
		#expect(restoredModel.articleFilter(for: restoredFeed) == .unread)
		#expect(restoredModel.articleFilter(for: restoredFolder) == .read)
		#expect(restoredModel.articleFilter(for: restoredForYou) == .unread)
		#expect(restoredModel.articleFilter(for: restoredStarred) == .all)
	}

	@Test func articleFilterRestoresAfterDisconnectAndReconnectToSameIdentity() async throws {
		let suiteName = "pigeon-article-filter-\(UUID().uuidString)"
		let defaults = try #require(UserDefaults(suiteName: suiteName))
		defer { defaults.removePersistentDomain(forName: suiteName) }
		let session = try makeSession(token: "same-session-token")
		let store = ReaderArticleFilterStore(defaults: defaults)
		let model = try makeModel(
			httpClient: MockHTTPClient(responseData: Data("Auth=pigeon/same-session-token".utf8)),
			articleFilterStore: store,
			session: session,
		)

		model.setArticleFilter(.all, for: .forYou)
		model.disconnect()
		#expect(model.articleFilter == .unread)

		model.password = "not-stored-password"
		await model.connect()

		#expect(model.session?.articleFilterStorageIdentity == session.articleFilterStorageIdentity)
		#expect(model.articleFilter == .all)
	}

	@Test func articleFilterCacheDoesNotBleedAcrossDisconnectAndSessionTransition() async throws {
		let suiteName = "pigeon-article-filter-\(UUID().uuidString)"
		let defaults = try #require(UserDefaults(suiteName: suiteName))
		defer { defaults.removePersistentDomain(forName: suiteName) }
		let firstSession = try makeSession(token: "first-session-token")
		let secondSession = try makeSession(token: "second-session-token")
		let store = ReaderArticleFilterStore(defaults: defaults)
		let model = try makeModel(
			httpClient: MockHTTPClient(responseData: Data("Auth=pigeon/second-session-token".utf8)),
			articleFilterStore: store,
			session: firstSession,
		)

		model.setArticleFilter(.all, for: .forYou)
		model.disconnect()
		#expect(model.articleFilter == .unread)

		model.password = "not-stored-password"
		await model.connect()

		#expect(model.session?.articleFilterStorageIdentity == secondSession.articleFilterStorageIdentity)
		#expect(model.articleFilter == .unread)
		model.articleFilter = .read
		#expect(store.filter(for: "forYou", session: firstSession) == .all)
		#expect(store.filter(for: "forYou", session: secondSession) == .read)
	}

	@Test func singleReadChangesMoveStoriesOutOfAndBackIntoTheActiveFilter() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled)
		let collection = ReaderNavigationItem.smart(.forYou, unreadCount: 1)
		let article = makeArticle(id: "selected")
		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.setArticles([article], for: collection)
		model.select(item: collection)
		model.select(article: article)
		model.articleFilter = .unread

		let readMutation = Task { await model.setRead(article, read: true) }
		let readRequest = await controlled.nextRequest()
		#expect(model.articles(for: collection).map(\.id) == [article.id])
		#expect(model.articles(for: collection).first?.isRead == true)
		#expect(model.selectedArticleID == article.id)
		#expect(model.selectedArticle?.isRead == true)
		#expect(model.allArticles(for: collection).first?.isRead == true)
		await controlled.resolve(readRequest)
		await readMutation.value

		let readArticle = try #require(model.allArticles(for: collection).first)
		let unreadMutation = Task { await model.setRead(readArticle, read: false) }
		let unreadRequest = await controlled.nextRequest()
		#expect(model.articles(for: collection).map(\.id) == [article.id])
		#expect(model.selectedArticleID == article.id)
		#expect(model.selectedArticle?.isRead == false)
		await controlled.resolve(unreadRequest)
		await unreadMutation.value
	}

	@Test func nextUnreadCrossesCollectionAndFeedBoundariesWithoutSelectingReadStories() throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let current = makeArticle(id: "current", isRead: true, receivedAt: 300, feedKey: "one")
		let read = makeArticle(id: "read", isRead: true, receivedAt: 200, feedKey: "one")
		let next = makeArticle(id: "next", receivedAt: 100, feedKey: "two")
		model.setArticles([current, read], for: .forYou)
		model.setArticles([next], for: .unread)
		model.select(section: .forYou)
		model.select(article: current)

		let selected = model.selectNextUnread(after: current)

		#expect(selected?.id == next.id)
		#expect(model.selectedArticleID == next.id)
		#expect(model.selectedArticle?.feedKey == "two")
	}

	@Test func configurableReadBehaviorSupportsManualAndScrollThresholdModes() async throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let article = makeArticle(id: "reading-behavior")
		model.setArticles([article], for: .forYou)
		model.readerTypography.markReadBehavior = .manually

		await model.recordExplicitOpen(for: article)
		#expect(model.allArticles(for: .forYou).first?.isRead == false)

		model.readerTypography.markReadBehavior = .onScroll
		let belowThreshold = model.recordScrollDepth(itemId: article.id, depth: 0.59)
		await belowThreshold?.value
		#expect(model.allArticles(for: .forYou).first?.isRead == false)
		let threshold = try #require(model.recordScrollDepth(itemId: article.id, depth: 0.6))
		await threshold.value
		#expect(model.allArticles(for: .forYou).first?.isRead == true)
	}

	@Test func scrollThresholdReadWorksAgainAfterMarkUnread() async throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let article = makeArticle(id: "scroll-unread")
		model.setArticles([article], for: .forYou)
		model.readerTypography.markReadBehavior = .onScroll

		let firstThreshold = try #require(model.recordScrollDepth(itemId: article.id, depth: 0.6))
		await firstThreshold.value
		#expect(model.allArticles(for: .forYou).first?.isRead == true)

		let readArticle = try #require(model.allArticles(for: .forYou).first)
		await model.setRead(readArticle, read: false)
		#expect(model.allArticles(for: .forYou).first?.isRead == false)

		let secondThreshold = try #require(model.recordScrollDepth(itemId: article.id, depth: 0.61))
		await secondThreshold.value
		#expect(model.allArticles(for: .forYou).first?.isRead == true)
	}

	@Test func scrollingAnAlreadyReadStoryDoesNotBlockLaterScrollRead() async throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let article = makeArticle(id: "already-read", isRead: true)
		model.setArticles([article], for: .forYou)
		model.readerTypography.markReadBehavior = .onScroll

		let alreadyRead = model.recordScrollDepth(itemId: article.id, depth: 0.8)
		await alreadyRead?.value
		#expect(model.allArticles(for: .forYou).first?.isRead == true)

		let readArticle = try #require(model.allArticles(for: .forYou).first)
		await model.setRead(readArticle, read: false)
		#expect(model.allArticles(for: .forYou).first?.isRead == false)

		let threshold = try #require(model.recordScrollDepth(itemId: article.id, depth: 0.8))
		await threshold.value
		#expect(model.allArticles(for: .forYou).first?.isRead == true)
	}

	@Test func afterSixtyPercentReadTreatsAFullyVisibleStoryAsRead() async throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let article = makeArticle(id: "fits-on-screen")
		model.setArticles([article], for: .forYou)
		model.readerTypography.markReadBehavior = .onScroll

		model.recordScrollDepth(itemId: article.id, depth: ArticleReadingProgress.depth(
			offset: 0,
			maximumOffset: 0,
			contentHeight: 360,
			isBodyLaidOut: false,
		))
		await Task.yield()
		#expect(model.allArticles(for: .forYou).first?.isRead == false)

		let readTask = model.recordScrollDepth(itemId: article.id, depth: ArticleReadingProgress.depth(
			offset: 0,
			maximumOffset: 0,
			contentHeight: 360,
			isBodyLaidOut: true,
		))
		await readTask?.value
		#expect(model.allArticles(for: .forYou).first?.isRead == true)
	}

	@Test func bulkReadUndoQueuesAReverseMutationAndRestoresEveryStory() async throws {
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: MockHTTPClient(statusCode: 500), offlineStore: store)
		let collection = ReaderNavigationItem.smart(.forYou, unreadCount: 2)
		let first = makeArticle(id: "first")
		let second = makeArticle(id: "second")
		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.setArticles([first, second], for: collection)

		await model.markAllStoriesAsRead(in: collection)
		#expect(model.canUndoBulkRead)
		#expect(model.allArticles(for: collection).allSatisfy { $0.isRead })

		await model.undoLastBulkRead()
		#expect(model.canUndoBulkRead == false)
		#expect(model.allArticles(for: collection).allSatisfy { $0.isRead == false })
		let pending = try await store.pendingMutations(
			accountID: try #require(model.session).storageIdentity,
			limit: 100,
		)
		#expect(pending.count == 2)
		#expect(pending.last?.mutation.value == false)
	}

	@Test func bulkReadUndoStaysOnTheCollectionThatMarkedStoriesRead() async throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let forYou = ReaderNavigationItem.smart(.forYou, unreadCount: 2)
		let starred = ReaderNavigationItem.smart(.starred, unreadCount: 1)
		let first = makeArticle(id: "first")
		let second = makeArticle(id: "second")
		var starredStory = makeArticle(id: "starred")
		starredStory.isStarred = true
		model.setNavigation(ReaderNavigationState(items: [forYou, starred]))
		model.setArticles([first, second], for: forYou)
		model.setArticles([starredStory], for: starred)

		await model.markAllStoriesAsRead(in: forYou)

		#expect(model.canUndoBulkRead)
		#expect(model.canUndoBulkRead(in: forYou))
		#expect(model.canUndoBulkRead(in: starred) == false)
		#expect(model.bulkReadUndoTitle == "Mark All as Read")
		#expect(model.allArticles(for: forYou).allSatisfy { $0.isRead })
		#expect(model.allArticles(for: starred).first?.isRead == false)

		await model.undoLastBulkRead()
		#expect(model.canUndoBulkRead == false)
		#expect(model.canUndoBulkRead(in: forYou) == false)
		#expect(model.allArticles(for: forYou).allSatisfy { $0.isRead == false })
	}

	@Test func laterBulkReadMovesUndoToTheNewCollection() async throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let forYou = ReaderNavigationItem.smart(.forYou, unreadCount: 1)
		let unread = ReaderNavigationItem.smart(.unread, unreadCount: 1)
		let forYouStory = makeArticle(id: "for-you")
		let unreadStory = makeArticle(id: "unread")
		model.setNavigation(ReaderNavigationState(items: [forYou, unread]))
		model.setArticles([forYouStory], for: forYou)
		model.setArticles([unreadStory], for: unread)

		await model.markAllStoriesAsRead(in: forYou)
		#expect(model.canUndoBulkRead(in: forYou))
		#expect(model.canUndoBulkRead(in: unread) == false)

		await model.markAllStoriesAsRead(in: unread)
		#expect(model.canUndoBulkRead(in: forYou) == false)
		#expect(model.canUndoBulkRead(in: unread))
		#expect(model.bulkReadUndoTitle == "Mark All as Read")
		#expect(model.allArticles(for: forYou).first?.isRead == true)
		#expect(model.allArticles(for: unread).isEmpty)

		await model.undoLastBulkRead()
		#expect(model.canUndoBulkRead == false)
		#expect(model.allArticles(for: forYou).first?.isRead == true)
		#expect(model.allArticles(for: unread).first?.isRead == false)
	}

	@Test func filteredBulkReadMovesAboveAndBelowStoriesOutOfTheUnreadProjection() async throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let collection = ReaderNavigationItem.smart(.forYou, unreadCount: 3)
		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.select(item: collection)
		model.setSortOrder(.newest, for: collection)
		let above = makeArticle(id: "above", receivedAt: 1_786_272_300)
		let boundary = makeArticle(id: "boundary", receivedAt: 1_786_272_200)
		let below = makeArticle(id: "below", receivedAt: 1_786_272_100)
		model.setArticles([below, boundary, above], for: collection)
		model.select(article: boundary)
		model.articleFilter = .unread

		await model.markStoriesAboveAsRead(boundary, in: collection)
		#expect(model.allArticles(for: collection).first(where: { $0.id == above.id })?.isRead == true)
		#expect(model.articles(for: collection).map(\.id) == [boundary.id, below.id])
		#expect(model.selectedArticleID == boundary.id)

		await model.markStoriesBelowAsRead(boundary, in: collection)
		#expect(model.allArticles(for: collection).first(where: { $0.id == below.id })?.isRead == true)
		#expect(model.articles(for: collection).map(\.id) == [boundary.id])
		#expect(model.selectedArticle?.id == boundary.id)
	}

	@Test func markAboveInReadFilterDoesNotMarkHiddenUnreadStories() async throws {
		let mock = MockHTTPClient()
		let model = try makeModel(httpClient: mock)
		let collection = ReaderNavigationItem.smart(.forYou, unreadCount: 2)
		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.select(item: collection)
		model.setSortOrder(.newest, for: collection)

		let hiddenUnreadAbove = makeArticle(id: "hidden-unread-above", receivedAt: 400)
		let visibleReadAbove = makeArticle(id: "visible-read-above", isRead: true, receivedAt: 300)
		let boundary = makeArticle(id: "boundary", isRead: true, receivedAt: 200)
		let hiddenUnreadBelow = makeArticle(id: "hidden-unread-below", receivedAt: 100)
		model.setArticles([hiddenUnreadAbove, visibleReadAbove, boundary, hiddenUnreadBelow], for: collection)
		model.articleFilter = .read
		model.select(article: boundary)

		#expect(model.articles(for: collection).map(\.id) == [visibleReadAbove.id, boundary.id])

		await model.markStoriesAboveAsRead(boundary, in: collection)

		#expect(model.allArticles(for: collection).first(where: { $0.id == hiddenUnreadAbove.id })?.isRead == false)
		#expect(model.allArticles(for: collection).first(where: { $0.id == visibleReadAbove.id })?.isRead == true)
		#expect(model.allArticles(for: collection).first(where: { $0.id == boundary.id })?.isRead == true)
		#expect(model.allArticles(for: collection).first(where: { $0.id == hiddenUnreadBelow.id })?.isRead == false)
		#expect(editTagReaderIDs(from: await mock.requests()).isEmpty)
		#expect(model.selectedArticleID == boundary.id)
	}

	@Test func markBelowInReadFilterDoesNotMarkHiddenUnreadStories() async throws {
		let mock = MockHTTPClient()
		let model = try makeModel(httpClient: mock)
		let collection = ReaderNavigationItem.smart(.forYou, unreadCount: 2)
		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.select(item: collection)
		model.setSortOrder(.newest, for: collection)

		let hiddenUnreadAbove = makeArticle(id: "hidden-unread-above", receivedAt: 400)
		let boundary = makeArticle(id: "boundary", isRead: true, receivedAt: 300)
		let visibleReadBelow = makeArticle(id: "visible-read-below", isRead: true, receivedAt: 200)
		let hiddenUnreadBelow = makeArticle(id: "hidden-unread-below", receivedAt: 100)
		model.setArticles([hiddenUnreadAbove, boundary, visibleReadBelow, hiddenUnreadBelow], for: collection)
		model.articleFilter = .read
		model.select(article: boundary)

		#expect(model.articles(for: collection).map(\.id) == [boundary.id, visibleReadBelow.id])

		await model.markStoriesBelowAsRead(boundary, in: collection)

		#expect(model.allArticles(for: collection).first(where: { $0.id == hiddenUnreadAbove.id })?.isRead == false)
		#expect(model.allArticles(for: collection).first(where: { $0.id == boundary.id })?.isRead == true)
		#expect(model.allArticles(for: collection).first(where: { $0.id == visibleReadBelow.id })?.isRead == true)
		#expect(model.allArticles(for: collection).first(where: { $0.id == hiddenUnreadBelow.id })?.isRead == false)
		#expect(editTagReaderIDs(from: await mock.requests()).isEmpty)
		#expect(model.selectedArticleID == boundary.id)
	}

	@Test func markAboveDuringSearchDoesNotMarkStoriesOutsideSearchResults() async throws {
		let mock = MockHTTPClient()
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: mock, offlineStore: store)
		let collection = ReaderNavigationItem.smart(.forYou, unreadCount: 3)
		let matchingAbove = makeArticle(id: "match-above", receivedAt: 400)
		let hiddenAbove = makeArticle(id: "other-above", receivedAt: 350)
		let boundary = makeArticle(id: "match-boundary", receivedAt: 300)
		let accountID = try #require(model.session?.storageIdentity)

		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.select(item: collection)
		model.setSortOrder(.newest, for: collection)
		model.articleFilter = .all
		model.setArticles([matchingAbove, hiddenAbove, boundary], for: collection)
		try await store.saveArticles(
			[matchingAbove, hiddenAbove, boundary],
			collectionID: collection.id,
			accountID: accountID,
		)

		await model.searchArticles(query: "match", scope: .collection, in: collection)
		#expect(model.displayedSearchResults.map(\.id) == [matchingAbove.id, boundary.id])

		await model.markStoriesAboveAsRead(boundary, in: collection)

		#expect(model.allArticles(for: collection).first(where: { $0.id == matchingAbove.id })?.isRead == true)
		#expect(model.allArticles(for: collection).first(where: { $0.id == hiddenAbove.id })?.isRead == false)
		#expect(model.allArticles(for: collection).first(where: { $0.id == boundary.id })?.isRead == false)
		#expect(editTagReaderIDs(from: await mock.requests()) == [matchingAbove.readerId])
	}

	@Test func markAllQueuesBoundedBatchAndUpdatesEveryLoadedUnreadStory() async throws {
		let mock = MockHTTPClient()
		let model = try makeModel(httpClient: mock)
		let collection = ReaderNavigationItem.smart(.forYou, unreadCount: 3)
		let unreadOne = makeArticle(id: "unread-one")
		let unreadTwo = makeArticle(id: "unread-two")
		let alreadyRead = makeArticle(id: "already-read", isRead: true)
		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.setArticles([unreadOne, alreadyRead, unreadTwo], for: collection)

		await model.markAllStoriesAsRead(in: collection)

		#expect(model.allArticles(for: collection).allSatisfy { $0.isRead })
		let request = try #require(await mock.lastRequest())
		let envelope = try JSONDecoder().decode(OfflineMutationEnvelope.self, from: try #require(request.body))
		#expect(envelope.mutations.count == 1)
		#expect(envelope.mutations.first?.scope == .all)
		#expect(Set(envelope.mutations.first?.itemIds ?? []) == Set([unreadOne.readerId, unreadTwo.readerId]))
	}

		@Test func markAllDuringFilteredSearchIgnoresHiddenUnreadHits() async throws {
		let mock = MockHTTPClient()
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: mock, offlineStore: store)
		let collection = ReaderNavigationItem.smart(.today, unreadCount: 1)
		let accountID = try #require(model.session?.storageIdentity)
		let day = ReaderLocalDayBounds.localDay(containing: .now).start
		let hiddenUnread = makeArticle(id: "hidden-unread", receivedDate: day.addingTimeInterval(1), title: "Newsletter unread")
		let visibleRead = makeArticle(id: "visible-read", isRead: true, receivedDate: day.addingTimeInterval(2), title: "Newsletter read")

		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.select(item: collection)
		model.setArticles([hiddenUnread, visibleRead], for: collection)
		try await store.saveArticles([hiddenUnread, visibleRead], collectionID: collection.id, accountID: accountID)
		model.articleFilter = .read
		await model.searchArticles(query: "Newsletter", scope: .collection, in: collection)

		#expect(model.displayedSearchResults.map(\.id) == [visibleRead.id])
		#expect(model.canMarkAllStoriesAsRead(in: collection) == false)
		await model.markAllStoriesAsRead(in: collection)

		#expect(model.allArticles(for: collection).first(where: { $0.id == hiddenUnread.id })?.isRead == false)
		#expect(editTagReaderIDs(from: await mock.requests()).isEmpty)
	}

		@Test func markAllDuringCollectionSearchMarksVisibleHitsNotHiddenNeighbors() async throws {
		let mock = MockHTTPClient()
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: mock, offlineStore: store)
		let collection = ReaderNavigationItem.smart(.today, unreadCount: 3)
		let accountID = try #require(model.session?.storageIdentity)
		let day = ReaderLocalDayBounds.localDay(containing: .now).start
		let visibleOne = makeArticle(id: "visible-one", receivedDate: day.addingTimeInterval(400), title: "Newsletter morning")
		let hiddenNeighbor = makeArticle(id: "hidden-neighbor", receivedDate: day.addingTimeInterval(300), title: "Weather brief")
		let visibleTwo = makeArticle(id: "visible-two", receivedDate: day.addingTimeInterval(200), title: "Newsletter evening")
		let alreadyReadHit = makeArticle(id: "already-read-hit", isRead: true, receivedDate: day.addingTimeInterval(100), title: "Newsletter recap")

		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.select(item: collection)
		model.setSortOrder(.newest, for: collection)
		model.setArticles([visibleOne, hiddenNeighbor, visibleTwo, alreadyReadHit], for: collection)
		try await store.saveArticles(
			[visibleOne, hiddenNeighbor, visibleTwo, alreadyReadHit],
			collectionID: collection.id,
			accountID: accountID,
		)
		model.articleFilter = .all

		await model.searchArticles(query: "Newsletter", scope: .collection, in: collection)
		#expect(model.searchResults.map(\.id) == [visibleOne.id, visibleTwo.id, alreadyReadHit.id])
		#expect(model.canMarkAllStoriesAsRead(in: collection))

		await model.markAllStoriesAsRead(in: collection)

		#expect(model.allArticles(for: collection).first(where: { $0.id == visibleOne.id })?.isRead == true)
		#expect(model.allArticles(for: collection).first(where: { $0.id == hiddenNeighbor.id })?.isRead == false)
		#expect(model.allArticles(for: collection).first(where: { $0.id == visibleTwo.id })?.isRead == true)
		#expect(model.allArticles(for: collection).first(where: { $0.id == alreadyReadHit.id })?.isRead == true)
		#expect(Set(editTagReaderIDs(from: await mock.requests())) == Set([visibleOne.readerId, visibleTwo.readerId]))
	}

		@Test func canMarkAllDuringSearchIgnoresHiddenUnreadNeighbors() async throws {
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: MockHTTPClient(), offlineStore: store)
		let collection = ReaderNavigationItem.smart(.today, unreadCount: 2)
		let accountID = try #require(model.session?.storageIdentity)
		let day = ReaderLocalDayBounds.localDay(containing: .now).start
		let readHit = makeArticle(id: "read-hit", isRead: true, receivedDate: day.addingTimeInterval(200), title: "Newsletter morning")
		let hiddenUnread = makeArticle(id: "hidden-unread", receivedDate: day.addingTimeInterval(100), title: "Weather brief")

		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.select(item: collection)
		model.setArticles([readHit, hiddenUnread], for: collection)
		try await store.saveArticles([readHit, hiddenUnread], collectionID: collection.id, accountID: accountID)

		#expect(model.canMarkAllStoriesAsRead(in: collection))
		await model.searchArticles(query: "Newsletter", scope: .collection, in: collection)
		#expect(model.searchResults.map(\.id) == [readHit.id])
		#expect(model.canMarkAllStoriesAsRead(in: collection) == false)
		}

		@Test func markAllDuringLibrarySearchMarksHitsMissingFromTheOpenList() async throws {
		let mock = MockHTTPClient()
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: mock, offlineStore: store)
		let today = ReaderNavigationItem.smart(.today, unreadCount: 2)
		let unread = ReaderNavigationItem.smart(.unread, unreadCount: 1)
		let accountID = try #require(model.session?.storageIdentity)
		let day = ReaderLocalDayBounds.localDay(containing: .now).start
		let todayUnrelated = makeArticle(id: "today-unrelated", receivedDate: day.addingTimeInterval(400), title: "Weather brief")
		let libraryHit = makeArticle(id: "library-hit", receivedDate: day.addingTimeInterval(300), title: "Newsletter extra")
		let todayHit = makeArticle(id: "today-hit", receivedDate: day.addingTimeInterval(200), title: "Newsletter noon")

		model.setNavigation(ReaderNavigationState(items: [today, unread]))
		model.select(item: today)
		model.setSortOrder(.newest, for: today)
		model.setArticles([todayUnrelated, todayHit], for: today)
		model.setArticles([libraryHit], for: unread)
		try await store.saveArticles([todayUnrelated, todayHit], collectionID: today.id, accountID: accountID)
		try await store.saveArticles([libraryHit], collectionID: unread.id, accountID: accountID)
		model.articleFilter = .all

		await model.searchArticles(query: "Newsletter", scope: .library, in: today)
		#expect(model.searchResults.map(\.id) == [libraryHit.id, todayHit.id])
		#expect(model.canMarkAllStoriesAsRead(in: today))

		await model.markAllStoriesAsRead(in: today)

		#expect(model.allArticles(for: unread).contains(where: { $0.id == libraryHit.id }) == false)
		#expect(model.allArticles(for: today).first(where: { $0.id == todayHit.id })?.isRead == true)
		#expect(model.allArticles(for: today).first(where: { $0.id == todayUnrelated.id })?.isRead == false)
		#expect(Set(editTagReaderIDs(from: await mock.requests())) == Set([libraryHit.readerId, todayHit.readerId]))
		}

		@Test func markAllAfterClearingSearchUsesTheCollectionCacheAgain() async throws {
		let mock = MockHTTPClient()
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: mock, offlineStore: store)
		let collection = ReaderNavigationItem.smart(.today, unreadCount: 2)
		let accountID = try #require(model.session?.storageIdentity)
		let day = ReaderLocalDayBounds.localDay(containing: .now).start
		let visibleHit = makeArticle(id: "visible-hit", receivedDate: day.addingTimeInterval(200), title: "Newsletter morning")
		let hiddenNeighbor = makeArticle(id: "hidden-neighbor", receivedDate: day.addingTimeInterval(100), title: "Weather brief")

		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.select(item: collection)
		model.setArticles([visibleHit, hiddenNeighbor], for: collection)
		try await store.saveArticles([visibleHit, hiddenNeighbor], collectionID: collection.id, accountID: accountID)

		await model.searchArticles(query: "Newsletter", scope: .collection, in: collection)
		#expect(model.searchResults.map(\.id) == [visibleHit.id])
		model.clearArticleSearch()
		#expect(model.canMarkAllStoriesAsRead(in: collection))

		await model.markAllStoriesAsRead(in: collection)

		#expect(model.allArticles(for: collection).allSatisfy { $0.isRead })
		#expect(Set(editTagReaderIDs(from: await mock.requests())) == Set([visibleHit.readerId, hiddenNeighbor.readerId]))
		}

	@Test func todayHidesYesterdayStoriesAfterLocalMidnight() async throws {
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: MockHTTPClient(), offlineStore: store)
		let todayItem = ReaderNavigationItem.smart(.today, unreadCount: 2)
		let unreadItem = ReaderNavigationItem.smart(.unread, unreadCount: 2)
		model.setNavigation(ReaderNavigationState(items: [todayItem, unreadItem]))

		let bounds = ReaderLocalDayBounds.localDay(containing: .now)
		let yesterday = makeArticle(id: "yesterday", receivedDate: bounds.start.addingTimeInterval(-60))
		let today = makeArticle(id: "today", receivedDate: bounds.start.addingTimeInterval(3_600))
		model.setArticles([yesterday, today], for: .today)
		model.setArticles([yesterday, today], for: .unread)

		#expect(model.articles(for: .today).map(\.id) == [today.id])
		#expect(model.allArticles(for: .today).map(\.id) == [today.id])
		#expect(model.allArticles(for: .unread).map(\.id) == [today.id, yesterday.id])

		let accountID = try #require(model.session).storageIdentity
		try await store.saveArticles([yesterday, today], collectionID: ReaderSection.today.rawValue, accountID: accountID)
		try await store.saveArticles([yesterday, today], collectionID: ReaderSection.unread.rawValue, accountID: accountID)

		await model.handleLocalDayChange()

		#expect(model.allArticles(for: .today).map(\.id) == [today.id])
		#expect(model.smartNavigationItems.first(where: { $0.smartSection == .today })?.unreadCount == 1)
		#expect(model.allArticles(for: .unread).map(\.id) == [today.id, yesterday.id])

		let snapshot = try await store.loadSnapshot(accountID: accountID)
		#expect(snapshot.articlesByCollection[ReaderSection.today.rawValue]?.map(\.id) == [today.id])
		#expect(snapshot.articlesByCollection[ReaderSection.unread.rawValue]?.map(\.id).contains(yesterday.id) == true)
	}

	@Test func lastSevenDaysDropsStoriesOlderThanTheWindowAfterMidnight() async throws {
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: MockHTTPClient(), offlineStore: store)
		let weekItem = ReaderNavigationItem.smart(.lastSevenDays, unreadCount: 3)
		let unreadItem = ReaderNavigationItem.smart(.unread, unreadCount: 3)
		model.setNavigation(ReaderNavigationState(items: [weekItem, unreadItem]))

		let today = ReaderLocalDayBounds.localDay(containing: .now)
		let week = try #require(ReaderSection.lastSevenDays.dayWindow(at: .now))
		let tooOld = makeArticle(id: "a-week-ago", receivedDate: week.start.addingTimeInterval(-60))
		let firstDay = makeArticle(id: "six-days-ago", receivedDate: week.start.addingTimeInterval(60))
		let yesterday = makeArticle(id: "yesterday", receivedDate: today.start.addingTimeInterval(-60))
		model.setArticles([tooOld, firstDay, yesterday], for: .lastSevenDays)
		model.setArticles([tooOld, firstDay, yesterday], for: .unread)

		// Yesterday is outside Today but inside the week; the week's first day counts.
		#expect(model.allArticles(for: .lastSevenDays).map(\.id) == [yesterday.id, firstDay.id])
		#expect(model.articles(for: .lastSevenDays).map(\.id) == [yesterday.id, firstDay.id])

		let accountID = try #require(model.session).storageIdentity
		try await store.saveArticles([tooOld, firstDay, yesterday], collectionID: weekItem.id, accountID: accountID)
		try await store.saveArticles([tooOld, firstDay, yesterday], collectionID: unreadItem.id, accountID: accountID)

		#expect(await model.handleLocalDayChange())

		#expect(model.allArticles(for: .lastSevenDays).map(\.id) == [yesterday.id, firstDay.id])
		// The dropped unread story leaves the count; the rest of the week stays.
		#expect(model.smartNavigationItems.first(where: { $0.smartSection == .lastSevenDays })?.unreadCount == 2)
		#expect(model.allArticles(for: .unread).map(\.id) == [yesterday.id, firstDay.id, tooOld.id])

		let snapshot = try await store.loadSnapshot(accountID: accountID)
		#expect(snapshot.articlesByCollection[weekItem.id]?.map(\.id) == [yesterday.id, firstDay.id])
		#expect(snapshot.articlesByCollection[unreadItem.id]?.map(\.id).contains(tooOld.id) == true)
	}

	@Test func todayKeepsSameDayStoriesWhenTheLocalDayHasNotChanged() async throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let todayItem = ReaderNavigationItem.smart(.today, unreadCount: 2)
		model.setNavigation(ReaderNavigationState(items: [todayItem]))
		let bounds = ReaderLocalDayBounds.localDay(containing: .now)
		let morning = makeArticle(id: "morning", receivedDate: bounds.start.addingTimeInterval(60))
		let evening = makeArticle(id: "evening", receivedDate: bounds.end.addingTimeInterval(-60))
		model.setArticles([morning, evening], for: .today)

		#expect(await model.handleLocalDayChange() == false)
		#expect(model.allArticles(for: .today).map(\.id) == [evening.id, morning.id])
		#expect(model.smartNavigationItems.first(where: { $0.smartSection == .today })?.unreadCount == 2)
	}

	@Test func todayPruneKeepsAnOpenYesterdayReaderWithoutPersistingItInToday() async throws {
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: MockHTTPClient(), offlineStore: store)
		let todayItem = ReaderNavigationItem.smart(.today, unreadCount: 2)
		let unreadItem = ReaderNavigationItem.smart(.unread, unreadCount: 2)
		model.setNavigation(ReaderNavigationState(items: [todayItem, unreadItem]))
		model.select(item: todayItem)

		let bounds = ReaderLocalDayBounds.localDay(containing: .now)
		let yesterday = makeArticle(id: "open-yesterday", receivedDate: bounds.start.addingTimeInterval(-60))
		let today = makeArticle(id: "today", receivedDate: bounds.start.addingTimeInterval(60))
		model.setArticles([yesterday, today], for: .today)
		model.setArticles([yesterday, today], for: .unread)
		model.select(article: yesterday)

		let accountID = try #require(model.session).storageIdentity
		try await store.saveArticles([yesterday, today], collectionID: todayItem.id, accountID: accountID)
		try await store.saveArticles([yesterday, today], collectionID: unreadItem.id, accountID: accountID)

		#expect(await model.handleLocalDayChange())

		#expect(model.allArticles(for: .today).map(\.id) == [today.id])
		#expect(model.selectedArticle?.id == yesterday.id)
		#expect(model.preferredCompactColumn == .detail)
		let snapshot = try await store.loadSnapshot(accountID: accountID)
		#expect(snapshot.articlesByCollection[todayItem.id]?.map(\.id) == [today.id])
	}

	@Test func markAllOnTodayAfterMidnightLeavesYesterdayUnreadInOtherLists() async throws {
		let mock = MockHTTPClient()
		let model = try makeModel(httpClient: mock)
		let todayItem = ReaderNavigationItem.smart(.today, unreadCount: 2)
		let unreadItem = ReaderNavigationItem.smart(.unread, unreadCount: 2)
		model.setNavigation(ReaderNavigationState(items: [todayItem, unreadItem]))
		model.select(item: todayItem)

		let bounds = ReaderLocalDayBounds.localDay(containing: .now)
		let yesterday = makeArticle(id: "yesterday", receivedDate: bounds.start.addingTimeInterval(-120))
		let today = makeArticle(id: "today", receivedDate: bounds.start.addingTimeInterval(1_200))
		model.setArticles([yesterday, today], for: .today)
		model.setArticles([yesterday, today], for: .unread)

		await model.markAllStoriesAsRead(in: todayItem)

		#expect(model.allArticles(for: .today).first(where: { $0.id == today.id })?.isRead == true)
		#expect(model.allArticles(for: .unread).first(where: { $0.id == yesterday.id })?.isRead == false)
		#expect(editTagReaderIDs(from: await mock.requests()) == [today.readerId])
	}

	@Test func loadingTodayDropsYesterdayRowsFromAStaleCache() async throws {
		let model = try makeModel(httpClient: MockHTTPClient(shouldFail: true))
		await model.prepareOfflineLibrary()
		let todayItem = ReaderNavigationItem.smart(.today, unreadCount: 2)
		model.setNavigation(ReaderNavigationState(items: [todayItem]))
		let bounds = ReaderLocalDayBounds.localDay(containing: .now)
		let yesterday = makeArticle(id: "yesterday", receivedDate: bounds.start.addingTimeInterval(-30))
		let today = makeArticle(id: "today", receivedDate: bounds.start.addingTimeInterval(90))
		model.setArticles([yesterday, today], for: .today)

		await model.load(section: .today)

		#expect(model.allArticles(for: .today).map(\.id) == [today.id])
		#expect(model.smartNavigationItems.first(where: { $0.smartSection == .today })?.unreadCount == 1)
	}

	@Test func restoringACachedLibraryDropsYesterdayFromToday() async throws {
		let session = try makeSession(token: "today-midnight-snapshot")
		let store = OfflineLibraryStore.inMemory()
		let bounds = ReaderLocalDayBounds.localDay(containing: .now)
		let yesterday = makeArticle(id: "yesterday", receivedDate: bounds.start.addingTimeInterval(-90))
		let today = makeArticle(id: "today", receivedDate: bounds.start.addingTimeInterval(180))
		let todayItem = ReaderNavigationItem.smart(.today, unreadCount: 1)
		let accountID = session.storageIdentity
		try await store.beginFullRebuild(accountID: accountID, at: Date(timeIntervalSince1970: 1_000))
		try await store.apply(
			IncrementalSyncPage(cursor: "warm-cursor", hasMore: false, changes: []),
			accountID: accountID,
		)
		try await store.saveNavigation(ReaderNavigationState(items: [todayItem]), accountID: accountID)
		try await store.finishSynchronization(accountID: accountID, at: Date(timeIntervalSince1970: 1_001))
		try await store.saveArticles([yesterday, today], collectionID: todayItem.id, accountID: accountID)

		let model = try makeModel(
			httpClient: MockHTTPClient(shouldFail: true),
			session: session,
			offlineStore: store,
		)
		await model.prepareOfflineLibrary()

		#expect(model.allArticles(for: .today).map(\.id) == [today.id])
		#expect(model.smartNavigationItems.first(where: { $0.smartSection == .today })?.unreadCount == 1)
		let snapshot = try await store.loadSnapshot(accountID: accountID)
		#expect(snapshot.articlesByCollection[ReaderSection.today.rawValue]?.map(\.id) == [today.id])
	}

	@Test func restoringAnEmptyTodayCacheDropsAnUntrustedContinuation() async throws {
		let session = try makeSession(token: "today-empty-continuation")
		let store = OfflineLibraryStore.inMemory()
		let todayItem = ReaderNavigationItem.smart(.today, unreadCount: 0)
		let accountID = session.storageIdentity
		try await store.saveNavigation(ReaderNavigationState(items: [todayItem]), accountID: accountID)
		try await store.saveCollectionContinuation(
			"old-day-next",
			collectionID: todayItem.id,
			accountID: accountID,
		)

		let model = try makeModel(
			httpClient: MockHTTPClient(shouldFail: true),
			session: session,
			offlineStore: store,
		)
		await model.prepareOfflineLibrary()

		#expect(model.allArticles(for: todayItem).isEmpty)
		#expect(model.canLoadMore(collection: todayItem) == false)
		let snapshot = try await store.loadSnapshot(accountID: accountID)
		#expect(snapshot.continuationsByCollection[todayItem.id] == nil)
	}

	@Test func incrementalSnapshotCannotResurrectAnOldTodayContinuationAfterInitialPrune() async throws {
		let session = try makeSession(token: "today-two-stage-continuation")
		let store = OfflineLibraryStore.inMemory()
		let bounds = ReaderLocalDayBounds.localDay(containing: .now)
		let yesterday = makeArticle(id: "two-stage-yesterday", receivedDate: bounds.start.addingTimeInterval(-60))
		let today = makeArticle(id: "two-stage-today", receivedDate: bounds.start.addingTimeInterval(60))
		let todayItem = ReaderNavigationItem.smart(.today, unreadCount: 2)
		let accountID = session.storageIdentity
		try await store.saveNavigation(ReaderNavigationState(items: [todayItem]), accountID: accountID)
		try await store.saveArticles([yesterday, today], collectionID: todayItem.id, accountID: accountID)
		try await store.saveCollectionContinuation("old-day-next", collectionID: todayItem.id, accountID: accountID)
		try await store.apply(
			IncrementalSyncPage(cursor: "warm-cursor", hasMore: false, changes: []),
			accountID: accountID,
		)
		try await store.finishSynchronization(accountID: accountID, at: .now)
		let syncPage = Data(
			"""
			{
			  "cursor": "after-status",
			  "hasMore": false,
			  "changes": [{
			    "sequence": 1,
			    "entityType": "status",
			    "entityId": "\(today.id)",
			    "operation": "upsert",
			    "changedAt": "2026-08-15T12:00:00.000Z",
			    "payload": {
			      "itemId": "\(today.id)",
			      "isRead": true,
			      "isStarred": false
			    }
			  }]
			}
			""".utf8,
		)
		let client = TodayReconciliationHTTPClient(changedPage: syncPage)
		let model = try makeModel(httpClient: client, session: session, offlineStore: store)

		await model.prepareOfflineLibrary()

		#expect(await client.syncAttempts() == 1)
		#expect(model.allArticles(for: todayItem).map(\.id) == [today.id])
		#expect(model.canLoadMore(collection: todayItem) == false)
		let snapshot = try await store.loadSnapshot(accountID: accountID)
		#expect(snapshot.articlesByCollection[todayItem.id]?.map(\.id) == [today.id])
		#expect(snapshot.continuationsByCollection[todayItem.id] == nil)

		// The first live page must establish a fresh token before load-more uses it;
		// the old persisted token must never be sent for today's request.
		await model.load(collection: todayItem)
		await model.loadMore(collection: todayItem)
		#expect(model.allArticles(for: todayItem).contains(where: { $0.id == "today-page-2" }))
		let todayContinuations = await client.todayPageContinuations()
		#expect(Array(todayContinuations.suffix(2)) == [nil, "today-page-2"])
		#expect(todayContinuations.contains("old-day-next") == false)
	}

	@Test func markAllWithReadFilterLeavesHiddenUnreadNeighborsUnread() async throws {
		let mock = MockHTTPClient()
		let model = try makeModel(httpClient: mock)
		let collection = ReaderNavigationItem.smart(.forYou, unreadCount: 2)
		let hiddenUnread = makeArticle(id: "hidden-unread", receivedAt: 1_786_272_300)
		let visibleRead = makeArticle(id: "visible-read", isRead: true, receivedAt: 1_786_272_200)
		let hiddenOlderUnread = makeArticle(id: "hidden-older-unread", receivedAt: 1_786_272_100)
		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.select(item: collection)
		model.setArticles([hiddenUnread, visibleRead, hiddenOlderUnread], for: collection)
		model.articleFilter = .read

		#expect(model.articles(for: collection).map(\.id) == [visibleRead.id])
		#expect(model.canMarkAllStoriesAsRead(in: collection) == false)

		await model.markAllStoriesAsRead(in: collection)

		#expect(model.allArticles(for: collection).first(where: { $0.id == hiddenUnread.id })?.isRead == false)
		#expect(model.allArticles(for: collection).first(where: { $0.id == hiddenOlderUnread.id })?.isRead == false)
		#expect(model.allArticles(for: collection).first(where: { $0.id == visibleRead.id })?.isRead == true)
		#expect(editTagReaderIDs(from: await mock.requests()).isEmpty)
	}

	@Test func markOlderThanWithReadFilterLeavesHiddenUnreadNeighborsUnread() async throws {
		let mock = MockHTTPClient()
		let model = try makeModel(httpClient: mock)
		let collection = ReaderNavigationItem.smart(.forYou, unreadCount: 2)
		let cutoff = Date(timeIntervalSince1970: 1_786_272_150)
		let hiddenNewerUnread = makeArticle(id: "hidden-newer-unread", receivedAt: 1_786_272_300)
		let visibleRead = makeArticle(id: "visible-read", isRead: true, receivedAt: 1_786_272_200)
		let hiddenOlderUnread = makeArticle(id: "hidden-older-unread", receivedAt: 1_786_272_100)
		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.select(item: collection)
		model.setSortOrder(.newest, for: collection)
		model.setArticles([hiddenNewerUnread, visibleRead, hiddenOlderUnread], for: collection)
		model.articleFilter = .read

		#expect(model.articles(for: collection).map(\.id) == [visibleRead.id])
		#expect(model.canMarkStoriesOlderThan(cutoff, in: collection) == false)

		await model.markStoriesOlderThan(cutoff, in: collection)

		#expect(model.allArticles(for: collection).first(where: { $0.id == hiddenNewerUnread.id })?.isRead == false)
		#expect(model.allArticles(for: collection).first(where: { $0.id == hiddenOlderUnread.id })?.isRead == false)
		#expect(model.allArticles(for: collection).first(where: { $0.id == visibleRead.id })?.isRead == true)
		#expect(editTagReaderIDs(from: await mock.requests()).isEmpty)
	}

	@Test func markAllWithUnreadFilterMarksOnlyTheVisibleUnreadRows() async throws {
		let mock = MockHTTPClient()
		let model = try makeModel(httpClient: mock)
		let collection = ReaderNavigationItem.smart(.forYou, unreadCount: 2)
		let unreadOne = makeArticle(id: "unread-one", receivedAt: 1_786_272_300)
		let alreadyRead = makeArticle(id: "already-read", isRead: true, receivedAt: 1_786_272_200)
		let unreadTwo = makeArticle(id: "unread-two", receivedAt: 1_786_272_100)
		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.select(item: collection)
		model.setArticles([unreadOne, alreadyRead, unreadTwo], for: collection)
		model.articleFilter = .unread

		#expect(model.canMarkAllStoriesAsRead(in: collection))
		await model.markAllStoriesAsRead(in: collection)

		#expect(model.allArticles(for: collection).first(where: { $0.id == unreadOne.id })?.isRead == true)
		#expect(model.allArticles(for: collection).first(where: { $0.id == unreadTwo.id })?.isRead == true)
		#expect(model.allArticles(for: collection).first(where: { $0.id == alreadyRead.id })?.isRead == true)
		#expect(Set(editTagReaderIDs(from: await mock.requests())) == Set([unreadOne.readerId, unreadTwo.readerId]))
		#expect(model.canMarkAllStoriesAsRead(in: collection) == false)
	}

	@Test func markAllWithAllFilterStillMarksEveryLoadedUnreadStory() async throws {
		let mock = MockHTTPClient()
		let model = try makeModel(httpClient: mock)
		let collection = ReaderNavigationItem.smart(.forYou, unreadCount: 2)
		let unreadOne = makeArticle(id: "unread-one", receivedAt: 1_786_272_300)
		let alreadyRead = makeArticle(id: "already-read", isRead: true, receivedAt: 1_786_272_200)
		let unreadTwo = makeArticle(id: "unread-two", receivedAt: 1_786_272_100)
		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.select(item: collection)
		model.setArticles([unreadOne, alreadyRead, unreadTwo], for: collection)
		model.articleFilter = .all

		#expect(model.canMarkAllStoriesAsRead(in: collection))
		await model.markAllStoriesAsRead(in: collection)

		#expect(model.allArticles(for: collection).allSatisfy { $0.isRead })
		#expect(Set(editTagReaderIDs(from: await mock.requests())) == Set([unreadOne.readerId, unreadTwo.readerId]))
	}

	@Test func folderMarkAllUsesUnreadStoriesFromEveryCachedFeedAndPersistsNavigation() async throws {
		let mock = MockHTTPClient()
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: mock, offlineStore: store)
		let workFolderID = "user/-/label/Work"
		let technologyFolderID = "user/-/label/Technology"
		let subscriptions = [
			makeSubscription(id: "feed/1", key: "dense", title: "Dense Discovery", folder: "Work"),
			makeSubscription(id: "feed/2", key: "marginal", title: "Marginal Revolution", folder: "Work"),
			makeSubscription(id: "feed/3", key: "strategy", title: "Stratechery", folder: "Technology"),
		]
		let readerSubscriptions = subscriptions.map { subscription in
			ReaderSubscription(
				id: subscription.id,
				title: subscription.title,
				categories: subscription.categories.map { ReaderSubscriptionCategory(id: $0.id, label: $0.label) },
				url: subscription.url.absoluteString,
			)
		}
		let navigation = ReaderNavigationCatalog.make(
			subscriptions: readerSubscriptions,
			unreadCounts: [
				ReaderUnreadCount(id: "feed/1", count: 1),
				ReaderUnreadCount(id: "feed/2", count: 1),
				ReaderUnreadCount(id: "feed/3", count: 1),
				ReaderUnreadCount(id: workFolderID, count: 2),
				ReaderUnreadCount(id: technologyFolderID, count: 1),
				ReaderUnreadCount(id: "user/-/state/com.google/reading-list", count: 3),
			],
			smartCounts: ReaderNavigationSmartCounts(forYou: 3, today: 3, unread: 3, starred: 0),
		)
		model.setSubscriptions(subscriptions)
		model.setNavigation(navigation, markAsLoaded: true)
		let workFolder = try #require(model.navigation.item(withID: workFolderID))
		let technologyFolder = try #require(model.navigation.item(withID: technologyFolderID))
		let dense = makeArticle(id: "dense-story", feedKey: "dense")
		let marginal = makeArticle(id: "marginal-story", feedKey: "marginal")
		let strategy = makeArticle(id: "strategy-story", feedKey: "strategy")
		// The selected folder page is partial: only Dense is cached there. Marginal
		// is available through the canonical For You cache instead.
		model.setArticles([dense], for: workFolder)
		model.setArticles([dense, marginal], for: .forYou)
		model.setArticles([strategy], for: technologyFolder)
		model.articleFilter = .all
		let accountID = try #require(model.session?.storageIdentity)
		try await store.saveNavigation(navigation, accountID: accountID)
		try await store.saveArticles([dense], collectionID: workFolderID, accountID: accountID)
		try await store.saveArticles([dense, marginal], collectionID: ReaderSection.forYou.rawValue, accountID: accountID)
		try await store.saveArticles([strategy], collectionID: technologyFolderID, accountID: accountID)

		model.select(item: workFolder)
		await model.markAllStoriesAsRead(in: workFolder)

		let pending = try await store.pendingMutations(accountID: accountID, limit: 100)
		#expect(Set(pending.flatMap { $0.mutation.itemIds }) == Set([dense.readerId, marginal.readerId]))
		#expect(model.navigation.item(withID: workFolderID)?.unreadCount == 0)
		#expect(model.feedNavigationItems(in: workFolder).allSatisfy { $0.unreadCount == 0 })
		#expect(model.navigation.item(withID: technologyFolderID)?.unreadCount == 1)
		#expect(model.feedNavigationItems(in: technologyFolder).first?.unreadCount == 1)

		let snapshot = try await store.loadSnapshot(accountID: accountID)
		#expect(snapshot.navigation?.item(withID: workFolderID)?.unreadCount == 0)
		#expect(snapshot.navigation?.item(withID: technologyFolderID)?.unreadCount == 1)
	}

	@Test func canMarkAllFolderWhenUnreadStoryIsOutsideVisiblePage() async throws {
		let folder = makePaginationCollection()
		let child = ReaderNavigationItem(
			id: "feed/1::\(folder.id)",
			title: "News",
			streamID: "feed/1",
			kind: .feed,
			unreadCount: 2,
			parentID: folder.id,
			feedKey: "feed/1",
			iconURL: nil,
			smartSection: nil,
		)
		let navigation = ReaderNavigationState(items: [
			ReaderNavigationItem(
				id: folder.id,
				title: folder.title,
				streamID: folder.streamID,
				kind: .folder,
				unreadCount: 2,
				parentID: nil,
				feedKey: nil,
				iconURL: nil,
				smartSection: nil,
			),
			child,
		])
		let model = try makeModel(httpClient: MockHTTPClient())
		model.setNavigation(navigation, markAsLoaded: true)
		model.setArticles([makeArticle(id: "already-read", isRead: true, feedKey: "feed/1")], for: folder)
		model.select(item: folder)
		model.articleFilter = .all

		#expect(model.canMarkAllStoriesAsRead(in: folder))
	}

	@Test func folderMarkAllUsesCountsRefreshedDuringCacheLookup() async throws {
		let folder = makePaginationCollection()
		let child = ReaderNavigationItem(
			id: "feed/1::\(folder.id)", title: "News", streamID: "feed/1",
			kind: .feed, unreadCount: 3, parentID: folder.id, feedKey: "feed/1",
			iconURL: nil, smartSection: nil,
		)
		let navigation = ReaderNavigationState(items: [folder, child])
		let store = PausingOfflineLibraryStore()
		let httpClient = PaginationHTTPClient(streamID: folder.streamID, originStreamID: "feed/1")
		let model = try makeModel(httpClient: httpClient, offlineStore: store)
		model.setNavigation(navigation, markAsLoaded: true)
		let first = makeArticle(id: "first-cached", feedKey: "feed/1")
		let second = makeArticle(id: "second-cached", feedKey: "feed/1")
		model.setArticles([first, second], for: folder)
		model.select(item: folder)
		model.articleFilter = .all
		await httpClient.failNextItemIDRequest()
		await store.pauseNextSnapshot()

		let markTask = Task { await model.markAllStoriesAsRead(in: folder) }
		await store.waitUntilSnapshotIsPaused()
		// A navigation refresh completes while the saved library is being read.
		// The two cached rows now cover the full unread scope, even offline.
		model.setNavigation(navigation.replacingCounts([folder.id: 2, child.id: 2]), markAsLoaded: true)
		await store.resumeSnapshot()
		await markTask.value

		let accountID = try #require(model.session?.storageIdentity)
		let pending = try await store.pendingMutations(accountID: accountID, limit: 100)
		#expect(Set(pending.flatMap { $0.mutation.itemIds }) == Set([first.readerId, second.readerId]))
		#expect(await httpClient.requests().filter { $0.path == "/reader/api/0/stream/items/ids" }.isEmpty)
		#expect(model.navigation.item(withID: folder.id)?.unreadCount == 0)
		#expect(model.navigation.item(withID: child.id)?.unreadCount == 0)
		#expect(model.canMarkAllStoriesAsRead(in: folder) == false)
		#expect(model.canMarkAllStoriesAsRead(in: child) == false)
	}

	@Test func folderMarkAllIgnoresUnrelatedCanonicalContinuationWhenCacheCoversCounts() async throws {
		let workFolderID = "user/-/label/Work"
		let subscriptions = [
			makeSubscription(id: "feed/1", key: "dense", title: "Dense Discovery", folder: "Work"),
			makeSubscription(id: "feed/2", key: "marginal", title: "Marginal Revolution", folder: "Work"),
		]
		let readerSubscriptions = subscriptions.map { subscription in
			ReaderSubscription(
				id: subscription.id,
				title: subscription.title,
				categories: subscription.categories.map { ReaderSubscriptionCategory(id: $0.id, label: $0.label) },
				url: subscription.url.absoluteString,
			)
		}
		let navigation = ReaderNavigationCatalog.make(
			subscriptions: readerSubscriptions,
			unreadCounts: [
				ReaderUnreadCount(id: "feed/1", count: 1),
				ReaderUnreadCount(id: "feed/2", count: 1),
				ReaderUnreadCount(id: workFolderID, count: 2),
			],
			smartCounts: ReaderNavigationSmartCounts(forYou: 2, today: 2, unread: 2, starred: 0),
		)
		let store = OfflineLibraryStore.inMemory()
		let httpClient = PaginationHTTPClient(streamID: workFolderID, originStreamID: "feed/1")
		let model = try makeModel(httpClient: httpClient, offlineStore: store)
		model.setSubscriptions(subscriptions)
		model.setNavigation(navigation, markAsLoaded: true)
		let folder = try #require(model.navigation.item(withID: workFolderID))
		let dense = makeArticle(id: "dense-story", feedKey: "dense")
		let marginal = makeArticle(id: "marginal-story", feedKey: "marginal")
		model.setArticles([dense, marginal], for: folder)
		model.setArticles([dense, marginal], for: .forYou)
		model.articleFilter = .all
		let accountID = try #require(model.session?.storageIdentity)
		try await store.saveNavigation(navigation, accountID: accountID)
		try await store.saveArticles([dense, marginal], collectionID: folder.id, accountID: accountID)
		try await store.saveArticles([dense, marginal], collectionID: ReaderSection.forYou.rawValue, accountID: accountID)
		try await store.saveCollectionContinuation("for-you-next", collectionID: ReaderSection.forYou.rawValue, accountID: accountID)

		await model.markAllStoriesAsRead(in: folder)

		let itemIDRequests = await httpClient.requests().filter { $0.path == "/reader/api/0/stream/items/ids" }
		#expect(itemIDRequests.isEmpty)
		let pending = try await store.pendingMutations(accountID: accountID, limit: 100)
		#expect(Set(pending.flatMap { $0.mutation.itemIds }) == Set([dense.readerId, marginal.readerId]))
		#expect(model.navigation.item(withID: folder.id)?.unreadCount == 0)
	}

	@Test func folderMarkAllReconcilesStaleCacheAndPersistsEmptyAuthoritativeStream() async throws {
		let folder = makePaginationCollection()
		let child = ReaderNavigationItem(
			id: "feed/1::\(folder.id)",
			title: "News",
			streamID: "feed/1",
			kind: .feed,
			unreadCount: 2,
			parentID: folder.id,
			feedKey: "feed/1",
			iconURL: nil,
			smartSection: nil,
		)
		let navigation = ReaderNavigationState(items: [folder, child])
		let store = OfflineLibraryStore.inMemory()
		let httpClient = PaginationHTTPClient(
			streamID: folder.streamID,
			originStreamID: "feed/1",
			emptyStream: true,
		)
		let model = try makeModel(httpClient: httpClient, offlineStore: store)
		model.setNavigation(navigation, markAsLoaded: true)
		let stale = makeArticle(id: "stale", feedKey: "feed/1")
		model.select(item: folder)
		model.articleFilter = .all
		let accountID = try #require(model.session?.storageIdentity)
		try await store.saveNavigation(navigation, accountID: accountID)
		try await store.saveArticles([stale], collectionID: folder.id, accountID: accountID)

		await model.markAllStoriesAsRead(in: folder)

		#expect(try await store.pendingMutations(accountID: accountID, limit: 100).isEmpty)
		#expect(model.allArticles(for: folder).first?.isRead == true)
		#expect(model.navigation.item(withID: folder.id)?.unreadCount == 0)
		#expect(model.navigation.item(withID: child.id)?.unreadCount == 0)
		let snapshot = try await store.loadSnapshot(accountID: accountID)
		#expect(snapshot.articlesByCollection[folder.id]?.first?.isRead == true)
		#expect(snapshot.navigation?.item(withID: folder.id)?.unreadCount == 0)
	}

	@Test func folderMarkAllPersistsEmptyAuthoritativeNavigationWithoutCachedRows() async throws {
		let folder = makePaginationCollection()
		let child = ReaderNavigationItem(
			id: "feed/1::\(folder.id)",
			title: "News",
			streamID: "feed/1",
			kind: .feed,
			unreadCount: folder.unreadCount,
			parentID: folder.id,
			feedKey: "feed/1",
			iconURL: nil,
			smartSection: nil,
		)
		let navigation = ReaderNavigationState(items: [folder, child])
		let store = OfflineLibraryStore.inMemory()
		let httpClient = PaginationHTTPClient(streamID: folder.streamID, emptyStream: true)
		let model = try makeModel(httpClient: httpClient, offlineStore: store)
		model.setNavigation(navigation, markAsLoaded: true)
		model.select(item: folder)
		model.articleFilter = .all
		let accountID = try #require(model.session?.storageIdentity)
		try await store.saveNavigation(navigation, accountID: accountID)

		await model.markAllStoriesAsRead(in: folder)

		#expect(try await store.pendingMutations(accountID: accountID, limit: 100).isEmpty)
		#expect(model.navigation.item(withID: folder.id)?.unreadCount == 0)
		#expect(model.navigation.item(withID: child.id)?.unreadCount == 0)
		let snapshot = try await store.loadSnapshot(accountID: accountID)
		#expect(snapshot.navigation?.item(withID: folder.id)?.unreadCount == 0)
		#expect(snapshot.navigation?.item(withID: child.id)?.unreadCount == 0)
	}

	@Test func folderMarkAllOverridesOlderQueuedUnreadIntent() async throws {
		let folder = ReaderNavigationItem(
			id: "user/-/label/News",
			title: "News",
			streamID: "user/-/label/News",
			kind: .folder,
			unreadCount: 1,
			parentID: nil,
			feedKey: nil,
			iconURL: nil,
			smartSection: nil,
		)
		let child = ReaderNavigationItem(
			id: "feed/1::\(folder.id)",
			title: "News",
			streamID: "feed/1",
			kind: .feed,
			unreadCount: 1,
			parentID: folder.id,
			feedKey: "feed/1",
			iconURL: nil,
			smartSection: nil,
		)
		let navigation = ReaderNavigationState(items: [folder, child])
		let store = OfflineLibraryStore.inMemory()
		let httpClient = PaginationHTTPClient(streamID: folder.streamID, originStreamID: "feed/1")
		let model = try makeModel(httpClient: httpClient, offlineStore: store)
		model.setNavigation(navigation, markAsLoaded: true)
		let article = makeArticle(id: "old-intent", feedKey: "feed/1")
		model.setArticles([article], for: folder)
		model.select(item: folder)
		model.articleFilter = .all

		await model.setRead(article, read: false)
		try await Task.sleep(for: .milliseconds(10))
		await model.markAllStoriesAsRead(in: folder)

		let accountID = try #require(model.session?.storageIdentity)
		let pending = try await store.pendingMutations(accountID: accountID, limit: 100)
		let batches = pending.filter { $0.mutation.kind == .setReadBatch }
		#expect(batches.count == 1)
		#expect(batches.first?.mutation.itemIds == [article.readerId])
		#expect(model.allArticles(for: folder).first?.isRead == true)
		#expect(model.navigation.item(withID: folder.id)?.unreadCount == 0)
		#expect(model.navigation.item(withID: child.id)?.unreadCount == 0)
	}

	@Test func folderMarkAllPreservesUnreadToggleOnCachedStoryOmittedByServer() async throws {
		let folder = makePaginationCollection()
		let child = ReaderNavigationItem(
			id: "feed/1::\(folder.id)",
			title: "News",
			streamID: "feed/1",
			kind: .feed,
			unreadCount: 2,
			parentID: folder.id,
			feedKey: "feed/1",
			iconURL: nil,
			smartSection: nil,
		)
		let navigation = ReaderNavigationState(items: [folder, child])
		let store = OfflineLibraryStore.inMemory()
		let httpClient = PaginationHTTPClient(streamID: folder.streamID, emptyStream: true)
		let model = try makeModel(httpClient: httpClient, offlineStore: store)
		model.setNavigation(navigation, markAsLoaded: true)
		let visibleUnread = makeArticle(id: "visible-unread", feedKey: "feed/1")
		let cachedRead = makeArticle(id: "cached-read", isRead: true, feedKey: "feed/1")
		model.setArticles([visibleUnread, cachedRead], for: folder)
		model.select(item: folder)
		model.articleFilter = .all
		await httpClient.pauseNextItemIDRequest()
		let markTask = Task { await model.markAllStoriesAsRead(in: folder) }
		for _ in 0..<1_000 {
			if await httpClient.isItemIDRequestPaused() { break }
			await Task.yield()
		}
		await model.setRead(cachedRead, read: false)
		let accountID = try #require(model.session?.storageIdentity)
		let pendingRead = try await store.pendingMutations(accountID: accountID, limit: 100)
		for action in pendingRead where action.mutation.kind == .setRead {
			try await store.markMutationApplied(id: action.mutation.id, accountID: accountID)
		}
		await httpClient.resumeItemIDRequest()
		await markTask.value

		let pending = try await store.pendingMutations(accountID: accountID, limit: 100)
		#expect(pending.filter { $0.mutation.kind == .setReadBatch }.isEmpty)
		#expect(pending.isEmpty)
		#expect(model.allArticles(for: folder).contains { $0.id == visibleUnread.id && $0.isRead })
		#expect(model.allArticles(for: folder).contains { $0.id == cachedRead.id && $0.isRead == false })
		#expect(model.navigation.item(withID: folder.id)?.unreadCount == 1)
		#expect(model.navigation.item(withID: child.id)?.unreadCount == 1)
	}

	@Test func folderMarkAllQueuesCachedReadStoryWhenServerReportsItUnread() async throws {
		let folder = makePaginationCollection()
		let child = ReaderNavigationItem(
			id: "feed/1::\(folder.id)",
			title: "News",
			streamID: "feed/1",
			kind: .feed,
			unreadCount: folder.unreadCount,
			parentID: folder.id,
			feedKey: "feed/1",
			iconURL: nil,
			smartSection: nil,
		)
		let navigation = ReaderNavigationState(items: [folder, child])
		let store = OfflineLibraryStore.inMemory()
		let httpClient = PaginationHTTPClient(streamID: folder.streamID, originStreamID: "feed/1", contentVersion: "v1")
		let model = try makeModel(httpClient: httpClient, offlineStore: store)
		model.setNavigation(navigation, markAsLoaded: true)
		let cachedReadStory = makeArticle(
			id: "newest",
			isRead: true,
			receivedAt: 1_786_272_003,
			feedKey: "feed/1",
			contentVersion: "v1",
		)
		model.setArticles([cachedReadStory], for: folder)
		model.select(item: folder)
		model.articleFilter = .all

		await model.markAllStoriesAsRead(in: folder)

		let accountID = try #require(model.session?.storageIdentity)
		let pending = try await store.pendingMutations(accountID: accountID, limit: 100)
		let batchMutations = pending.filter { $0.mutation.kind == .setReadBatch }
		#expect(batchMutations.count == 1)
		#expect(batchMutations.first?.mutation.itemIds.contains(cachedReadStory.readerId) == true)
		#expect(model.allArticles(for: folder).contains { $0.id == cachedReadStory.id && $0.isRead })
		#expect(model.navigation.item(withID: folder.id)?.unreadCount == 0)
		#expect(model.navigation.item(withID: child.id)?.unreadCount == 0)
	}

	@Test func folderMarkAllIncludesUnreadStoryDiscoveredDuringPagination() async throws {
		let folder = makePaginationCollection()
		let child = ReaderNavigationItem(
			id: "feed/1::\(folder.id)",
			title: "News",
			streamID: "feed/1",
			kind: .feed,
			unreadCount: 3,
			parentID: folder.id,
			feedKey: "feed/1",
			iconURL: nil,
			smartSection: nil,
		)
		let navigation = ReaderNavigationState(items: [folder, child])
		let httpClient = PaginationHTTPClient(streamID: folder.streamID, originStreamID: "feed/1", contentVersion: "v1")
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: httpClient, offlineStore: store)
		model.setNavigation(navigation, markAsLoaded: true)
		let firstPageStory = makeArticle(id: "newest", receivedAt: 1_786_272_003, feedKey: "feed/1", contentVersion: "v1")
		model.setArticles([firstPageStory], for: folder)
		model.select(item: folder)
		model.articleFilter = .all

		await httpClient.pauseNextItemIDRequest()
		let markTask = Task { await model.markAllStoriesAsRead(in: folder) }
		await httpClient.waitUntilItemIDRequestIsPaused()
		// This row arrives in the local cache while the first page is in flight.
		// The authoritative server page still reports the same unread ID below.
		let discoveredDuringPagination = makeArticle(
			id: "older",
			receivedAt: 1_786_272_001,
			feedKey: "feed/1",
		)
		model.setArticles([firstPageStory, discoveredDuringPagination], for: folder)
		await httpClient.resumeItemIDRequest()
		await markTask.value

		let accountID = try #require(model.session?.storageIdentity)
		let pending = try await store.pendingMutations(accountID: accountID, limit: 100)
		let batches = pending.filter { $0.mutation.kind == .setReadBatch }
		#expect(batches.count == 1)
		#expect(Set(batches.flatMap { $0.mutation.itemIds }) == Set([firstPageStory.readerId, "middle", "older"]))
		#expect(model.navigation.item(withID: folder.id)?.unreadCount == 0)
		#expect(model.navigation.item(withID: child.id)?.unreadCount == 0)
	}

	@Test func folderMarkAllPersistsSnapshotOnlyTargetAfterMutationIsAcknowledged() async throws {
		let folder = ReaderNavigationItem(
			id: "user/-/label/News",
			title: "News",
			streamID: "user/-/label/News",
			kind: .folder,
			unreadCount: 2,
			parentID: nil,
			feedKey: nil,
			iconURL: nil,
			smartSection: nil,
		)
		let child = ReaderNavigationItem(
			id: "feed/1::\(folder.id)",
			title: "News",
			streamID: "feed/1",
			kind: .feed,
			unreadCount: 2,
			parentID: folder.id,
			feedKey: "feed/1",
			iconURL: nil,
			smartSection: nil,
		)
		let navigation = ReaderNavigationState(items: [folder, child])
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(
			httpClient: PaginationHTTPClient(streamID: folder.streamID, originStreamID: "feed/1"),
			offlineStore: store,
		)
		model.setNavigation(navigation, markAsLoaded: true)
		let visible = makeArticle(id: "visible", feedKey: "feed/1")
		let hidden = makeArticle(id: "hidden", feedKey: "feed/1")
		let unrelated = makeArticle(id: "unrelated", feedKey: "other-feed")
		model.setArticles([visible], for: folder)
		model.select(item: folder)
		model.articleFilter = .all
		let accountID = try #require(model.session?.storageIdentity)
		try await store.saveNavigation(navigation, accountID: accountID)
		try await store.saveArticles([visible], collectionID: folder.id, accountID: accountID)
		try await store.saveArticles([hidden], collectionID: child.id, accountID: accountID)
		try await store.saveArticles(
			[hidden, unrelated],
			collectionID: ReaderSection.forYou.rawValue,
			accountID: accountID,
		)
		try await store.saveCollectionContinuation(
			"for-you-next",
			collectionID: ReaderSection.forYou.rawValue,
			accountID: accountID,
		)

		await model.markAllStoriesAsRead(in: folder)

		let pendingBeforeAcknowledgement = try await store.pendingMutations(accountID: accountID, limit: 100)
		#expect(Set(pendingBeforeAcknowledgement.filter { $0.mutation.kind == .setReadBatch }.flatMap { $0.mutation.itemIds }) == Set([visible.readerId, hidden.readerId]))
		#expect(model.allArticles(for: child).contains { $0.id == hidden.id && $0.isRead })
		for action in pendingBeforeAcknowledgement {
			try await store.markMutationApplied(id: action.mutation.id, accountID: accountID)
		}

		let reloaded = try await store.loadSnapshot(accountID: accountID)
		#expect(reloaded.articlesByCollection[child.id]?.contains { $0.id == hidden.id && $0.isRead } == true)
		#expect(reloaded.articlesByCollection[ReaderSection.forYou.rawValue]?.contains { $0.id == unrelated.id && $0.isRead == false } == true)
		#expect(reloaded.continuationsByCollection[ReaderSection.forYou.rawValue] == "for-you-next")
	}

	@Test func folderMarkAllPreservesReadIntentCreatedDuringPagination() async throws {
		let folder = makePaginationCollection()
		let child = ReaderNavigationItem(
			id: "feed/1::\(folder.id)",
			title: "News",
			streamID: "feed/1",
			kind: .feed,
			unreadCount: 3,
			parentID: folder.id,
			feedKey: "feed/1",
			iconURL: nil,
			smartSection: nil,
		)
		let navigation = ReaderNavigationState(items: [folder, child])
		let httpClient = PaginationHTTPClient(streamID: folder.streamID, originStreamID: "feed/1")
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: httpClient, offlineStore: store)
		model.setNavigation(navigation, markAsLoaded: true)
		let firstPageStory = makeArticle(id: "newest", receivedAt: 1_786_272_003, feedKey: "feed/1")
		model.setArticles([firstPageStory], for: folder)
		model.select(item: folder)
		model.articleFilter = .all
		await httpClient.pauseNextItemIDRequest()
		let markTask = Task { await model.markAllStoriesAsRead(in: folder) }
		await httpClient.waitUntilItemIDRequestIsPaused()
		await model.setRead(firstPageStory, read: true)
		var firstPageStoryRead = firstPageStory
		firstPageStoryRead.isRead = true
		let newArrival = makeArticle(
			id: "arrived-during-mark-all",
			receivedAt: Date.now.timeIntervalSince1970 + 60,
			feedKey: "feed/1",
		)
		model.setArticles([firstPageStoryRead, newArrival], for: folder)
		await httpClient.resumeItemIDRequest()
		await markTask.value

		let accountID = try #require(model.session?.storageIdentity)
		let pending = try await store.pendingMutations(accountID: accountID, limit: 100)
		let batchMutations = pending.filter { $0.mutation.kind == .setReadBatch }
		#expect(batchMutations.count == 1)
		#expect(Set(batchMutations.flatMap { $0.mutation.itemIds }) == Set(["middle", "older"]))
		#expect(batchMutations.flatMap { $0.mutation.itemIds }.contains(firstPageStory.readerId) == false)
		let singleReadMutations = pending.filter { $0.mutation.kind == .setRead }
		#expect(singleReadMutations.count == 1)
		#expect(singleReadMutations.first?.mutation.itemIds == [firstPageStory.readerId])
		#expect(model.allArticles(for: folder).contains { $0.id == newArrival.id && $0.isRead == false })
		#expect(model.navigation.item(withID: folder.id)?.unreadCount == 1)
		#expect(model.navigation.item(withID: child.id)?.unreadCount == 1)
	}

	@Test func folderMarkAllWalksEveryUnreadPageBeforeQueueingWhenCacheIsPartial() async throws {
		let folder = makePaginationCollection()
		let child = ReaderNavigationItem(
			id: "feed/1::\(folder.id)",
			title: "News",
			streamID: "feed/1",
			kind: .feed,
			unreadCount: 3,
			parentID: folder.id,
			feedKey: "feed/1",
			iconURL: nil,
			smartSection: nil,
		)
		let navigation = ReaderNavigationState(items: [folder, child])
		let httpClient = PaginationHTTPClient(streamID: folder.streamID, originStreamID: "feed/1", contentVersion: "v1")
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: httpClient, offlineStore: store)
		model.setNavigation(navigation, markAsLoaded: true)
		let firstPageStory = makeArticle(id: "newest", receivedAt: 1_786_272_003, feedKey: "feed/1", contentVersion: "v1")
		model.setArticles([firstPageStory], for: folder)
		model.select(item: folder)
		model.articleFilter = .all

		await model.markAllStoriesAsRead(in: folder)

		let accountID = try #require(model.session?.storageIdentity)
		let pending = try await store.pendingMutations(accountID: accountID, limit: 100)
		#expect(Set(pending.flatMap { $0.mutation.itemIds }) == Set([
			firstPageStory.readerId,
			"middle",
			"older",
		]))
		#expect(model.navigation.item(withID: folder.id)?.unreadCount == 0)
		#expect(model.navigation.item(withID: child.id)?.unreadCount == 0)
		let itemIDRequests = await httpClient.requests().filter { $0.path == "/reader/api/0/stream/items/ids" }
		#expect(itemIDRequests.map { $0.query["c"] } == [nil, "page-2"])
	}

	@Test(.timeLimit(.minutes(1)), arguments: [false, true], ["success", "cancel", "disconnect"])
	func markAllReadReportsPendingAndRejectsDuplicateActions(isFeed: Bool, outcome: String) async throws {
		let folder = makePaginationCollection()
		let child = ReaderNavigationItem(
			id: "feed/1::\(folder.id)", title: "News", streamID: "feed/1", kind: .feed,
			unreadCount: 3, parentID: folder.id, feedKey: "feed/1", iconURL: nil, smartSection: nil,
		)
		let collection = isFeed ? child : folder
		let httpClient = PaginationHTTPClient(streamID: collection.streamID, originStreamID: "feed/1")
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: httpClient, offlineStore: store)
		let accountID = try #require(model.session?.storageIdentity)
		model.setNavigation(ReaderNavigationState(items: [folder, child]), markAsLoaded: true)
		model.setArticles([makeArticle(id: "newest", feedKey: "feed/1")], for: collection)
		model.select(item: collection)
		model.articleFilter = .all
		await httpClient.pauseNextItemIDRequest()
		let operation = Task { await model.markAllStoriesAsRead(in: collection) }
		await httpClient.waitUntilItemIDRequestIsPaused()

		#expect(model.markingAllReadCollectionID == collection.id)
		#expect(model.canMarkAllStoriesAsRead(in: collection) == false)
		#expect(model.canMarkAllStoriesAsRead(in: isFeed ? folder : child) == false)
		await model.markAllStoriesAsRead(in: collection)
		#expect(await httpClient.requests().filter { $0.path == "/reader/api/0/stream/items/ids" }.count == 1)
		#expect(try await store.pendingMutations(accountID: accountID, limit: 100).isEmpty)
		#expect(model.allArticles(for: collection).first?.isRead == false)

		if outcome == "cancel" { operation.cancel() }
		if outcome == "disconnect" {
			model.disconnect()
			#expect(model.markingAllReadCollectionID == nil)
		}
		await httpClient.resumeItemIDRequest()
		await operation.value

		#expect(model.markingAllReadCollectionID == nil)
		#expect(model.errorMessage == nil)
		let pending = try await store.pendingMutations(accountID: accountID, limit: 100)
		if outcome == "success" {
			#expect(pending.count == 1)
			#expect(model.navigation.item(withID: collection.id)?.unreadCount == 0)
			#expect(model.canUndoBulkRead(in: collection))
		} else {
			#expect(pending.isEmpty)
			if outcome == "cancel" { #expect(model.canMarkAllStoriesAsRead(in: collection)) }
		}
	}

	@Test func folderMarkAllLeavesCountsAndQueueUntouchedWhenPaginationFails() async throws {
		let folder = makePaginationCollection()
		let child = ReaderNavigationItem(
			id: "feed/1::\(folder.id)",
			title: "News",
			streamID: "feed/1",
			kind: .feed,
			unreadCount: 3,
			parentID: folder.id,
			feedKey: "feed/1",
			iconURL: nil,
			smartSection: nil,
		)
		let navigation = ReaderNavigationState(items: [folder, child])
		let httpClient = PaginationHTTPClient(streamID: folder.streamID, originStreamID: "feed/1")
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: httpClient, offlineStore: store)
		model.setNavigation(navigation, markAsLoaded: true)
		let firstPageStory = makeArticle(id: "newest", receivedAt: 1_786_272_003, feedKey: "feed/1")
		model.setArticles([firstPageStory], for: folder)
		model.select(item: folder)
		model.articleFilter = .all
		await httpClient.failNextItemIDRequest()

		await model.markAllStoriesAsRead(in: folder)

		let accountID = try #require(model.session?.storageIdentity)
		#expect(try await store.pendingMutations(accountID: accountID, limit: 100).isEmpty)
		#expect(model.navigation.item(withID: folder.id)?.unreadCount == 3)
		#expect(model.navigation.item(withID: child.id)?.unreadCount == 3)
		#expect(model.allArticles(for: folder).first?.isRead == false)
		#expect(model.errorMessage != nil)
		#expect(model.markingAllReadCollectionID == nil)
		#expect(model.canMarkAllStoriesAsRead(in: folder))
	}

	@Test func markOlderThanWithUnreadFilterMarksOnlyVisibleOlderUnreadRows() async throws {
		let mock = MockHTTPClient()
		let model = try makeModel(httpClient: mock)
		let collection = ReaderNavigationItem.smart(.forYou, unreadCount: 2)
		let cutoff = Date(timeIntervalSince1970: 1_786_272_150)
		let newerUnread = makeArticle(id: "newer-unread", receivedAt: 1_786_272_300)
		let alreadyRead = makeArticle(id: "already-read", isRead: true, receivedAt: 1_786_272_050)
		let olderUnread = makeArticle(id: "older-unread", receivedAt: 1_786_272_100)
		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.select(item: collection)
		model.setSortOrder(.newest, for: collection)
		model.setArticles([newerUnread, alreadyRead, olderUnread], for: collection)
		model.articleFilter = .unread

		#expect(model.articles(for: collection).map(\.id) == [newerUnread.id, olderUnread.id])
		#expect(model.canMarkStoriesOlderThan(cutoff, in: collection))

		await model.markStoriesOlderThan(cutoff, in: collection)

		#expect(model.allArticles(for: collection).first(where: { $0.id == newerUnread.id })?.isRead == false)
		#expect(model.allArticles(for: collection).first(where: { $0.id == olderUnread.id })?.isRead == true)
		#expect(model.allArticles(for: collection).first(where: { $0.id == alreadyRead.id })?.isRead == true)
		#expect(Set(editTagReaderIDs(from: await mock.requests())) == Set([olderUnread.readerId]))
		#expect(model.canMarkStoriesOlderThan(cutoff, in: collection) == false)
	}

	@Test func markOlderThanWithAllFilterStillMarksEveryLoadedOlderUnreadStory() async throws {
		let mock = MockHTTPClient()
		let model = try makeModel(httpClient: mock)
		let collection = ReaderNavigationItem.smart(.forYou, unreadCount: 2)
		let cutoff = Date(timeIntervalSince1970: 1_786_272_150)
		let newerUnread = makeArticle(id: "newer-unread", receivedAt: 1_786_272_300)
		let alreadyRead = makeArticle(id: "already-read", isRead: true, receivedAt: 1_786_272_050)
		let olderUnread = makeArticle(id: "older-unread", receivedAt: 1_786_272_100)
		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.select(item: collection)
		model.setSortOrder(.newest, for: collection)
		model.setArticles([newerUnread, alreadyRead, olderUnread], for: collection)
		model.articleFilter = .all

		#expect(model.canMarkStoriesOlderThan(cutoff, in: collection))
		await model.markStoriesOlderThan(cutoff, in: collection)

		#expect(model.allArticles(for: collection).first(where: { $0.id == newerUnread.id })?.isRead == false)
		#expect(model.allArticles(for: collection).first(where: { $0.id == olderUnread.id })?.isRead == true)
		#expect(model.allArticles(for: collection).first(where: { $0.id == alreadyRead.id })?.isRead == true)
		#expect(Set(editTagReaderIDs(from: await mock.requests())) == Set([olderUnread.readerId]))
	}

	@Test func filteredBulkReadStaysQueuedAndOptimisticWhenOffline() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled)
		let collection = ReaderNavigationItem.smart(.forYou, unreadCount: 2)
		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.select(item: collection)
		model.setSortOrder(.newest, for: collection)
		let above = makeArticle(id: "above", receivedAt: 1_786_272_200)
		let boundary = makeArticle(id: "boundary", receivedAt: 1_786_272_100)
		model.setArticles([boundary, above], for: collection)
		model.select(article: boundary)
		model.articleFilter = .unread

		let mutation = Task { await model.markStoriesAboveAsRead(boundary, in: collection) }
		let request = await controlled.nextRequest()
		#expect(model.articles(for: collection).map(\.id) == [boundary.id])
		#expect(model.selectedArticleID == boundary.id)

		await controlled.resolve(request, statusCode: 500)
		await mutation.value

		#expect(model.allArticles(for: collection).first(where: { $0.id == above.id })?.isRead == true)
		#expect(model.articles(for: collection).map(\.id) == [boundary.id])
		#expect(model.selectedArticleID == boundary.id)
		#expect(model.selectedArticle?.id == boundary.id)
		#expect(model.offlineStorageStats.pendingMutationCount == 1)
	}

	@Test func concurrentLoadsForOneCollectionShareOneRawRequest() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled, offlineSynchronizationEnabled: false)
		let collection = ReaderNavigationItem.smart(.forYou)

		let first = Task { await model.load(collection: collection, force: true) }
		let request = await controlled.nextRequest()
		let second = Task { await model.load(collection: collection, force: true) }
		await controlled.resolve(request, data: try responseData(items: [makeArticle(id: "coalesced")]))
		await first.value
		await second.value

		#expect(await controlled.requestCount() == 1)
		#expect(model.allArticles(for: collection).map(\.id) == ["coalesced"])
	}

	@Test func cancellingOneLoadWaiterDoesNotCancelTheSharedCollectionRequest() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled, offlineSynchronizationEnabled: false)
		let collection = ReaderNavigationItem.smart(.forYou)

		let owner = Task { await model.load(collection: collection, force: true) }
		let request = await controlled.nextRequest()
		let cancelledWaiter = Task { await model.load(collection: collection, force: true) }
		await Task.yield()
		cancelledWaiter.cancel()
		await controlled.resolve(request, data: try responseData(items: [makeArticle(id: "shared-work")]))
		await owner.value
		await cancelledWaiter.value

		#expect(await controlled.requestCount() == 1)
		#expect(model.allArticles(for: collection).map(\.id) == ["shared-work"])
	}

	@Test(.timeLimit(.minutes(1))) func concurrentViewEntryPreparationAndCollectionLoadShareOneSync() async throws {
		let controlled = ControlledHTTPClient()
		let fixture = try await makeWarmFeedModel(httpClient: controlled, continuation: "cached-next-page")

		let preparation = Task { await fixture.model.prepareOfflineLibrary() }
		await Task.yield()
		let sync = await controlled.nextRequest()
		#expect(sync.request.url?.path == "/api/v1/sync")
		// Launch starts at Home; enter the feed after the cached snapshot is ready.
		fixture.model.select(item: fixture.collection)
		let (entryStarted, entryStart) = AsyncStream<Void>.makeStream()
		let entry = Task { @MainActor in
			entryStart.yield(())
			await fixture.model.load(collection: fixture.collection)
		}
		var entryStartedIterator = entryStarted.makeAsyncIterator()
		_ = await entryStartedIterator.next()
		await controlled.resolve(
			sync,
			data: Data(#"{"cursor":"warm-cursor","hasMore":false,"changes":[]}"#.utf8),
		)
		await preparation.value
		await entry.value

		#expect(await controlled.requestCount() == 1)
		#expect(fixture.model.articles(for: fixture.collection).map(\.id) == ["cached-feed-article"])
	}

	@Test func disconnectedAccountCannotCommitACompletedCollectionLoad() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled, offlineSynchronizationEnabled: false)
		let collection = ReaderNavigationItem.smart(.forYou)

		let load = Task { await model.load(collection: collection, force: true) }
		let request = await controlled.nextRequest()
		model.disconnect()
		await controlled.resolve(request, data: try responseData(items: [makeArticle(id: "old-account")]))
		await load.value

		#expect(model.session == nil)
		#expect(model.allArticles(for: collection).isEmpty)
	}

	@Test func canonicalBodyAndStatusUpdatesReachEveryViewWithoutChangingForYouRanking() async throws {
		let controlled = ControlledHTTPClient()
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: controlled, offlineStore: store, offlineSynchronizationEnabled: false)
		let forYou = ReaderNavigationItem.smart(.forYou, unreadCount: 1)
		let feed = ReaderNavigationItem(
			id: "feed/7",
			title: "Alpha",
			streamID: "feed/7",
			kind: .feed,
			unreadCount: 1,
			parentID: nil,
			feedKey: "feed/7",
			iconURL: nil,
			smartSection: nil,
		)
		let readerID = "tag:google.com,2005:reader/item/0000000000000001"
		model.setNavigation(ReaderNavigationState(items: [forYou, feed]))
		let forYouArticle = makeArticle(
			id: "folder-item-1",
			score: 91,
			feedKey: "feed/7",
			readerId: readerID,
			html: "<p>Old body</p>",
		)
		let feedArticle = makeArticle(
			id: "folder-item-1",
			score: 0,
			feedKey: "feed/7",
			readerId: readerID,
			html: "<p>Old body</p>",
		)
		model.setArticles([forYouArticle], for: forYou)
		model.setArticles([feedArticle], for: feed)
		model.select(item: feed)

		let load = Task { await model.load(collection: feed, force: true) }
		let request = await controlled.nextRequest()
		#expect(request.request.url?.path == "/reader/api/0/stream/items/ids")
		await controlled.resolve(request, data: streamIDsData(ids: ["1"], continuation: nil))
		let contents = await controlled.nextRequest()
		#expect(contents.request.url?.path == "/reader/api/0/stream/items/contents")
		let revisedContents: [String: Any] = [
			"id": "feed/7", "updated": 0,
			"items": [[
				"id": readerID,
				"title": "Revised story", "published": 1_786_272_100,
				"categories": ["user/-/state/com.google/read", "user/-/state/com.google/starred"],
				"content": ["content": "<p>Revised body</p>"],
				"summary": ["content": "Revised body"],
				"alternate": [],
				"origin": ["streamId": "feed/7", "title": "Alpha", "htmlUrl": "https://example.com"],
			]],
		]
		await controlled.resolve(contents, data: try JSONSerialization.data(withJSONObject: revisedContents))
		await load.value

		let refreshedForYou = try #require(model.allArticles(for: forYou).first(where: { $0.readerId == readerID }))
		let refreshedFeed = try #require(model.allArticles(for: feed).first(where: { $0.readerId == readerID }))
		#expect(refreshedForYou.html == "<p>Revised body</p>")
		#expect(refreshedForYou.isRead)
		#expect(model.articles(for: forYou).isEmpty)
		#expect(model.navigation.item(withID: forYou.id)?.unreadCount == 0)
		#expect(refreshedForYou.isStarred)
		#expect(refreshedForYou.score == 91)
		#expect(refreshedFeed.html == "<p>Revised body</p>")
		#expect(refreshedFeed.isRead)
		#expect(refreshedFeed.isStarred)
		let accountID = try #require(model.session?.storageIdentity)
		let snapshot = try await store.loadSnapshot(accountID: accountID)
		#expect(snapshot.navigation?.item(withID: forYou.id)?.unreadCount == 0)
		let restored = try makeModel(httpClient: MockHTTPClient(shouldFail: true), offlineStore: store)
		await restored.prepareOfflineLibrary()
		#expect(restored.navigation.item(withID: forYou.id)?.unreadCount == 0)
		#expect(restored.navigation.item(withID: feed.id)?.title == feed.title)
		#expect(restored.allArticles(for: feed).first?.isRead == true)
	}

	@Test(.timeLimit(.minutes(1)), arguments: ["for-you", "feed"]) func prunedLiveResponsesPreserveCompleteCachedBodies(collectionKind: String) async throws {
		let controlled = ControlledHTTPClient()
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: controlled, offlineStore: store, offlineSynchronizationEnabled: false)
		let forYou = ReaderNavigationItem.smart(.forYou, unreadCount: 1)
		let feed = ReaderNavigationItem(id: "feed/7", title: "Alpha", streamID: "feed/7", kind: .feed, unreadCount: 1, parentID: nil, feedKey: "feed/7", iconURL: nil, smartSection: nil)
		let article = makeArticle(id: "cached-complete", score: 80, feedKey: feed.id, readerId: "tag:google.com,2005:reader/item/0000000000000001", html: "<p>The complete saved newsletter.</p>")
		model.setNavigation(ReaderNavigationState(items: [forYou, feed]))
		model.setArticles([article], for: forYou)
		model.setArticles([article], for: feed)
		let accountID = try #require(model.session?.storageIdentity)
		try await store.saveArticles([article], collectionID: forYou.id, accountID: accountID)
		try await store.saveArticles([article], collectionID: feed.id, accountID: accountID)
		let collection = collectionKind == "for-you" ? forYou : feed
		let loading = Task { await model.load(collection: collection, force: true) }
		let first = await controlled.nextRequest()
		let placeholder = "<p>This older read article is no longer stored offline.</p>"
		if collectionKind == "for-you" {
			let incoming = makeArticle(id: article.id, isRead: true, isStarred: true, score: 82, feedKey: feed.id, readerId: article.readerId, html: placeholder, title: "Updated title")
			var response = try #require(JSONSerialization.jsonObject(with: responseData(items: [incoming])) as? [String: Any])
			var items = try #require(response["items"] as? [[String: Any]])
			items[0]["isBodyPruned"] = true
			items[0]["text"] = "Unavailable body"
			response["items"] = items
			await controlled.resolve(first, data: try JSONSerialization.data(withJSONObject: response))
		} else {
			await controlled.resolve(first, data: streamIDsData(ids: ["1"], continuation: nil))
			let contents = await controlled.nextRequest()
			let response: [String: Any] = ["id": feed.id, "updated": 0, "items": [[
				"id": article.readerId, "title": "Updated title", "published": 1_786_272_100,
				"categories": ["user/-/state/com.google/read", "user/-/state/com.google/starred"],
				"content": ["content": placeholder], "isBodyPruned": true,
				"origin": ["streamId": feed.id, "title": "Alpha"],
			]]]
			await controlled.resolve(contents, data: try JSONSerialization.data(withJSONObject: response))
		}
		await loading.value
		for collection in [forYou, feed] {
			let updated = try #require(model.allArticles(for: collection).first)
			#expect(updated.html == article.html)
			#expect(updated.text == article.text)
			#expect(updated.title == "Updated title")
			#expect(updated.isRead && updated.isStarred)
			#expect(updated.isBodyPruned != true)
		}
		#expect(model.allArticles(for: forYou).first?.score == (collectionKind == "for-you" ? 82 : 80))
		let snapshot = try await store.loadSnapshot(accountID: accountID)
		#expect(snapshot.articlesByCollection[forYou.id]?.first?.html == article.html)
		#expect(snapshot.articlesByCollection[feed.id]?.first?.html == article.html)
	}

	@Test(.timeLimit(.minutes(1))) func resetPersonalizationDropsQueuedFeedbackAndRefreshesPendingChangeCount() async throws {
		let controlled = ControlledHTTPClient()
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: controlled, offlineStore: store, offlineSynchronizationEnabled: false)
		let article = makeArticle(id: "queued-before-reset", score: 80)
		model.setArticles([article], for: .forYou)
		let accountID = try #require(model.session?.storageIdentity)
		for type in [EngagementEventType.notInterested, .moreLikeThis] {
			let feedback = Task { await model.recordPreference(type, for: article) }
			let request = await controlled.nextRequest()
			await controlled.resolve(request, statusCode: 500)
			await feedback.value
		}
		let retained = OfflineMutation(id: "retain-star", kind: .setStarred, itemIds: [article.readerId], value: true)
		try await store.enqueue(retained, accountID: accountID)
		await model.refreshOfflineStorageStats()
		#expect(model.offlineStorageStats.pendingMutationCount == 3)
		#expect(model.allArticles(for: .forYou).isEmpty)
		let resetting = Task { await model.resetPersonalization() }
		let reset = await controlled.nextRequest()
		await controlled.resolve(reset)
		let snapshot = await controlled.nextRequest()
		await controlled.resolve(snapshot, data: try personalizationData(topics: []))
		let recommendations = await controlled.nextRequest()
		await controlled.resolve(recommendations, data: try responseData(items: [article]))
		#expect(await resetting.value)
		#expect(model.allArticles(for: .forYou).map(\.id) == [article.id])
		#expect(model.allArticles(for: .forYou).first?.isStarred == true)
		#expect(try await store.pendingMutations(accountID: accountID, limit: 100).map(\.mutation.id) == [retained.id])
		#expect(model.offlineStorageStats.pendingMutationCount == 1)
	}

	@Test(.timeLimit(.minutes(1))) func acknowledgedRejectionCanReturnAfterPersonalizationReset() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled, offlineSynchronizationEnabled: false)
		let article = makeArticle(id: "previously-rejected", score: 80)
		model.setArticles([article], for: .forYou)
		let feedback = Task { await model.recordPreference(.notInterested, for: article) }
		let mutation = await controlled.nextRequest()
		await controlled.resolve(mutation, data: try appliedMutationResponse(for: mutation))
		await feedback.value
		#expect(model.allArticles(for: .forYou).isEmpty)
		let resetting = Task { await model.resetPersonalization() }
		let reset = await controlled.nextRequest()
		await controlled.resolve(reset)
		let snapshot = await controlled.nextRequest()
		await controlled.resolve(snapshot, data: try personalizationData(topics: []))
		let recommendations = await controlled.nextRequest()
		await controlled.resolve(recommendations, data: try responseData(items: [article]))
		#expect(await resetting.value)
		#expect(model.allArticles(for: .forYou).map(\.id) == [article.id])
	}

	@Test(.timeLimit(.minutes(1))) func failedOutboxReadRetainsTheForYouPageAfterQueuedRejection() async throws {
		let controlled = ControlledHTTPClient()
		let store = PausingOfflineLibraryStore()
		let model = try makeModel(httpClient: controlled, offlineStore: store, offlineSynchronizationEnabled: false)
		let collection = ReaderNavigationItem.smart(.forYou, unreadCount: 2)
		let rejected = makeArticle(id: "queued-rejected", score: 80)
		let retained = makeArticle(id: "retained-cache", score: 75)
		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.setArticles([rejected, retained], for: collection)
		let feedback = Task { await model.recordPreference(.notInterested, for: rejected) }
		let mutation = await controlled.nextRequest()
		await controlled.resolve(mutation, statusCode: 500)
		await feedback.value
		await store.failNextPendingMutations()
		let loading = Task { await model.load(collection: collection, force: true) }
		let page = await controlled.nextRequest()
		await controlled.resolve(page, data: try responseData(items: [rejected, retained]))
		await loading.value
		#expect(model.allArticles(for: collection).map(\.id) == [retained.id])
		#expect(model.navigation.item(withID: collection.id)?.unreadCount == 1)
		#expect(model.errorMessage == "Pending story changes are unavailable.")
		let snapshot = try await store.loadSnapshot(accountID: try #require(model.session?.storageIdentity))
		#expect(snapshot.articlesByCollection[collection.id]?.map(\.id) == [retained.id])
	}

	@Test(.timeLimit(.minutes(1))) func oversizedForYouSnapshotFailsWithoutReplacingTheCompleteCache() async throws {
		let controlled = ControlledHTTPClient()
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: controlled, offlineStore: store, offlineSynchronizationEnabled: false)
		let collection = ReaderNavigationItem.smart(.forYou, unreadCount: 1)
		let cached = makeArticle(id: "complete-existing-cache", score: 80)
		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.setArticles([cached], for: collection)
		let accountID = try #require(model.session?.storageIdentity)
		try await store.saveArticles([cached], collectionID: collection.id, accountID: accountID)
		let loading = Task { await model.load(collection: collection, force: true) }
		// A continuation after page 22 advertises an invalid 1101st candidate.
		for page in 0..<22 {
			let request = await controlled.nextRequest()
			let articles = (0..<50).map { makeArticle(id: "page-\(page)-story-\($0)", score: 80) }
			await controlled.resolve(request, data: try responseData(items: articles, continuation: "page-\(page + 1)"))
		}
		await loading.value
		#expect(await controlled.requestCount() == 22)
		#expect(model.allArticles(for: collection).map(\.id) == [cached.id])
		#expect(model.navigation.item(withID: collection.id)?.unreadCount == 1)
		#expect(model.errorMessage != nil)
		let snapshot = try await store.loadSnapshot(accountID: accountID)
		#expect(snapshot.articlesByCollection[collection.id]?.map(\.id) == [cached.id])
	}

	@Test(.timeLimit(.minutes(1))) func repeatedForYouSnapshotExpiryPreservesTheVisibleAndDurableCache() async throws {
		let controlled = ControlledHTTPClient()
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: controlled, offlineStore: store, offlineSynchronizationEnabled: false)
		let collection = ReaderNavigationItem.smart(.forYou, unreadCount: 1)
		let cached = makeArticle(id: "previous-complete-cache", score: 80)
		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.setArticles([cached], for: collection)
		let accountID = try #require(model.session?.storageIdentity)
		try await store.saveArticles([cached], collectionID: collection.id, accountID: accountID)
		let loading = Task { await model.load(collection: collection, force: true) }
		for attempt in 0..<2 {
			let first = await controlled.nextRequest()
			await controlled.resolve(first, data: try responseData(items: [makeArticle(id: "partial-\(attempt)")], continuation: "next-\(attempt)"))
			let second = await controlled.nextRequest()
			await controlled.resolve(second, data: Data(#"{"code":"recommendation_continuation_expired"}"#.utf8), statusCode: 410)
		}
		await loading.value
		#expect(await controlled.requestCount() == 4)
		#expect(model.allArticles(for: collection).map(\.id) == [cached.id])
		#expect(model.navigation.item(withID: collection.id)?.unreadCount == 1)
		#expect(model.errorMessage != nil)
		let snapshot = try await store.loadSnapshot(accountID: accountID)
		#expect(snapshot.articlesByCollection[collection.id]?.map(\.id) == [cached.id])
	}

	@Test func forYouCanonicalOrderSurvivesCrossCollectionRefreshWithStableArticleIDs() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled, offlineSynchronizationEnabled: false)
		let forYou = ReaderNavigationItem.smart(.forYou)
		let feed = ReaderNavigationItem(
			id: "feed/7",
			title: "Alpha",
			streamID: "feed/7",
			kind: .feed,
			unreadCount: 1,
			parentID: nil,
			feedKey: "feed/7",
			iconURL: nil,
			smartSection: nil,
		)
		let firstReaderID = "tag:google.com,2005:reader/item/0000000000000001"
		let secondReaderID = "tag:google.com,2005:reader/item/0000000000000002"
		let first = makeArticle(
			id: "uuid-first",
			score: 91,
			feedKey: "feed/7",
			readerId: firstReaderID,
			receivedDate: Date(timeIntervalSince1970: 1_786_272_100),
			html: "<p>Original first body</p>",
		)
		let second = makeArticle(
			id: "uuid-second",
			score: 10,
			feedKey: "feed/7",
			readerId: secondReaderID,
			receivedDate: Date(timeIntervalSince1970: 1_786_272_200),
		)
		model.setArticles([first, second], for: forYou)
		model.setArticles([], for: feed)

		let load = Task { await model.load(collection: feed, force: true) }
		let ids = await controlled.nextRequest()
		#expect(ids.request.url?.path == "/reader/api/0/stream/items/ids")
		await controlled.resolve(ids, data: streamIDsData(ids: ["1"], continuation: nil))
		let contents = await controlled.nextRequest()
		#expect(contents.request.url?.path == "/reader/api/0/stream/items/contents")
		await controlled.resolve(
			contents,
			data: Data("""
			{"id":"feed/7","updated":0,"items":[{"id":"\(firstReaderID)","categories":[],"title":"Revised first","published":1786272100,"summary":{"content":"<p>Revised first body</p>"},"content":{"content":"<p>Revised first body</p>"},"alternate":[],"origin":{"streamId":"feed/7","title":"Alpha","htmlUrl":"https://example.com"}}]}
			""".utf8),
		)
		await load.value

		let refreshedForYou = try #require(model.allArticles(for: forYou).first(where: { $0.readerId == firstReaderID }))
		#expect(refreshedForYou.id == first.id)
		#expect(refreshedForYou.html == "<p>Revised first body</p>")
		#expect(refreshedForYou.score == first.score)
		#expect(model.allArticles(for: forYou).map(\.id) == [first.id, second.id])

		model.setSortOrder(.newest, for: forYou)
		#expect(model.allArticles(for: forYou).map(\.id) == [second.id, first.id])
		model.setSortOrder(.recommended, for: forYou)
		#expect(model.allArticles(for: forYou).map(\.id) == [first.id, second.id])
		#expect(model.allArticles(for: forYou).map(\.score) == [first.score, second.score])
	}

	@Test func acknowledgedReadAndStarEditsSurviveAStaleHeldCollectionResponse() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled, offlineSynchronizationEnabled: false)
		let collection = ReaderNavigationItem.smart(.forYou)
		let article = makeArticle(id: "edited", isRead: false)
		model.setArticles([article], for: collection)

		let load = Task { await model.load(collection: collection, force: true) }
		let staleResponse = await controlled.nextRequest()

		let read = Task { await model.setRead(article, read: true) }
		let readRequest = await controlled.nextRequest()
		await controlled.resolve(readRequest, data: try appliedMutationResponse(for: readRequest))
		await read.value

		let starred = Task { await model.setStarred(article, starred: true) }
		let starredRequest = await controlled.nextRequest()
		await controlled.resolve(starredRequest, data: try appliedMutationResponse(for: starredRequest))
		await starred.value

		await controlled.resolve(staleResponse, data: try responseData(items: [article]))
		await load.value

		let current = try #require(model.allArticles(for: collection).first)
		#expect(current.isRead)
		#expect(current.isStarred)
	}

	@Test func unrelatedCollectionMutationDoesNotSuppressAConcurrentRemoteStatusUpdate() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled, offlineSynchronizationEnabled: false)
		let forYou = ReaderNavigationItem.smart(.forYou)
		let starred = ReaderNavigationItem.smart(.starred)
		let target = makeArticle(id: "remote-status", isRead: false)
		let unrelated = makeArticle(id: "unrelated", isRead: false)
		model.setArticles([target], for: forYou)

		let load = Task { await model.load(collection: forYou, force: true) }
		let request = await controlled.nextRequest()
		model.setArticles([unrelated], for: starred)
		let remoteUpdate = Recommendation(
			id: target.id,
			readerId: target.readerId,
			feedKey: target.feedKey,
			source: target.source,
			title: target.title,
			html: target.html,
			text: target.text,
			originalURL: target.originalURL,
			receivedAt: target.receivedAt,
			isRead: true,
			isStarred: target.isStarred,
			score: target.score,
			confidence: target.confidence,
			sampleCount: target.sampleCount,
			explanation: target.explanation,
			learningState: target.learningState,
		)
		await controlled.resolve(request, data: try responseData(items: [remoteUpdate]))
		await load.value

		#expect(model.allArticles(for: forYou).first?.isRead == true)
	}

	@Test func targetedRefreshPreservesAnotherCollectionPaginationAndOlderPages() async throws {
		let client = PaginationHTTPClient()
		let model = try makeModel(httpClient: client, offlineSynchronizationEnabled: false)
		let first = makePaginationCollection()
		let second = ReaderNavigationItem(
			id: "user/-/label/Other",
			title: "Other",
			streamID: first.streamID,
			kind: .folder,
			unreadCount: 3,
			parentID: nil,
			feedKey: nil,
			iconURL: nil,
			smartSection: nil,
		)
		model.setNavigation(ReaderNavigationState(items: [first, second]))

		await model.load(collection: first)
		await model.loadMore(collection: first)
		await model.load(collection: second)
		#expect(model.canLoadMore(collection: second))
		#expect(model.allArticles(for: first).map(\.id) == ["newest", "middle", "older"])

		await model.refresh(collection: first)

		#expect(model.allArticles(for: first).map(\.id) == ["newest", "middle", "older"])
		#expect(model.canLoadMore(collection: second))
		#expect(model.allArticles(for: second).map(\.id) == ["newest", "middle"])
	}

	@Test func lifecycleReconnectRetriesAfterARecentFailure() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled, offlineSynchronizationEnabled: false)
		model.configurePlatformServices()
		model.setApplicationActive(true)

		let firstAttempt = Task { await model.refreshForLifecycle() }
		let failedRequest = await controlled.nextRequest()
		await controlled.fail(failedRequest, with: URLError(.notConnectedToInternet))
		let retryAttempt = await controlled.nextRequest()
		await controlled.fail(retryAttempt, with: URLError(.notConnectedToInternet))
		await firstAttempt.value
		#expect(model.isOffline)

		let restored = Task {
			await BackgroundRefreshManager.shared.pathChangeHandler?()
		}
		let retryRequest = await controlled.nextRequest()
		await controlled.resolve(retryRequest, data: try responseData(items: [makeArticle(id: "after-reconnect")]))
		await restored.value

		#expect(model.isOffline == false)
		#expect(model.allArticles(for: .smart(.forYou)).map(\.id) == ["after-reconnect"])
	}

	@Test(.timeLimit(.minutes(1)), arguments: [false, true])
	func obsoleteWidgetPreparationCannotOverwriteANewerSnapshotOrSignOut(disconnect: Bool) async throws {
		let gate = TestPreparationGate()
		var written: [PigeonWidgetSnapshot] = []
		let model = try makeModel(
			httpClient: MockHTTPClient(shouldFail: true), offlineSynchronizationEnabled: false,
			prepareWidgetSnapshot: { input in
				let prepared = await WidgetSnapshotBuilder.prepare(input)
				await gate.pauseFirst()
				return prepared
			},
			saveWidgetSnapshot: { written.append($0) },
		)
		model.setArticles([makeArticle(id: "old-account-story")], for: .forYou)
		let first = Task { await model.writeWidgetSnapshotOffMain() }
		await gate.waitUntilPaused()
		if disconnect {
			model.disconnect()
			#expect(model.session == nil)
		} else {
			model.setArticles([makeArticle(id: "newer-story")], for: .forYou)
			await model.writeWidgetSnapshotOffMain()
		}
		let current = try #require(written.last)
		#expect(current.recent.map(\.id) == (disconnect ? [] : ["newer-story"]))
		let committedCount = written.count
		await gate.release()
		_ = await first.value
		#expect(written.count == committedCount)
		#expect(written.last == current)
	}

	@Test func scenePhaseBackgroundRequestsABackgroundTaskAndDoesNotRefresh() async throws {
		let previousSnapshot = PigeonWidgetSnapshot.load()
		defer { previousSnapshot.save() }

		let runner = RecordingSceneBackgroundTaskRunner()
		let controlled = ControlledHTTPClient()
		let model = try makeModel(
			httpClient: controlled,
			offlineSynchronizationEnabled: false,
			sceneBackgroundTasks: runner,
		)
		model.setArticles([makeArticle(id: "scene-flush-recent", receivedAt: 1_786_272_200)], for: .unread)

		model.handleScenePhase(.background)

		#expect(runner.beginCount == 1)
		#expect(runner.names == ["pigeon.scene-background-flush"])
		#expect(await controlled.requestCount() == 0)

		await model.waitForSceneBackgroundFlush()

		#expect(runner.endCount == 1)
		#expect(PigeonWidgetSnapshot.load().recent.map(\.id).contains("scene-flush-recent"))
	}

	@Test(.timeLimit(.minutes(1)), arguments: [false, true])
	func obsoleteSceneFlushCompletionAndExpirationDoNotEndTheNextGrant(expirationFirst: Bool) async throws {
		let firstGate = TestPreparationGate()
		let secondGate = TestPreparationGate()
		let runner = RecordingSceneBackgroundTaskRunner()
		let model = try makeModel(
			httpClient: ControlledHTTPClient(),
			offlineSynchronizationEnabled: false,
			sceneBackgroundTasks: runner,
			prepareWidgetSnapshot: { input in
				let prepared = await WidgetSnapshotBuilder.prepare(input)
				if await firstGate.pauseFirst() == false {
					await secondGate.pauseFirst()
				}
				return prepared
			},
			saveWidgetSnapshot: { _ in },
		)
		model.handleScenePhase(.background)
		await firstGate.waitUntilPaused()
		var firstWaitStarted = false
		let firstCompletion = Task { @MainActor in
			firstWaitStarted = true
			await model.waitForSceneBackgroundFlush()
		}
		while firstWaitStarted == false { await Task.yield() }
		let firstID = SceneBackgroundTaskID(rawValue: 1)
		let secondID = SceneBackgroundTaskID(rawValue: 2)
		runner.expire(firstID)
		#expect(runner.endedIDs == [firstID])

		model.handleScenePhase(.background)
		await secondGate.waitUntilPaused()
		#expect(runner.beginCount == 2)
		if expirationFirst {
			runner.expire(firstID)
			#expect(runner.endedIDs == [firstID])
		}
		await firstGate.release()
		await firstCompletion.value
		#expect(runner.endedIDs == [firstID])

		runner.expire(firstID)
		#expect(runner.endedIDs == [firstID])
		await secondGate.release()
		await model.waitForSceneBackgroundFlush()
		#expect(await secondGate.wasCancelled == false)
		#expect(runner.endedIDs == [firstID, secondID])
	}

	@Test func scenePhaseInactiveStaysCheapAndDoesNotFlush() async throws {
		let runner = RecordingSceneBackgroundTaskRunner()
		let model = try makeModel(
			httpClient: ControlledHTTPClient(),
			offlineSynchronizationEnabled: false,
			sceneBackgroundTasks: runner,
		)

		model.handleScenePhase(.inactive)

		#expect(runner.beginCount == 0)
		await model.waitForSceneBackgroundFlush()
		#expect(runner.endCount == 0)
	}

	@Test func scenePhaseActiveStartsLifecycleRefreshWithoutABackgroundTask() async throws {
		let runner = RecordingSceneBackgroundTaskRunner()
		let controlled = ControlledHTTPClient()
		let model = try makeModel(
			httpClient: controlled,
			offlineSynchronizationEnabled: false,
			sceneBackgroundTasks: runner,
		)
		model.configurePlatformServices()
		model.handleScenePhase(.active)

		#expect(runner.beginCount == 0)
		let request = await controlled.nextRequest()
		await controlled.resolve(request, data: try responseData(items: [makeArticle(id: "after-active")]))
		#expect(request.request.url?.path.isEmpty == false)
	}

	@Test(.timeLimit(.minutes(1)))
	func lifecycleJoiningAPublishedLoadKeepsTheLibraryOnlineAndRefreshesCachedFolders() async throws {
		let fixture = try await makeCachedFolderFixture(token: "lifecycle-shared-publication")
		let client = StartupHTTPClient(
			subscriptionsData: try subscriptionsData([fixture.subscription]),
			recommendationsData: try responseData(items: [makeArticle(id: "live-for-you")]),
			folderItemIDs: ["live-folder"],
		)
		let gate = TestPreparationGate()
		let model = try makeModel(
			httpClient: client, session: fixture.session, offlineStore: fixture.store,
			offlineSynchronizationEnabled: false,
			prepareWidgetSnapshot: { input in
				let snapshot = await WidgetSnapshotBuilder.prepare(input)
				await gate.pauseFirst()
				return snapshot
			},
			saveWidgetSnapshot: { _ in },
		)
		model.setNavigation(ReaderNavigationState(items: [.smart(.forYou), fixture.folder]))
		model.setArticles([fixture.cachedArticle], for: fixture.folder)
		model.setApplicationActive(true)
		let firstLoad = Task { await model.load(section: .forYou, force: true) }
		await gate.waitUntilPaused()
		#expect(model.allArticles(for: .smart(.forYou)).map(\.id) == ["live-for-you"])

		var lifecycleStarted = false
		let lifecycle = Task { @MainActor in
			lifecycleStarted = true
			await model.performLifecycleRefresh(accountID: fixture.session.storageIdentity)
		}
		// With offline sync disabled, this same-actor entry reaches the shared
		// load's suspension before another main-actor task can release its gate.
		while lifecycleStarted == false { await Task.yield() }
		await gate.release()
		await firstLoad.value
		await lifecycle.value
		#expect(model.isOffline == false)

		model.select(item: fixture.folder)
		await model.loadForDisplay(collection: fixture.folder)
		#expect(await client.folderPageRequestCount() == 1)
		#expect(model.allArticles(for: fixture.folder).contains { $0.id == "live-folder" })
	}

	@Test func failedLifecycleLoadStillMarksTheCachedLibraryOffline() async throws {
		let model = try makeModel(httpClient: MockHTTPClient(shouldFail: true), offlineSynchronizationEnabled: false)
		model.setArticles([makeArticle(id: "cached-for-you")], for: .forYou)
		model.setApplicationActive(true)
		let accountID = try #require(model.session?.storageIdentity)
		await model.performLifecycleRefresh(accountID: accountID)
		#expect(model.isOffline)
		#expect(model.allArticles(for: .smart(.forYou)).map(\.id) == ["cached-for-you"])
	}

	@Test func lifecycleRefreshDoesNotMarkAClosedAccountOfflineAfterAHeldLoad() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled, offlineSynchronizationEnabled: false)
		model.configurePlatformServices()
		model.setApplicationActive(true)

		let refresh = Task { await model.refreshForLifecycle() }
		let request = await controlled.nextRequest()
		model.disconnect()
		await controlled.resolve(request, data: try responseData(items: [makeArticle(id: "stale-account")]))
		await refresh.value

		#expect(model.isOffline == false)
		#expect(model.errorMessage == nil)
		#expect(model.allArticles(for: .smart(.forYou)).isEmpty)
	}

	@Test func refreshKeepsAnOpenArticleWhenAStatusChangeRemovesItsUnreadRow() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled, offlineSynchronizationEnabled: false)
		let collection = ReaderNavigationItem.smart(.forYou)
		let article = makeArticle(id: "open-unread", isRead: false)
		model.setArticles([article], for: collection)
		model.select(item: collection)
		model.select(article: article)
		model.articleFilter = .unread

		let load = Task { await model.load(collection: collection, force: true) }
		let request = await controlled.nextRequest()
		let readArticle = Recommendation(
			id: article.id,
			readerId: article.readerId,
			feedKey: article.feedKey,
			source: article.source,
			title: article.title,
			html: article.html,
			text: article.text,
			originalURL: article.originalURL,
			receivedAt: article.receivedAt,
			isRead: true,
			isStarred: article.isStarred,
			score: article.score,
			confidence: article.confidence,
			sampleCount: article.sampleCount,
			explanation: article.explanation,
			learningState: article.learningState,
		)
		await controlled.resolve(request, data: try responseData(items: [readArticle]))
		await load.value

		#expect(model.articles(for: collection).isEmpty)
		#expect(model.selectedArticleID == article.id)
		#expect(model.selectedArticle?.isRead == true)
		#expect(model.preferredCompactColumn == .detail)
	}

	@Test func filteredBulkReadUsesRecommendedServerOrderForDisplayedBoundary() async throws {
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(
			httpClient: MockHTTPClient(statusCode: 500),
			offlineStore: store,
		)
		let collection = ReaderNavigationItem.smart(.forYou, unreadCount: 2)
		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.select(item: collection)

		// Recommended preserves the server's order even when recency and score
		// would put the boundary story first under an explicit local sort.
		let above = makeArticle(id: "recommended-above", receivedAt: 1_786_272_100, score: 10)
		let boundary = makeArticle(id: "recommended-boundary", receivedAt: 1_786_272_200, score: 90)
		model.setArticles([above, boundary], for: collection)
		model.select(article: boundary)
		model.articleFilter = .unread

		await model.markStoriesAboveAsRead(boundary, in: collection)

		#expect(model.allArticles(for: collection).first(where: { $0.id == above.id })?.isRead == true)
		#expect(model.allArticles(for: collection).first(where: { $0.id == boundary.id })?.isRead == false)
		#expect(model.articles(for: collection).map(\.id) == [boundary.id])
		#expect(model.selectedArticleID == boundary.id)
		#expect(model.offlineStorageStats.pendingMutationCount == 1)
		let requests = try await store.pendingMutations(
			accountID: try #require(model.session).storageIdentity,
			limit: 10,
		)
		#expect(requests.first?.mutation.itemIds == [above.readerId])
	}

	@Test func markOlderThanDuringFilteredSearchIgnoresHiddenUnreadHits() async throws {
		let mock = MockHTTPClient()
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: mock, offlineStore: store)
		let collection = ReaderNavigationItem.smart(.forYou, unreadCount: 1)
		let accountID = try #require(model.session?.storageIdentity)
		let cutoff = Date(timeIntervalSince1970: 1_786_272_150)
		let hiddenUnread = makeArticle(id: "hidden-unread", receivedAt: 1_786_272_100, title: "Newsletter unread")
		let visibleRead = makeArticle(id: "visible-read", isRead: true, receivedAt: 1_786_272_050, title: "Newsletter read")

		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.select(item: collection)
		model.setArticles([hiddenUnread, visibleRead], for: collection)
		try await store.saveArticles([hiddenUnread, visibleRead], collectionID: collection.id, accountID: accountID)
		model.articleFilter = .read
		await model.searchArticles(query: "Newsletter", scope: .collection, in: collection)

		#expect(model.displayedSearchResults.map(\.id) == [visibleRead.id])
		#expect(model.canMarkStoriesOlderThan(cutoff, in: collection) == false)
		await model.markStoriesOlderThan(cutoff, in: collection)

		#expect(model.allArticles(for: collection).first(where: { $0.id == hiddenUnread.id })?.isRead == false)
		#expect(editTagReaderIDs(from: await mock.requests()).isEmpty)
	}

	@Test func markOlderThanDuringCollectionSearchMarksVisibleHitsNotHiddenNeighbors() async throws {
		let mock = MockHTTPClient()
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: mock, offlineStore: store)
		let collection = ReaderNavigationItem.smart(.forYou, unreadCount: 4)
		let accountID = try #require(model.session?.storageIdentity)
		let cutoff = Date(timeIntervalSince1970: 1_786_272_150)
		let olderVisible = makeArticle(
			id: "older-visible",
			receivedAt: 1_786_272_100,
			title: "Newsletter morning",
		)
		let olderHidden = makeArticle(
			id: "older-hidden",
			receivedAt: 1_786_272_050,
			title: "Weather brief",
		)
		let newerVisible = makeArticle(
			id: "newer-visible",
			receivedAt: 1_786_272_200,
			title: "Newsletter evening",
		)
		let olderReadHit = makeArticle(
			id: "older-read-hit",
			isRead: true,
			receivedAt: 1_786_272_000,
			title: "Newsletter recap",
		)

		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.select(item: collection)
		model.setSortOrder(.newest, for: collection)
		model.setArticles([newerVisible, olderVisible, olderHidden, olderReadHit], for: collection)
		try await store.saveArticles(
			[newerVisible, olderVisible, olderHidden, olderReadHit],
			collectionID: collection.id,
			accountID: accountID,
		)
		model.articleFilter = .all

		await model.searchArticles(query: "Newsletter", scope: .collection, in: collection)
		#expect(model.searchResults.map(\.id) == [newerVisible.id, olderVisible.id, olderReadHit.id])
		#expect(model.canMarkStoriesOlderThan(cutoff, in: collection))

		await model.markStoriesOlderThan(cutoff, in: collection)

		#expect(model.allArticles(for: collection).first(where: { $0.id == olderVisible.id })?.isRead == true)
		#expect(model.allArticles(for: collection).first(where: { $0.id == olderHidden.id })?.isRead == false)
		#expect(model.allArticles(for: collection).first(where: { $0.id == newerVisible.id })?.isRead == false)
		#expect(model.allArticles(for: collection).first(where: { $0.id == olderReadHit.id })?.isRead == true)
		#expect(Set(editTagReaderIDs(from: await mock.requests())) == Set([olderVisible.readerId]))
	}

	@Test func canMarkOlderThanDuringSearchIgnoresHiddenOlderNeighbors() async throws {
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: MockHTTPClient(), offlineStore: store)
		let collection = ReaderNavigationItem.smart(.forYou, unreadCount: 2)
		let accountID = try #require(model.session?.storageIdentity)
		let cutoff = Date(timeIntervalSince1970: 1_786_272_150)
		let newerHit = makeArticle(
			id: "newer-hit",
			receivedAt: 1_786_272_200,
			title: "Newsletter morning",
		)
		let olderHidden = makeArticle(
			id: "older-hidden",
			receivedAt: 1_786_272_100,
			title: "Weather brief",
		)

		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.select(item: collection)
		model.setArticles([newerHit, olderHidden], for: collection)
		try await store.saveArticles([newerHit, olderHidden], collectionID: collection.id, accountID: accountID)

		#expect(model.canMarkStoriesOlderThan(cutoff, in: collection))
		await model.searchArticles(query: "Newsletter", scope: .collection, in: collection)
		#expect(model.searchResults.map(\.id) == [newerHit.id])
		#expect(model.canMarkStoriesOlderThan(cutoff, in: collection) == false)
	}

	@Test func markOlderThanDuringLibrarySearchMarksHitsMissingFromTheOpenList() async throws {
		let mock = MockHTTPClient()
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: mock, offlineStore: store)
		let forYou = ReaderNavigationItem.smart(.forYou, unreadCount: 2)
		let unread = ReaderNavigationItem.smart(.unread, unreadCount: 1)
		let accountID = try #require(model.session?.storageIdentity)
		let cutoff = Date(timeIntervalSince1970: 1_786_272_150)
		let forYouUnrelatedOlder = makeArticle(
			id: "for-you-unrelated-older",
			receivedAt: 1_786_272_050,
			title: "Weather brief",
		)
		let libraryHitOlder = makeArticle(
			id: "library-hit-older",
			receivedAt: 1_786_272_100,
			title: "Newsletter extra",
		)
		let forYouHitNewer = makeArticle(
			id: "for-you-hit-newer",
			receivedAt: 1_786_272_200,
			title: "Newsletter noon",
		)

		model.setNavigation(ReaderNavigationState(items: [forYou, unread]))
		model.select(item: forYou)
		model.setSortOrder(.newest, for: forYou)
		model.setArticles([forYouUnrelatedOlder, forYouHitNewer], for: forYou)
		model.setArticles([libraryHitOlder], for: unread)
		try await store.saveArticles([forYouUnrelatedOlder, forYouHitNewer], collectionID: forYou.id, accountID: accountID)
		try await store.saveArticles([libraryHitOlder], collectionID: unread.id, accountID: accountID)
		model.articleFilter = .all

		await model.searchArticles(query: "Newsletter", scope: .library, in: forYou)
		#expect(model.searchResults.map(\.id) == [forYouHitNewer.id, libraryHitOlder.id])
		#expect(model.canMarkStoriesOlderThan(cutoff, in: forYou))

		await model.markStoriesOlderThan(cutoff, in: forYou)

		#expect(model.allArticles(for: unread).contains(where: { $0.id == libraryHitOlder.id }) == false)
		#expect(model.allArticles(for: forYou).first(where: { $0.id == forYouHitNewer.id })?.isRead == false)
		#expect(model.allArticles(for: forYou).first(where: { $0.id == forYouUnrelatedOlder.id })?.isRead == false)
		#expect(Set(editTagReaderIDs(from: await mock.requests())) == Set([libraryHitOlder.readerId]))
	}

	@Test func markOlderThanAfterClearingSearchUsesTheCollectionCacheAgain() async throws {
		let mock = MockHTTPClient()
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: mock, offlineStore: store)
		let collection = ReaderNavigationItem.smart(.forYou, unreadCount: 2)
		let accountID = try #require(model.session?.storageIdentity)
		let cutoff = Date(timeIntervalSince1970: 1_786_272_150)
		let olderVisible = makeArticle(
			id: "older-visible",
			receivedAt: 1_786_272_100,
			title: "Newsletter morning",
		)
		let olderHidden = makeArticle(
			id: "older-hidden",
			receivedAt: 1_786_272_050,
			title: "Weather brief",
		)

		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.select(item: collection)
		model.setArticles([olderVisible, olderHidden], for: collection)
		try await store.saveArticles([olderVisible, olderHidden], collectionID: collection.id, accountID: accountID)

		await model.searchArticles(query: "Newsletter", scope: .collection, in: collection)
		#expect(model.searchResults.map(\.id) == [olderVisible.id])
		model.clearArticleSearch()
		#expect(model.canMarkStoriesOlderThan(cutoff, in: collection))

		await model.markStoriesOlderThan(cutoff, in: collection)

		#expect(model.allArticles(for: collection).allSatisfy { $0.isRead })
		#expect(Set(editTagReaderIDs(from: await mock.requests())) == Set([olderVisible.readerId, olderHidden.readerId]))
	}

		@Test func widgetSnapshotCountsAllStarredStoriesNotOnlyTheUnreadBadge() throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let unread = ReaderNavigationItem.smart(.unread, unreadCount: 4)
		let starred = ReaderNavigationItem.smart(.starred, unreadCount: 1)
		model.setNavigation(ReaderNavigationState(items: [unread, starred]))

		var unreadStarred = makeArticle(id: "unread-starred")
		unreadStarred.isStarred = true
		var readStarred = makeArticle(id: "read-starred", isRead: true)
		readStarred.isStarred = true
		let unreadPlain = makeArticle(id: "unread-plain")
		model.setArticles([unreadStarred, readStarred], for: .starred)
		model.setArticles([unreadStarred, unreadPlain], for: .unread)

		let snapshot = model.writeWidgetSnapshot()

		#expect(snapshot.unreadCount == 4)
		#expect(snapshot.starredCount == 2)
		#expect(model.navigation.item(withID: ReaderSection.starred.rawValue)?.unreadCount == 1)
	}

	@Test func widgetSnapshotUsesTheStarredUnreadBadgeBeforeAnyStarredRowsAreCached() throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		model.setNavigation(
			ReaderNavigationState(items: [
				.smart(.unread, unreadCount: 6),
				.smart(.starred, unreadCount: 3),
			]),
		)

		let snapshot = model.writeWidgetSnapshot()

		#expect(snapshot.unreadCount == 6)
		#expect(snapshot.starredCount == 3)
	}

	@Test func widgetSnapshotUsesTheStarredUnreadBadgeWhenTheCachedPageIsEmpty() throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		model.setNavigation(
			ReaderNavigationState(items: [
				.smart(.unread, unreadCount: 6),
				.smart(.starred, unreadCount: 3),
			]),
		)
		model.setArticles([], for: .starred)

		let snapshot = model.writeWidgetSnapshot()

		#expect(snapshot.starredCount == 3)
	}

	@Test func widgetStarredCountDoesNotTreatAPartialPageAsTheTotal() {
		#expect(
			WidgetStarredCountResolver.resolve(
				cachedCount: 30,
				knownStarredCount: 30,
				unreadBadge: 40,
				previousTotal: nil,
				hasMore: true,
			) == 40,
		)
	}

	@Test func widgetStarredCountRetainsReadStoriesBeyondThePartialPage() {
		#expect(
			WidgetStarredCountResolver.resolve(
				cachedCount: 2,
				knownStarredCount: 2,
				unreadBadge: 1,
				previousTotal: 4,
				hasMore: true,
			) == 4,
		)
	}

	@Test func widgetSnapshotCountsReadStarredStoriesFromOtherListsWhenStarredIsUnloaded() throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		model.setNavigation(
			ReaderNavigationState(items: [
				.smart(.unread, unreadCount: 1),
				.smart(.starred, unreadCount: 0),
				.smart(.today, unreadCount: 0),
			]),
		)

		var readStarred = makeArticle(id: "saved-and-read", isRead: true)
		readStarred.isStarred = true
		model.setArticles([readStarred], for: .today)

		let snapshot = model.writeWidgetSnapshot()

		#expect(snapshot.starredCount == 1)
	}

		@Test func clearOfflineArticlesRefreshesStaleWidgetRows() async throws {
		let previousSnapshot = PigeonWidgetSnapshot.load()
		defer { previousSnapshot.save() }

		let session = try makeSession(token: "clear-offline-widgets")
		let store = OfflineLibraryStore.inMemory()
		let forYou = ReaderNavigationItem.smart(.forYou, unreadCount: 1)
		let recent = makeArticle(id: "widget-recent", receivedAt: 1_786_272_200)
		let recommended = makeArticle(id: "widget-for-you", receivedAt: 1_786_272_100)
		try await store.saveNavigation(ReaderNavigationState(items: [forYou]), accountID: session.storageIdentity)
		try await store.saveArticles([recommended], collectionID: forYou.id, accountID: session.storageIdentity)

		let model = try makeModel(httpClient: MockHTTPClient(), session: session, offlineStore: store)
		model.setArticles([recent], for: .unread)
		model.setArticles([recommended], for: .forYou)
		model.select(article: recommended)
		model.writeWidgetSnapshot()

		let before = PigeonWidgetSnapshot.load()
		#expect(before.recent.map(\.id).contains("widget-recent"))
		#expect(before.forYou.map(\.id) == ["widget-for-you"])
		#expect(model.selectedArticleID == recommended.id)
		#expect(model.preferredCompactColumn == .detail)

		await model.clearOfflineArticles()

		#expect(model.allArticles(for: .forYou).isEmpty)
		#expect(model.allArticles(for: .unread).isEmpty)
		#expect(model.selectedArticleID == nil)
		#expect(model.preferredCompactColumn == .content)
		let after = PigeonWidgetSnapshot.load()
		#expect(after.recent.isEmpty)
		#expect(after.forYou.isEmpty)
		}

	@Test func sidebarFilterRestoresCollectionsAndKeepsUnreadSmartViewVisible() throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let workFolderID = "user/-/label/Work"
		let emptyFolderID = "user/-/label/Empty"
		let state = ReaderNavigationCatalog.make(
			subscriptions: [
				ReaderSubscription(id: "feed/1", title: "Unread folder feed", categories: [ReaderSubscriptionCategory(id: workFolderID, label: "Work")], url: "https://pigeon.test/feed/work-unread"),
				ReaderSubscription(id: "feed/2", title: "Read folder feed", categories: [ReaderSubscriptionCategory(id: workFolderID, label: "Work")], url: "https://pigeon.test/feed/work-read"),
				ReaderSubscription(id: "feed/3", title: "Empty folder feed", categories: [ReaderSubscriptionCategory(id: emptyFolderID, label: "Empty")], url: "https://pigeon.test/feed/empty"),
				ReaderSubscription(id: "feed/4", title: "Unread uncategorized feed", categories: [], url: "https://pigeon.test/feed/unread"),
				ReaderSubscription(id: "feed/5", title: "Read uncategorized feed", categories: [], url: "https://pigeon.test/feed/read"),
			],
			unreadCounts: [
				ReaderUnreadCount(id: "feed/1", count: 2),
				ReaderUnreadCount(id: "feed/2", count: 0),
				ReaderUnreadCount(id: "feed/3", count: 0),
				ReaderUnreadCount(id: "feed/4", count: 1),
				ReaderUnreadCount(id: "feed/5", count: 0),
				ReaderUnreadCount(id: workFolderID, count: 2),
				ReaderUnreadCount(id: emptyFolderID, count: 0),
			],
			smartCounts: ReaderNavigationSmartCounts(forYou: 0, today: 0, unread: 3, starred: 0),
		)
		model.setNavigation(state)

		let workFolder = try #require(model.folderNavigationItems.first(where: { $0.id == workFolderID }))
		#expect(model.smartNavigationItems.count == ReaderSection.allCases.count)
		#expect(model.smartNavigationItems.contains(where: { $0.smartSection == .unread }))
		#expect(model.visibleSmartNavigationItems.contains(where: { $0.smartSection == .unread }))
		#expect(model.visibleFolderNavigationItems.map(\.id) == [emptyFolderID, workFolderID])
		#expect(model.visibleFeedNavigationItems(in: workFolder).map(\.title) == ["Read folder feed", "Unread folder feed"])
		#expect(model.visibleUncategorizedFeedNavigationItems.map(\.title) == ["Read uncategorized feed", "Unread uncategorized feed"])

		model.sidebarFilter = .unread
		#expect(model.visibleFolderNavigationItems.map(\.id) == [workFolderID])
		#expect(model.visibleFeedNavigationItems(in: workFolder).map(\.title) == ["Unread folder feed"])
		#expect(model.visibleUncategorizedFeedNavigationItems.map(\.title) == ["Unread uncategorized feed"])

		model.sidebarFilter = .all
		#expect(model.visibleFolderNavigationItems.map(\.id) == [emptyFolderID, workFolderID])
		#expect(model.visibleFeedNavigationItems(in: workFolder).map(\.title) == ["Read folder feed", "Unread folder feed"])
		#expect(model.visibleUncategorizedFeedNavigationItems.map(\.title) == ["Read uncategorized feed", "Unread uncategorized feed"])
	}

	@Test func markAboveDuringFilteredSearchIgnoresHiddenUnreadHits() async throws {
		let mock = MockHTTPClient()
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: mock, offlineStore: store)
		let collection = ReaderNavigationItem.smart(.today, unreadCount: 1)
		let accountID = try #require(model.session?.storageIdentity)
		let day = ReaderLocalDayBounds.localDay(containing: .now).start
		let hiddenUnread = makeArticle(id: "hidden-unread", receivedDate: day.addingTimeInterval(300), title: "Newsletter unread")
		let visibleReadBoundary = makeArticle(id: "read-boundary", isRead: true, receivedDate: day.addingTimeInterval(200), title: "Newsletter read")

		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.select(item: collection)
		model.setArticles([hiddenUnread, visibleReadBoundary], for: collection)
		try await store.saveArticles([hiddenUnread, visibleReadBoundary], collectionID: collection.id, accountID: accountID)
		model.articleFilter = .read
		await model.searchArticles(query: "Newsletter", scope: .collection, in: collection)

		#expect(model.searchResults.map(\.id) == [hiddenUnread.id, visibleReadBoundary.id])
		#expect(model.displayedSearchResults.map(\.id) == [visibleReadBoundary.id])
		await model.markStoriesAboveAsRead(visibleReadBoundary, in: collection)

		#expect(model.allArticles(for: collection).first(where: { $0.id == hiddenUnread.id })?.isRead == false)
		#expect(editTagReaderIDs(from: await mock.requests()).isEmpty)
	}

	@Test func markAboveDuringSearchUsesVisibleHitsNotCollectionNeighbors() async throws {
		let mock = MockHTTPClient()
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: mock, offlineStore: store)
		let collection = ReaderNavigationItem.smart(.today, unreadCount: 4)
		let accountID = try #require(model.session?.storageIdentity)
		let day = ReaderLocalDayBounds.localDay(containing: .now).start
		let visibleAbove = makeArticle(id: "visible-above", receivedDate: day.addingTimeInterval(400), title: "Newsletter morning")
		let hiddenNeighbor = makeArticle(id: "hidden-neighbor", receivedDate: day.addingTimeInterval(300), title: "Weather brief")
		let boundary = makeArticle(id: "boundary", receivedDate: day.addingTimeInterval(200), title: "Newsletter noon")
		let visibleBelow = makeArticle(id: "visible-below", receivedDate: day.addingTimeInterval(100), title: "Newsletter evening")

		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.select(item: collection)
		model.setSortOrder(.newest, for: collection)
		model.setArticles([visibleAbove, hiddenNeighbor, boundary, visibleBelow], for: collection)
		try await store.saveArticles(
			[visibleAbove, hiddenNeighbor, boundary, visibleBelow],
			collectionID: collection.id,
			accountID: accountID,
		)
		model.articleFilter = .all
		model.select(article: boundary)

		await model.searchArticles(query: "Newsletter", scope: .collection, in: collection)

		#expect(model.searchResults.map(\.id) == [visibleAbove.id, boundary.id, visibleBelow.id])

		await model.markStoriesAboveAsRead(boundary, in: collection)

		#expect(model.allArticles(for: collection).first(where: { $0.id == visibleAbove.id })?.isRead == true)
		#expect(model.allArticles(for: collection).first(where: { $0.id == hiddenNeighbor.id })?.isRead == false)
		#expect(model.allArticles(for: collection).first(where: { $0.id == boundary.id })?.isRead == false)
		#expect(model.allArticles(for: collection).first(where: { $0.id == visibleBelow.id })?.isRead == false)
		#expect(editTagReaderIDs(from: await mock.requests()) == [visibleAbove.readerId])
		#expect(model.selectedArticleID == boundary.id)
	}

	@Test func markBelowDuringSearchUsesVisibleHitsNotCollectionNeighbors() async throws {
		let mock = MockHTTPClient()
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: mock, offlineStore: store)
		let collection = ReaderNavigationItem.smart(.today, unreadCount: 4)
		let accountID = try #require(model.session?.storageIdentity)
		let day = ReaderLocalDayBounds.localDay(containing: .now).start
		let visibleAbove = makeArticle(id: "visible-above", receivedDate: day.addingTimeInterval(400), title: "Newsletter morning")
		let hiddenNeighbor = makeArticle(id: "hidden-neighbor", receivedDate: day.addingTimeInterval(300), title: "Weather brief")
		let boundary = makeArticle(id: "boundary", receivedDate: day.addingTimeInterval(200), title: "Newsletter noon")
		let visibleBelow = makeArticle(id: "visible-below", receivedDate: day.addingTimeInterval(100), title: "Newsletter evening")

		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.select(item: collection)
		model.setSortOrder(.newest, for: collection)
		model.setArticles([visibleAbove, hiddenNeighbor, boundary, visibleBelow], for: collection)
		try await store.saveArticles(
			[visibleAbove, hiddenNeighbor, boundary, visibleBelow],
			collectionID: collection.id,
			accountID: accountID,
		)
		model.articleFilter = .all

		await model.searchArticles(query: "Newsletter", scope: .collection, in: collection)

		#expect(model.searchResults.map(\.id) == [visibleAbove.id, boundary.id, visibleBelow.id])

		await model.markStoriesBelowAsRead(boundary, in: collection)

		#expect(model.allArticles(for: collection).first(where: { $0.id == visibleAbove.id })?.isRead == false)
		#expect(model.allArticles(for: collection).first(where: { $0.id == hiddenNeighbor.id })?.isRead == false)
		#expect(model.allArticles(for: collection).first(where: { $0.id == boundary.id })?.isRead == false)
		#expect(model.allArticles(for: collection).first(where: { $0.id == visibleBelow.id })?.isRead == true)
		#expect(editTagReaderIDs(from: await mock.requests()) == [visibleBelow.readerId])
	}

	@Test func markAboveDuringLibrarySearchIncludesHitsMissingFromTheOpenList() async throws {
		let mock = MockHTTPClient()
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: mock, offlineStore: store)
		let today = ReaderNavigationItem.smart(.today, unreadCount: 2)
		let unread = ReaderNavigationItem.smart(.unread, unreadCount: 1)
		let accountID = try #require(model.session?.storageIdentity)
		let day = ReaderLocalDayBounds.localDay(containing: .now).start
		let todayUnrelated = makeArticle(id: "today-unrelated", receivedDate: day.addingTimeInterval(400), title: "Weather brief")
		let libraryAbove = makeArticle(id: "library-above", receivedDate: day.addingTimeInterval(300), title: "Newsletter extra")
		let todayBoundary = makeArticle(id: "today-boundary", receivedDate: day.addingTimeInterval(200), title: "Newsletter noon")

		model.setNavigation(ReaderNavigationState(items: [today, unread]))
		model.select(item: today)
		model.setSortOrder(.newest, for: today)
		model.setArticles([todayUnrelated, todayBoundary], for: today)
		model.setArticles([libraryAbove], for: unread)
		try await store.saveArticles([todayUnrelated, todayBoundary], collectionID: today.id, accountID: accountID)
		try await store.saveArticles([libraryAbove], collectionID: unread.id, accountID: accountID)
		model.articleFilter = .all
		model.select(article: todayBoundary)

		await model.searchArticles(query: "Newsletter", scope: .library, in: today)

		#expect(model.searchResults.map(\.id) == [libraryAbove.id, todayBoundary.id])

		await model.markStoriesAboveAsRead(todayBoundary, in: today)

		#expect(model.allArticles(for: unread).contains(where: { $0.id == libraryAbove.id }) == false)
		#expect(model.allArticles(for: today).first(where: { $0.id == todayUnrelated.id })?.isRead == false)
		#expect(model.allArticles(for: today).first(where: { $0.id == todayBoundary.id })?.isRead == false)
		#expect(editTagReaderIDs(from: await mock.requests()) == [libraryAbove.readerId])
		#expect(model.selectedArticleID == todayBoundary.id)
	}

	@Test func markAboveUsesStrictBoundaryAndNewestDisplayedOrder() async throws {
		let mock = MockHTTPClient()
		let model = try makeModel(httpClient: mock)
		let collection = ReaderNavigationItem.smart(.unread, unreadCount: 3)
		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.select(item: collection)
		model.setSortOrder(.newest, for: collection)

		let day = ReaderLocalDayBounds.localDay(containing: .now).start.addingTimeInterval(12 * 60 * 60)
		let alreadyRead = makeArticle(id: "already-read", isRead: true, receivedDate: day.addingTimeInterval(300))
		let unreadAbove = makeArticle(id: "unread-above", receivedDate: day.addingTimeInterval(200))
		let boundary = makeArticle(id: "boundary", receivedDate: day.addingTimeInterval(100))
		let below = makeArticle(id: "below", receivedDate: day)
		model.setArticles([below, boundary, unreadAbove, alreadyRead], for: collection)
		model.articleFilter = .all
		model.select(article: boundary)

		await model.markStoriesAboveAsRead(boundary, in: collection)

		#expect(model.articles(for: collection).map(\.id) == [alreadyRead.id, boundary.id, below.id])
		#expect(model.articles(for: collection).first(where: { $0.id == alreadyRead.id })?.isRead == true)
		#expect(model.articles(for: collection).contains(where: { $0.id == unreadAbove.id }) == false)
		#expect(model.articles(for: collection).first(where: { $0.id == boundary.id })?.isRead == false)
		#expect(model.articles(for: collection).first(where: { $0.id == below.id })?.isRead == false)
		#expect(editTagReaderIDs(from: await mock.requests()) == [unreadAbove.readerId])
		#expect(model.selectedArticleID == boundary.id)
		#expect(model.preferredCompactColumn == .detail)
	}

	@Test func markBelowUsesStrictBoundaryAndScoreDisplayedOrder() async throws {
		let mock = MockHTTPClient()
		let model = try makeModel(httpClient: mock)
		let collection = ReaderNavigationItem.smart(.forYou, unreadCount: 3)
		model.setNavigation(ReaderNavigationState(items: [collection]))
		model.select(item: collection)
		model.setSortOrder(.score, for: collection)

		let high = makeArticle(id: "high", score: 90)
		let boundary = makeArticle(id: "boundary", score: 50)
		let low = makeArticle(id: "low", score: 10)
		model.setArticles([low, boundary, high], for: collection)
		model.articleFilter = .all

		await model.markStoriesBelowAsRead(boundary, in: collection)

		#expect(model.articles(for: collection).map(\.id) == [high.id, boundary.id, low.id])
		#expect(model.articles(for: collection).first(where: { $0.id == high.id })?.isRead == false)
		#expect(model.articles(for: collection).first(where: { $0.id == boundary.id })?.isRead == false)
		#expect(model.articles(for: collection).first(where: { $0.id == low.id })?.isRead == true)
		#expect(editTagReaderIDs(from: await mock.requests()) == [low.readerId])
	}

	@Test(arguments: [ReaderNavigationKind.smart, ReaderNavigationKind.folder, ReaderNavigationKind.feed])
	func bulkReadSupportsSmartFolderAndFeedCollections(kind: ReaderNavigationKind) async throws {
		let mock = MockHTTPClient()
		let model = try makeModel(httpClient: mock)
		let state = try makeNavigationState(unreadCount: 2)
		model.setNavigation(state)
		let folder = try #require(model.folderNavigationItems.first)
		let feed = try #require(model.feedNavigationItems(in: folder).first)
		let currentCollection: ReaderNavigationItem
		switch kind {
		case .smart:
			currentCollection = try #require(model.smartNavigationItems.first(where: { $0.smartSection == .unread }))
		case .folder:
			currentCollection = folder
		case .feed:
			currentCollection = feed
		}
		model.select(item: currentCollection)
		model.setSortOrder(.newest, for: currentCollection)

		let day = ReaderLocalDayBounds.localDay(containing: .now).start.addingTimeInterval(12 * 60 * 60)
		let alreadyRead = makeArticle(id: "already-read", isRead: true, feedKey: "alpha", receivedDate: day.addingTimeInterval(300))
		var target = makeArticle(id: "target", feedKey: "alpha", receivedDate: day.addingTimeInterval(200))
		target.isStarred = true
		var boundary = makeArticle(id: "boundary", feedKey: "alpha", receivedDate: day.addingTimeInterval(100))
		boundary.isStarred = true
		let displayed = [alreadyRead, target, boundary]
		for item in state.items {
			model.setArticles(displayed, for: item)
		}
		model.articleFilter = .all
		model.select(article: boundary)

		await model.markStoriesAboveAsRead(boundary, in: currentCollection)

		#expect(editTagReaderIDs(from: await mock.requests()) == [target.readerId])
		for item in state.items {
			if item.smartSection == .unread {
				#expect(model.allArticles(for: item).contains(where: { $0.id == target.id }) == false)
			} else {
				#expect(model.allArticles(for: item).first(where: { $0.id == target.id })?.isRead == true)
			}
			#expect(model.allArticles(for: item).first(where: { $0.id == boundary.id })?.isRead == false)
			#expect(model.allArticles(for: item).first(where: { $0.id == alreadyRead.id })?.isRead == true)
		}
		#expect(model.navigation.items.filter { $0.smartSection != .saved }.allSatisfy { $0.unreadCount == 1 })
		#expect(model.selectedArticleID == boundary.id)
		#expect(model.preferredCompactColumn == .detail)
	}

	@Test func bulkReadUsesOneDurableBatchAndKeepsOptimisticStateOnFailure() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled)
		let state = try makeNavigationState(unreadCount: 2)
		model.setNavigation(state)
		let folder = try #require(model.folderNavigationItems.first)
		let feed = try #require(model.feedNavigationItems(in: folder).first)
		model.select(item: feed)
		model.setSortOrder(.newest, for: feed)

		let day = ReaderLocalDayBounds.localDay(containing: .now).start.addingTimeInterval(12 * 60 * 60)
		var first = makeArticle(id: "first", feedKey: "alpha", receivedDate: day.addingTimeInterval(200))
		first.isStarred = true
		var second = makeArticle(id: "second", feedKey: "alpha", receivedDate: day.addingTimeInterval(100))
		second.isStarred = true
		let boundary = makeArticle(id: "boundary", feedKey: "alpha", receivedDate: day)
		let displayed = [first, second, boundary]
		for item in state.items {
			model.setArticles(displayed, for: item)
		}
		model.articleFilter = .all
		model.select(article: boundary)

		let mutation = Task { await model.markStoriesAboveAsRead(boundary, in: feed) }
		let request = await controlled.nextRequest()
		#expect(model.navigation.items.allSatisfy { $0.unreadCount == 0 })
		for item in state.items {
			if item.smartSection == .unread {
				#expect(model.allArticles(for: item).contains(where: { $0.id == first.id || $0.id == second.id }) == false)
			} else {
				#expect(model.allArticles(for: item).first(where: { $0.id == first.id })?.isRead == true)
				#expect(model.allArticles(for: item).first(where: { $0.id == second.id })?.isRead == true)
			}
			#expect(model.allArticles(for: item).first(where: { $0.id == boundary.id })?.isRead == false)
		}

		let envelope = try JSONDecoder().decode(
			OfflineMutationEnvelope.self,
			from: #require(request.request.httpBody),
		)
		#expect(envelope.mutations.count == 1)
		#expect(Set(envelope.mutations[0].itemIds) == Set([first.readerId, second.readerId]))
		await controlled.resolve(request, statusCode: 500)
		await mutation.value

		for item in state.items {
			if item.smartSection == .unread {
				#expect(model.allArticles(for: item).contains(where: { $0.id == first.id || $0.id == second.id }) == false)
			} else {
				#expect(model.allArticles(for: item).first(where: { $0.id == first.id })?.isRead == true)
				#expect(model.allArticles(for: item).first(where: { $0.id == second.id })?.isRead == true)
			}
			#expect(model.allArticles(for: item).first(where: { $0.id == boundary.id })?.isRead == false)
		}
		#expect(model.navigation.items.allSatisfy { $0.unreadCount == 0 })
		#expect(model.selectedArticleID == boundary.id)
		#expect(model.preferredCompactColumn == .detail)
		#expect(model.offlineStorageStats.pendingMutationCount == 1)
		#expect(model.isOffline == false)
	}

	@Test func renamingAFeedUpdatesTheSidebarImmediatelyAndPersists() async throws {
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: MockHTTPClient(), offlineStore: store)
		let subscription = makeSubscription(id: "feed/1", key: "daily", title: "Daily", folder: nil)
		model.setSubscriptions([subscription])
		model.setNavigation(try makeUncategorizedFeedNavigation(subscription: subscription, unreadCount: 2))
		model.select(item: try #require(model.navigation.item(withID: subscription.id)))

		#expect(await model.renameFeed(subscription, to: "Morning Brief"))
		#expect(model.navigation.item(withID: subscription.id)?.title == "Morning Brief")
		#expect(model.selectedCollection.title == "Morning Brief")
		#expect(model.selectedCollection.id == subscription.id)

		let snapshot = try await store.loadSnapshot(accountID: try #require(model.session).storageIdentity)
		#expect(snapshot.subscriptions.first?.title == "Morning Brief")
		#expect(snapshot.navigation?.item(withID: subscription.id)?.title == "Morning Brief")
	}

	@Test func unsubscribingAFeedRemovesItFromTheSidebarAndPersists() async throws {
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: MockHTTPClient(), offlineStore: store)
		let daily = makeSubscription(id: "feed/1", key: "daily", title: "Daily", folder: nil)
		let weekly = makeSubscription(id: "feed/2", key: "weekly", title: "Weekly", folder: nil)
		model.setSubscriptions([daily, weekly])
		model.setNavigation(try makeUncategorizedFeedNavigation(subscriptions: [daily, weekly], unreadCount: 1))
		model.select(section: .forYou)

		#expect(await model.unsubscribe(daily))
		#expect(model.subscriptions.map(\.id) == ["feed/2"])
		#expect(model.navigation.item(withID: daily.id) == nil)
		#expect(model.navigation.item(withID: weekly.id)?.title == "Weekly")
		#expect(model.selectedNavigationID == ReaderSection.forYou.rawValue)

		let snapshot = try await store.loadSnapshot(accountID: try #require(model.session).storageIdentity)
		#expect(snapshot.subscriptions.map(\.id) == ["feed/2"])
		#expect(snapshot.navigation?.item(withID: daily.id) == nil)
		#expect(snapshot.navigation?.item(withID: weekly.id)?.title == "Weekly")
	}

	@Test func unsubscribingTheOpenFeedLeavesASmartViewInsteadOfAGhost() async throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let subscription = makeSubscription(id: "feed/1", key: "daily", title: "Daily", folder: "Design")
		let feedID = "feed/1::user/-/label/Design"
		model.setSubscriptions([subscription])
		model.setNavigation(try makeFolderFeedNavigation(subscription: subscription, unreadCount: 3))
		let feed = try #require(model.navigation.item(withID: feedID))
		model.setArticles([makeArticle(id: "open-feed-article", feedKey: "daily")], for: feed)
		model.select(item: feed)
		model.select(article: try #require(model.allArticles(for: feed).first))

		#expect(await model.unsubscribe(subscription))
		#expect(model.navigation.item(withID: feedID) == nil)
		#expect(model.navigation.item(withID: "user/-/label/Design") == nil)
		#expect(model.navigation.item(withID: subscription.id) == nil)
		#expect(model.selectedCollection.smartSection == .forYou)
		#expect(model.selectedArticleID == nil)
		#expect(model.allArticles(for: feed).isEmpty)
	}

	@Test func unsubscribingAFeedClearsStoredChildrenAndContinuationsWithoutTouchingAnotherFeed() async throws {
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: MockHTTPClient(shouldFail: true), offlineStore: store)
		let removed = makeSubscription(id: "feed/1", key: "daily", title: "Daily", folder: "Design")
		let retained = makeSubscription(id: "feed/2", key: "weekly", title: "Weekly", folder: nil)
		installSubscriptions([removed, retained], on: model)
		let removedChildID = "feed/1::user/-/label/Design"
		let removedFolderID = "user/-/label/Design"
		let retainedID = retained.id
		let removedArticle = makeArticle(id: "removed-story", feedKey: "daily")
		let retainedArticle = makeArticle(id: "retained-story", feedKey: "weekly")
		let accountID = try #require(model.session).storageIdentity
		try await store.saveSubscriptions(model.subscriptions, accountID: accountID)
		try await store.saveNavigation(model.navigation, accountID: accountID)
		try await store.saveArticles([removedArticle], collectionID: removedChildID, accountID: accountID)
		try await store.saveArticles([removedArticle], collectionID: removedFolderID, accountID: accountID)
		try await store.saveArticles([retainedArticle], collectionID: retainedID, accountID: accountID)
		try await store.saveCollectionContinuation("removed-next", collectionID: removedChildID, accountID: accountID)
		try await store.saveCollectionContinuation("removed-folder-next", collectionID: removedFolderID, accountID: accountID)
		try await store.saveCollectionContinuation("retained-next", collectionID: retainedID, accountID: accountID)

		#expect(await model.unsubscribe(removed))

		let snapshot = try await store.loadSnapshot(accountID: accountID)
		#expect((snapshot.articlesByCollection[removedChildID] ?? []).isEmpty)
		#expect((snapshot.articlesByCollection[removedFolderID] ?? []).isEmpty)
		#expect(snapshot.continuationsByCollection[removedChildID] == nil)
		#expect(snapshot.continuationsByCollection[removedFolderID] == nil)
		#expect(snapshot.articlesByCollection[retainedID]?.map(\.id) == [retainedArticle.id])
		#expect(snapshot.continuationsByCollection[retainedID] == "retained-next")

		// Re-adding the same subscription must not resurrect its old collection rows.
		try await store.saveSubscriptions([removed, retained], accountID: accountID)
		installSubscriptions([removed, retained], on: model)
		try await store.saveNavigation(model.navigation, accountID: accountID)
		let restoredSnapshot = try await store.loadSnapshot(accountID: accountID)
		#expect((restoredSnapshot.articlesByCollection[removedChildID] ?? []).isEmpty)
		#expect(restoredSnapshot.continuationsByCollection[removedChildID] == nil)
	}

	@Test func staleFeedUnsubscribeUsesTheSameOfflineCleanupAndUndoRestoresNavigationLocally() async throws {
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: MockHTTPClient(shouldFail: true), offlineStore: store)
		let removed = makeSubscription(id: "feed/1", key: "daily", title: "Daily", folder: "Design")
		let retained = makeSubscription(id: "feed/2", key: "weekly", title: "Weekly", folder: nil)
		installSubscriptions([removed, retained], on: model)
		let removedChildID = "feed/1::user/-/label/Design"
		let removedFolderID = "user/-/label/Design"
		let removedArticle = makeArticle(id: "stale-removed", feedKey: "daily")
		let retainedArticle = makeArticle(id: "stale-retained", feedKey: "weekly")
		let accountID = try #require(model.session).storageIdentity
		try await store.saveSubscriptions(model.subscriptions, accountID: accountID)
		try await store.saveNavigation(model.navigation, accountID: accountID)
		try await store.saveArticles([removedArticle], collectionID: removedChildID, accountID: accountID)
		try await store.saveArticles([removedArticle], collectionID: removedFolderID, accountID: accountID)
		try await store.saveArticles([retainedArticle], collectionID: retained.id, accountID: accountID)
		try await store.saveCollectionContinuation("stale-next", collectionID: removedChildID, accountID: accountID)
		try await store.saveCollectionContinuation("stale-folder-next", collectionID: removedFolderID, accountID: accountID)
		try await store.saveCollectionContinuation("retained-next", collectionID: retained.id, accountID: accountID)

		let stale = StaleFeed(
			feedKey: removed.feedKey,
			streamId: removed.id,
			title: removed.title,
			sourceType: "rss",
			sourceURL: nil,
			siteURL: nil,
			lastArticleAt: nil,
			lastSuccessAt: nil,
			httpStatus: nil,
			archived: false,
		)
		#expect(await model.unsubscribeStaleFeeds([stale]))

		var snapshot = try await store.loadSnapshot(accountID: accountID)
		#expect((snapshot.articlesByCollection[removedChildID] ?? []).isEmpty)
		#expect((snapshot.articlesByCollection[removedFolderID] ?? []).isEmpty)
		#expect(snapshot.continuationsByCollection[removedChildID] == nil)
		#expect(snapshot.continuationsByCollection[removedFolderID] == nil)
		#expect(snapshot.articlesByCollection[retained.id]?.map(\.id) == [retainedArticle.id])
		#expect(snapshot.continuationsByCollection[retained.id] == "retained-next")

		await model.undoStaleFeedAction()

		#expect(model.navigation.item(withID: removedChildID) != nil)
		snapshot = try await store.loadSnapshot(accountID: accountID)
		#expect(snapshot.navigation?.item(withID: removedChildID) != nil)
		#expect(snapshot.subscriptions.contains(where: { $0.id == removed.id }))
		#expect((snapshot.articlesByCollection[removedChildID] ?? []).isEmpty)
		#expect(snapshot.continuationsByCollection[removedChildID] == nil)
	}

	@Test func emptyFeedRenameIsRejectedBeforeQueueing() async throws {
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: MockHTTPClient(), offlineStore: store)
		let subscription = makeSubscription(id: "feed/1", key: "daily", title: "Daily", folder: nil)
		model.setSubscriptions([subscription])

		#expect(await model.renameFeed(subscription, to: "   ") == false)
		#expect(model.errorMessage == "Feed names must be between 1 and 200 characters.")
		#expect(model.subscriptions.first?.title == "Daily")
		let pending = try await store.pendingMutations(
			accountID: try #require(model.session).storageIdentity,
			limit: 100,
		)
		#expect(pending.isEmpty)
	}

	@Test func offlineFeedRenameStaysVisibleAndQueuedWhenRequestFails() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled)
		let subscription = makeSubscription(id: "feed/1", key: "daily", title: "Daily", folder: nil)
		model.setSubscriptions([subscription])

		let mutation = Task { await model.renameFeed(subscription, to: "Renamed") }
		let request = await controlled.nextRequest()
		#expect(model.subscriptions.first?.title == "Renamed")

		await controlled.resolve(request, statusCode: 500)
		let succeeded = await mutation.value

		#expect(succeeded)
		#expect(model.subscriptions.first?.title == "Renamed")
		#expect(model.offlineStorageStats.pendingMutationCount == 1)
		#expect(model.isOffline == false)
	}

	@Test func multiFolderFeedEditQueuesEveryFolderAndPersistsOptimisticSubscription() async throws {
		let controlled = ControlledHTTPClient()
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: controlled, offlineStore: store)
		let subscription = FeedSubscription(
			id: "feed/1",
			title: "Daily",
			categories: [
				FeedCategory(id: "user/-/label/Design", label: "Design"),
				FeedCategory(id: "user/-/label/Reading", label: "Reading"),
			],
			url: try #require(URL(string: "https://pigeon.test/feed/daily")),
			htmlUrl: nil,
			iconUrl: nil,
		)
		model.setSubscriptions([subscription])
		model.setNavigation(
			ReaderNavigationCatalog.make(
				subscriptions: [
					ReaderSubscription(
						id: subscription.id,
						title: subscription.title,
						categories: subscription.categories.map {
							ReaderSubscriptionCategory(id: $0.id, label: $0.label)
						},
						url: subscription.url.absoluteString,
					),
				],
				unreadCounts: [ReaderUnreadCount(id: subscription.id, count: 3)],
				smartCounts: ReaderNavigationSmartCounts(forYou: 3, today: 1, unread: 3, starred: 0),
			),
		)

		let edit = Task {
			await model.moveFeed(subscription, toFolderNames: ["Reading", "Research", "Reading"])
		}
		let request = await controlled.nextRequest()
		let envelope = try JSONDecoder().decode(
			OfflineMutationEnvelope.self,
			from: try #require(request.request.httpBody),
		)
		#expect(envelope.mutations.count == 1)
		#expect(envelope.mutations[0].kind == .moveFeed)
		#expect(envelope.mutations[0].feedId == subscription.id)
		#expect(envelope.mutations[0].folders == ["Reading", "Research"])
		#expect(model.subscriptions.first?.folderNames == ["Reading", "Research"])
		#expect(model.folderNavigationItems.map(\.title) == ["Reading", "Research"])

		let snapshot = try await store.loadSnapshot(accountID: try #require(model.session).storageIdentity)
		#expect(snapshot.subscriptions.first?.folderNames == ["Reading", "Research"])

		await controlled.resolve(request, statusCode: 500)
		#expect(await edit.value)
		let pending = try await store.pendingMutations(
			accountID: try #require(model.session).storageIdentity,
			limit: 100,
		)
		#expect(pending.map(\.mutation.folders) == [["Reading", "Research"]])
		#expect(model.subscriptions.first?.folderNames == ["Reading", "Research"])
		#expect(model.isOffline == false)
	}

	@Test func multiFolderFeedEditRejectsInvalidFolderNamesBeforeQueueing() async throws {
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: MockHTTPClient(), offlineStore: store)
		let subscription = makeSubscription(id: "feed/1", key: "daily", title: "Daily", folder: "Design")
		model.setSubscriptions([subscription])

		let succeeded = await model.moveFeed(subscription, toFolderNames: ["Research", " "])

		#expect(succeeded == false)
		#expect(model.errorMessage == "Folder names must be between 1 and 80 characters.")
		#expect(model.subscriptions.first?.folderNames == ["Design"])
		let pending = try await store.pendingMutations(
			accountID: try #require(model.session).storageIdentity,
			limit: 100,
		)
		#expect(pending.isEmpty)
	}

	@Test func folderRenameRebuildsSidebarAndKeepsTheOpenFolder() async throws {
		let controlled = ControlledHTTPClient()
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: controlled, offlineStore: store)
		let subscription = makeSubscription(id: "feed/1", key: "daily", title: "Daily", folder: "Design")
		installSubscriptions([subscription], on: model)
		let folder = try #require(model.folderNavigationItems.first)
		let article = makeArticle(id: "design-story")
		model.select(item: folder)
		model.setArticles([article], for: folder)
		model.setArticleFilter(.all, for: folder)
		model.toggleFolder(folder)

		let rename = Task { await model.renameFolder("Design", to: "Studio") }
		let request = await controlled.nextRequest()
		let envelope = try JSONDecoder().decode(
			OfflineMutationEnvelope.self,
			from: try #require(request.request.httpBody),
		)
		#expect(envelope.mutations[0].kind == .moveFeed)
		#expect(envelope.mutations[0].folders == ["Studio"])
		#expect(model.subscriptions.first?.folderNames == ["Studio"])
		#expect(model.folderNavigationItems.map(\.title) == ["Studio"])
		#expect(model.folderNavigationItems.contains(where: { $0.title == "Design" }) == false)

		let renamed = try #require(model.folderNavigationItems.first)
		#expect(model.selectedNavigationID == renamed.id)
		#expect(model.articles(for: renamed).map(\.id) == [article.id])
		#expect(model.articleFilter(for: renamed) == .all)
		#expect(model.isFolderExpanded(renamed))

		let snapshot = try await store.loadSnapshot(accountID: try #require(model.session).storageIdentity)
		#expect(snapshot.subscriptions.first?.folderNames == ["Studio"])
		#expect(snapshot.navigation?.folderItems.map(\.title) == ["Studio"])

		await controlled.resolve(request, statusCode: 500)
		#expect(await rename.value)
		#expect(model.folderNavigationItems.map(\.title) == ["Studio"])
		#expect(model.isOffline == false)
	}

	/// A feed pushed above its folder (Cards) follows a rename: the folder
	/// under it and the feed's row in it both get the new folder's ids.
	@Test func folderRenameKeepsAFeedPushedAboveTheFolder() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled)
		#expect(model.readerTypography.look == .cards)
		let subscription = makeSubscription(id: "feed/1", key: "daily", title: "Daily", folder: "Design")
		installSubscriptions([subscription], on: model)
		let folder = try #require(model.folderNavigationItems.first)
		let feed = try #require(model.feedNavigationItems(in: folder).first)
		model.select(item: folder)
		model.openFeed(feed, fromFolder: folder)

		let rename = Task { await model.renameFolder("Design", to: "Studio") }
		let request = await controlled.nextRequest()
		let renamed = try #require(model.folderNavigationItems.first)
		let renamedFeed = try #require(model.feedNavigationItems(in: renamed).first)
		#expect(model.contentRootCollection.id == renamed.id)
		#expect(model.cardFeedPath == [ReaderCardFeedDestination(feedID: renamedFeed.id)])
		#expect(model.selectedNavigationID == renamedFeed.id)

		await controlled.resolve(request)
		#expect(await rename.value)
		model.cardFeedPath = []
		#expect(model.selectedNavigationID == renamed.id)
	}

	/// Only Cards gives the list column a stack. Leaving it keeps the pushed
	/// feed open as the column's only list rather than showing the folder.
	@Test func leavingCardsKeepsAFeedPushedAboveItsFolderOpen() throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let subscription = makeSubscription(id: "feed/1", key: "daily", title: "Daily", folder: "Design")
		installSubscriptions([subscription], on: model)
		let folder = try #require(model.folderNavigationItems.first)
		let feed = try #require(model.feedNavigationItems(in: folder).first)
		model.select(item: folder)
		model.openFeed(feed, fromFolder: folder)

		model.readerTypography.look = .reeder
		#expect(model.contentRootCollection.id == feed.id)
		// The stack going away writes an empty path; that is not a pop.
		model.cardFeedPath = []
		#expect(model.selectedNavigationID == feed.id)
		#expect(model.contentRootCollection.id == feed.id)
	}

	@Test func folderRenameDiscardsAnInFlightLoadWithoutLeavingTheRenamedFolderLoading() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled)
		let subscription = makeSubscription(id: "feed/1", key: "daily", title: "Daily", folder: "Design")
		installSubscriptions([subscription], on: model)
		let folder = try #require(model.folderNavigationItems.first)
		model.select(item: folder)

		let load = Task { await model.load(collection: folder, force: true) }
		let loadRequest = await controlled.nextRequest()
		let rename = Task { await model.renameFolder("Design", to: "Studio") }
		let mutationRequest = await controlled.nextRequest()
		let renamedID = "user/-/label/Studio"
		#expect(model.selectedNavigationID == renamedID)

		await controlled.resolve(loadRequest, data: streamIDsData(ids: [], continuation: "stale-next"))
		await controlled.resolve(mutationRequest)
		_ = await load.value
		#expect(await rename.value)

		let renamed = try #require(model.folderNavigationItems.first)
		#expect(renamed.id == renamedID)
		#expect(model.isLoading(collection: renamed) == false)
		#expect(model.isLoadingMore(collection: renamed) == false)

		let freshLoad = Task { await model.load(collection: renamed, force: true) }
		let freshRequest = await controlled.nextRequest()
		await controlled.resolve(freshRequest, data: streamIDsData(ids: [], continuation: nil))
		await freshLoad.value
		#expect(model.isLoading(collection: renamed) == false)
	}

	@Test func folderRenameDiscardsAnInFlightLoadMoreWithoutLeavingPaginationBlocked() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled)
		let subscription = makeSubscription(id: "feed/1", key: "daily", title: "Daily", folder: "Design")
		installSubscriptions([subscription], on: model)
		let folder = try #require(model.folderNavigationItems.first)
		model.select(item: folder)

		let initialLoad = Task { await model.load(collection: folder, force: true) }
		let initialRequest = await controlled.nextRequest()
		await controlled.resolve(initialRequest, data: streamIDsData(ids: [], continuation: "first-next"))
		await initialLoad.value
		#expect(model.canLoadMore(collection: folder))

		let staleLoadMore = Task { await model.loadMore(collection: folder) }
		let staleRequest = await controlled.nextRequest()
		let rename = Task { await model.renameFolder("Design", to: "Studio") }
		let mutationRequest = await controlled.nextRequest()
		let renamedID = "user/-/label/Studio"
		#expect(model.selectedNavigationID == renamedID)

		await controlled.resolve(staleRequest, data: streamIDsData(ids: [], continuation: "stale-next"))
		await controlled.resolve(mutationRequest)
		await staleLoadMore.value
		#expect(await rename.value)

		let renamed = try #require(model.folderNavigationItems.first)
		#expect(renamed.id == renamedID)
		#expect(model.isLoadingMore(collection: renamed) == false)
		#expect(model.canLoadMore(collection: renamed))

		let freshLoadMore = Task { await model.loadMore(collection: renamed) }
		let freshRequest = await controlled.nextRequest()
		await controlled.resolve(freshRequest, data: streamIDsData(ids: [], continuation: nil))
		await freshLoadMore.value
		#expect(model.isLoadingMore(collection: renamed) == false)
		#expect(model.canLoadMore(collection: renamed) == false)
	}

	@Test func folderRenameRejectsADuplicateNameBeforeQueueing() async throws {
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: MockHTTPClient(), offlineStore: store)
		installSubscriptions(
			[
				makeSubscription(id: "feed/1", key: "daily", title: "Daily", folder: "Design"),
				makeSubscription(id: "feed/2", key: "news", title: "News", folder: "Studio"),
			],
			on: model,
		)

		let succeeded = await model.renameFolder("Design", to: "studio")

		#expect(succeeded == false)
		#expect(model.errorMessage == "A folder with that name already exists.")
		#expect(model.folderNavigationItems.map(\.title) == ["Design", "Studio"])
		let pending = try await store.pendingMutations(
			accountID: try #require(model.session).storageIdentity,
			limit: 100,
		)
		#expect(pending.isEmpty)
	}

	@Test func validFolderRenameRetryClearsThePreviousDuplicateError() async throws {
		let model = try makeModel(httpClient: MockHTTPClient(shouldFail: true))
		installSubscriptions(
			[
				makeSubscription(id: "feed/1", key: "daily", title: "Daily", folder: "Design"),
				makeSubscription(id: "feed/2", key: "news", title: "News", folder: "Studio"),
			],
			on: model,
		)

		#expect(await model.renameFolder("Design", to: "studio") == false)
		#expect(model.errorMessage == "A folder with that name already exists.")
		#expect(await model.renameFolder("Design", to: "Draft"))
		#expect(model.errorMessage == nil)
		#expect(model.folderNavigationItems.map(\.title) == ["Draft", "Studio"])
	}

	@Test func validFeedManagementRetriesClearAStaleValidationError() async throws {
		let model = try makeModel(httpClient: MockHTTPClient(shouldFail: true))
		let subscription = makeSubscription(id: "feed/1", key: "daily", title: "Daily", folder: "Design")
		installSubscriptions([subscription], on: model)

		model.errorMessage = "The previous operation failed."
		#expect(await model.renameFeed(subscription, to: "Morning"))
		#expect(model.errorMessage == nil)

		model.errorMessage = "The previous operation failed."
		#expect(await model.moveFeed(subscription, toFolderNames: ["Reading"]))
		#expect(model.errorMessage == nil)
	}

	@Test func droppingAFeedOnAFolderMovesItOutOfTheFolderItWasDraggedFrom() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled)
		installSubscriptions(
			[
				makeSubscription(id: "feed/1", key: "daily", title: "Daily", folder: "Design"),
				makeSubscription(id: "feed/2", key: "news", title: "News", folder: "Studio"),
			],
			on: model,
		)

		let drop = Task {
			await model.dropFeed(ReaderFeedDragItem(streamID: "feed/1", sourceFolder: "Design"), onFolder: "Studio")
		}
		let request = await controlled.nextRequest()
		let envelope = try JSONDecoder().decode(
			OfflineMutationEnvelope.self,
			from: try #require(request.request.httpBody),
		)
		#expect(envelope.mutations.map(\.kind) == [.moveFeed])
		#expect(envelope.mutations[0].feedId == "feed/1")
		#expect(envelope.mutations[0].folders == ["Studio"])
		#expect(model.subscription(id: "feed/1")?.folderNames == ["Studio"])
		#expect(model.folderNavigationItems.map(\.title) == ["Studio"])
		await controlled.resolve(request, statusCode: 500)
		#expect(await drop.value)
	}

	@Test func droppingAFeedOnFeedsTakesItOutOfItsFolders() async throws {
		let model = try makeModel(httpClient: MockHTTPClient(shouldFail: true))
		installSubscriptions(
			[makeSubscription(id: "feed/1", key: "daily", title: "Daily", folder: "Design")],
			on: model,
		)

		#expect(await model.dropFeed(ReaderFeedDragItem(streamID: "feed/1", sourceFolder: "Design"), onFolder: nil))
		#expect(model.subscription(id: "feed/1")?.folderNames == [])
		#expect(model.folderNavigationItems.isEmpty)
		#expect(model.uncategorizedFeedNavigationItems.map(\.title) == ["Daily"])
	}

	@Test func droppingAFeedMovesItOutOfAFolderShownUnderATrimmedTitle() async throws {
		let model = try makeModel(httpClient: MockHTTPClient(shouldFail: true))
		installSubscriptions(
			[makeSubscription(id: "feed/1", key: "daily", title: "Daily", folder: " Design ")],
			on: model,
		)
		let dragged = ReaderFeedDragItem(streamID: "feed/1", sourceFolder: "Design")

		#expect(model.folderNavigationItems.map(\.title) == ["Design"])
		#expect(model.canDropFeed(dragged, onFolder: "Design") == false)
		#expect(model.canDropFeed(dragged, onFolder: "Studio"))
		#expect(await model.dropFeed(dragged, onFolder: "Studio"))
		#expect(model.subscription(id: "feed/1")?.folderNames == ["Studio"])
	}

	@Test func droppingAFeedWhereItAlreadyIsWritesNothing() async throws {
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: MockHTTPClient(shouldFail: true), offlineStore: store)
		installSubscriptions(
			[makeSubscription(id: "feed/1", key: "daily", title: "Daily", folder: "Design")],
			on: model,
		)
		let accountID = try #require(model.session).storageIdentity

		#expect(model.canDropFeed(ReaderFeedDragItem(streamID: "feed/1", sourceFolder: "Design"), onFolder: "Design") == false)
		#expect(await model.dropFeed(ReaderFeedDragItem(streamID: "feed/1", sourceFolder: "Design"), onFolder: "Design") == false)
		#expect(await model.dropFeed(ReaderFeedDragItem(streamID: "feed/missing", sourceFolder: nil), onFolder: "Design") == false)
		#expect(model.subscription(id: "feed/1")?.folderNames == ["Design"])
		#expect(try await store.pendingMutations(accountID: accountID).isEmpty)
	}

	@Test func renamingFolderRemapsUnloadedCachedArticlesAndContinuationsAcrossRestart() async throws {
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: MockHTTPClient(shouldFail: true), offlineStore: store)
		let subscription = makeSubscription(id: "feed/1", key: "daily", title: "Daily", folder: "Design")
		installSubscriptions([subscription], on: model)
		let accountID = try #require(model.session).storageIdentity
		let oldFolderID = "user/-/label/Design"
		let oldChildID = "feed/1::\(oldFolderID)"
		let article = makeArticle(id: "rename-offline", feedKey: "daily")
		try await store.saveSubscriptions(model.subscriptions, accountID: accountID)
		try await store.saveNavigation(model.navigation, accountID: accountID)
		try await store.saveArticles([article], collectionID: oldFolderID, accountID: accountID)
		try await store.saveArticles([article], collectionID: oldChildID, accountID: accountID)
		try await store.saveCollectionContinuation("old-folder-next", collectionID: oldFolderID, accountID: accountID)
		try await store.saveCollectionContinuation("old-child-next", collectionID: oldChildID, accountID: accountID)

		#expect(await model.renameFolder("Design", to: "Studio"))

		let newFolderID = "user/-/label/Studio"
		let newChildID = "feed/1::\(newFolderID)"
		let snapshot = try await store.loadSnapshot(accountID: accountID)
		#expect((snapshot.articlesByCollection[oldFolderID] ?? []).isEmpty)
		#expect((snapshot.articlesByCollection[oldChildID] ?? []).isEmpty)
		#expect(snapshot.articlesByCollection[newFolderID]?.map(\.id) == [article.id])
		#expect(snapshot.articlesByCollection[newChildID]?.map(\.id) == [article.id])
		#expect(snapshot.continuationsByCollection[oldFolderID] == nil)
		#expect(snapshot.continuationsByCollection[oldChildID] == nil)
		#expect(snapshot.continuationsByCollection[newFolderID] == "old-folder-next")
		#expect(snapshot.continuationsByCollection[newChildID] == "old-child-next")
	}

	@Test func folderDeleteRemovesTheSidebarFolderAndKeepsFeedsSubscribed() async throws {
		let controlled = ControlledHTTPClient()
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: controlled, offlineStore: store)
		let subscription = makeSubscription(id: "feed/1", key: "daily", title: "Daily", folder: "Design")
		installSubscriptions([subscription], on: model)
		model.select(section: .forYou)

		let deletion = Task { await model.deleteFolder("Design") }
		let request = await controlled.nextRequest()
		let envelope = try JSONDecoder().decode(
			OfflineMutationEnvelope.self,
			from: try #require(request.request.httpBody),
		)
		#expect(envelope.mutations[0].kind == .moveFeed)
		#expect(envelope.mutations[0].folders == [])
		#expect(model.subscriptions.first?.folderNames == [])
		#expect(model.folderNavigationItems.isEmpty)
		#expect(model.uncategorizedFeedNavigationItems.map(\.title) == ["Daily"])
		#expect(model.selectedNavigationID == ReaderSection.forYou.rawValue)

		let snapshot = try await store.loadSnapshot(accountID: try #require(model.session).storageIdentity)
		#expect(snapshot.subscriptions.first?.folderNames == [])
		#expect(snapshot.navigation?.folderItems.isEmpty == true)

		await controlled.resolve(request, statusCode: 500)
		#expect(await deletion.value)
		#expect(model.folderNavigationItems.isEmpty)
		#expect(model.isOffline == false)
	}

	@Test func deletingTheOpenFolderOpensASmartViewInsteadOfAGhostFolder() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled)
		let subscription = makeSubscription(id: "feed/1", key: "daily", title: "Daily", folder: "Design")
		installSubscriptions([subscription], on: model)
		let folder = try #require(model.folderNavigationItems.first)
		model.select(item: folder)
		model.setArticles([makeArticle(id: "design-story")], for: folder)

		let deletion = Task { await model.deleteFolder("Design") }
		let request = await controlled.nextRequest()

		#expect(model.folderNavigationItems.isEmpty)
		#expect(model.selectedNavigationID == ReaderSection.forYou.rawValue)
		#expect(model.selectedCollection.smartSection == .forYou)
		#expect(model.selectedCollection.title != "Design")

		await controlled.resolve(request, statusCode: 500)
		#expect(await deletion.value)
	}

	@Test func deletingAFolderKeepsASelectedFeedVisibleAsUncategorized() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled)
		let subscription = makeSubscription(id: "feed/1", key: "daily", title: "Daily", folder: "Design")
		installSubscriptions([subscription], on: model)
		let folder = try #require(model.folderNavigationItems.first)
		let feed = try #require(model.feedNavigationItems(in: folder).first)
		let article = makeArticle(id: "daily-story")
		model.select(item: feed)
		model.setArticles([article], for: feed)

		let deletion = Task { await model.deleteFolder("Design") }
		let request = await controlled.nextRequest()

		let uncategorized = try #require(model.uncategorizedFeedNavigationItems.first)
		#expect(uncategorized.title == "Daily")
		#expect(model.selectedNavigationID == uncategorized.id)
		#expect(model.articles(for: uncategorized).map(\.id) == [article.id])
		#expect(model.folderNavigationItems.isEmpty)

		await controlled.resolve(request, statusCode: 500)
		#expect(await deletion.value)
	}

	@Test func deletingAFolderRemapsEveryAffectedFeedCacheAndCleansOldRowsOffline() async throws {
		let directory = FileManager.default.temporaryDirectory
			.appending(path: "pigeon-delete-folder-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
		let databaseURL = directory.appending(path: "library.sqlite")
		defer { try? FileManager.default.removeItem(at: directory) }
		let store = OfflineLibraryStore(databaseURL: databaseURL)
		let model = try makeModel(httpClient: MockHTTPClient(shouldFail: true), offlineStore: store)
		let first = FeedSubscription(
			id: "feed/1",
			title: "Daily",
			categories: [
				FeedCategory(id: "user/-/label/Old", label: "Old"),
				FeedCategory(id: "user/-/label/New", label: "New"),
			],
			url: try #require(URL(string: "https://pigeon.test/feed/daily")),
			htmlUrl: nil,
			iconUrl: nil,
		)
		let second = makeSubscription(id: "feed/2", key: "weekly", title: "Weekly", folder: "Old")
		installSubscriptions([first, second], on: model)
		model.select(section: .forYou)

		let oldFolder = try #require(model.navigation.item(withID: "user/-/label/Old"))
		let newFolder = try #require(model.navigation.item(withID: "user/-/label/New"))
		let firstOld = try #require(model.navigation.item(withID: "feed/1::user/-/label/Old"))
		let firstNew = try #require(model.navigation.item(withID: "feed/1::user/-/label/New"))
		let secondOld = try #require(model.navigation.item(withID: "feed/2::user/-/label/Old"))
		let secondStory = makeArticle(id: "weekly-old", receivedAt: 1_786_272_100, feedKey: "weekly")
		let firstOldStory = makeArticle(id: "daily-old", receivedAt: 1_786_272_300, feedKey: "daily")
		let firstNewStory = makeArticle(id: "daily-new", receivedAt: 1_786_272_200, feedKey: "daily")
		model.setArticles([firstOldStory], for: firstOld)
		model.setArticles([firstNewStory], for: firstNew)
		model.setArticles([firstOldStory, firstNewStory], for: newFolder)
		model.setArticles([secondStory], for: secondOld)

		let accountID = try #require(model.session).storageIdentity
		try await store.saveSubscriptions(model.subscriptions, accountID: accountID)
		try await store.saveNavigation(model.navigation, accountID: accountID)
		try await store.saveArticles([firstOldStory], collectionID: firstOld.id, accountID: accountID)
		try await store.saveArticles([firstNewStory], collectionID: firstNew.id, accountID: accountID)
		try await store.saveArticles([firstOldStory, firstNewStory], collectionID: newFolder.id, accountID: accountID)
		try await store.saveArticles([secondStory], collectionID: secondOld.id, accountID: accountID)
		try await store.saveCollectionContinuation("old-daily-next", collectionID: firstOld.id, accountID: accountID)
		try await store.saveCollectionContinuation("old-weekly-next", collectionID: secondOld.id, accountID: accountID)

		#expect(await model.deleteFolder("Old"))

		let uncategorized = try #require(model.navigation.item(withID: "feed/2"))
		#expect(model.allArticles(for: firstNew).map(\.id).contains(firstOldStory.id))
		#expect(Set(model.allArticles(for: newFolder).map(\.id)) == Set([firstOldStory.id, firstNewStory.id]))
		#expect(model.allArticles(for: uncategorized).map(\.id) == [secondStory.id])
		#expect(model.allArticles(for: firstOld).isEmpty)
		#expect(model.allArticles(for: secondOld).isEmpty)

		let restartedStore = OfflineLibraryStore(databaseURL: databaseURL)
		let snapshot = try await restartedStore.loadSnapshot(accountID: accountID)
		#expect((snapshot.articlesByCollection[oldFolder.id] ?? []).isEmpty)
		#expect((snapshot.articlesByCollection[firstOld.id] ?? []).isEmpty)
		#expect((snapshot.articlesByCollection[secondOld.id] ?? []).isEmpty)
		#expect(Set(snapshot.articlesByCollection[newFolder.id, default: []].map(\.id)) == Set([firstOldStory.id, firstNewStory.id]))
		#expect(snapshot.articlesByCollection[firstNew.id]?.map(\.id).contains(firstOldStory.id) == true)
		#expect(snapshot.articlesByCollection[uncategorized.id]?.map(\.id) == [secondStory.id])
		#expect(snapshot.continuationsByCollection[firstOld.id] == nil)
		#expect(snapshot.continuationsByCollection[secondOld.id] == nil)
		#expect(snapshot.navigation?.item(withID: oldFolder.id) == nil)
		#expect(snapshot.navigation?.item(withID: firstOld.id) == nil)
		#expect(snapshot.navigation?.item(withID: secondOld.id) == nil)
	}

	@Test func deletingAFolderUsesSubscriptionCategoriesWhenNavigationOmitsTheDeletedChild() async throws {
		let directory = FileManager.default.temporaryDirectory
			.appending(path: "pigeon-partial-delete-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
		let databaseURL = directory.appending(path: "library.sqlite")
		defer { try? FileManager.default.removeItem(at: directory) }
		let store = OfflineLibraryStore(databaseURL: databaseURL)
		let model = try makeModel(httpClient: MockHTTPClient(shouldFail: true), offlineStore: store)
		let subscription = FeedSubscription(
			id: "feed/1",
			title: "Daily",
			categories: [
				FeedCategory(id: "user/-/label/Old", label: "Old"),
				FeedCategory(id: "user/-/label/New", label: "New"),
			],
			url: try #require(URL(string: "https://pigeon.test/feed/daily")),
			htmlUrl: nil,
			iconUrl: nil,
		)
		installSubscriptions([subscription], on: model)
		let oldFolderID = "user/-/label/Old"
		let newFolderID = "user/-/label/New"
		let oldChildID = "feed/1::\(oldFolderID)"
		let newChildID = "feed/1::\(newFolderID)"
		let partialNavigation = ReaderNavigationState(
			items: model.navigation.items.filter { $0.id != oldChildID },
			expandedFolderIDs: model.navigation.expandedFolderIDs,
		)
		model.setNavigation(partialNavigation, markAsLoaded: true)
		let article = makeArticle(id: "partial-delete", feedKey: "daily")
		let accountID = try #require(model.session).storageIdentity
		try await store.saveSubscriptions(model.subscriptions, accountID: accountID)
		try await store.saveNavigation(partialNavigation, accountID: accountID)
		try await store.saveArticles([article], collectionID: oldFolderID, accountID: accountID)
		try await store.saveArticles([article], collectionID: oldChildID, accountID: accountID)
		try await store.saveArticles([], collectionID: newFolderID, accountID: accountID)
		try await store.saveArticles([], collectionID: newChildID, accountID: accountID)
		try await store.saveCollectionContinuation("old-child-next", collectionID: oldChildID, accountID: accountID)

		#expect(await model.deleteFolder("Old"))

		let snapshot = try await OfflineLibraryStore(databaseURL: databaseURL).loadSnapshot(accountID: accountID)
		#expect((snapshot.articlesByCollection[oldFolderID] ?? []).isEmpty)
		#expect((snapshot.articlesByCollection[oldChildID] ?? []).isEmpty)
		#expect(snapshot.articlesByCollection[newFolderID]?.map(\.id) == [article.id])
		#expect(snapshot.articlesByCollection[newChildID]?.map(\.id) == [article.id])
		#expect(snapshot.continuationsByCollection[oldChildID] == nil)
		#expect(snapshot.continuationsByCollection[newChildID] == "old-child-next")
	}

	@Test func movingTheOpenFeedKeepsStoriesAndAvoidsAGhostCollection() async throws {
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: MockHTTPClient(), offlineStore: store)
		let subscription = makeSubscription(id: "feed/1", key: "daily", title: "Daily", folder: nil)
		let article = makeArticle(id: "daily-1", feedKey: "feed/1")
		installFeedLibrary(model, subscriptions: [subscription])
		let feed = try #require(model.uncategorizedFeedNavigationItems.first)
		model.select(item: feed)
		model.setArticles([article], for: feed)

		let succeeded = await model.moveFeed(subscription, toFolderNames: ["Reading"])

		#expect(succeeded)
		let reading = try #require(model.folderNavigationItems.first(where: { $0.title == "Reading" }))
		let moved = try #require(model.feedNavigationItems(in: reading).first)
		#expect(model.selectedCollection.id == moved.id)
		#expect(model.navigation.item(withID: model.selectedCollection.id) != nil)
		#expect(model.allArticles(for: moved).map(\.id) == ["daily-1"])
		#expect(model.uncategorizedFeedNavigationItems.isEmpty)
		#expect(model.allArticles(for: feed).isEmpty)

		let snapshot = try await store.loadSnapshot(accountID: try #require(model.session).storageIdentity)
		#expect(snapshot.articlesByCollection[moved.id]?.map(\.id) == ["daily-1"])
		#expect((snapshot.articlesByCollection[feed.id] ?? []).isEmpty)
		#expect(snapshot.navigation?.item(withID: moved.id) != nil)
	}

	@Test func movingAFeedFromAnotherListRemapsItsCacheToTheNewSidebarRow() async throws {
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: MockHTTPClient(), offlineStore: store)
		let subscription = makeSubscription(id: "feed/1", key: "daily", title: "Daily", folder: "Design")
		let article = makeArticle(id: "daily-1", feedKey: "feed/1")
		installFeedLibrary(model, subscriptions: [subscription])
		let design = try #require(model.folderNavigationItems.first(where: { $0.title == "Design" }))
		let feed = try #require(model.feedNavigationItems(in: design).first)
		model.select(section: .forYou)
		model.setArticles([article], for: feed)

		let succeeded = await model.moveFeed(subscription, toFolderNames: ["Reading"])

		#expect(succeeded)
		#expect(model.selectedCollection.smartSection == .forYou)
		let reading = try #require(model.folderNavigationItems.first(where: { $0.title == "Reading" }))
		let moved = try #require(model.feedNavigationItems(in: reading).first)
		#expect(model.allArticles(for: moved).map(\.id) == ["daily-1"])
		#expect(model.allArticles(for: feed).isEmpty)

		let snapshot = try await store.loadSnapshot(accountID: try #require(model.session).storageIdentity)
		#expect(snapshot.articlesByCollection[moved.id]?.map(\.id) == ["daily-1"])
		#expect((snapshot.articlesByCollection[feed.id] ?? []).isEmpty)
	}

	@Test func movingAFeedDoesNotOverwriteAStoredDestinationCollectionBeforeItIsLoaded() async throws {
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: MockHTTPClient(shouldFail: true), offlineStore: store)
		let subscription = makeSubscription(id: "feed/1", key: "daily", title: "Daily", folder: "Design")
		installSubscriptions([subscription], on: model)
		let accountID = try #require(model.session).storageIdentity
		try await store.saveSubscriptions(model.subscriptions, accountID: accountID)
		try await store.saveNavigation(model.navigation, accountID: accountID)
		let destinationID = "feed/1::user/-/label/Reading"
		let destinationArticle = makeArticle(id: "stored-destination", feedKey: "daily")
		try await store.saveArticles([destinationArticle], collectionID: destinationID, accountID: accountID)

		#expect(await model.moveFeed(subscription, toFolderNames: ["Reading"]))

		let snapshot = try await store.loadSnapshot(accountID: accountID)
		#expect(snapshot.articlesByCollection[destinationID]?.map(\.id) == [destinationArticle.id])
		#expect((snapshot.articlesByCollection["feed/1::user/-/label/Design"] ?? []).isEmpty)
	}

	@Test func movingAFeedUsesSubscriptionCategoriesWhenNavigationOmitsTheOldChild() async throws {
		let directory = FileManager.default.temporaryDirectory
			.appending(path: "pigeon-partial-move-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
		let databaseURL = directory.appending(path: "library.sqlite")
		defer { try? FileManager.default.removeItem(at: directory) }
		let store = OfflineLibraryStore(databaseURL: databaseURL)
		let model = try makeModel(httpClient: MockHTTPClient(shouldFail: true), offlineStore: store)
		let subscription = makeSubscription(id: "feed/1", key: "daily", title: "Daily", folder: "Design")
		installSubscriptions([subscription], on: model)
		let oldFolderID = "user/-/label/Design"
		let oldChildID = "feed/1::\(oldFolderID)"
		let partialNavigation = ReaderNavigationState(
			items: model.navigation.items.filter { $0.id != oldChildID },
			expandedFolderIDs: model.navigation.expandedFolderIDs,
		)
		model.setNavigation(partialNavigation, markAsLoaded: true)
		let article = makeArticle(id: "partial-move", feedKey: "daily")
		let accountID = try #require(model.session).storageIdentity
		try await store.saveSubscriptions(model.subscriptions, accountID: accountID)
		try await store.saveNavigation(partialNavigation, accountID: accountID)
		try await store.saveArticles([article], collectionID: oldFolderID, accountID: accountID)
		try await store.saveArticles([article], collectionID: oldChildID, accountID: accountID)
		try await store.saveCollectionContinuation("design-next", collectionID: oldChildID, accountID: accountID)

		#expect(await model.moveFeed(subscription, toFolderNames: ["Reading"]))

		let newChildID = "feed/1::user/-/label/Reading"
		let snapshot = try await OfflineLibraryStore(databaseURL: databaseURL).loadSnapshot(accountID: accountID)
		#expect((snapshot.articlesByCollection[oldFolderID] ?? []).isEmpty)
		#expect((snapshot.articlesByCollection[oldChildID] ?? []).isEmpty)
		#expect(snapshot.articlesByCollection[newChildID]?.map(\.id) == [article.id])
		#expect(snapshot.continuationsByCollection[oldChildID] == nil)
		#expect(snapshot.continuationsByCollection[newChildID] == "design-next")
	}

	@Test func movingTheLastFeedOutOfTheOpenFolderLeavesASmartView() async throws {
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: MockHTTPClient(), offlineStore: store)
		let subscription = makeSubscription(id: "feed/1", key: "daily", title: "Daily", folder: "Design")
		let article = makeArticle(id: "daily-1", feedKey: "feed/1")
		installFeedLibrary(model, subscriptions: [subscription])
		let design = try #require(model.folderNavigationItems.first(where: { $0.title == "Design" }))
		let feed = try #require(model.feedNavigationItems(in: design).first)
		model.select(item: design)
		model.setArticles([article], for: design)
		model.setArticles([article], for: feed)

		let succeeded = await model.moveFeed(subscription, toFolderNames: ["Reading"])

		#expect(succeeded)
		#expect(model.folderNavigationItems.contains(where: { $0.title == "Design" }) == false)
		#expect(model.selectedCollection.smartSection == .forYou)
		#expect(model.navigation.item(withID: model.selectedCollection.id) != nil)
		let reading = try #require(model.folderNavigationItems.first(where: { $0.title == "Reading" }))
		let moved = try #require(model.feedNavigationItems(in: reading).first)
		#expect(model.allArticles(for: moved).map(\.id) == ["daily-1"])
		#expect((model.allArticles(for: design)).isEmpty)

		let snapshot = try await store.loadSnapshot(accountID: try #require(model.session).storageIdentity)
		#expect(snapshot.articlesByCollection[moved.id]?.map(\.id) == ["daily-1"])
		#expect((snapshot.articlesByCollection[design.id] ?? []).isEmpty)
	}

	@Test func movingAFeedOutOfALoadedFolderDropsThoseStories() async throws {
		let store = OfflineLibraryStore.inMemory()
		let model = try makeModel(httpClient: MockHTTPClient(), offlineStore: store)
		let daily = makeSubscription(id: "feed/1", key: "daily", title: "Daily", folder: "Design")
		let stay = makeSubscription(id: "feed/2", key: "stay", title: "Stay", folder: "Design")
		let dailyArticle = makeArticle(id: "daily-1", feedKey: "feed/1")
		let stayArticle = makeArticle(id: "stay-1", feedKey: "feed/2")
		installFeedLibrary(model, subscriptions: [daily, stay])
		let design = try #require(model.folderNavigationItems.first(where: { $0.title == "Design" }))
		model.select(item: design)
		model.setArticles([dailyArticle, stayArticle], for: design)

		let succeeded = await model.moveFeed(daily, toFolderNames: ["Reading"])

		#expect(succeeded)
		#expect(model.selectedCollection.id == design.id)
		#expect(model.allArticles(for: design).map(\.id) == ["stay-1"])
		let reading = try #require(model.folderNavigationItems.first(where: { $0.title == "Reading" }))
		#expect(model.feedNavigationItems(in: reading).map(\.title) == ["Daily"])

		let snapshot = try await store.loadSnapshot(accountID: try #require(model.session).storageIdentity)
		#expect(snapshot.articlesByCollection[design.id]?.map(\.id) == ["stay-1"])
	}

	@Test func olderLibraryLoadCannotReplaceNewerSubscriptions() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled)

		let olderLoad = Task { await model.loadLibrary(force: true) }
		let olderRequest = await controlled.nextRequest()
		let newerLoad = Task { await model.loadLibrary(force: true) }
		let newerRequest = await controlled.nextRequest()

		await controlled.resolve(newerRequest, data: try subscriptionsData([
				makeSubscription(id: "feed/2", key: "newer", title: "Newer", folder: nil),
			]))
			_ = await newerLoad.value
			await controlled.resolve(olderRequest, data: try subscriptionsData([
				makeSubscription(id: "feed/1", key: "older", title: "Older", folder: nil),
			]))
			_ = await olderLoad.value

		#expect(model.subscriptions.map(\.title) == ["Newer"])
	}

	@Test func forYouWidgetSnapshotSkipsReadRecommendationsAndKeepsLaterUnreadRows() throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let readLeaders = (1...5).map { index in
			makeArticle(id: "read-\(index)", isRead: true, receivedAt: 1_786_272_500 + TimeInterval(index), score: 90 - index)
		}
		let unreadTrail = [
			makeArticle(id: "unread-a", isRead: false, receivedAt: 1_786_272_200, score: 40),
			makeArticle(id: "unread-b", isRead: false, receivedAt: 1_786_272_100, score: 30),
		]
		model.setArticles(readLeaders + unreadTrail, for: .forYou)

		let snapshot = model.makeWidgetSnapshot()

		#expect(snapshot.forYou.map(\.id) == ["unread-a", "unread-b"])
	}

	@Test func recentWidgetSnapshotStillIncludesTheNewestReadStory() throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let newestRead = makeArticle(id: "newest-read", isRead: true, receivedAt: 1_786_273_000, score: 10, feedKey: "alpha")
		let olderUnread = makeArticle(id: "older-unread", isRead: false, receivedAt: 1_786_272_000, score: 80)
		model.setArticles([newestRead], for: .today)
		model.setArticles([olderUnread], for: .forYou)

		let snapshot = model.makeWidgetSnapshot()

		#expect(snapshot.recent.map(\.id).contains("newest-read"))
		#expect(snapshot.forYou.map(\.id) == ["older-unread"])
	}

	@Test func forYouWidgetSnapshotDropsAStoryAfterItIsMarkedRead() async throws {
		let model = try makeModel(httpClient: MockHTTPClient(statusCode: 500))
		let keep = makeArticle(id: "keep-unread", isRead: false, receivedAt: 1_786_272_200, score: 60)
		let finished = makeArticle(id: "just-read", isRead: false, receivedAt: 1_786_272_100, score: 50)
		model.setArticles([keep, finished], for: .forYou)
		#expect(model.makeWidgetSnapshot().forYou.map(\.id) == ["keep-unread", "just-read"])

		await model.setRead(finished, read: true)

		#expect(model.allArticles(for: .forYou).first(where: { $0.id == "just-read" })?.isRead == true)
		#expect(model.makeWidgetSnapshot().forYou.map(\.id) == ["keep-unread"])
	}

	@Test func disconnectedLibraryLoadCannotRestoreThePreviousAccountsSubscriptions() async throws {
		let controlled = ControlledHTTPClient()
		let model = try makeModel(httpClient: controlled)

		let load = Task { await model.loadLibrary(force: true) }
		let request = await controlled.nextRequest()
		model.disconnect()
		await controlled.resolve(request, data: try subscriptionsData([
			makeSubscription(id: "feed/old", key: "old", title: "Old account", folder: nil),
		]))
		_ = await load.value

		#expect(model.session == nil)
		#expect(model.subscriptions.isEmpty)
	}

	@Test func articleDeepLinkOpensTheFeedInsteadOfAnArbitraryCachedList() async throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		model.setNavigation(try makeNavigationState(unreadCount: 1), markAsLoaded: true)
		let article = makeArticle(id: "widget-story", feedKey: "alpha")
		let feed = try #require(model.navigation.items.first(where: { $0.kind == .feed }))
		let folder = try #require(model.folderNavigationItems.first)
		model.setArticles([article], for: .forYou)
		model.setArticles([article], for: .unread)
		model.setArticles([article], for: .today)
		model.setArticles([article], for: feed)
		model.select(section: .unread)

		await model.handleDeepLink(PigeonDeepLink.article("widget-story", collection: nil).url)

		#expect(model.selectedArticle?.id == article.id)
		#expect(model.selectedCollection.id == feed.id)
		#expect(model.isFolderExpanded(folder))
		#expect(model.preferredCompactColumn == .detail)
	}

	@Test func articleDeepLinkHonorsAnExplicitForYouCollection() async throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		model.setNavigation(try makeNavigationState(unreadCount: 1), markAsLoaded: true)
		let article = makeArticle(id: "foryou-story", feedKey: "alpha")
		let feed = try #require(model.navigation.items.first(where: { $0.kind == .feed }))
		model.setArticles([article], for: .forYou)
		model.setArticles([article], for: .unread)
		model.setArticles([article], for: feed)
		model.select(section: .unread)

		await model.handleDeepLink(
			PigeonDeepLink.article("foryou-story", collection: ReaderSection.forYou.rawValue).url
		)

		#expect(model.selectedArticle?.id == article.id)
		#expect(model.selectedCollection.smartSection == .forYou)
	}

	@Test func articleDeepLinkPrefersTodayWhenTheFeedRowIsMissing() async throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		model.setNavigation(try makeNavigationState(unreadCount: 1), markAsLoaded: true)
		let article = makeArticle(id: "today-story", feedKey: "unknown-feed")
		model.setArticles([article], for: .unread)
		model.setArticles([article], for: .forYou)
		model.setArticles([article], for: .today)
		model.select(section: .unread)

		await model.handleDeepLink(PigeonDeepLink.article("today-story", collection: nil).url)

		#expect(model.selectedArticle?.id == article.id)
		#expect(model.selectedCollection.smartSection == .today)
	}

	@Test func forYouWidgetSnapshotDeepLinksStayOnForYou() throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		model.setNavigation(try makeNavigationState(unreadCount: 1), markAsLoaded: true)
		let article = makeArticle(id: "widget-foryou", feedKey: "alpha")
		let todayArticle = makeArticle(id: "widget-today", receivedAt: Date.now.timeIntervalSince1970, feedKey: "alpha")
		model.setArticles([article], for: .forYou)
		model.setArticles([todayArticle], for: .today)
		model.writeWidgetSnapshot()

		let snapshot = PigeonWidgetSnapshot.load()
		let forYouLink = try #require(snapshot.forYou.first?.deepLink)
		#expect(PigeonDeepLink(url: forYouLink) == .article(article.id, collection: ReaderSection.forYou.rawValue))
		let recentLink = try #require(snapshot.recent.first(where: { $0.id == todayArticle.id })?.deepLink)
		#expect(PigeonDeepLink(url: recentLink) == .article(todayArticle.id, collection: ReaderSection.today.rawValue))
	}

	@Test func warmReloadBenchmarkBeforeAndAfterOptimization() async throws {
		var baselineLaunchSamples: [Double] = []
		var baselineRefreshSamples: [Double] = []
		var launchSamples: [Double] = []
		var refreshSamples: [Double] = []
		var launchRequests = 0
		var launchBytes = 0
		var refreshRequests = 0
		var refreshBytes = 0

		for run in 1...3 {
			let baseline = try await makeWarmBenchmarkModel()
			let baselineClient = PigeonAPIClient(
				session: try #require(baseline.model.session),
				httpClient: baseline.client,
			)
			let baselineLaunchStart = Date.now.timeIntervalSinceReferenceDate
			_ = try await baselineClient.incrementalSync(cursor: "warm-cursor")
				_ = await baseline.model.loadNavigation(force: true)
				_ = await baseline.model.loadLibrary(force: true)
			let baselineLaunchPage = try await baselineClient.recommendationsPage(from: baseline.collection.streamID)
			try await baseline.store.saveArticles(
				baselineLaunchPage.items,
				collectionID: baseline.collection.id,
				accountID: try #require(baseline.model.session?.storageIdentity),
			)
			try await baseline.store.saveNavigation(
				baseline.model.navigation,
				accountID: try #require(baseline.model.session?.storageIdentity),
			)
			baseline.model.setArticles(baselineLaunchPage.items, for: baseline.collection)
			baseline.model.writeWidgetSnapshot()
			let baselineLaunchElapsed = Date.now.timeIntervalSinceReferenceDate - baselineLaunchStart
			baselineLaunchSamples.append(baselineLaunchElapsed)

			await baseline.client.resetMetrics()
			let baselineRefreshStart = Date.now.timeIntervalSinceReferenceDate
			let baselineRefreshPage = try await baselineClient.recommendationsPage(from: baseline.collection.streamID)
			try await baseline.store.saveArticles(
				baselineRefreshPage.items,
				collectionID: baseline.collection.id,
				accountID: try #require(baseline.model.session?.storageIdentity),
			)
			try await baseline.store.saveNavigation(
				baseline.model.navigation,
				accountID: try #require(baseline.model.session?.storageIdentity),
			)
			baseline.model.setArticles(baselineRefreshPage.items, for: baseline.collection)
			baseline.model.writeWidgetSnapshot()
				_ = await baseline.model.loadNavigation(force: true)
			let baselineRefreshElapsed = Date.now.timeIntervalSinceReferenceDate - baselineRefreshStart
			baselineRefreshSamples.append(baselineRefreshElapsed)
			print("RELOAD_BENCH baseline run=\(run) launch=\(baselineLaunchElapsed) refresh=\(baselineRefreshElapsed)")

			let launch = try await makeWarmBenchmarkModel()
			let launchStart = Date.now.timeIntervalSinceReferenceDate
			async let shellPreparation: Void = launch.model.prepareOfflineLibrary()
			async let visibleCollectionLoad: Void = launch.model.load(collection: launch.collection)
			_ = await (shellPreparation, visibleCollectionLoad)
			launch.model.select(item: launch.collection)
			let launchElapsed = Date.now.timeIntervalSinceReferenceDate - launchStart
			let launchMetrics = await launch.client.metrics()
			launchSamples.append(launchElapsed)
			launchRequests += launchMetrics.requestCount
			launchBytes += launchMetrics.byteCount
			print("RELOAD_BENCH launch run=\(run) seconds=\(launchElapsed) requests=\(launchMetrics.requestCount) bytes=\(launchMetrics.byteCount)")

			await launch.client.resetMetrics()
			let refreshStart = Date.now.timeIntervalSinceReferenceDate
			await launch.model.refresh(collection: launch.collection)
			let refreshElapsed = Date.now.timeIntervalSinceReferenceDate - refreshStart
			let refreshMetrics = await launch.client.metrics()
			refreshSamples.append(refreshElapsed)
			refreshRequests += refreshMetrics.requestCount
			refreshBytes += refreshMetrics.byteCount
			print("RELOAD_BENCH refresh run=\(run) seconds=\(refreshElapsed) requests=\(refreshMetrics.requestCount) bytes=\(refreshMetrics.byteCount)")
			#expect(launchMetrics.paths == ["/api/v1/sync"])
			#expect(refreshMetrics.paths == ["/api/v1/sync"])
		}

		let baselineLaunchMedian = median(baselineLaunchSamples)
		let baselineRefreshMedian = median(baselineRefreshSamples)
		let launchMedian = median(launchSamples)
		let refreshMedian = median(refreshSamples)
		print("RELOAD_BENCH summary baselineLaunchMedian=\(baselineLaunchMedian) launchMedian=\(launchMedian) baselineRefreshMedian=\(baselineRefreshMedian) refreshMedian=\(refreshMedian) launchAvgRequests=\(launchRequests / 3) launchAvgBytes=\(launchBytes / 3) refreshAvgRequests=\(refreshRequests / 3) refreshAvgBytes=\(refreshBytes / 3)")
		// The network baseline now makes one contents request per page instead of
		// five sequential chunks, so the warm path's advantage is ~4-6x, not 10x.
		#expect(launchMedian <= baselineLaunchMedian * 0.3)
		#expect(refreshMedian <= baselineRefreshMedian * 0.3)
	}

	private func median(_ samples: [Double]) -> Double {
		let sorted = samples.sorted()
		return sorted[sorted.count / 2]
	}

	private func makeCachedFolderFixture(
		token: String = "cached-folder-account",
		selectedNavigationID: String = ReaderSection.forYou.rawValue,
	) async throws -> (
		session: PigeonSession,
		store: OfflineLibraryStore,
		subscription: FeedSubscription,
		folder: ReaderNavigationItem,
		cachedArticle: Recommendation
	) {
		let session = try makeSession(token: token)
		let store = OfflineLibraryStore.inMemory()
		let subscription = makeSubscription(id: "feed/7", key: "alpha", title: "Alpha", folder: "News")
		let readerSubscription = ReaderSubscription(
			id: subscription.id,
			title: subscription.title,
			categories: [ReaderSubscriptionCategory(id: "user/-/label/News", label: "News")],
			url: subscription.url.absoluteString,
		)
		let navigation = ReaderNavigationCatalog.make(
			subscriptions: [readerSubscription],
			unreadCounts: [],
			smartCounts: ReaderNavigationSmartCounts(forYou: 0, today: 0, unread: 0, starred: 0),
		)
		let folder = try #require(navigation.folderItems.first)
		let cachedArticle = makeArticle(id: "cached-folder", feedKey: "alpha")
		let restoration = ReaderRestorationState(
			selectedNavigationID: selectedNavigationID,
			selectedArticleIDs: [:],
			sortOrders: [:],
			articleFilters: [:],
			sidebarFilter: ReaderSidebarFilter.all.rawValue,
			expandedFolderIDs: [],
			compactColumn: .content,
			readerModes: [:],
			articleScrollOffsets: [:],
		)
		let accountID = session.storageIdentity
		try await store.saveNavigation(navigation, accountID: accountID)
		try await store.saveSubscriptions([subscription], accountID: accountID)
		try await store.saveArticles([cachedArticle], collectionID: folder.id, accountID: accountID)
		try await store.saveRestoration(restoration, accountID: accountID)
		try await store.apply(
			IncrementalSyncPage(cursor: "warm-cursor", hasMore: false, changes: []),
			accountID: accountID,
		)
		try await store.finishSynchronization(accountID: accountID)
		return (session, store, subscription, folder, cachedArticle)
	}

	private func makeWarmPreparationModel(
		httpClient: any HTTPClient,
		alsoCached otherCollections: [ReaderNavigationItem] = [],
	) async throws -> ReaderAppModel {
		let session = try makeSession(token: "warm-preparation-token")
		let store = OfflineLibraryStore.inMemory()
		let collection = ReaderNavigationItem.smart(.forYou, unreadCount: 1)
		let navigation = ReaderNavigationState(
			items: ReaderSection.allCases.map { section in
				ReaderNavigationItem.smart(section, unreadCount: section == .forYou ? 1 : 0)
			},
			expandedFolderIDs: [],
		)
		try await store.beginFullRebuild(accountID: session.storageIdentity, at: Date(timeIntervalSince1970: 1_000))
		try await store.apply(
			IncrementalSyncPage(cursor: "warm-cursor", hasMore: false, changes: []),
			accountID: session.storageIdentity,
		)
		try await store.saveNavigation(navigation, accountID: session.storageIdentity)
		try await store.finishSynchronization(accountID: session.storageIdentity, at: .now)
		try await store.saveArticles(
			[makeArticle(id: "cached-for-you")],
			collectionID: collection.id,
			accountID: session.storageIdentity,
		)
		for other in otherCollections {
			try await store.saveArticles(
				[makeArticle(id: "cached-\(other.id)")],
				collectionID: other.id,
				accountID: session.storageIdentity,
			)
		}
		try await store.saveRestoration(
			ReaderRestorationState(
				selectedNavigationID: collection.id,
				selectedArticleIDs: [:],
				sortOrders: [:],
				articleFilters: [:],
				sidebarFilter: ReaderSidebarFilter.all.rawValue,
				expandedFolderIDs: [],
				compactColumn: .content,
				readerModes: [:],
				articleScrollOffsets: [:],
			),
			accountID: session.storageIdentity,
		)
		return try makeModel(
			httpClient: httpClient,
			session: session,
			offlineStore: store,
		)
	}

	private func makeWarmFeedModel(
		httpClient: any HTTPClient,
		cachedHTML: String = "<p>Body</p>",
		continuation: String? = nil,
	) async throws -> (model: ReaderAppModel, collection: ReaderNavigationItem, store: OfflineLibraryStore) {
		let session = try makeSession(token: "warm-feed-token")
		let store = OfflineLibraryStore.inMemory()
		let collection = ReaderNavigationItem(
			id: "feed/7",
			title: "Daily Brief",
			streamID: "feed/7",
			kind: .feed,
			unreadCount: 1,
			parentID: nil,
			feedKey: "daily",
			iconURL: nil,
			smartSection: nil,
		)
		let navigation = ReaderNavigationState(
			items: ReaderSection.allCases.map { ReaderNavigationItem.smart($0) } + [collection],
			expandedFolderIDs: [],
		)
		try await store.beginFullRebuild(accountID: session.storageIdentity, at: Date(timeIntervalSince1970: 1_000))
		try await store.apply(
			IncrementalSyncPage(cursor: "warm-cursor", hasMore: false, changes: []),
			accountID: session.storageIdentity,
		)
		try await store.saveNavigation(navigation, accountID: session.storageIdentity)
		try await store.finishSynchronization(accountID: session.storageIdentity, at: .now)
		try await store.saveSubscriptions(
			[makeSubscription(id: collection.id, key: "daily", title: collection.title, folder: nil)],
			accountID: session.storageIdentity,
		)
		try await store.saveArticles(
			[makeArticle(id: "cached-feed-article", feedKey: "daily", html: cachedHTML)],
			collectionID: collection.id,
			accountID: session.storageIdentity,
		)
		try await store.saveArticles(
			[makeArticle(id: "cached-home-for-you")],
			collectionID: ReaderSection.forYou.rawValue,
			accountID: session.storageIdentity,
		)
		try await store.saveCollectionContinuation(
			continuation,
			collectionID: collection.id,
			accountID: session.storageIdentity,
		)
		try await store.saveRestoration(
			ReaderRestorationState(
				selectedNavigationID: collection.id,
				selectedArticleIDs: [:],
				sortOrders: [:],
				articleFilters: [:],
				sidebarFilter: ReaderSidebarFilter.all.rawValue,
				expandedFolderIDs: [],
				compactColumn: .content,
				readerModes: [:],
				articleScrollOffsets: [:],
			),
			accountID: session.storageIdentity,
		)
		let model = try makeModel(httpClient: httpClient, session: session, offlineStore: store)
		return (model, collection, store)
	}

	private func makeWarmBenchmarkModel() async throws -> (
		model: ReaderAppModel,
		client: BenchmarkHTTPClient,
		store: OfflineLibraryStore,
		collection: ReaderNavigationItem,
	) {
		let session = try makeSession(token: "benchmark-token")
		let store = OfflineLibraryStore.inMemory()
		let client = BenchmarkHTTPClient()
		let collection = ReaderNavigationItem(
			id: "feed/7",
			title: "Benchmark Feed",
			streamID: "feed/7",
			kind: .feed,
			unreadCount: 50,
			parentID: nil,
			feedKey: "daily",
			iconURL: nil,
			smartSection: nil,
		)
		let navigation = ReaderNavigationState(
			items: ReaderSection.allCases.map { section in
				ReaderNavigationItem.smart(section, unreadCount: section == .unread ? 50 : 0)
			} + [collection],
			expandedFolderIDs: [],
		)
		let articles = (0..<50).map { index in
			makeArticle(
				id: "item-\(index)",
				feedKey: "daily",
				readerId: "item-\(index)",
			)
		}
		try await store.beginFullRebuild(accountID: session.storageIdentity, at: Date(timeIntervalSince1970: 1_000))
		try await store.apply(
			IncrementalSyncPage(cursor: "warm-cursor", hasMore: false, changes: []),
			accountID: session.storageIdentity,
		)
		try await store.saveNavigation(navigation, accountID: session.storageIdentity)
		try await store.finishSynchronization(accountID: session.storageIdentity, at: .now)
		try await store.saveSubscriptions(
			[makeSubscription(id: collection.id, key: "daily", title: collection.title, folder: nil)],
			accountID: session.storageIdentity,
		)
		try await store.saveArticles(articles, collectionID: collection.id, accountID: session.storageIdentity)
		try await store.saveArticles(
			[makeArticle(id: "cached-home-for-you")],
			collectionID: ReaderSection.forYou.rawValue,
			accountID: session.storageIdentity,
		)
		try await store.saveCollectionContinuation(
			"page-2",
			collectionID: collection.id,
			accountID: session.storageIdentity,
		)
		let restoration = ReaderRestorationState(
			selectedNavigationID: collection.id,
			selectedArticleIDs: [:],
			sortOrders: [:],
			articleFilters: [:],
			sidebarFilter: ReaderSidebarFilter.all.rawValue,
			expandedFolderIDs: [],
			compactColumn: .content,
			readerModes: [:],
			articleScrollOffsets: [:],
		)
		try await store.saveRestoration(restoration, accountID: session.storageIdentity)
		let model = try makeModel(httpClient: client, session: session, offlineStore: store)
		return (model, client, store, collection)
	}

	@Test func readerModeFollowsAFeedAcrossForYouAndStreamKeys() throws {
		let suiteName = "pigeon-reader-mode-model-\(UUID().uuidString)"
		let defaults = try #require(UserDefaults(suiteName: suiteName))
		defer { defaults.removePersistentDomain(forName: suiteName) }
		let store = ReaderModeStore(defaults: defaults)
		let model = try makeModel(httpClient: MockHTTPClient(), readerModeStore: store)
		model.setNavigation(try makeNavigationState(unreadCount: 0))

		#expect(model.readerMode(for: "alpha") == .feedContent)
		#expect(model.readerMode(for: "feed/7") == .feedContent)

		model.setReaderMode(.readerView, for: "alpha")
		#expect(model.readerMode(for: "feed/7") == .readerView)
		let session = try #require(model.session)
		#expect(store.mode(for: "feed/7", session: session) == .readerView)

		model.setReaderMode(.website, for: "feed/7")
		#expect(model.readerMode(for: "alpha") == .website)
		#expect(store.mode(for: "alpha", session: session) == .website)
	}

	@Test func readerModeFindsALegacyKeyAfterNavigationLoads() throws {
		let suiteName = "pigeon-reader-mode-legacy-\(UUID().uuidString)"
		let defaults = try #require(UserDefaults(suiteName: suiteName))
		defer { defaults.removePersistentDomain(forName: suiteName) }
		let store = ReaderModeStore(defaults: defaults)
		store.setMode(.website, for: "alpha")
		let model = try makeModel(httpClient: MockHTTPClient(), readerModeStore: store)

		#expect(model.readerMode(for: "feed/7") == .feedContent)

		model.setNavigation(try makeNavigationState(unreadCount: 0))

		#expect(model.readerMode(for: "feed/7") == .website)
		#expect(model.readerMode(for: "alpha") == .website)
	}

	@Test func urlLessArticleDoesNotRewriteStoredFeedReaderMode() throws {
		let suiteName = "pigeon-reader-mode-urlless-\(UUID().uuidString)"
		let defaults = try #require(UserDefaults(suiteName: suiteName))
		defer { defaults.removePersistentDomain(forName: suiteName) }
		let model = try makeModel(
			httpClient: MockHTTPClient(),
			readerModeStore: ReaderModeStore(defaults: defaults),
		)
		model.setNavigation(try makeNavigationState(unreadCount: 0))
		let withURL = makeArticle(
			id: "with-url",
			feedKey: "alpha",
			originalURL: URL(string: "https://example.com/story"),
		)
		let withoutURL = makeArticle(id: "no-url", feedKey: "feed/7")

		model.setReaderMode(.readerView, for: withURL)
		#expect(model.readerMode(for: "feed/7") == .readerView)

		model.setReaderMode(.feedContent, for: withoutURL)

		#expect(model.readerMode(for: "alpha") == .readerView)
		#expect(model.readerMode(for: "feed/7") == .readerView)
	}

	@Test func failedSearchKeepsThePreviousResultsUntilASuccessfulReplacement() async throws {
		let store = ScriptedSearchOfflineLibraryStore()
		let model = try makeModel(httpClient: MockHTTPClient(), offlineStore: store)
		let collection = ReaderNavigationItem.smart(.forYou)
		let article = makeArticle(id: "saved")
		let accountID = try #require(model.session?.storageIdentity)
		try await store.saveArticles([article], collectionID: collection.id, accountID: accountID)
		let first = await model.searchArticles(query: "Story", scope: .collection, in: collection)
		#expect(first == .completed)
		#expect(model.searchResults.map(\.id) == [article.id])
		await store.failNextSearch(with: URLError(.cannotOpenFile))
		let failed = await model.searchArticles(query: "missing", scope: .collection, in: collection)
		#expect(failed == .failed)
		#expect(model.searchResults.map(\.id) == [article.id])
		#expect(model.isSearchingArticles == false)
		let retried = await model.searchArticles(query: "missing", scope: .collection, in: collection)
		#expect(retried == .completed)
		#expect(model.searchResults.isEmpty)
	}

	@Test func manualReadUndoRestoresAStoryRemovedByTheUnreadFilter() async throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let article = makeArticle(id: "undo-read")
		model.articles = [article]
		model.articleFilter = .unread

		await model.setRead(article, read: true, offersUndo: true)
		let undo = try #require(model.articleUndo)
		#expect(model.articles.map(\.id) == [article.id])
		#expect(model.articles.first?.isRead == true)
		#expect(undo.message == "Marked read")
		await model.undoArticleAction(id: undo.id)

		#expect(model.articles.map(\.id) == [article.id])
		#expect(model.articles.first?.isRead == false)
		#expect(model.articleUndo == nil)
	}

	@Test func starUndoUpdatesEveryCachedCopy() async throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let article = makeArticle(id: "undo-star", receivedAt: Date.now.timeIntervalSince1970)
		model.setArticles([article], for: .forYou)
		model.setArticles([article], for: .today)
		await model.setStarred(article, starred: true, offersUndo: true)
		let undo = try #require(model.articleUndo)
		#expect(model.allArticles(for: .today).first?.isStarred == true)

		await model.undoArticleAction(id: undo.id)
		#expect(model.allArticles(for: .forYou).first?.isStarred == false)
		#expect(model.allArticles(for: .today).first?.isStarred == false)
	}

	@Test func oldUndoCannotReverseANewerAction() async throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let first = makeArticle(id: "first-undo")
		let second = makeArticle(id: "second-undo")
		model.articles = [first, second]
		await model.setRead(first, read: true, offersUndo: true)
		let previousUndo = try #require(model.articleUndo)
		await model.setStarred(second, starred: true, offersUndo: true)
		let latestUndo = try #require(model.articleUndo)

		await model.undoArticleAction(id: previousUndo.id)
		model.dismissArticleUndo(id: previousUndo.id)
		#expect(model.article(withId: first.id)?.isRead == true)
		#expect(model.article(withId: second.id)?.isStarred == true)
		#expect(model.articleUndo?.id == latestUndo.id)
	}

	@Test func automaticReadDoesNotOfferUndoAndSupersedesStaleManualUndo() async throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let article = makeArticle(id: "auto-read")
		model.articles = [article]
		await model.setRead(article, read: true)
		#expect(model.articleUndo == nil)
		await model.setRead(article, read: false, offersUndo: true)
		#expect(model.articleUndo != nil)
		await model.setRead(article, read: true)
		#expect(model.articleUndo == nil)
		#expect(model.article(withId: article.id)?.isRead == true)
	}

	@Test func disconnectClearsIndividualUndoAndCannotChangeTheNextAccount() async throws {
		let model = try makeModel(httpClient: MockHTTPClient())
		let article = makeArticle(id: "account-undo")
		model.articles = [article]
		await model.setStarred(article, starred: true, offersUndo: true)
		let undo = try #require(model.articleUndo)
		model.disconnect()
		#expect(model.articleUndo == nil)
		await model.undoArticleAction(id: undo.id)
		#expect(model.articles.isEmpty)
	}

	@Test func readerDocumentIsReusedUntilItsDownloadedArticleChanges() async throws {
		let extractor = ScriptedReaderViewExtractor(htmlDocument: try ReaderViewDocument(contentHTML: "<p>Prepared body</p>"))
		let model = try makeModel(httpClient: MockHTTPClient(), readerViewExtractor: extractor)
		let article = makeArticle(id: "prepared")
		_ = try await model.loadReaderView(for: article)
		_ = try await model.loadReaderView(for: article)
		#expect(extractor.htmlExtractionCount == 1)
		let changed = makeArticle(id: article.id, html: "<p>Updated article body</p>")
		_ = try await model.loadReaderView(for: changed)
		#expect(extractor.htmlExtractionCount == 2)
	}

	@Test func addFeedLoadsTheFirstYouTubeSubscriptionIntoTheUnreadSidebarAndShowsItsLatestItems() async throws {
		let httpClient = PostAddYouTubeFeedHTTPClient()
		let model = try makeModel(httpClient: httpClient)
		model.sidebarFilter = .unread
		#expect(model.subscriptions.isEmpty)

		let added = await model.addFeed(
			urlText: "https://www.youtube.com/feeds/videos.xml?channel_id=UCnative3feed",
			folderName: "Creators",
		)

		#expect(added)
		#expect(model.subscriptions.count == 1)
		#expect(model.subscriptions.first?.title == "Native YouTube Channel")
		#expect(model.subscriptions.first?.folderNames == ["Creators"])

		let folder = try #require(model.folderNavigationItems.first(where: { $0.id == PostAddYouTubeFeedHTTPClient.folderID }))
		let feed = try #require(model.feedNavigationItems(in: folder).first(where: { $0.streamID == PostAddYouTubeFeedHTTPClient.feedID }))
		#expect(folder.unreadCount == 3)
		#expect(feed.unreadCount == 3)
		#expect(model.navigation.item(withID: ReaderSection.unread.rawValue)?.unreadCount == 3)
		#expect(model.visibleFolderNavigationItems.map(\.id) == [folder.id])
		#expect(model.visibleFeedNavigationItems(in: folder).map(\.id) == [feed.id])

		model.select(item: feed)
		await model.load(collection: feed, force: true)

		#expect(model.selectedCollection.id == feed.id)
		#expect(model.articles(for: feed).count == 3)
		#expect(model.articles(for: feed).map(\.id) == [
			"youtube-video-3",
			"youtube-video-2",
			"youtube-video-1",
		])
		#expect(model.articles(for: feed).allSatisfy { $0.feedKey == PostAddYouTubeFeedHTTPClient.feedID })

		let requests = await httpClient.requests()
		#expect(requests.contains { $0.path == "/reader/api/0/subscription/quickadd" })
		#expect(requests.contains { $0.path == "/reader/api/0/subscription/edit" })
		#expect(requests.filter { $0.path == "/reader/api/0/subscription/list" }.count >= 2)
		#expect(requests.filter { $0.path == "/reader/api/0/stream/items/contents" }.count == 1)
	}

	private func makeModel(
		httpClient: any HTTPClient,
		articleFilterStore: ReaderArticleFilterStore? = nil,
		readerModeStore: ReaderModeStore? = nil,
		session: PigeonSession? = nil,
		readerViewExtractor: (any ReaderViewExtracting)? = nil,
		offlineStore: (any OfflineLibraryStoring)? = nil,
		bootstrapProvider: (any OfflineLibraryBootstrapProviding)? = nil,
		offlineSynchronizationEnabled: Bool = true,
		offlineSyncDelay: @escaping @Sendable (UInt64) async throws -> Void = { _ in },
		sceneBackgroundTasks: (any SceneBackgroundTaskRunning)? = nil,
		prepareWidgetSnapshot: @escaping WidgetSnapshotBuilder.Prepare = WidgetSnapshotBuilder.prepare,
		saveWidgetSnapshot: @escaping @MainActor (PigeonWidgetSnapshot) -> Void = { $0.save() },
		prepareCachedSnapshot: @escaping CachedLibrarySnapshotPreparation.Prepare = CachedLibrarySnapshotPreparation.prepare,
	) throws -> ReaderAppModel {
		let baseURL = try #require(URL(string: "https://pigeon.test"))
		let storedSession = session ?? PigeonSession(baseURL: baseURL, token: "server-token")
		let isolatedDefaults = try #require(UserDefaults(suiteName: "pigeon-article-filter-\(UUID().uuidString)"))
		return ReaderAppModel(
			sessionStore: TestSessionStore(session: storedSession),
			httpClient: httpClient,
			readerModeStore: readerModeStore ?? ReaderModeStore(defaults: isolatedDefaults),
			articleFilterStore: articleFilterStore ?? ReaderArticleFilterStore(defaults: isolatedDefaults),
			smartViewStore: ReaderSmartViewStore(defaults: isolatedDefaults),
			offlineStore: offlineStore ?? OfflineLibraryStore.inMemory(),
			offlineSynchronizationEnabled: offlineSynchronizationEnabled,
			readerTypography: ReaderTypographySettings(defaults: isolatedDefaults),
			keyboardShortcuts: ReaderKeyboardShortcutSettings(defaults: isolatedDefaults),
			readerViewExtractor: readerViewExtractor,
			bootstrapProvider: bootstrapProvider,
			offlineSyncDelay: offlineSyncDelay,
			sceneBackgroundTasks: sceneBackgroundTasks ?? UIApplicationSceneBackgroundTaskRunner.shared,
			prepareWidgetSnapshot: prepareWidgetSnapshot,
			saveWidgetSnapshot: saveWidgetSnapshot,
			prepareCachedSnapshot: prepareCachedSnapshot,
		)
	}

	private func makeSession(token: String) throws -> PigeonSession {
		PigeonSession(baseURL: try #require(URL(string: "https://pigeon.test")), token: token)
	}

	private func makeNavigationState(unreadCount: Int) throws -> ReaderNavigationState {
		ReaderNavigationCatalog.make(
			subscriptions: [
				ReaderSubscription(
					id: "feed/7",
					title: "Alpha",
					categories: [ReaderSubscriptionCategory(id: "user/-/label/Work", label: "Work")],
					url: "https://pigeon.test/feed/alpha",
				),
			],
			unreadCounts: [
				ReaderUnreadCount(id: "feed/7", count: unreadCount),
				ReaderUnreadCount(id: "user/-/label/Work", count: unreadCount),
				ReaderUnreadCount(id: "user/-/state/com.google/reading-list", count: unreadCount),
			],
			smartCounts: ReaderNavigationSmartCounts(
				forYou: unreadCount,
				today: unreadCount,
				unread: unreadCount,
				starred: unreadCount,
				lastSevenDays: unreadCount,
			),
		)
	}

	private func makeUncategorizedFeedNavigation(
		subscription: FeedSubscription,
		unreadCount: Int,
	) throws -> ReaderNavigationState {
		try makeUncategorizedFeedNavigation(subscriptions: [subscription], unreadCount: unreadCount)
	}

	private func makeUncategorizedFeedNavigation(
		subscriptions: [FeedSubscription],
		unreadCount: Int,
	) throws -> ReaderNavigationState {
		ReaderNavigationCatalog.make(
			subscriptions: subscriptions.map {
				ReaderSubscription(
					id: $0.id,
					title: $0.title,
					categories: $0.categories.map { ReaderSubscriptionCategory(id: $0.id, label: $0.label) },
					url: $0.url.absoluteString,
				)
			},
			unreadCounts: subscriptions.map { ReaderUnreadCount(id: $0.id, count: unreadCount) },
			smartCounts: ReaderNavigationSmartCounts(
				forYou: unreadCount,
				today: unreadCount,
				unread: unreadCount,
				starred: 0,
			),
		)
	}

	private func makeFolderFeedNavigation(
		subscription: FeedSubscription,
		unreadCount: Int,
	) throws -> ReaderNavigationState {
		ReaderNavigationCatalog.make(
			subscriptions: [
				ReaderSubscription(
					id: subscription.id,
					title: subscription.title,
					categories: subscription.categories.map { ReaderSubscriptionCategory(id: $0.id, label: $0.label) },
					url: subscription.url.absoluteString,
				),
			],
			unreadCounts: [
				ReaderUnreadCount(id: subscription.id, count: unreadCount),
				ReaderUnreadCount(id: "user/-/label/Design", count: unreadCount),
			],
			smartCounts: ReaderNavigationSmartCounts(
				forYou: unreadCount,
				today: unreadCount,
				unread: unreadCount,
				starred: 0,
			),
		)
	}

	private func makePaginationCollection() -> ReaderNavigationItem {
		ReaderNavigationItem(
			id: "user/-/label/News",
			title: "News",
			streamID: "user/-/label/News",
			kind: .folder,
			unreadCount: 3,
			parentID: nil,
			feedKey: nil,
			iconURL: nil,
			smartSection: nil,
		)
	}

	private func installSubscriptions(
		_ subscriptions: [FeedSubscription],
		on model: ReaderAppModel,
		unreadCount: Int = 1,
	) {
		model.setSubscriptions(subscriptions)
		var unreadCounts = subscriptions.map { ReaderUnreadCount(id: $0.id, count: unreadCount) }
		var seenFolders = Set<String>()
		for subscription in subscriptions {
			for name in subscription.folderNames where seenFolders.insert(name).inserted {
				unreadCounts.append(ReaderUnreadCount(id: "user/-/label/\(name)", count: unreadCount))
			}
		}
		model.setNavigation(
			ReaderNavigationCatalog.make(
				subscriptions: subscriptions.map { subscription in
					ReaderSubscription(
						id: subscription.id,
						title: subscription.title,
						categories: subscription.categories.map {
							ReaderSubscriptionCategory(id: $0.id, label: $0.label)
						},
						url: subscription.url.absoluteString,
					)
				},
				unreadCounts: unreadCounts,
				smartCounts: ReaderNavigationSmartCounts(
					forYou: unreadCount,
					today: unreadCount,
					unread: unreadCount,
					starred: 0,
				),
			),
			markAsLoaded: true,
		)
	}

	private func installFeedLibrary(
		_ model: ReaderAppModel,
		subscriptions: [FeedSubscription],
		unreadCount: Int = 1,
	) {
		installSubscriptions(subscriptions, on: model, unreadCount: unreadCount)
	}

	private func makeStaleFeed(_ subscription: FeedSubscription) -> StaleFeed {
		StaleFeed(
			feedKey: subscription.feedKey, streamId: subscription.id, title: subscription.title,
			sourceType: "rss", sourceURL: nil, siteURL: nil, lastArticleAt: nil,
			lastSuccessAt: nil, httpStatus: nil, archived: false,
		)
	}

	private func makeSubscription(id: String, key: String, title: String, folder: String?) -> FeedSubscription {
		guard let url = URL(string: "https://pigeon.test/feed/\(key)") else {
			preconditionFailure("Invalid test URL")
		}
		let categories = folder.map { [FeedCategory(id: "user/-/label/\($0)", label: $0)] } ?? []
		return FeedSubscription(id: id, title: title, categories: categories, url: url, htmlUrl: nil, iconUrl: nil)
	}

	private func seedLongOfflineQueue(databaseURL: URL, accountID: String, targetID: String, targetKind: OfflineMutationKind) throws {
		var connection: OpaquePointer?
		try #require(sqlite3_open_v2(databaseURL.path, &connection, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
		let database = try #require(connection)
		defer { sqlite3_close(database) }
		try #require(sqlite3_exec(database, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK)
		var prepared: OpaquePointer?
		try #require(sqlite3_prepare_v2(database, "INSERT INTO pending_actions (account_id, id, kind, payload, created_at) VALUES (?, ?, ?, ?, ?)", -1, &prepared, nil) == SQLITE_OK)
		let statement = try #require(prepared)
		defer { sqlite3_finalize(statement) }
		let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
		let encoder = JSONEncoder()
		let startedAt = Date.now.timeIntervalSince1970 - 10_000
		// Persist the same Codable payloads as enqueue, in FIFO order. Bulk
		// setup avoids repeatedly projecting the entire prefix during fixture creation.
		for index in 0..<10_000 {
			let mutation = OfflineMutation(
				id: index == 0 ? "older-target-choice" : "other-offline-read-\(index)",
				kind: index == 0 ? targetKind : .setRead,
				itemIds: [index == 0 ? targetID : String(index + 1_000)], value: true, scope: .single,
			)
			let payload = try encoder.encode(mutation)
			try #require(accountID.withCString { sqlite3_bind_text(statement, 1, $0, -1, transient) } == SQLITE_OK)
			try #require(mutation.id.withCString { sqlite3_bind_text(statement, 2, $0, -1, transient) } == SQLITE_OK)
			try #require(mutation.kind.rawValue.withCString { sqlite3_bind_text(statement, 3, $0, -1, transient) } == SQLITE_OK)
			try #require(payload.withUnsafeBytes { sqlite3_bind_blob(statement, 4, $0.baseAddress, Int32($0.count), transient) } == SQLITE_OK)
			try #require(sqlite3_bind_double(statement, 5, startedAt + Double(index)) == SQLITE_OK)
			try #require(sqlite3_step(statement) == SQLITE_DONE)
			try #require(sqlite3_reset(statement) == SQLITE_OK)
			try #require(sqlite3_clear_bindings(statement) == SQLITE_OK)
		}
		try #require(sqlite3_exec(database, "COMMIT", nil, nil, nil) == SQLITE_OK)
	}

	private func makeArticle(
		id: String,
		isRead: Bool = false,
		isStarred: Bool = false,
		receivedAt: TimeInterval = 1_786_272_000,
		score: Int = 50,
		feedKey: String = "daily",
		readerId: String? = nil,
		receivedDate: Date? = nil,
		html: String = "<p>Body</p>",
		originalURL: URL? = nil,
		title: String? = nil,
		contentVersion: String? = nil,
	) -> Recommendation {
		Recommendation(
			id: id,
			readerId: readerId ?? "tag:google.com,2005:reader/item/\(id)",
			feedKey: feedKey,
			source: "Daily",
			title: title ?? "Story \(id)",
			html: html,
			text: "Body",
			originalURL: originalURL,
			receivedAt: receivedDate ?? Date(timeIntervalSince1970: receivedAt),
			isRead: isRead,
			isStarred: isStarred,
			score: score,
			confidence: 0,
			sampleCount: 0,
			explanation: "Starting with recency",
			learningState: "Starting with recency",
			contentVersion: contentVersion,
		)
	}

	private func editTagReaderIDs(from requests: [MockHTTPClient.RequestSnapshot]) -> [String] {
		requests
			.filter { $0.url.path == "/api/v1/mutations" }
			.compactMap(\.body)
			.compactMap { try? JSONDecoder().decode(OfflineMutationEnvelope.self, from: $0) }
			.flatMap { $0.mutations.flatMap(\.itemIds) }
	}

	private func responseData(items: [Recommendation], continuation: String? = nil) throws -> Data {
		let response = RecommendationsResponse(
			generatedAt: Date(timeIntervalSince1970: 1_786_272_000),
			view: "for-you",
			items: items,
			continuation: continuation
		)
		let encoder = JSONEncoder()
		encoder.dateEncodingStrategy = .iso8601
		return try encoder.encode(response)
	}

	private func personalizationData(topics: [String]) throws -> Data {
		let snapshot = PersonalizationSnapshot(
			exportedAt: Date(timeIntervalSince1970: 1_786_272_000),
			policy: PersonalizationPolicy(
				plainLanguageSummary: "Signals",
				confirmedSignals: [],
				confirmationRule: "Confirmed",
				retention: "Retained",
			),
			history: [],
			monitoredTopics: topics,
		)
		let encoder = JSONEncoder()
		encoder.dateEncodingStrategy = .iso8601
		return try encoder.encode(snapshot)
	}

	private func appliedMutationResponse(for request: ControlledHTTPClient.PendingRequest) throws -> Data {
		let envelope = try JSONDecoder().decode(
			OfflineMutationEnvelope.self,
			from: try #require(request.request.httpBody),
		)
		let results = envelope.mutations.map { mutation in
			"{\"mutationId\":\"\(mutation.id)\",\"status\":\"applied\",\"appliedAt\":\"2026-09-06T12:00:00Z\",\"error\":null}"
		}.joined(separator: ",")
		return Data("{\"results\":[\(results)]}".utf8)
	}

	private func continuingSyncPage(cursor: String) -> Data {
		Data("{\"cursor\":\"\(cursor)\",\"hasMore\":true,\"changes\":[]}".utf8)
	}

	private func emptySyncPage(cursor: String) -> Data {
		Data("{\"cursor\":\"\(cursor)\",\"hasMore\":false,\"changes\":[]}".utf8)
	}

	/// A `GET /api/v1/library` page with snapshot cursor `v1:9`: the "daily"
	/// feed (stream `feed/1`) and unread articles without bodies.
	private func libraryListingPage(
		continuation: String?,
		articleIDs: [String],
		withFeed: Bool = true,
		receivedAt: [String: String] = [:],
	) -> Data {
		let continuationJSON = continuation.map { "\"\($0)\"" } ?? "null"
		let feeds = withFeed
			? #"[{"feedKey":"daily","streamId":"feed/1","title":"Daily","isActive":true,"folders":[],"sourceType":"rss"}]"#
			: "[]"
		let articles = articleIDs.map { id in
			let received = receivedAt[id] ?? "2026-08-15T11:00:00.000Z"
			return #"{"id":"\#(id)","readerId":"reader-\#(id)","feedKey":"daily","source":"Daily","title":"Story \#(id)","receivedAt":"\#(received)","isRead":false,"isStarred":false,"isBodyPruned":false}"#
		}
		return Data(#"{"snapshotCursor":"v1:9","continuation":\#(continuationJSON),"feeds":\#(feeds),"articles":[\#(articles.joined(separator: ","))]}"#.utf8)
	}

	/// A cache written before integrity tracking: it has to be rebuilt.
	private func makeLegacyCacheStore(session: PigeonSession) async throws -> OfflineLibraryStore {
		let store = OfflineLibraryStore.inMemory()
		try await store.saveNavigation(
			ReaderNavigationState(items: [.smart(.forYou, unreadCount: 1)], expandedFolderIDs: []),
			accountID: session.storageIdentity,
		)
		try await store.saveArticles(
			[makeArticle(id: "legacy-article")],
			collectionID: ReaderSection.forYou.rawValue,
			accountID: session.storageIdentity,
		)
		return store
	}

	private func statusSyncPage(itemID: String) -> Data {
		Data("""
		{"cursor":"status-cursor","hasMore":false,"changes":[{"sequence":2,"entityType":"status","entityId":"\(itemID)","operation":"upsert","changedAt":"2026-08-21T12:00:00.000Z","payload":{"itemId":"\(itemID)","isRead":true,"isStarred":false,"updatedAt":"2026-08-21T12:00:00.000Z","version":2,"mutationId":null}}]}
		""".utf8)
	}

	private func subscriptionsData(_ subscriptions: [FeedSubscription]) throws -> Data {
		try JSONEncoder().encode(SubscriptionListResponse(subscriptions: subscriptions))
	}

	private func streamIDsData(ids: [String], continuation: String?) -> Data {
		let itemRefs = ids.map { "{\"id\":\"\($0)\"}" }.joined(separator: ",")
		let continuationField = continuation.map { ",\"continuation\":\"\($0)\"" } ?? ""
		return Data("{\"itemRefs\":[\(itemRefs)]\(continuationField)}".utf8)
	}

	private func streamContentsData(ids: [String]) -> Data {
		let published = Int(Date.now.timeIntervalSince1970)
		let items = ids.map {
			"{\"id\":\"\($0)\",\"categories\":[],\"title\":\"\($0)\",\"published\":\(published),\"summary\":{\"content\":\"<p>Body</p>\"},\"content\":{\"content\":\"<p>Body</p>\"},\"alternate\":[],\"origin\":{\"streamId\":\"feed/7\",\"title\":\"Today\",\"htmlUrl\":\"https://example.com\"}}"
		}.joined(separator: ",")
		return Data("{\"id\":\"user/-/state/com.google/reading-list\",\"updated\":0,\"items\":[\(items)]}".utf8)
	}
}

private actor PersonalizationRaceHTTPClient: HTTPClient {
	let controlled: ControlledHTTPClient
	let freshData: Data
	private var recommendationCount = 0

	init(controlled: ControlledHTTPClient, freshData: Data) {
		self.controlled = controlled
		self.freshData = freshData
	}

	func data(for request: URLRequest) async throws -> (Data, URLResponse) {
		if let url = request.url, url.path == "/api/v1/recommendations" {
			recommendationCount += 1
			if recommendationCount > 2 {
				guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
					throw PigeonError.invalidResponse
				}
				return (freshData, response)
			}
		}
		return try await controlled.data(for: request)
	}

	func recommendationRequests() -> Int { recommendationCount }
}

private actor TopicMutationHTTPClient: HTTPClient {
	private let snapshotData: Data
	private let resetSnapshotData: Data?
	private let updateStatusCode: Int
	private var capturedPaths: [String] = []
	private var currentSnapshotData: Data

	init(snapshotData: Data, resetSnapshotData: Data? = nil, updateStatusCode: Int = 200) {
		self.snapshotData = snapshotData
		self.resetSnapshotData = resetSnapshotData
		self.updateStatusCode = updateStatusCode
		self.currentSnapshotData = snapshotData
	}

	func data(for request: URLRequest) async throws -> (Data, URLResponse) {
		guard let url = request.url else { throw PigeonError.invalidServerURL }
		capturedPaths.append(url.path)
		let data: Data
		let statusCode: Int
		switch (url.path, request.httpMethod) {
		case ("/api/v1/personalization", "PUT"):
			if updateStatusCode == 200 {
				currentSnapshotData = snapshotData
				data = snapshotData
			} else {
				data = Data("server unavailable".utf8)
			}
			statusCode = updateStatusCode
		case ("/api/v1/personalization", "DELETE"):
			let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
			if queryItems.contains(where: { $0.name == "all" && $0.value == "1" }),
				let resetSnapshotData {
				currentSnapshotData = resetSnapshotData
			}
			data = Data()
			statusCode = 200
		case ("/api/v1/personalization", _):
			data = currentSnapshotData
			statusCode = 200
		case ("/api/v1/recommendations", _):
			data = Data(#"{"generatedAt":"2026-08-21T00:00:00Z","view":"for-you","items":[]}"#.utf8)
			statusCode = 200
		default:
			data = Data(#"{"error":"not found"}"#.utf8)
			statusCode = 404
		}
		guard let response = HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil, headerFields: nil) else {
			throw PigeonError.invalidResponse
		}
		return (data, response)
	}

	func paths() -> [String] {
		capturedPaths
	}
}

private struct BenchmarkMetrics: Sendable {
	let requestCount: Int
	let byteCount: Int
	let paths: [String]
}

private actor IntegritySyncHTTPClient: HTTPClient {
	struct SyncResponse: Sendable {
		let data: Data
		let statusCode: Int
	}

	struct Request: Sendable {
		let path: String
		let query: [String: String]
	}

	private var syncResponses: [SyncResponse]
	/// Served in order for `/api/v1/library`; once empty the server has no
	/// listing (404), like a Worker from before the listing existed.
	private var libraryResponses: [SyncResponse]
	private let subscriptionStatusCode: Int
	private var capturedRequests: [Request] = []
	private var holdsLibraryRequests = false
	private var heldLibraryRequests: [CheckedContinuation<Void, Never>] = []
	private var libraryArrivalWaiters: [CheckedContinuation<Void, Never>] = []
	/// `POST /api/v1/library/articles` answers every other posted id with
	/// the body `<p>Body of <id></p>`.
	private let missingArticleIDs: Set<String>
	/// Answered with a body that is only whitespace.
	private let blankBodyArticleIDs: Set<String>
	private var postedArticleBatches: [[String]] = []
	private var holdsArticleRequests = false
	private var heldArticleRequests: [CheckedContinuation<Void, Never>] = []
	private var articleArrivalWaiters: [CheckedContinuation<Void, Never>] = []

	init(
		syncResponses: [SyncResponse],
		libraryResponses: [SyncResponse] = [],
		missingArticleIDs: Set<String> = [],
		blankBodyArticleIDs: Set<String> = [],
		subscriptionStatusCode: Int = 200,
	) {
		self.syncResponses = syncResponses
		self.libraryResponses = libraryResponses
		self.missingArticleIDs = missingArticleIDs
		self.blankBodyArticleIDs = blankBodyArticleIDs
		self.subscriptionStatusCode = subscriptionStatusCode
	}

	func data(for request: URLRequest) async throws -> (Data, URLResponse) {
		guard let url = request.url else { throw PigeonError.invalidServerURL }
		let query = (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
			.reduce(into: [String: String]()) { result, item in
				if let value = item.value { result[item.name] = value }
			}
		capturedRequests.append(Request(path: url.path, query: query))

		let response: SyncResponse
		switch url.path {
		case "/api/v1/sync":
			response = syncResponses.isEmpty
				? SyncResponse(data: Data(#"{"cursor":"default","hasMore":false,"changes":[]}"#.utf8), statusCode: 200)
				: syncResponses.removeFirst()
		case "/api/v1/library":
			if holdsLibraryRequests {
				await withCheckedContinuation { continuation in
					heldLibraryRequests.append(continuation)
					libraryArrivalWaiters.forEach { $0.resume() }
					libraryArrivalWaiters.removeAll()
				}
			}
			response = libraryResponses.isEmpty
				? SyncResponse(data: Data(#"{"error":"not found"}"#.utf8), statusCode: 404)
				: libraryResponses.removeFirst()
		case "/api/v1/library/articles":
			let posted = try JSONDecoder().decode([String: [String]].self, from: request.httpBody ?? Data())["ids"] ?? []
			postedArticleBatches.append(posted)
			if holdsArticleRequests {
				await withCheckedContinuation { continuation in
					heldArticleRequests.append(continuation)
					articleArrivalWaiters.forEach { $0.resume() }
					articleArrivalWaiters.removeAll()
				}
			}
			response = articlesResponse(for: posted)
		case "/reader/api/0/subscription/list":
			response = SyncResponse(data: Data(#"{"subscriptions":[]}"#.utf8), statusCode: subscriptionStatusCode)
		case "/reader/api/0/unread-count", "/reader/api/0/stream/items/ids":
			response = SyncResponse(data: Data(#"{"unreadcounts":[],"itemRefs":[]}"#.utf8), statusCode: 200)
		case "/api/v1/recommendations":
			response = SyncResponse(
				data: Data(#"{"generatedAt":"2026-08-21T00:00:00Z","view":"for-you","items":[]}"#.utf8),
				statusCode: 200,
			)
		default:
			response = SyncResponse(data: Data(#"{"error":"not found"}"#.utf8), statusCode: 404)
		}
		guard let httpResponse = HTTPURLResponse(
			url: url,
			statusCode: response.statusCode,
			httpVersion: nil,
			headerFields: nil,
		) else {
			throw PigeonError.invalidResponse
		}
		return (response.data, httpResponse)
	}

	func requests() -> [Request] {
		capturedRequests
	}

	func syncRequests() -> [Request] {
		capturedRequests.filter { $0.path == "/api/v1/sync" }
	}

	func libraryRequests() -> [Request] {
		capturedRequests.filter { $0.path == "/api/v1/library" }
	}

	/// Library requests wait until `releaseLibraryRequests()`.
	func holdLibraryRequests() {
		holdsLibraryRequests = true
	}

	func waitForHeldLibraryRequest() async {
		guard heldLibraryRequests.isEmpty else { return }
		await withCheckedContinuation { libraryArrivalWaiters.append($0) }
	}

	func releaseLibraryRequests() {
		holdsLibraryRequests = false
		heldLibraryRequests.forEach { $0.resume() }
		heldLibraryRequests.removeAll()
	}

	/// The ids each `POST /api/v1/library/articles` asked for, in order.
	func articleBatches() -> [[String]] {
		postedArticleBatches
	}

	/// Article requests wait until `releaseArticleRequests()`.
	func holdArticleRequests() {
		holdsArticleRequests = true
	}

	func waitForHeldArticleRequest() async {
		guard heldArticleRequests.isEmpty else { return }
		await withCheckedContinuation { articleArrivalWaiters.append($0) }
	}

	func releaseArticleRequests() {
		holdsArticleRequests = false
		heldArticleRequests.forEach { $0.resume() }
		heldArticleRequests.removeAll()
	}

	private func articlesResponse(for ids: [String]) -> SyncResponse {
		let articles = ids.filter { missingArticleIDs.contains($0) == false }.map { id in
			let html = blankBodyArticleIDs.contains(id) ? "   " : "<p>Body of \(id)</p>"
			return #"{"id":"\#(id)","readerId":"reader-\#(id)","feedKey":"daily","source":"Daily","title":"Story \#(id)","html":"\#(html)","receivedAt":"2026-08-15T11:00:00.000Z","isRead":false,"isStarred":false,"isBodyPruned":false}"#
		}
		let missing = ids.filter { missingArticleIDs.contains($0) }.map { "\"\($0)\"" }
		return SyncResponse(
			data: Data(#"{"articles":[\#(articles.joined(separator: ","))],"missing":[\#(missing.joined(separator: ","))]}"#.utf8),
			statusCode: 200,
		)
	}
}

private actor FailThenSucceedSyncHTTPClient: HTTPClient {
	private let failingSyncAttempt: Int
	private var syncCount = 0

	init(failingSyncAttempt: Int) {
		self.failingSyncAttempt = failingSyncAttempt
	}

	func data(for request: URLRequest) async throws -> (Data, URLResponse) {
		guard let url = request.url else {
			throw PigeonError.invalidServerURL
		}

		if url.path == "/api/v1/sync" {
			syncCount += 1
			if syncCount == failingSyncAttempt {
				guard let response = HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil) else {
					throw PigeonError.invalidResponse
				}
				return (Data("Sync failed".utf8), response)
			}
		}

		let data = Data(#"{"cursor":"warm-cursor","hasMore":false,"changes":[]}"#.utf8)
		guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
			throw PigeonError.invalidResponse
		}
		return (data, response)
	}

	func syncAttempts() -> Int {
		syncCount
	}
}

private actor TodayFilteredPageHTTPClient: HTTPClient {
	struct RequestSnapshot: Sendable {
		let path: String
		let query: [String: String]
	}

	private let readingListID = "user/-/state/com.google/reading-list"
	private var capturedRequests: [RequestSnapshot] = []

	func data(for request: URLRequest) async throws -> (Data, URLResponse) {
		guard let url = request.url else {
			throw PigeonError.invalidServerURL
		}
		let query = (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
			.reduce(into: [String: String]()) { result, item in
				if let value = item.value { result[item.name] = value }
			}
		capturedRequests.append(RequestSnapshot(path: url.path, query: query))

		let data: Data
		let statusCode: Int
		switch url.path {
		case "/reader/api/0/stream/items/ids":
			guard query["s"] == readingListID else {
				data = Data(#"{"itemRefs":[]}"#.utf8)
				statusCode = 200
				break
			}
			switch query["c"] {
			case nil:
				let itemRefs = (0..<50).map { "{\"id\":\"read-\($0)\"}" }.joined(separator: ",")
				data = Data("{\"itemRefs\":[\(itemRefs)],\"continuation\":\"today-page-2\"}".utf8)
				statusCode = 200
			case "today-page-2":
				data = Data(#"{"itemRefs":[{"id":"today-unread"}]}"#.utf8)
				statusCode = 200
			default:
				data = Data(#"{"itemRefs":[]}"#.utf8)
				statusCode = 200
			}
		case "/reader/api/0/stream/items/contents":
			let ids = Self.formValues(from: request.httpBody, named: "i")
			let published = Int(Date.now.timeIntervalSince1970)
			let items = ids.map { id in
				let categories = id.hasPrefix("read-")
					? "[\"user/-/state/com.google/read\"]"
					: "[]"
				return "{\"id\":\"\(id)\",\"categories\":\(categories),\"title\":\"\(id)\",\"published\":\(published),\"summary\":{\"content\":\"<p>Body</p>\"},\"content\":{\"content\":\"<p>Body</p>\"},\"alternate\":[],\"origin\":{\"streamId\":\"\(readingListID)\",\"title\":\"Today\",\"htmlUrl\":\"https://example.com\"}}"
			}.joined(separator: ",")
			data = Data("{\"id\":\"\(readingListID)\",\"updated\":0,\"items\":[\(items)]}".utf8)
			statusCode = 200
		default:
			data = Data(#"{"error":"not found"}"#.utf8)
			statusCode = 404
		}

		guard let response = HTTPURLResponse(
			url: url,
			statusCode: statusCode,
			httpVersion: nil,
			headerFields: nil,
		) else {
			throw PigeonError.invalidResponse
		}
		return (data, response)
	}

	func todayPageContinuations() -> [String?] {
		capturedRequests
			.filter { $0.path == "/reader/api/0/stream/items/ids" && $0.query["s"] == readingListID }
			.map { $0.query["c"] }
	}

	func todayPageLimits() -> [String?] {
		capturedRequests
			.filter { $0.path == "/reader/api/0/stream/items/ids" && $0.query["s"] == readingListID }
			.map { $0.query["n"] }
	}

	private static func formValues(from body: Data?, named name: String) -> [String] {
		let rawBody = String(decoding: body ?? Data(), as: UTF8.self)
		let queryItems = URLComponents(string: "https://pigeon.test/?\(rawBody)")?.queryItems ?? []
		return queryItems.filter { $0.name == name }.compactMap(\.value)
	}
}

private actor TodayReconciliationHTTPClient: HTTPClient {
	struct RequestSnapshot: Sendable {
		let path: String
		let query: [String: String]
	}

	private let changedPage: Data
	private var syncCount = 0
	private var capturedRequests: [RequestSnapshot] = []

	init(changedPage: Data) {
		self.changedPage = changedPage
	}

	func data(for request: URLRequest) async throws -> (Data, URLResponse) {
		guard let url = request.url else {
			throw PigeonError.invalidServerURL
		}
		let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
		let query = queryItems.reduce(into: [String: String]()) { result, item in
			if let value = item.value { result[item.name] = value }
		}
		capturedRequests.append(RequestSnapshot(path: url.path, query: query))
		let data: Data
		if url.path == "/api/v1/sync" {
			syncCount += 1
			data = syncCount == 1
				? changedPage
				: Data(#"{"cursor":"after-status","hasMore":false,"changes":[]}"#.utf8)
		} else if url.path == "/reader/api/0/stream/items/ids" {
			switch query["c"] {
			case nil: data = Data(#"{"itemRefs":[{"id":"today-page-1"}],"continuation":"today-page-2"}"#.utf8)
			case "today-page-2": data = Data(#"{"itemRefs":[{"id":"today-page-2"}]}"#.utf8)
			default: data = Data(#"{"itemRefs":[]}"#.utf8)
			}
		} else if url.path == "/reader/api/0/stream/items/contents" {
			let ids = Self.formValues(from: request.httpBody, named: "i")
			let items = ids.map { id in
				"{\"id\":\"\(id)\",\"categories\":[],\"title\":\"\(id)\",\"published\":\(Int(Date.now.timeIntervalSince1970)),\"summary\":{\"content\":\"<p>Body</p>\"},\"content\":{\"content\":\"<p>Body</p>\"},\"alternate\":[],\"origin\":{\"streamId\":\"user/-/state/com.google/reading-list\",\"title\":\"Today\",\"htmlUrl\":\"https://example.com\"}}"
			}.joined(separator: ",")
			data = Data("{\"id\":\"user/-/state/com.google/reading-list\",\"updated\":0,\"items\":[\(items)]}".utf8)
		} else if url.path == "/reader/api/0/subscription/list" {
			data = Data(#"{"subscriptions":[]}"#.utf8)
		} else if url.path == "/reader/api/0/unread-count" {
			data = Data(#"{"unreadcounts":[]}"#.utf8)
		} else {
			data = Data()
		}
		guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
			throw PigeonError.invalidResponse
		}
		return (data, response)
	}

	func syncAttempts() -> Int {
		syncCount
	}

	func todayPageContinuations() -> [String?] {
		capturedRequests
			.filter {
				$0.path == "/reader/api/0/stream/items/ids"
				&& $0.query["s"] == "user/-/state/com.google/reading-list"
			}
			.map { $0.query["c"] }
	}

	private static func formValues(from body: Data?, named name: String) -> [String] {
		let rawBody = String(decoding: body ?? Data(), as: UTF8.self)
		let queryItems = URLComponents(string: "https://pigeon.test/?\(rawBody)")?.queryItems ?? []
		return queryItems.filter { $0.name == name }.compactMap(\.value)
	}
}

private actor WarmFeedRecoveryHTTPClient: HTTPClient {
	private var capturedPaths: [String] = []

	func data(for request: URLRequest) async throws -> (Data, URLResponse) {
		guard let url = request.url else { throw PigeonError.invalidServerURL }
		capturedPaths.append(url.path)
		let data: Data
		switch url.path {
		case "/api/v1/sync":
			data = Data(#"{"cursor":"warm-cursor","hasMore":false,"changes":[]}"#.utf8)
		case "/reader/api/0/stream/items/ids":
			data = Data(#"{"itemRefs":[{"id":"cached-feed-article"}]}"#.utf8)
		case "/reader/api/0/stream/items/contents":
			data = Data(
				#"{"id":"feed/7","updated":0,"items":[{"id":"cached-feed-article","categories":[],"title":"Recovered","published":1786272000,"summary":{"content":"<p>Recovered body</p>"},"content":{"content":"<p>Recovered body</p>"},"alternate":[],"origin":{"streamId":"feed/7","title":"Daily Brief","htmlUrl":"https://example.com"}}]}"#.utf8
			)
		default:
			data = Data(#"{"error":"not found"}"#.utf8)
		}
		guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
			throw PigeonError.invalidResponse
		}
		return (data, response)
	}

	func paths() -> [String] {
		capturedPaths
	}
}

private actor BenchmarkHTTPClient: HTTPClient {
	private var requestCount = 0
	private var byteCount = 0
	private var paths: [String] = []
	private let body = String(repeating: "newsletter-body-", count: 750)

	func data(for request: URLRequest) async throws -> (Data, URLResponse) {
		guard let url = request.url else { throw PigeonError.invalidServerURL }
		let delay: UInt64 = url.path == "/reader/api/0/stream/items/contents" ? 100_000_000 : 25_000_000
		try await Task.sleep(nanoseconds: delay)
		let data = try responseData(for: request, url: url)
		requestCount += 1
		byteCount += (request.httpBody?.count ?? 0) + data.count
		paths.append(url.path)
		return (data, try response(for: url))
	}

	func metrics() -> BenchmarkMetrics {
		BenchmarkMetrics(requestCount: requestCount, byteCount: byteCount, paths: paths)
	}

	func resetMetrics() {
		requestCount = 0
		byteCount = 0
		paths = []
	}

	private func responseData(for request: URLRequest, url: URL) throws -> Data {
		switch url.path {
		case "/api/v1/sync":
			return Data(#"{"cursor":"warm-cursor","hasMore":false,"changes":[]}"#.utf8)
		case "/reader/api/0/subscription/list":
			return Data(#"{"subscriptions":[{"id":"feed/7","title":"Benchmark Feed","categories":[],"url":"https://pigeon.test/feed/daily","iconUrl":null}]}"#.utf8)
		case "/reader/api/0/unread-count":
			return Data(#"{"unreadcounts":[{"id":"feed/7","count":50}]}"#.utf8)
		case "/reader/api/0/stream/items/ids":
			let streamID = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "s" })?.value
			guard streamID == "feed/7" else { return Data(#"{"itemRefs":[]}"#.utf8) }
			let refs = (0..<50).map { "{\"id\":\"item-\($0)\"}" }.joined(separator: ",")
			return Data("{\"itemRefs\":[\(refs)]}".utf8)
		case "/reader/api/0/stream/items/contents":
			let rawBody = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
			let ids = (URLComponents(string: "https://pigeon.test/?\(rawBody)")?.queryItems ?? [])
				.filter { $0.name == "i" }
				.compactMap(\.value)
			let items = ids.map { id in
				"{\"id\":\"\(id)\",\"categories\":[],\"title\":\"Story \(id)\",\"published\":1786272000,\"summary\":{\"content\":\"<p>\(body)</p>\"},\"content\":{\"content\":\"<p>\(body)</p>\"},\"alternate\":[],\"origin\":{\"streamId\":\"feed/7\",\"title\":\"Benchmark Feed\",\"htmlUrl\":\"https://pigeon.test/feed/daily\"}}"
			}.joined(separator: ",")
			return Data("{\"id\":\"feed/7\",\"updated\":0,\"items\":[\(items)]}".utf8)
		case "/api/v1/recommendations":
			return Data(#"{"generatedAt":"2026-08-21T00:00:00Z","view":"for-you","items":[]}"#.utf8)
		default:
			return Data(#"{"error":"not found"}"#.utf8)
		}
	}

	private func response(for url: URL) throws -> HTTPURLResponse {
		guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
			throw PigeonError.invalidResponse
		}
		return response
	}
}

private enum LaunchStoreError: Error, LocalizedError, Sendable {
	case snapshotUnavailable
	case pendingMutationsUnavailable
	case articleSaveUnavailable

	var errorDescription: String? {
		switch self {
		case .snapshotUnavailable: "The cached library snapshot is unavailable."
		case .pendingMutationsUnavailable: "Pending story changes are unavailable."
		case .articleSaveUnavailable: "The story cache could not be saved."
		}
	}
}

private actor PausingOfflineLibraryStore: OfflineLibraryStoring {
	private let base = OfflineLibraryStore.inMemory()
	private var shouldPauseNextArticleSave = false
	private var articleSavePauseCollectionID: String?
	private var articleSavePauses = 0
	private var articleSaveIsPaused = false
	private var pauseWaiters: [CheckedContinuation<Void, Never>] = []
	private var resumeContinuation: CheckedContinuation<Void, Never>?
	private var shouldPauseNextSubscriptionSave = false
	private var subscriptionSaveIsPaused = false
	private var subscriptionSaveWaiters: [CheckedContinuation<Void, Never>] = []
	private var subscriptionSaveResumeContinuation: CheckedContinuation<Void, Never>?

	func pauseNextSubscriptionSave() { shouldPauseNextSubscriptionSave = true }

	func waitUntilSubscriptionSaveIsPaused() async {
		if subscriptionSaveIsPaused { return }
		await withCheckedContinuation { subscriptionSaveWaiters.append($0) }
	}

	func resumeSubscriptionSave() {
		subscriptionSaveResumeContinuation?.resume()
		subscriptionSaveResumeContinuation = nil
	}

	private var shouldPauseNextClear = false
	private var clearIsPaused = false
	private var clearPauseWaiters: [CheckedContinuation<Void, Never>] = []
	private var clearResumeContinuation: CheckedContinuation<Void, Never>?

	func pauseNextClear() { shouldPauseNextClear = true }

	func waitUntilClearIsPaused() async {
		if clearIsPaused { return }
		await withCheckedContinuation { clearPauseWaiters.append($0) }
	}

	func resumeClear() {
		clearResumeContinuation?.resume()
		clearResumeContinuation = nil
	}

	private var shouldFailNextSnapshot = false
	private var shouldPauseNextSnapshot = false
	private var snapshotIsPaused = false
	private var snapshotPauseCount = 0
	private var snapshotPauseWaiters: [CheckedContinuation<Void, Never>] = []
	private var snapshotResumeContinuation: CheckedContinuation<Void, Never>?
	private var shouldPauseNextPendingStateSnapshot = false
	private var pendingStateSnapshotReadsToSkip = 0
	private var pendingStateSnapshotIsPaused = false
	private var pendingStateSnapshotWaiters: [CheckedContinuation<Void, Never>] = []
	private var pendingStateSnapshotResume: CheckedContinuation<Void, Never>?

	func pauseNextPendingStateSnapshot() {
		shouldPauseNextPendingStateSnapshot = true
		// The load reads its page overlay before refreshing shared pending state.
		pendingStateSnapshotReadsToSkip = 1
	}

	func waitUntilPendingStateSnapshotIsPaused() async {
		if pendingStateSnapshotIsPaused { return }
		await withCheckedContinuation { pendingStateSnapshotWaiters.append($0) }
	}

	func resumePendingStateSnapshot() {
		pendingStateSnapshotResume?.resume()
		pendingStateSnapshotResume = nil
	}

	private var shouldFailNextPendingMutations = false
	private var shouldFailNextArticleSaveCollectionID: String?

	func pauseNextArticleSave(for collectionID: String? = nil) {
		shouldPauseNextArticleSave = true
		articleSavePauseCollectionID = collectionID
	}

	func failNextSnapshot() {
		shouldFailNextSnapshot = true
	}

	func pauseNextSnapshot() {
		shouldPauseNextSnapshot = true
	}

	func waitUntilSnapshotIsPaused() async {
		if snapshotIsPaused { return }
		await withCheckedContinuation { continuation in
			snapshotPauseWaiters.append(continuation)
		}
	}

	func waitUntilSnapshotPauseCount(_ target: Int) async {
		while snapshotPauseCount < target {
			guard Task.isCancelled == false else { return }
			await Task.yield()
		}
	}

	func resumeSnapshot() {
		snapshotResumeContinuation?.resume()
		snapshotResumeContinuation = nil
	}

	func seed(
		navigation: ReaderNavigationState,
		subscriptions: [FeedSubscription],
		articlesByCollection: [String: [Recommendation]],
		restoration: ReaderRestorationState,
		accountID: String,
	) async throws {
		try await base.saveNavigation(navigation, accountID: accountID)
		try await base.saveSubscriptions(subscriptions, accountID: accountID)
		for (collectionID, articles) in articlesByCollection {
			try await base.saveArticles(articles, collectionID: collectionID, accountID: accountID)
		}
		try await base.saveRestoration(restoration, accountID: accountID)
	}

	func failNextPendingMutations() {
		shouldFailNextPendingMutations = true
	}

	func failNextArticleSave(for collectionID: String? = nil) {
		shouldFailNextArticleSaveCollectionID = collectionID ?? "*"
	}

	func waitUntilArticleSaveIsPaused() async {
		if articleSaveIsPaused { return }
		await withCheckedContinuation { continuation in
			pauseWaiters.append(continuation)
		}
	}

	func resumeArticleSave() {
		resumeContinuation?.resume()
		resumeContinuation = nil
	}

	func articleSavePauseCount() -> Int {
		articleSavePauses
	}

	func loadSnapshot(accountID: String) async throws -> CachedLibrarySnapshot {
		if shouldFailNextSnapshot {
			shouldFailNextSnapshot = false
			throw LaunchStoreError.snapshotUnavailable
		}
		if shouldPauseNextSnapshot {
			shouldPauseNextSnapshot = false
			snapshotPauseCount += 1
			snapshotIsPaused = true
			let waiters = snapshotPauseWaiters
			snapshotPauseWaiters.removeAll()
			for waiter in waiters {
				waiter.resume()
			}
			await withCheckedContinuation { continuation in
				snapshotResumeContinuation = continuation
			}
			snapshotIsPaused = false
		}
		return try await base.loadSnapshot(accountID: accountID)
	}

	/// Only the whole-library read is paused: the launch preview reads one
	/// collection and must be able to finish while that read is held.
	func loadSnapshot(accountID: String, collectionIDs: Set<String>) async throws -> CachedLibrarySnapshot {
		try await base.loadSnapshot(accountID: accountID, collectionIDs: collectionIDs)
	}

	func saveNavigation(_ navigation: ReaderNavigationState, accountID: String) async throws {
		try await base.saveNavigation(navigation, accountID: accountID)
	}

	func saveSubscriptions(_ subscriptions: [FeedSubscription], accountID: String) async throws {
		if shouldPauseNextSubscriptionSave {
			shouldPauseNextSubscriptionSave = false
			subscriptionSaveIsPaused = true
			let waiters = subscriptionSaveWaiters
			subscriptionSaveWaiters.removeAll()
			for waiter in waiters { waiter.resume() }
			await withCheckedContinuation { subscriptionSaveResumeContinuation = $0 }
			subscriptionSaveIsPaused = false
		}
		try await base.saveSubscriptions(subscriptions, accountID: accountID)
	}

	func saveArticles(_ articles: [Recommendation], collectionID: String, accountID: String) async throws {
		if shouldFailNextArticleSaveCollectionID == "*" || shouldFailNextArticleSaveCollectionID == collectionID {
			shouldFailNextArticleSaveCollectionID = nil
			throw LaunchStoreError.articleSaveUnavailable
		}
		if shouldPauseNextArticleSave,
			articleSavePauseCollectionID == nil || articleSavePauseCollectionID == collectionID {
			shouldPauseNextArticleSave = false
			articleSavePauseCollectionID = nil
			articleSavePauses += 1
			articleSaveIsPaused = true
			let waiters = pauseWaiters
			pauseWaiters.removeAll()
			for waiter in waiters {
				waiter.resume()
			}
			await withCheckedContinuation { continuation in
				resumeContinuation = continuation
			}
			articleSaveIsPaused = false
		}
		try await base.saveArticles(articles, collectionID: collectionID, accountID: accountID)
	}

	func saveCollectionContinuation(_ continuation: String?, collectionID: String, accountID: String) async throws {
		try await base.saveCollectionContinuation(continuation, collectionID: collectionID, accountID: accountID)
	}

	func saveRestoration(_ restoration: ReaderRestorationState, accountID: String) async throws {
		try await base.saveRestoration(restoration, accountID: accountID)
	}

	private var shouldFailNextEnqueue = false
	private var shouldPauseNextEnqueue = false
	private var enqueueIsPaused = false
	private var shouldFailResumedEnqueue = false
	private var enqueueResume: CheckedContinuation<Void, Never>?

	func failNextEnqueue() { shouldFailNextEnqueue = true }
	func pauseNextEnqueue() { shouldPauseNextEnqueue = true }

	func waitUntilEnqueueIsPaused() async {
		while enqueueIsPaused == false {
			guard Task.isCancelled == false else { return }
			await Task.yield()
		}
	}

	func resumeEnqueue(failing: Bool = false) {
		shouldFailResumedEnqueue = failing
		enqueueResume?.resume()
		enqueueResume = nil
	}

	func enqueue(_ mutation: OfflineMutation, accountID: String) async throws {
		if shouldFailNextEnqueue {
			shouldFailNextEnqueue = false
			throw LaunchStoreError.snapshotUnavailable
		}
		if shouldPauseNextEnqueue {
			shouldPauseNextEnqueue = false
			enqueueIsPaused = true
			await withCheckedContinuation { enqueueResume = $0 }
			enqueueIsPaused = false
			if shouldFailResumedEnqueue {
				shouldFailResumedEnqueue = false
				throw LaunchStoreError.snapshotUnavailable
			}
		}
		try await base.enqueue(mutation, accountID: accountID)
	}

	func pendingMutations(accountID: String, limit: Int) async throws -> [PendingOfflineMutation] {
		if shouldFailNextPendingMutations {
			shouldFailNextPendingMutations = false
			throw LaunchStoreError.pendingMutationsUnavailable
		}
		let captured = try await base.pendingMutations(accountID: accountID, limit: limit)
		if shouldPauseNextPendingStateSnapshot, limit == Int.max {
			if pendingStateSnapshotReadsToSkip > 0 {
				pendingStateSnapshotReadsToSkip -= 1
				return captured
			}
			shouldPauseNextPendingStateSnapshot = false
			pendingStateSnapshotIsPaused = true
			let waiters = pendingStateSnapshotWaiters
			pendingStateSnapshotWaiters.removeAll()
			for waiter in waiters { waiter.resume() }
			await withCheckedContinuation { pendingStateSnapshotResume = $0 }
			pendingStateSnapshotIsPaused = false
		}
		return captured
	}

	func markMutationApplied(id: String, accountID: String) async throws {
		try await base.markMutationApplied(id: id, accountID: accountID)
	}

	func recordMutationFailure(id: String, message: String, accountID: String) async throws {
		try await base.recordMutationFailure(id: id, message: message, accountID: accountID)
	}

	func apply(_ page: IncrementalSyncPage, accountID: String) async throws {
		try await base.apply(page, accountID: accountID)
	}

	func abandonFullRebuild(accountID: String, startedAt: Date) async throws {
		try await base.abandonFullRebuild(accountID: accountID, startedAt: startedAt)
	}

	func storageStats(accountID: String) async throws -> OfflineStorageStats {
		try await base.storageStats(accountID: accountID)
	}

	func cleanupReadBodies(accountID: String, keepingNewest count: Int) async throws -> Int {
		try await base.cleanupReadBodies(accountID: accountID, keepingNewest: count)
	}

	func clearCachedArticles(accountID: String) async throws {
		if shouldPauseNextClear {
			shouldPauseNextClear = false
			clearIsPaused = true
			let waiters = clearPauseWaiters
			clearPauseWaiters.removeAll()
			for waiter in waiters { waiter.resume() }
			await withCheckedContinuation { clearResumeContinuation = $0 }
			clearIsPaused = false
		}
		try await base.clearCachedArticles(accountID: accountID)
	}

	func searchArticles(
		query: String,
		collectionID: String?,
		accountID: String,
		limit: Int,
	) async throws -> [Recommendation] {
		try await base.searchArticles(
			query: query,
			collectionID: collectionID,
			accountID: accountID,
			limit: limit,
		)
	}
}

private actor ScriptedSearchOfflineLibraryStore: OfflineLibraryStoring {
	private let base = OfflineLibraryStore.inMemory()
	private var nextSearchError: Error?

	func failNextSearch(with error: Error) {
		nextSearchError = error
	}

	func loadSnapshot(accountID: String) async throws -> CachedLibrarySnapshot {
		try await base.loadSnapshot(accountID: accountID)
	}

	func saveNavigation(_ navigation: ReaderNavigationState, accountID: String) async throws {
		try await base.saveNavigation(navigation, accountID: accountID)
	}

	func saveSubscriptions(_ subscriptions: [FeedSubscription], accountID: String) async throws {
		try await base.saveSubscriptions(subscriptions, accountID: accountID)
	}

	func saveArticles(_ articles: [Recommendation], collectionID: String, accountID: String) async throws {
		try await base.saveArticles(articles, collectionID: collectionID, accountID: accountID)
	}

	func saveCollectionContinuation(_ continuation: String?, collectionID: String, accountID: String) async throws {
		try await base.saveCollectionContinuation(continuation, collectionID: collectionID, accountID: accountID)
	}

	func saveRestoration(_ restoration: ReaderRestorationState, accountID: String) async throws {
		try await base.saveRestoration(restoration, accountID: accountID)
	}

	func enqueue(_ mutation: OfflineMutation, accountID: String) async throws {
		try await base.enqueue(mutation, accountID: accountID)
	}

	func pendingMutations(accountID: String, limit: Int) async throws -> [PendingOfflineMutation] {
		try await base.pendingMutations(accountID: accountID, limit: limit)
	}

	func markMutationApplied(id: String, accountID: String) async throws {
		try await base.markMutationApplied(id: id, accountID: accountID)
	}

	func recordMutationFailure(id: String, message: String, accountID: String) async throws {
		try await base.recordMutationFailure(id: id, message: message, accountID: accountID)
	}

	func apply(_ page: IncrementalSyncPage, accountID: String) async throws {
		try await base.apply(page, accountID: accountID)
	}

	func abandonFullRebuild(accountID: String, startedAt: Date) async throws {
		try await base.abandonFullRebuild(accountID: accountID, startedAt: startedAt)
	}

	func storageStats(accountID: String) async throws -> OfflineStorageStats {
		try await base.storageStats(accountID: accountID)
	}

	func cleanupReadBodies(accountID: String, keepingNewest count: Int) async throws -> Int {
		try await base.cleanupReadBodies(accountID: accountID, keepingNewest: count)
	}

	func clearCachedArticles(accountID: String) async throws {
		try await base.clearCachedArticles(accountID: accountID)
	}

	func searchArticles(
		query: String,
		collectionID: String?,
		accountID: String,
		limit: Int,
	) async throws -> [Recommendation] {
		if let nextSearchError {
			self.nextSearchError = nil
			throw nextSearchError
		}
		return try await base.searchArticles(
			query: query,
			collectionID: collectionID,
			accountID: accountID,
			limit: limit,
		)
	}
}

@MainActor
private final class ScriptedReaderViewExtractor: ReaderViewExtracting {
	var urlError: Error?
	var urlDocument: ReaderViewDocument?
	var htmlDocument: ReaderViewDocument?
	var htmlError: Error?
	private(set) var extractedHTML: String?
	private(set) var htmlExtractionCount = 0

	init(urlError: Error? = nil, urlDocument: ReaderViewDocument? = nil, htmlDocument: ReaderViewDocument? = nil, htmlError: Error? = nil) {
		self.urlError = urlError
		self.urlDocument = urlDocument
		self.htmlDocument = htmlDocument
		self.htmlError = htmlError
	}

	func extract(from url: URL) async throws -> ReaderViewDocument {
		if let urlError {
			throw urlError
		}
		return try urlDocument ?? ReaderViewDocument(contentHTML: "<p>From URL</p>")
	}

	func extract(html: String, title: String?, baseURL: URL?) async throws -> ReaderViewDocument {
		htmlExtractionCount += 1
		extractedHTML = html
		if let htmlError {
			throw htmlError
		}
		if let htmlDocument {
			return htmlDocument
		}
		throw ReaderViewError.extractionFailed
	}
}

private actor StartupHTTPClient: HTTPClient {
	private let subscriptionsData: Data
	private let recommendationsData: Data
	private let folderItemIDs: [String]
	private var remainingSyncFailures: Int
	private var subscriptionRequestCount = 0
	private var folderPageRequests = 0
	private var currentFolderItemID: String?

	init(
		subscriptionsData: Data,
		recommendationsData: Data,
		folderItemID: String? = nil,
		folderItemIDs: [String]? = nil,
		syncFailures: Int = 0,
	) {
		self.subscriptionsData = subscriptionsData
		self.recommendationsData = recommendationsData
		self.folderItemIDs = folderItemIDs ?? folderItemID.map { [$0] } ?? []
		self.remainingSyncFailures = syncFailures
	}

	func data(for request: URLRequest) async throws -> (Data, URLResponse) {
		guard let url = request.url else {
			throw PigeonError.invalidServerURL
		}

		let data: Data
		let statusCode: Int
		switch url.path {
		case "/api/v1/sync":
			if remainingSyncFailures > 0 {
				remainingSyncFailures -= 1
				throw URLError(.notConnectedToInternet)
			}
			data = Data(#"{"cursor":"0","hasMore":false,"changes":[]}"#.utf8)
			statusCode = 200
		case "/reader/api/0/subscription/list":
			subscriptionRequestCount += 1
			data = subscriptionsData
			statusCode = subscriptionRequestCount == 1 ? 503 : 200
		case "/reader/api/0/unread-count":
			data = Data(#"{"unreadcounts":[]}"#.utf8)
			statusCode = 200
		case "/reader/api/0/stream/items/ids":
			let streamID = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "s" })?.value
			if streamID == "user/-/label/News", folderItemIDs.isEmpty == false {
				let index = min(folderPageRequests, folderItemIDs.count - 1)
				let folderItemID = folderItemIDs[index]
				folderPageRequests += 1
				currentFolderItemID = folderItemID
				data = Data("{\"itemRefs\":[{\"id\":\"\(folderItemID)\"}],\"continuation\":\"folder-next\"}".utf8)
			} else {
				data = Data(#"{"itemRefs":[]}"#.utf8)
			}
			statusCode = 200
		case "/reader/api/0/stream/items/contents":
			if let folderItemID = currentFolderItemID {
				data = Data("{\"id\":\"user/-/label/News\",\"updated\":0,\"items\":[{\"id\":\"\(folderItemID)\",\"categories\":[],\"title\":\"Live folder\",\"published\":1786272000,\"summary\":{\"content\":\"<p>Body</p>\"},\"content\":{\"content\":\"<p>Body</p>\"},\"alternate\":[],\"origin\":{\"streamId\":\"feed/7\",\"title\":\"News\",\"htmlUrl\":\"https://example.com\"}}]}".utf8)
			} else {
				data = Data(#"{"items":[]}"#.utf8)
			}
			statusCode = 200
		case "/api/v1/recommendations":
			data = recommendationsData
			statusCode = 200
		default:
			data = Data("not found".utf8)
			statusCode = 404
		}

		guard let response = HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil, headerFields: nil) else {
			throw PigeonError.invalidResponse
		}
		return (data, response)
	}

	func folderPageRequestCount() -> Int {
		folderPageRequests
	}
}

private actor PaginationHTTPClient: HTTPClient {
	struct RequestSnapshot: Sendable {
		let path: String
		let query: [String: String]
		let method: String?
		let body: Data?
	}

	private let repeatsContinuation: Bool
	private let streamID: String
	private let originStreamID: String?
	private let emptyStream: Bool
	/// When set, refs and items carry this `contentVersion` like a Pigeon server,
	/// so cached bodies holding the same version are reused instead of refetched.
	private let contentVersion: String?
	private var capturedRequests: [RequestSnapshot] = []
	private var shouldFailNextItemIDRequest = false
	private var shouldPauseNextItemIDRequest = false
	private var itemIDRequestIsPaused = false
	private var itemIDResumeRequested = false
	private var itemIDPauseWaiters: [CheckedContinuation<Void, Never>] = []
	private var itemIDResumeContinuation: CheckedContinuation<Void, Never>?

	init(
		repeatsContinuation: Bool = false,
		streamID: String = "user/-/label/News",
		originStreamID: String? = nil,
		emptyStream: Bool = false,
		contentVersion: String? = nil,
	) {
		self.repeatsContinuation = repeatsContinuation
		self.streamID = streamID
		self.originStreamID = originStreamID
		self.emptyStream = emptyStream
		self.contentVersion = contentVersion
	}

	func data(for request: URLRequest) async throws -> (Data, URLResponse) {
		guard let url = request.url else {
			throw PigeonError.invalidServerURL
		}
		let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
		let query = queryItems.reduce(into: [String: String]()) { result, item in
			if let value = item.value { result[item.name] = value }
		}
		capturedRequests.append(RequestSnapshot(path: url.path, query: query, method: request.httpMethod, body: request.httpBody))
		if url.path == "/reader/api/0/stream/items/ids", shouldFailNextItemIDRequest {
			shouldFailNextItemIDRequest = false
			throw URLError(.notConnectedToInternet)
		}
		if url.path == "/reader/api/0/stream/items/ids", shouldPauseNextItemIDRequest {
			shouldPauseNextItemIDRequest = false
			itemIDRequestIsPaused = true
			let waiters = itemIDPauseWaiters
			itemIDPauseWaiters.removeAll()
			for waiter in waiters {
				waiter.resume()
			}
			if itemIDResumeRequested {
				itemIDResumeRequested = false
			} else {
				await withCheckedContinuation { continuation in
					itemIDResumeContinuation = continuation
				}
			}
			itemIDRequestIsPaused = false
		}

		let data: Data
		switch url.path {
		case "/reader/api/0/stream/items/ids":
			guard query["s"] == streamID else {
				data = Data(#"{"itemRefs":[]}"#.utf8)
				return (data, try Self.response(for: url, statusCode: 200))
			}
			if emptyStream {
				data = Data(#"{"itemRefs":[]}"#.utf8)
				break
			}
			switch query["c"] {
			case nil:
				data = Data("{\"itemRefs\":[\(itemRef("newest")),\(itemRef("middle"))],\"continuation\":\"page-2\"}".utf8)
			case "page-2":
				let continuation = repeatsContinuation ? ",\"continuation\":\"page-2\"" : ""
				data = Data("{\"itemRefs\":[\(itemRef("older"))]\(continuation)}".utf8)
			default:
				data = Data(#"{"itemRefs":[]}"#.utf8)
			}
		case "/reader/api/0/stream/items/contents":
			data = contentsResponse(
				for: Self.formValues(from: request.httpBody, named: "i"),
				streamID: originStreamID ?? streamID,
			)
		default:
			data = Data(#"{"error":"not found"}"#.utf8)
		}

		let statusCode = url.path == "/reader/api/0/stream/items/contents" || url.path == "/reader/api/0/stream/items/ids" ? 200 : 404
		return (data, try Self.response(for: url, statusCode: statusCode))
	}

	func requests() -> [RequestSnapshot] {
		capturedRequests
	}

	func failNextItemIDRequest() {
		shouldFailNextItemIDRequest = true
	}

	func pauseNextItemIDRequest() {
		shouldPauseNextItemIDRequest = true
	}

	func waitUntilItemIDRequestIsPaused() async {
		if itemIDRequestIsPaused { return }
		await withCheckedContinuation { continuation in
			itemIDPauseWaiters.append(continuation)
		}
	}

	func isItemIDRequestPaused() -> Bool {
		itemIDRequestIsPaused
	}

	func resumeItemIDRequest() {
		if let continuation = itemIDResumeContinuation {
			continuation.resume()
			itemIDResumeContinuation = nil
		} else {
			itemIDResumeRequested = true
		}
	}

	private func itemRef(_ id: String) -> String {
		guard let contentVersion else { return "{\"id\":\"\(id)\"}" }
		return "{\"id\":\"\(id)\",\"contentVersion\":\"\(contentVersion)\"}"
	}

	private func contentsResponse(for ids: [String], streamID: String) -> Data {
		let versionField = contentVersion.map { ",\"contentVersion\":\"\($0)\"" } ?? ""
		let items = ids.map { id in
			let published: Int
			switch id {
			case "newest": published = 1_786_272_003
			case "middle": published = 1_786_272_002
			default: published = 1_786_272_001
			}
			return "{\"id\":\"\(id)\",\"categories\":[],\"title\":\"\(id.capitalized)\",\"published\":\(published),\"summary\":{\"content\":\"<p>Body</p>\"},\"content\":{\"content\":\"<p>Body</p>\"},\"alternate\":[],\"origin\":{\"streamId\":\"\(streamID)\",\"title\":\"News\",\"htmlUrl\":\"https://example.com\"}\(versionField)}"
		}.joined(separator: ",")
		return Data("{\"id\":\"\(streamID)\",\"updated\":0,\"items\":[\(items)]}".utf8)
	}

	private static func formValues(from body: Data?, named name: String) -> [String] {
		let rawBody = String(decoding: body ?? Data(), as: UTF8.self)
		let queryItems = URLComponents(string: "https://pigeon.test/?\(rawBody)")?.queryItems ?? []
		return queryItems.filter { $0.name == name }.compactMap(\.value)
	}

	private static func response(for url: URL, statusCode: Int) throws -> HTTPURLResponse {
		guard let response = HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil, headerFields: nil) else {
			throw PigeonError.invalidResponse
		}
		return response
	}
}

private actor MutationReplayFailureHTTPClient: HTTPClient {
	private let replayFailureStatusCode: Int?
	private let selectedSection: ReaderSection
	private let replayCancellation: Bool
	private let useNormalizedItemFixture: Bool
	private var capturedPaths: [String] = []
	private var shouldPauseMutationReplay = false
	private var mutationReplayIsPaused = false
	private var mutationReplayWaiters: [CheckedContinuation<Void, Never>] = []
	private var mutationReplayResumeContinuation: CheckedContinuation<Void, Never>?

	init(
		replayFailureStatusCode: Int? = nil,
		selectedSection: ReaderSection = .forYou,
		replayCancellation: Bool = false,
		useNormalizedItemFixture: Bool = false,
	) {
		self.replayFailureStatusCode = replayFailureStatusCode
		self.selectedSection = selectedSection
		self.replayCancellation = replayCancellation
		self.useNormalizedItemFixture = useNormalizedItemFixture
	}

	func pauseNextMutationReplay() {
		shouldPauseMutationReplay = true
	}

	func waitUntilMutationReplayIsPaused() async {
		if mutationReplayIsPaused { return }
		await withCheckedContinuation { continuation in
			mutationReplayWaiters.append(continuation)
		}
	}

	func resumeMutationReplay() async {
		mutationReplayResumeContinuation?.resume()
		mutationReplayResumeContinuation = nil
	}

	func data(for request: URLRequest) async throws -> (Data, URLResponse) {
		guard let url = request.url else {
			throw PigeonError.invalidServerURL
		}
		capturedPaths.append(url.path)

		let statusCode: Int
		let data: Data
		switch url.path {
		case "/api/v1/mutations":
			if shouldPauseMutationReplay {
				shouldPauseMutationReplay = false
				mutationReplayIsPaused = true
				let waiters = mutationReplayWaiters
				mutationReplayWaiters.removeAll()
				for waiter in waiters {
					waiter.resume()
				}
				await withCheckedContinuation { continuation in
					mutationReplayResumeContinuation = continuation
				}
				mutationReplayIsPaused = false
			}
			if replayCancellation {
				throw CancellationError()
			}
			guard let replayFailureStatusCode else {
				throw URLError(.notConnectedToInternet)
			}
			statusCode = replayFailureStatusCode
			data = Data(#"{"error":"mutation replay unavailable"}"#.utf8)
		case "/api/v1/recommendations":
			statusCode = 200
			data = useNormalizedItemFixture ? Self.normalizedItemRecommendationsData : Self.recommendationsData
		case "/api/v1/sync":
			statusCode = 200
			data = Data(#"{"cursor":"launch-cursor","hasMore":false,"changes":[]}"#.utf8)
		case "/api/v1/library":
			// A Worker from before the listing: rebuilds replay the change log.
			statusCode = 404
			data = Data(#"{"error":"not found"}"#.utf8)
		case "/reader/api/0/subscription/list":
			statusCode = 200
			data = Data(#"{"subscriptions":[]}"#.utf8)
		case "/reader/api/0/unread-count":
			statusCode = 200
			data = Data(#"{"unreadcounts":[]}"#.utf8)
		case "/reader/api/0/stream/items/ids":
			statusCode = 200
			let streamID = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "s" })?.value
			data = selectedSection == .today && streamID == "user/-/state/com.google/reading-list"
				? Data(#"{"itemRefs":[{"id":"today-launch"}]}"#.utf8)
				: Data(#"{"itemRefs":[]}"#.utf8)
		case "/reader/api/0/stream/items/contents":
			statusCode = 200
			let published = Int(Date.now.timeIntervalSince1970)
			data = Data("{\"id\":\"user/-/state/com.google/reading-list\",\"updated\":0,\"items\":[{\"id\":\"today-launch\",\"categories\":[],\"title\":\"Today launch\",\"published\":\(published),\"summary\":{\"content\":\"<p>Body</p>\"},\"content\":{\"content\":\"<p>Body</p>\"},\"alternate\":[],\"origin\":{\"streamId\":\"user/-/state/com.google/reading-list\",\"title\":\"Today\",\"htmlUrl\":\"https://example.com\"}}]}".utf8)
		default:
			statusCode = 200
			data = Data(#"{}"#.utf8)
		}

		guard let response = HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil, headerFields: nil) else {
			throw PigeonError.invalidResponse
		}
		return (data, response)
	}

	func paths() -> [String] {
		capturedPaths
	}

	nonisolated private static let recommendationsData = Data(#"{"generatedAt":"2026-09-06T12:00:00Z","view":"for-you","items":[{"id":"launch-article","readerId":"queued-reader-id","feedKey":"daily","source":"Daily","author":null,"title":"Story launch-article","html":"<p>Body</p>","text":"Body","originalURL":null,"receivedAt":"2026-09-06T12:00:00Z","isRead":false,"isStarred":false,"score":50,"confidence":0,"sampleCount":0,"explanation":"Starting with recency","learningState":"Starting with recency"},{"id":"launch-visible","readerId":"launch-visible-reader-id","feedKey":"daily","source":"Daily","author":null,"title":"Story launch-visible","html":"<p>Body</p>","text":"Body","originalURL":null,"receivedAt":"2026-09-06T12:00:00Z","isRead":false,"isStarred":false,"score":40,"confidence":0,"sampleCount":0,"explanation":"Starting with recency","learningState":"Starting with recency"}]}"#.utf8)
	nonisolated private static let normalizedItemRecommendationsData = Data(#"{"generatedAt":"2026-09-06T12:00:00Z","view":"for-you","items":[{"id":"10","readerId":"10","feedKey":"daily","source":"Daily","author":null,"title":"Story ten","html":"<p>Body</p>","text":"Body","originalURL":null,"receivedAt":"2026-09-06T12:00:00Z","isRead":false,"isStarred":false,"score":50,"confidence":0,"sampleCount":0,"explanation":"Starting with recency","learningState":"Starting with recency"}]}"#.utf8)
}

private actor PostAddYouTubeFeedHTTPClient: HTTPClient {
	static let feedID = "feed/youtube-native"
	static let folderID = "user/-/label/Creators"

	struct RequestSnapshot: Sendable {
		let path: String
		let query: [String: String]
		let method: String?
		let body: Data?
	}

	private var didAddFeed = false
	private var didAssignFolder = false
	private var capturedRequests: [RequestSnapshot] = []

	func data(for request: URLRequest) async throws -> (Data, URLResponse) {
		guard let url = request.url else {
			throw PigeonError.invalidServerURL
		}
		let query = (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
			.reduce(into: [String: String]()) { result, item in
				if let value = item.value {
					result[item.name] = value
				}
			}
		capturedRequests.append(
			RequestSnapshot(path: url.path, query: query, method: request.httpMethod, body: request.httpBody),
		)

		let data: Data
		let statusCode: Int
		switch url.path {
		case "/reader/api/0/subscription/quickadd":
			didAddFeed = true
			data = Data(
				#"{"query":"https://www.youtube.com/feeds/videos.xml?channel_id=UCnative3feed","numResults":1,"streamId":"feed/youtube-native","streamName":"Native YouTube Channel","isNew":true}"#.utf8,
			)
			statusCode = 200
		case "/reader/api/0/subscription/edit":
			guard didAddFeed else {
				data = Data(#"{"error":"feed was not added first"}"#.utf8)
				statusCode = 409
				break
			}
			let form = Self.formValues(from: request.httpBody)
			guard form["s"] == [Self.feedID], form["a"] == [Self.folderID] else {
				data = Data(#"{"error":"unexpected subscription edit"}"#.utf8)
				statusCode = 422
				break
			}
			didAssignFolder = true
			data = Data()
			statusCode = 200
		case "/reader/api/0/subscription/list":
			data = subscriptionListData()
			statusCode = 200
		case "/reader/api/0/unread-count":
			data = unreadCountsData()
			statusCode = 200
		case "/reader/api/0/stream/items/ids":
			data = streamIDsData(for: query["s"])
			statusCode = 200
		case "/reader/api/0/stream/items/contents":
			let ids = Self.formValues(from: request.httpBody, named: "i")
			data = streamContentsData(ids: ids)
			statusCode = 200
		default:
			data = Data(#"{"error":"not found"}"#.utf8)
			statusCode = 404
		}

		guard let response = HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil, headerFields: nil) else {
			throw PigeonError.invalidResponse
		}
		return (data, response)
	}

	func requests() -> [RequestSnapshot] {
		capturedRequests
	}

	private func subscriptionListData() -> Data {
		guard didAddFeed else {
			return Data(#"{"subscriptions":[]}"#.utf8)
		}
		let categories = didAssignFolder
			? #"[{"id":"user/-/label/Creators","label":"Creators"}]"#
			: "[]"
		return Data(
			"{\"subscriptions\":[{\"id\":\"\(Self.feedID)\",\"title\":\"Native YouTube Channel\",\"categories\":\(categories),\"url\":\"https://pigeon.test/feed/youtube-native\",\"iconUrl\":null}]}".utf8,
		)
	}

	private func unreadCountsData() -> Data {
		guard didAddFeed else {
			return Data(#"{"unreadcounts":[]}"#.utf8)
		}
		return Data(
			"{\"unreadcounts\":[{\"id\":\"\(Self.feedID)\",\"count\":3},{\"id\":\"\(Self.folderID)\",\"count\":3},{\"id\":\"user/-/state/com.google/reading-list\",\"count\":3}]}".utf8,
		)
	}

	private func streamIDsData(for streamID: String?) -> Data {
		guard didAddFeed else {
			return Data(#"{"itemRefs":[]}"#.utf8)
		}
		guard streamID == Self.feedID || streamID == "user/-/state/com.google/reading-list" else {
			return Data(#"{"itemRefs":[]}"#.utf8)
		}
		return Data(
			#"{"itemRefs":[{"id":"youtube-video-3"},{"id":"youtube-video-2"},{"id":"youtube-video-1"}]}"#.utf8,
		)
	}

	private func streamContentsData(ids: [String]) -> Data {
		let items = ids.enumerated().map { offset, id in
			let published = 1_786_272_003 - offset
			return "{\"id\":\"\(id)\",\"categories\":[],\"title\":\"Native upload \(4 - offset)\",\"published\":\(published),\"summary\":{\"content\":\"<p>Video summary \(offset)</p>\"},\"content\":{\"content\":\"<p>Video body \(offset)</p>\"},\"alternate\":[{\"href\":\"https://www.youtube.com/watch?v=\(id)\"}],\"origin\":{\"streamId\":\"\(Self.feedID)\",\"title\":\"Native YouTube Channel\",\"htmlUrl\":\"https://www.youtube.com/channel/UCnative3feed\"}}"
		}.joined(separator: ",")
		return Data(
			"{\"id\":\"\(Self.feedID)\",\"updated\":0,\"items\":[\(items)]}".utf8,
		)
	}

	private static func formValues(from body: Data?, named name: String? = nil) -> [String] {
		let rawBody = String(decoding: body ?? Data(), as: UTF8.self)
		let queryItems = URLComponents(string: "https://pigeon.test/?\(rawBody)")?.queryItems ?? []
		return queryItems
			.filter { name == nil || $0.name == name }
			.compactMap(\.value)
	}

	private static func formValues(from body: Data?) -> [String: [String]] {
		let rawBody = String(decoding: body ?? Data(), as: UTF8.self)
		let queryItems = URLComponents(string: "https://pigeon.test/?\(rawBody)")?.queryItems ?? []
		return Dictionary(grouping: queryItems, by: \.name).mapValues { items in
			items.compactMap(\.value)
		}
	}
}

/// Deliberately ignores cancellation of an in-flight HTTP response so account
/// boundaries are tested even when the server has already completed the request.
private actor PausingSubscriptionHTTPClient: HTTPClient {
	let pausedPath: String
	let pausedStatus: Int
	let loginToken: String
	let responses: [String: Data]
	private(set) var requests: [URLRequest] = []
	private var didPause = false
	private var pausedResponse: CheckedContinuation<Void, Never>?
	private var waiters: [CheckedContinuation<Void, Never>] = []

	init(pausedPath: String, pausedStatus: Int = 200, loginToken: String, responses: [String: Data] = [:]) {
		self.pausedPath = pausedPath
		self.pausedStatus = pausedStatus
		self.loginToken = loginToken
		self.responses = responses
	}

	func waitUntilPaused() async {
		if didPause { return }
		await withCheckedContinuation { waiters.append($0) }
	}

	func resume() {
		pausedResponse?.resume()
		pausedResponse = nil
	}

	func data(for request: URLRequest) async throws -> (Data, URLResponse) {
		requests.append(request)
		let url = try #require(request.url)
		let isPausedRequest = url.path == pausedPath && didPause == false
		if isPausedRequest {
			await withCheckedContinuation { continuation in
				pausedResponse = continuation
				didPause = true
				for waiter in waiters { waiter.resume() }
				waiters.removeAll()
			}
		}
		let body: Data
		var status = isPausedRequest ? pausedStatus : 200
		if let response = responses[url.path] {
			body = response
		} else {
			switch url.path {
			case "/accounts/ClientLogin": body = Data("Auth=pigeon/\(loginToken)".utf8)
			case "/reader/api/0/subscription/quickadd":
				body = try JSONEncoder().encode(QuickAddResponse(query: "https://example.com/feed", numResults: 1, streamId: "feed/\(requests.count)", streamName: "Imported", isNew: true))
			case "/reader/api/0/subscription/list": body = Data(#"{"subscriptions":[]}"#.utf8)
			case "/reader/api/0/subscription/edit": body = Data("OK".utf8)
			default:
				body = Data("Unexpected refresh".utf8)
				status = 503
			}
		}
		let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
		return (body, response)
	}
}
