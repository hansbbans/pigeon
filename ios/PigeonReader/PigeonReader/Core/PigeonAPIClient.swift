import Foundation

nonisolated struct RecommendationsResponse: Codable, Sendable {
	let generatedAt: Date
	let view: String
	let items: [Recommendation]
	let continuation: String?

	init(generatedAt: Date, view: String, items: [Recommendation], continuation: String? = nil) {
		self.generatedAt = generatedAt
		self.view = view
		self.items = items
		self.continuation = continuation
	}
}

nonisolated struct ArticleCountResponse: Decodable, Sendable {
	let count: Int
}

struct ReaderRecommendationsPage: Sendable {
	let items: [Recommendation]
	let continuation: String?
	let fetchedContentCount: Int

	init(items: [Recommendation], continuation: String?, fetchedContentCount: Int = 0) {
		self.items = items
		self.continuation = continuation
		self.fetchedContentCount = fetchedContentCount
	}
}

struct PigeonAPIClient: Sendable {
	private static let streamItemIDPageLimit = 50
	// One `stream/items/contents` request covers a whole ids page; larger pages fan out to at most this many in flight.
	private static let streamItemContentChunkSize = 50
	private static let maximumConcurrentContentRequests = 3
	/// The offline library asks `library/articles` for twenty ids at a time too.
	private static let libraryArticleBatchSize = 20
	// The server ranks at most 1,100 candidates and sends 50 complete bodies per page.
	private static let maximumRecommendationPages = 22

	let session: PigeonSession
	private let httpClient: any HTTPClient

	init(session: PigeonSession, httpClient: any HTTPClient = URLSessionHTTPClient()) {
		self.session = session
		self.httpClient = httpClient
	}

	static func authenticate(
		baseURL: URL,
		password: String,
		httpClient: any HTTPClient = URLSessionHTTPClient()
	) async throws -> PigeonSession {
		let normalizedURL = try normalizeServerURL(baseURL)
		let request = makeClientLoginRequest(baseURL: normalizedURL, password: password)
		let (data, response) = try await httpClient.data(for: request)
		try Self.validate(response: response, data: data)

		let body = String(decoding: data, as: UTF8.self)
		guard let authLine = body.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("Auth=") }) else {
			throw PigeonError.authenticationFailed
		}
		let rawToken = authLine.dropFirst("Auth=".count)
		guard rawToken.hasPrefix("pigeon/"), rawToken.count > "pigeon/".count else {
			throw PigeonError.authenticationFailed
		}
		return PigeonSession(baseURL: normalizedURL, token: String(rawToken.dropFirst("pigeon/".count)))
	}

	static func makeClientLoginRequest(baseURL: URL, password: String) -> URLRequest {
		let endpoint = baseURL.appending(path: "accounts/ClientLogin")
		var request = URLRequest(url: endpoint)
		request.httpMethod = "POST"
		request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
		var components = URLComponents()
		components.queryItems = [
			URLQueryItem(name: "Email", value: "pigeon"),
			URLQueryItem(name: "Passwd", value: password),
			URLQueryItem(name: "service", value: "reader"),
		]
		request.httpBody = components.percentEncodedQuery?.data(using: .utf8)
		return request
	}

	/// `cachedRecommendations` (the app's in-memory collections) lets For You
	/// reuse bodies the app already holds: a story whose cached copy has the
	/// server's current `contentVersion` is not downloaded again.
	func recommendations(
		for section: ReaderSection,
		limit: Int = 30,
		cachedRecommendations: [[Recommendation]] = [],
	) async throws -> [Recommendation] {
		do {
			return try await loadRecommendations(for: section, limit: limit, cachedRecommendations: cachedRecommendations)
		} catch let PigeonError.server(statusCode, message)
			where section == .forYou && statusCode == 410 && Self.isExpiredRecommendationContinuation(message) {
			// The server's bounded snapshot can expire while reading its pages.
			// Restart once with an empty buffer; a second failure reaches the model
			// so it retains the previous readable cache instead of publishing a subset.
			try Task.checkCancellation()
			return try await loadRecommendations(for: section, limit: limit, cachedRecommendations: cachedRecommendations)
		}
	}

	/// Joins For You's body-less ranking with bodies. A cached copy at the
	/// server's current `contentVersion` is reused; the rest come from
	/// `library/articles`, which carries the same raw HTML and plain text as the
	/// paged For You responses and trims each answer to the server's body
	/// budget, so no request can run past the Worker's CPU limit.
	private func recommendations(
		from metadata: [RecommendationMetadata],
		cachedRecommendations: [[Recommendation]],
	) async throws -> [Recommendation] {
		// Indexing the cached copies is linear in the whole in-memory library.
		let plan = await Task.detached(priority: .userInitiated) {
			ForYouBodyPlan(metadata: metadata, cachedRecommendations: cachedRecommendations)
		}.value
		let fetched = try await libraryArticleBodies(ids: plan.missingIDs)
		try Task.checkCancellation()
		// A story the server no longer has (deleted after it was ranked) is left out.
		return plan.ranked.compactMap { item in
			if let cached = plan.reusedBodies[item.id] {
				return item.recommendation(withBodyFrom: cached)
			}
			return fetched[item.id].map { item.recommendation(withBodyFrom: $0) }
		}
	}

	/// Bodies by article id from `library/articles`, a few requests in flight.
	/// The server answers each request with the articles that fit its body
	/// budget (always at least one) and lists ids it no longer has in
	/// `missing`; trimmed ids are asked for again in the next round.
	private func libraryArticleBodies(ids: [String]) async throws -> [String: IncrementalSyncPayload] {
		var bodies: [String: IncrementalSyncPayload] = [:]
		var pending = ids
		while pending.isEmpty == false {
			try Task.checkCancellation()
			let batchSize = Self.libraryArticleBatchSize
			let batches = stride(from: 0, to: pending.count, by: batchSize).map { startIndex in
				Array(pending[startIndex..<min(startIndex + batchSize, pending.count)])
			}
			var answered = Set<String>()
			try await withThrowingTaskGroup(of: LibraryArticlesResponse.self) { group in
				var nextBatchIndex = 0
				func enqueueNextBatch() {
					guard nextBatchIndex < batches.count else { return }
					let batch = batches[nextBatchIndex]
					nextBatchIndex += 1
					group.addTask { try await self.libraryArticles(ids: batch) }
				}
				for _ in 0..<min(Self.maximumConcurrentContentRequests, batches.count) {
					enqueueNextBatch()
				}
				while let response = try await group.next() {
					for article in response.articles {
						guard let id = article.id else { continue }
						bodies[id] = article
						answered.insert(id)
					}
					answered.formUnion(response.missing)
					enqueueNextBatch()
				}
			}
			let remaining = pending.filter { answered.contains($0) == false }
			// Each answer covers at least the first id it was asked for, so a round
			// that answers nothing would repeat forever.
			guard remaining.count < pending.count else { throw PigeonError.invalidResponse }
			pending = remaining
		}
		return bodies
	}

	private static func isExpiredRecommendationContinuation(_ message: String) -> Bool {
		PigeonError.serverCode(in: Data(message.utf8)) == "recommendation_continuation_expired"
	}

	private func loadRecommendations(
		for section: ReaderSection,
		limit: Int,
		cachedRecommendations: [[Recommendation]],
	) async throws -> [Recommendation] {
		var articles: [Recommendation] = []
		var seenIDs = Set<String>()
		var seenContinuations = Set<String>()
		var continuation: String?
		repeat {
			try Task.checkCancellation()
			var components = try endpointComponents(path: "api/v1/recommendations")
			components.queryItems = [URLQueryItem(name: "view", value: section.apiValue)]
			if section != .forYou {
				components.queryItems?.append(URLQueryItem(name: "limit", value: String(limit)))
			}
			let asksForMetadata = section == .forYou && continuation == nil
			if asksForMetadata {
				// The whole ranked pool in one response, without bodies. Servers
				// without the mode ignore this and send the first page of bodies.
				components.queryItems?.append(URLQueryItem(name: "content", value: "none"))
			}
			if let continuation {
				components.queryItems?.append(URLQueryItem(name: "continuation", value: continuation))
			}
			let (data, _) = try await requestJSON(components: components)
			try Task.checkCancellation()
			if asksForMetadata, try await Self.decodeOffMain(RecommendationContentProbe.self, from: data).isBodiless {
				let metadata = try await Self.decodeOffMain(RecommendationMetadataResponse.self, from: data)
				return try await recommendations(from: metadata.items, cachedRecommendations: cachedRecommendations)
			}
			let page = try await Self.decodeOffMain(RecommendationsResponse.self, from: data)
			let newArticles = page.items.filter { seenIDs.insert($0.id).inserted }
			articles.append(contentsOf: newArticles)
			continuation = section == .forYou ? page.continuation : nil
			if let continuation {
				// A changing pool may repeat stories. A stalled/malformed cursor must
				// fail the load, preserving the app's previous readable cache.
				guard continuation.isEmpty == false, continuation.utf8.count <= 200,
					seenContinuations.insert(continuation).inserted,
					newArticles.isEmpty == false, seenContinuations.count < Self.maximumRecommendationPages else {
					throw PigeonError.invalidResponse
				}
			}
		} while continuation != nil
		return articles
	}

	func syncHealth() async throws -> SyncHealthSnapshot {
		let (data, _) = try await requestJSON(path: "app/status")
		return try decoder.decode(ServerStatusResponse.self, from: data).syncHealth
	}

	func retryFeed(feedKey: String) async throws {
		_ = try await sendJSON(path: "app/status/retry", method: "POST", body: ["feed_key": feedKey])
	}

	func staleFeeds(days: Int = 90) async throws -> StaleFeedSnapshot {
		var components = try endpointComponents(path: "api/v1/stale-feeds")
		components.queryItems = [URLQueryItem(name: "days", value: String(min(max(days, 30), 730)))]
		let (data, _) = try await requestJSON(components: components)
		return try decoder.decode(StaleFeedSnapshot.self, from: data)
	}

	func setStaleFeedsArchived(_ feedKeys: [String], action: StaleFeedArchiveAction) async throws {
		guard feedKeys.isEmpty == false else { return }
		_ = try await sendJSON(
			path: "api/v1/stale-feeds",
			method: "POST",
			body: StaleFeedArchiveRequest(action: action, feedKeys: Array(feedKeys.prefix(100))),
		)
	}

	func incrementalSync(cursor: String?, limit: Int = 200) async throws -> IncrementalSyncPage {
		var components = try endpointComponents(path: "api/v1/sync")
		var queryItems = [URLQueryItem(name: "limit", value: String(min(max(limit, 1), 200)))]
		if let cursor, cursor.isEmpty == false {
			queryItems.append(URLQueryItem(name: "cursor", value: cursor))
		}
		components.queryItems = queryItems
		let (data, _) = try await requestJSON(components: components)
		return try await Self.decodeOffMain(IncrementalSyncPage.self, from: data)
	}

	func libraryPage(continuation: String?, limit: Int = 200) async throws -> LibraryListingPage {
		var components = try endpointComponents(path: "api/v1/library")
		// The server serves at most 200 rows a page.
		var queryItems = [URLQueryItem(name: "limit", value: String(min(max(limit, 1), 200)))]
		if let continuation, continuation.isEmpty == false {
			queryItems.append(URLQueryItem(name: "continuation", value: continuation))
		}
		components.queryItems = queryItems
		let (data, _) = try await requestJSON(components: components)
		return try await Self.decodeOffMain(LibraryListingPage.self, from: data)
	}

	/// Bodies for up to fifty ids; callers batch larger sets.
	func libraryArticles(ids: [String]) async throws -> LibraryArticlesResponse {
		guard ids.isEmpty == false else {
			return LibraryArticlesResponse(articles: [], missing: [])
		}
		let data = try await sendJSON(
			path: "api/v1/library/articles",
			method: "POST",
			body: ["ids": Array(ids.prefix(50))],
			timeoutInterval: 30,
		)
		return try await Self.decodeOffMain(LibraryArticlesResponse.self, from: data)
	}

	func sendMutations(_ mutations: [OfflineMutation]) async throws -> OfflineMutationBatchResponse {
		guard mutations.isEmpty == false else {
			return OfflineMutationBatchResponse(results: [])
		}
		let data = try await sendJSON(
			path: "api/v1/mutations",
			method: "POST",
			body: OfflineMutationEnvelope(mutations: Array(mutations.prefix(100))),
		)
		let decoded = try decoder.decode(OfflineMutationBatchResponse.self, from: data)
		guard Set(decoded.results.map(\.mutationId)).count == decoded.results.count else {
			// OfflineMutationReplayer indexes receipts by mutation ID. Duplicate
			// receipts would otherwise trap Dictionary(uniqueKeysWithValues:).
			throw PigeonError.invalidResponse
		}
		return decoded
	}

	/// `countsLastSevenDays` is off while that view is hidden: nothing shows
	/// its count, so the request is not made.
	func navigationSnapshot(
		now: Date = .now,
		dayBounds: ReaderLocalDayBounds? = nil,
		countsLastSevenDays: Bool = true,
	) async throws -> ReaderNavigationSnapshot {
		let bounds = dayBounds ?? ReaderLocalDayBounds.localDay(containing: now)
		// The week ends with the same local day, so both counts share a boundary.
		let weekBounds = ReaderLocalDayBounds.lastSevenDays(endingWith: bounds.start)
		async let subscriptions = readerSubscriptions()
		async let unreadCounts = readerUnreadCounts()
		async let starredUnreadCount = ignoringNonCancellationErrors { try await self.unreadCount(in: "user/-/state/com.google/starred") }
		async let todayUnreadCount = ignoringNonCancellationErrors { try await self.unreadCount(on: bounds) }
		async let lastSevenDaysUnreadCount = countsLastSevenDays
			? ignoringNonCancellationErrors { try await self.unreadArticleCount(in: weekBounds) }
			: nil
		return try await ReaderNavigationSnapshot(
			subscriptions: subscriptions,
			unreadCounts: unreadCounts,
			starredUnreadCount: starredUnreadCount,
			todayUnreadCount: todayUnreadCount,
			lastSevenDaysUnreadCount: lastSevenDaysUnreadCount,
		)
	}

	func readerSubscriptions() async throws -> [ReaderSubscription] {
		let (data, _) = try await requestJSON(path: "reader/api/0/subscription/list")
		return try decoder.decode(ReaderSubscriptionListResponse.self, from: data).subscriptions
	}

	// Keep the feed-library API available to the existing management screens while the
	// reader sidebar uses the richer ReaderSubscription models above.
	func subscriptions() async throws -> [FeedSubscription] {
		var request = makeAuthorizedRequest(url: session.baseURL.appending(path: "reader/api/0/subscription/list"))
		request.httpMethod = "GET"
		let (data, response) = try await httpClient.data(for: request)
		try Self.validate(response: response, data: data)
		// The Read It Later system feed is not a feed the library can manage.
		return try decoder.decode(SubscriptionListResponse.self, from: data).subscriptions
			.filter { $0.feedKey != SavedItems.feedKey }
	}

	@discardableResult
	func addSubscription(url: URL) async throws -> QuickAddResponse {
		var components = try endpointComponents(path: "reader/api/0/subscription/quickadd")
		components.queryItems = [URLQueryItem(name: "quickadd", value: url.absoluteString)]
		var request = makeAuthorizedRequest(url: try endpointURL(components: components))
		request.httpMethod = "GET"
		let (data, response) = try await httpClient.data(for: request)
		try Self.validate(response: response, data: data)
		return try decoder.decode(QuickAddResponse.self, from: data)
	}

	func searchYouTubeChannels(query: String) async throws -> YouTubeChannelSearchResponse {
		let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
		guard trimmedQuery.count >= 2 else {
			return YouTubeChannelSearchResponse(channels: [], mode: .search, message: "Enter at least 2 characters to search.")
		}
		try Task.checkCancellation()
		var components = try endpointComponents(path: "feeds/youtube/search")
		components.queryItems = [URLQueryItem(name: "q", value: trimmedQuery)]
		let (data, _) = try await requestJSON(components: components)
		try Task.checkCancellation()
		return try decoder.decode(YouTubeChannelSearchResponse.self, from: data)
	}

	func editSubscription(
		id: String,
		title: String? = nil,
		addingFolders: [String] = [],
		removingFolders: [String] = []
	) async throws {
		var queryItems = [
			URLQueryItem(name: "ac", value: "edit"),
			URLQueryItem(name: "s", value: id),
		]
		if let title {
			queryItems.append(URLQueryItem(name: "t", value: title))
		}
		queryItems.append(contentsOf: addingFolders.map {
			URLQueryItem(name: "a", value: "user/-/label/\($0)")
		})
		queryItems.append(contentsOf: removingFolders.map {
			URLQueryItem(name: "r", value: "user/-/label/\($0)")
		})
		try await sendSubscriptionEdit(queryItems)
	}

	func unsubscribe(id: String) async throws {
		try await sendSubscriptionEdit([
			URLQueryItem(name: "ac", value: "unsubscribe"),
			URLQueryItem(name: "s", value: id),
		])
	}

	func readerUnreadCounts() async throws -> [ReaderUnreadCount] {
		var components = try endpointComponents(path: "reader/api/0/unread-count")
		components.queryItems = [Self.excludeSavedFeedItem]
		let (data, response) = try await requestJSON(components: components)
		_ = response
		return try decoder.decode(ReaderUnreadCountResponse.self, from: data).unreadCounts
	}

	func streamContents(
		streamID: String,
		excludeTag: String? = nil,
		limit: Int = 1_000,
		continuation: String? = nil,
	) async throws -> ReaderStreamContentsResponse {
		var components = try endpointComponents(path: "reader/api/0/stream/contents")
		var queryItems = [
			URLQueryItem(name: "s", value: streamID),
			URLQueryItem(name: "n", value: String(min(max(limit, 1), 1_000))),
			Self.excludeSavedFeedItem,
		]
		if let excludeTag {
			queryItems.append(URLQueryItem(name: "xt", value: excludeTag))
		}
		if let continuation {
			queryItems.append(URLQueryItem(name: "c", value: continuation))
		}
		components.queryItems = queryItems
		let (data, _) = try await requestJSON(components: components)
		return try await Self.decodeOffMain(ReaderStreamContentsResponse.self, from: data)
	}

	func streamItemIDs(
		streamID: String,
		excludeTag: String? = nil,
		olderThanUnix: Int? = nil,
		limit: Int = 1_000,
		continuation: String? = nil,
	) async throws -> ReaderStreamItemIDsResponse {
		var components = try endpointComponents(path: "reader/api/0/stream/items/ids")
		var queryItems = [
			URLQueryItem(name: "s", value: streamID),
			URLQueryItem(name: "n", value: String(min(max(limit, 1), 1_000))),
			Self.excludeSavedFeedItem,
		]
		if let excludeTag {
			queryItems.append(URLQueryItem(name: "xt", value: excludeTag))
		}
		if let olderThanUnix {
			queryItems.append(URLQueryItem(name: "ot", value: String(olderThanUnix)))
		}
		if let continuation {
			queryItems.append(URLQueryItem(name: "c", value: continuation))
		}
		components.queryItems = queryItems
		let (data, _) = try await requestJSON(components: components)
		return try decoder.decode(ReaderStreamItemIDsResponse.self, from: data)
	}

	private func streamItemContents(itemIDs: [String]) async throws -> ReaderStreamContentsResponse {
		var request = makeAuthorizedRequest(url: session.baseURL.appending(path: "reader/api/0/stream/items/contents"))
		request.httpMethod = "POST"
		request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
		var components = URLComponents()
		components.queryItems = itemIDs.map { URLQueryItem(name: "i", value: $0) }
		request.httpBody = components.percentEncodedQuery?.data(using: .utf8)
		let (data, response) = try await httpClient.data(for: request)
		try Self.validate(response: response, data: data)
		return try await Self.decodeOffMain(ReaderStreamContentsResponse.self, from: data)
	}

	func recommendations(from streamID: String, dayBounds: ReaderLocalDayBounds? = nil) async throws -> [Recommendation] {
		let page = try await recommendationsPage(from: streamID, dayBounds: dayBounds)
		return page.items
	}

	func recommendationsPage(
		from streamID: String,
		dayBounds: ReaderLocalDayBounds? = nil,
		excludeTag: String? = nil,
		continuation: String? = nil,
		cachedRecommendations: [Recommendation] = [],
		limit: Int = Self.streamItemIDPageLimit,
	) async throws -> ReaderRecommendationsPage {
		try Task.checkCancellation()
		let page = try await streamItemIDs(
			streamID: streamID,
			excludeTag: excludeTag,
			olderThanUnix: dayBounds.map { max($0.startSeconds - 1, 0) },
			limit: min(max(limit, 1), Self.streamItemIDPageLimit),
			continuation: continuation,
		)
		var seenItemIDs = Set<String>()
		let orderedReferences = page.itemRefs.filter { reference in
			seenItemIDs.insert(ReaderArticleIdentity.normalized(reference.id)).inserted
		}

		var cachedByAlias: [String: Recommendation] = [:]
		for recommendation in cachedRecommendations where recommendation.html.isEmpty == false {
			for alias in ReaderArticleIdentity.aliases(id: recommendation.id, readerID: recommendation.readerId) {
				cachedByAlias[alias] = recommendation
			}
		}

		// A cached body is current only when the server tells us its version and it
		// matches what we hold. Refs without a version (older servers) always refetch.
		var recommendationsByID: [String: Recommendation] = [:]
		var missingItemIDs: [String] = []
		for reference in orderedReferences {
			let normalizedID = ReaderArticleIdentity.normalized(reference.id)
			guard let version = reference.contentVersion,
				var cached = cachedByAlias[normalizedID],
				cached.contentVersion == version else {
				missingItemIDs.append(reference.id)
				continue
			}
			if let read = reference.read {
				cached.isRead = read
			}
			if let starred = reference.starred {
				cached.isStarred = starred
			}
			recommendationsByID[normalizedID] = cached
		}

		for item in try await streamItems(itemIDs: missingItemIDs) {
			let article = recommendation(from: item, fallbackStreamID: streamID)
			for alias in ReaderArticleIdentity.aliases(id: article.id, readerID: article.readerId) {
				recommendationsByID[alias] = article
			}
		}

		let recommendations = orderedReferences.compactMap {
			recommendationsByID[ReaderArticleIdentity.normalized($0.id)]
		}.filter { recommendation in
			guard let dayBounds else { return true }
			return dayBounds.contains(recommendation.receivedAt)
		}
		return ReaderRecommendationsPage(
			items: recommendations,
			continuation: page.continuation,
			fetchedContentCount: missingItemIDs.count,
		)
	}

	/// Pigeon's `xs=saved`: the reading-list, read, starred and folder streams
	/// and the reading-list unread total leave out Read It Later, which this app
	/// lists in its own section. The saved feed's own `feed/<id>` is unaffected.
	static let excludeSavedFeedItem = URLQueryItem(name: "xs", value: "saved")

	/// Fetches bodies for `itemIDs` in chunks of `streamItemContentChunkSize`, running at
	/// most `maximumConcurrentContentRequests` chunks at once. Result order is unspecified.
	private func streamItems(itemIDs: [String]) async throws -> [ReaderStreamItem] {
		guard itemIDs.isEmpty == false else { return [] }
		let chunks = stride(from: 0, to: itemIDs.count, by: Self.streamItemContentChunkSize).map { startIndex in
			Array(itemIDs[startIndex..<min(startIndex + Self.streamItemContentChunkSize, itemIDs.count)])
		}
		if chunks.count == 1 {
			return try await streamItemsChunk(itemIDs: chunks[0])
		}
		return try await withThrowingTaskGroup(of: [ReaderStreamItem].self) { group in
			var items: [ReaderStreamItem] = []
			items.reserveCapacity(itemIDs.count)
			var nextChunkIndex = 0
			func enqueueNextChunk() {
				guard nextChunkIndex < chunks.count else { return }
				let chunk = chunks[nextChunkIndex]
				nextChunkIndex += 1
				group.addTask { try await self.streamItemsChunk(itemIDs: chunk) }
			}
			for _ in 0..<min(Self.maximumConcurrentContentRequests, chunks.count) {
				enqueueNextChunk()
			}
			while let chunkItems = try await group.next() {
				items.append(contentsOf: chunkItems)
				enqueueNextChunk()
			}
			return items
		}
	}

	private func streamItemsChunk(itemIDs: [String]) async throws -> [ReaderStreamItem] {
		try Task.checkCancellation()
		let contentPage = try await streamItemContents(itemIDs: itemIDs)
		let requestedIDs = Set(itemIDs.map(ReaderArticleIdentity.normalized))
		let returnedIDs = Set(contentPage.items.map { ReaderArticleIdentity.normalized($0.id) })
		guard requestedIDs.isSubset(of: returnedIDs) else {
			// The IDs endpoint and content endpoint must describe the same
			// page. Silently dropping missing bodies would persist a fake
			// empty collection over a previously readable cache.
			throw PigeonError.invalidResponse
		}
		return contentPage.items
	}

	func unreadCount(in streamID: String) async throws -> Int {
		try await unreadItemCount(streamID: streamID)
	}

	func unreadCount(on dayBounds: ReaderLocalDayBounds) async throws -> Int {
		try await unreadItemCount(
			streamID: "user/-/state/com.google/reading-list",
			olderThanUnix: max(dayBounds.startSeconds - 1, 0),
		)
	}

	private func unreadItemCount(streamID: String, olderThanUnix: Int? = nil) async throws -> Int {
		var count = 0
		var continuation: String?
		var seenContinuations = Set<String>()

		while true {
			try Task.checkCancellation()
			let page = try await streamItemIDs(
				streamID: streamID,
				excludeTag: "user/-/state/com.google/read",
				olderThanUnix: olderThanUnix,
				continuation: continuation,
			)
			count += page.itemRefs.count
			guard let nextContinuation = page.continuation,
				seenContinuations.insert(nextContinuation).inserted else {
				return count
			}
			continuation = nextContinuation
		}
	}

	private func ignoringNonCancellationErrors<T>(_ operation: () async throws -> T) async throws -> T? {
		do {
			return try await operation()
		} catch is CancellationError {
			throw CancellationError()
		} catch {
			return nil
		}
	}

	/// Unread stories received within `bounds`, counted by the server in one
	/// query (`/api/v1/browser/articles/count`, as the web app counts its
	/// days). Paging a week of IDs 1,000 at a time costs the Worker far more.
	func unreadArticleCount(in bounds: ReaderLocalDayBounds) async throws -> Int {
		var components = try endpointComponents(path: "api/v1/browser/articles/count")
		components.queryItems = [
			URLQueryItem(name: "stream", value: "all"),
			URLQueryItem(name: "filter", value: "unread"),
			URLQueryItem(name: "since", value: bounds.start.formatted(.iso8601)),
			URLQueryItem(name: "before", value: bounds.end.formatted(.iso8601)),
		]
		let (data, _) = try await requestJSON(components: components)
		return try decoder.decode(ArticleCountResponse.self, from: data).count
	}

	func updateItemState(readerId: String, tag: String, enabled: Bool) async throws {
		try await sendForm(
			path: "reader/api/0/edit-tag",
			queryItems: [
				URLQueryItem(name: "i", value: readerId),
				URLQueryItem(name: enabled ? "a" : "r", value: tag),
			],
		)
	}

	func sendEngagement(_ events: [EngagementEvent]) async throws {
		try await sendEvents(path: "api/v1/engagement", events: events)
	}

	/// The server accepts 1 to 200 events per request. Servers that predate the
	/// endpoint answer 404; callers treat every failure as silent.
	func sendReadingLog(_ events: [ReadingLogEvent]) async throws {
		try await sendEvents(path: "api/v1/reading-log", events: events)
	}

	private func sendEvents<Event: Encodable>(path: String, events: [Event]) async throws {
		let encoder = JSONEncoder()
		encoder.dateEncodingStrategy = .iso8601
		_ = try await sendJSON(
			path: path,
			method: "POST",
			body: EventsEnvelope(events: events),
			contentType: "application/json",
			encoder: encoder,
		)
	}

	func personalization() async throws -> PersonalizationSnapshot {
		let (data, _) = try await requestJSON(path: "api/v1/personalization")
		return try decoder.decode(PersonalizationSnapshot.self, from: data)
	}

	func updatePersonalization(monitoredTopics: [String]) async throws -> PersonalizationSnapshot {
		let topics = try PersonalizationTopicRules.validated(monitoredTopics)
		try Task.checkCancellation()
		let data = try await sendJSON(
			path: "api/v1/personalization",
			method: "PUT",
			body: PersonalizationTopicsUpdate(monitoredTopics: topics),
		)
		try Task.checkCancellation()
		return try decoder.decode(PersonalizationSnapshot.self, from: data)
	}

	func deletePersonalizationHistory(id: String) async throws {
		try await deletePersonalization(queryItem: URLQueryItem(name: "id", value: id))
	}

	func resetPersonalization() async throws {
		try await deletePersonalization(queryItem: URLQueryItem(name: "all", value: "1"))
	}

	private func deletePersonalization(queryItem: URLQueryItem) async throws {
		var components = try endpointComponents(path: "api/v1/personalization")
		components.queryItems = [queryItem]
		var request = makeAuthorizedRequest(url: try endpointURL(components: components))
		request.httpMethod = "DELETE"
		let (data, response) = try await httpClient.data(for: request)
		try Self.validate(response: response, data: data)
	}

	// MARK: - Read It Later

	/// Saves a bare link. The server stores it as pending; the app extracts it
	/// afterwards and uploads the result with `uploadSavedContent`.
	func saveLink(url: URL, title: String? = nil) async throws -> SavedItemResponse {
		let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
		return try await sendEncodedJSON(
			path: "api/v1/saved",
			method: "POST",
			body: SaveLinkRequest(url: url.absoluteString, title: trimmedTitle?.isEmpty == false ? trimmedTitle : nil),
		)
	}

	func uploadSavedContent(id: String, content: SavedItemContent) async throws -> SavedItemResponse {
		try await sendEncodedJSON(path: Self.itemPath(prefix: "api/v1/saved", id: id, suffix: "content"), method: "PUT", body: content)
	}

	/// Sent after the last extraction attempt. Never downgrades a finished item.
	func reportSavedExtractionFailure(id: String) async throws -> SavedItemResponse {
		try await sendEncodedJSON(path: Self.itemPath(prefix: "api/v1/saved", id: id, suffix: "content"), method: "PUT", body: SavedExtractionFailure())
	}

	/// `<prefix>/<id>/<suffix>`, with the id percent-encoded into one path
	/// segment (reader ids contain `/`, `:` and `,`).
	private static func itemPath(prefix: String, id: String, suffix: String) -> String {
		let encoded = id.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? id
		return "\(prefix)/\(encoded)" + (suffix.isEmpty ? "" : "/" + suffix)
	}

	/// An endpoint whose path is already percent-encoded; `appending(path:)`
	/// would encode the id's percent signs again.
	private func encodedEndpointURL(path: String) throws -> URL {
		guard var components = URLComponents(url: session.baseURL, resolvingAgainstBaseURL: false) else {
			throw PigeonError.invalidServerURL
		}
		let basePath = components.percentEncodedPath.hasSuffix("/") ? String(components.percentEncodedPath.dropLast()) : components.percentEncodedPath
		components.percentEncodedPath = basePath + "/" + path
		return try endpointURL(components: components)
	}

	func exchangeReaderState(_ request: ReaderStateRequest) async throws -> ReaderStatePage {
		try await sendEncodedJSON(path: "api/v1/reader-state", method: "POST", body: request)
	}

	private func sendEncodedJSON<Body: Encodable, Response: Decodable>(
		path: String,
		method: String,
		body: Body,
	) async throws -> Response {
		let data = try await sendJSON(url: try encodedEndpointURL(path: path), method: method, body: body)
		return try decoder.decode(Response.self, from: data)
	}

	private func sendJSON<Body: Encodable>(
		path: String,
		method: String,
		body: Body,
		contentType: String = "application/json; charset=utf-8",
		timeoutInterval: TimeInterval? = nil,
		encoder: JSONEncoder = JSONEncoder(),
	) async throws -> Data {
		try await sendJSON(
			url: session.baseURL.appending(path: path),
			method: method,
			body: body,
			contentType: contentType,
			timeoutInterval: timeoutInterval,
			encoder: encoder,
		)
	}

	private func sendJSON<Body: Encodable>(
		url: URL,
		method: String,
		body: Body,
		contentType: String = "application/json; charset=utf-8",
		timeoutInterval: TimeInterval? = nil,
		encoder: JSONEncoder = JSONEncoder(),
	) async throws -> Data {
		var request = makeAuthorizedRequest(url: url)
		request.httpMethod = method
		request.setValue(contentType, forHTTPHeaderField: "Content-Type")
		request.httpBody = try encoder.encode(body)
		if let timeoutInterval {
			request.timeoutInterval = timeoutInterval
		}
		let (data, response) = try await httpClient.data(for: request)
		try Self.validate(response: response, data: data)
		return data
	}

	// MARK: - YouTube transcripts

	/// The stored transcript, or nil when the item has none (`transcript_not_found`).
	/// Throws `YouTubeTranscriptFormatError` for a format version this build does not know.
	func transcript(itemID: String) async throws -> StoredYouTubeTranscript? {
		var request = makeAuthorizedRequest(url: try encodedEndpointURL(path: Self.itemPath(prefix: "api/v1/items", id: itemID, suffix: "transcript")))
		request.httpMethod = "GET"
		request.timeoutInterval = 20
		let (data, response) = try await httpClient.data(for: request)
		if (response as? HTTPURLResponse)?.statusCode == 404,
			PigeonError.serverCode(in: data) == "transcript_not_found" {
			return nil
		}
		try Self.validate(response: response, data: data)
		return try decoder.decode(StoredYouTubeTranscript.self, from: data)
	}

	/// Stores a transcript for a video item. Errors carry the Worker's `code`
	/// (`PigeonError.serverCode`): 413 `transcript_too_large`, 422 `not_a_video`.
	func uploadTranscript(itemID: String, transcript: YouTubeTranscript) async throws -> YouTubeTranscriptUploadResponse {
		try await sendEncodedJSON(
			path: Self.itemPath(prefix: "api/v1/items", id: itemID, suffix: "transcript"),
			method: "PUT",
			body: transcript,
		)
	}

	func exportPersonalization() async throws -> String {
		var components = try endpointComponents(path: "api/v1/personalization")
		components.queryItems = [URLQueryItem(name: "download", value: "1")]
		let (data, _) = try await requestJSON(components: components)
		return String(decoding: data, as: UTF8.self)
	}

	private func recommendation(from item: ReaderStreamItem, fallbackStreamID: String) -> Recommendation {
		let source = item.origin?.title ?? "Pigeon"
		let html = item.content?.content ?? item.summary?.content ?? "<p>No article content available.</p>"
		return Recommendation(
			id: item.id,
			readerId: item.id,
			// Saved items key on the system feed, as they do in sync payloads.
			feedKey: item.savedMetadata?.extractionState != nil
				? SavedItems.feedKey
				: item.origin?.streamID ?? fallbackStreamID,
			source: source,
			author: item.author,
			title: item.title,
			html: html,
			text: nil,
			originalURL: item.alternate.first.flatMap { URL(string: $0.href) },
			receivedAt: Date(timeIntervalSince1970: TimeInterval(item.published)),
			isRead: item.isRead,
			isStarred: item.isStarred,
			score: 0,
			confidence: 0,
			sampleCount: 0,
			explanation: "From \(source)",
			learningState: "Reader subscription",
			isBodyPruned: item.isBodyPruned,
			contentVersion: item.contentVersion,
			isPaywalled: item.isPaywalled,
			length: item.length,
			saved: item.savedMetadata,
			hasTranscript: item.hasTranscript,
			nativeId: item.nativeId,
		)
	}

	private func requestJSON(path: String) async throws -> (Data, URLResponse) {
		let components = try endpointComponents(path: path)
		return try await requestJSON(components: components)
	}

	private func requestJSON(components: URLComponents) async throws -> (Data, URLResponse) {
		let url = try endpointURL(components: components)
		var request = makeAuthorizedRequest(url: url)
		request.httpMethod = "GET"
		let (data, response) = try await httpClient.data(for: request)
		try Self.validate(response: response, data: data)
		return (data, response)
	}

	private func sendSubscriptionEdit(_ queryItems: [URLQueryItem]) async throws {
		try await sendForm(path: "reader/api/0/subscription/edit", queryItems: queryItems)
	}

	private func sendForm(path: String, queryItems: [URLQueryItem]) async throws {
		var request = makeAuthorizedRequest(url: session.baseURL.appending(path: path))
		request.httpMethod = "POST"
		request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
		var components = URLComponents()
		components.queryItems = queryItems
		request.httpBody = components.percentEncodedQuery?.data(using: .utf8)
		let (data, response) = try await httpClient.data(for: request)
		try Self.validate(response: response, data: data)
	}

	private var decoder: JSONDecoder {
		Self.makeDecoder()
	}

	/// Decodes a large response away from the main actor. This client takes the
	/// target's main-actor default, and a sync page or a page of story bodies is
	/// megabytes of JSON: decoded inline, each one stalls scrolling.
	private static func decodeOffMain<Response: Decodable & Sendable>(
		_ type: Response.Type,
		from data: Data,
	) async throws -> Response {
		try await Task.detached(priority: .userInitiated) {
			try makeDecoder().decode(type, from: data)
		}.value
	}

	nonisolated private static func makeDecoder() -> JSONDecoder {
		let decoder = JSONDecoder()
		decoder.dateDecodingStrategy = .custom { decoder in
			let container = try decoder.singleValueContainer()
			let value = try container.decode(String.self)
			// Every story decodes a date. ISO8601DateFormatter is thread-safe, so
			// the two formatters are shared instead of allocated per value.
			if let date = fractionalISO8601Formatter.date(from: value) {
				return date
			}
			guard let date = standardISO8601Formatter.date(from: value) else {
				throw DecodingError.dataCorruptedError(in: container, debugDescription: "Expected an ISO 8601 date.")
			}
			return date
		}
		return decoder
	}

	nonisolated(unsafe) private static let fractionalISO8601Formatter: ISO8601DateFormatter = {
		let formatter = ISO8601DateFormatter()
		formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
		return formatter
	}()

	nonisolated(unsafe) private static let standardISO8601Formatter: ISO8601DateFormatter = {
		let formatter = ISO8601DateFormatter()
		formatter.formatOptions = [.withInternetDateTime]
		return formatter
	}()

	private func endpointComponents(path: String) throws -> URLComponents {
		guard let components = URLComponents(url: session.baseURL.appending(path: path), resolvingAgainstBaseURL: false) else {
			throw PigeonError.invalidServerURL
		}
		return components
	}

	private func endpointURL(components: URLComponents) throws -> URL {
		guard let url = components.url else {
			throw PigeonError.invalidServerURL
		}
		return url
	}

	private func makeAuthorizedRequest(url: URL) -> URLRequest {
		var request = URLRequest(url: url)
		request.setValue("GoogleLogin auth=pigeon/\(session.token)", forHTTPHeaderField: "Authorization")
		request.setValue("application/json", forHTTPHeaderField: "Accept")
		// Tells the Pigeon server this is a first-party client: stream responses carry
		// `contentVersion` and a single body instead of `summary` + `content`.
		request.setValue("pigeon-reader/2", forHTTPHeaderField: "X-Pigeon-Client")
		return request
	}

	private static func normalizeServerURL(_ url: URL) throws -> URL {
		guard let scheme = url.scheme?.lowercased(), scheme == "https", url.host != nil else {
			throw PigeonError.invalidServerURL
		}
		var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
		components?.fragment = nil
		components?.query = nil
		let trimmedPath = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
		components?.path = trimmedPath.isEmpty ? "" : "/\(trimmedPath)"
		guard let normalized = components?.url else {
			throw PigeonError.invalidServerURL
		}
		return normalized
	}

	private static func validate(response: URLResponse, data: Data) throws {
		guard let httpResponse = response as? HTTPURLResponse else {
			throw PigeonError.invalidResponse
		}
		guard 200..<300 ~= httpResponse.statusCode else {
			let message = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
			if httpResponse.statusCode == 401 {
				throw PigeonError.authenticationFailed
			}
			throw PigeonError.server(statusCode: httpResponse.statusCode, message: message)
		}
	}
}

private struct EventsEnvelope<Event: Encodable>: Encodable {
	let events: [Event]
}

private struct PersonalizationTopicsUpdate: Codable, Sendable {
	let monitoredTopics: [String]
}

// MARK: - Editorial features

extension PigeonAPIClient {
	func fetchDailyEdition(
		budget: DailyEditionBudget = .fifteen, date: String? = nil, refresh: Bool = false,
	) async throws -> DailyEditionResponse {
		var query = [URLQueryItem(name: "budget", value: String(budget.rawValue))]
		if let date { query.append(URLQueryItem(name: "date", value: date)) }
		if refresh { query.append(URLQueryItem(name: "refresh", value: "1")) }
		return try await editorialRead("api/v1/edition", query: query)
	}

	func completeDailyEdition(
		date: String, budget: DailyEditionBudget, markItemsRead: Bool = false,
	) async throws -> DailyEditionResponse {
		struct Completion: Encodable {
			let date: String
			let budget: DailyEditionBudget
			let markItemsRead: Bool
		}
		return try await sendEncodedJSON(
			path: "api/v1/edition/complete", method: "POST",
			body: Completion(date: date, budget: budget, markItemsRead: markItemsRead),
		)
	}

	func fetchWhatsNew(itemID: String) async throws -> WhatsNewResponse {
		try await editorialRead(Self.itemPath(prefix: "api/v1/items", id: itemID, suffix: "whats-new"))
	}

	func fetchWhatsNewBatch(itemIDs: [String]) async throws -> WhatsNewBatchResponse {
		try await sendEncodedJSON(path: "api/v1/whats-new/batch", method: "POST", body: ["itemIds": itemIDs])
	}

	func fetchBestLinks(days: Int = 14, limit: Int = 30, minSources: Int = 2) async throws -> BestLinksResponse {
		try await editorialRead("api/v1/best-links", query: [
			URLQueryItem(name: "days", value: String(days)),
			URLQueryItem(name: "limit", value: String(limit)),
			URLQueryItem(name: "minSources", value: String(minSources)),
		])
	}

	func fetchFollowedStories() async throws -> FollowedStoriesResponse {
		try await editorialRead("api/v1/stories")
	}

	func createFollowedStory(
		title: String? = nil, keywords: [String]? = nil, fromItemID: String? = nil, cadence: StoryCadence = .materialChanges,
	) async throws -> FollowedStory {
		struct Creation: Encodable {
			let title: String?
			let keywords: [String]?
			let fromItemId: String?
			let cadence: StoryCadence
		}
		return try await sendEncodedJSON(
			path: "api/v1/stories", method: "POST",
			body: Creation(title: title, keywords: keywords, fromItemId: fromItemID, cadence: cadence),
		)
	}

	func updateFollowedStory(
		id: String, title: String? = nil, keywords: [String]? = nil, cadence: StoryCadence? = nil,
		status: StoryStatus? = nil, markViewed: Bool? = nil,
	) async throws -> FollowedStory {
		struct Update: Encodable {
			let title: String?
			let keywords: [String]?
			let cadence: StoryCadence?
			let status: StoryStatus?
			let markViewed: Bool?
		}
		return try await sendEncodedJSON(
			path: Self.storyPath(id), method: "PATCH",
			body: Update(title: title, keywords: keywords, cadence: cadence, status: status, markViewed: markViewed),
		)
	}

	func deleteFollowedStory(id: String) async throws {
		var request = makeAuthorizedRequest(url: try encodedEndpointURL(path: Self.storyPath(id)))
		request.httpMethod = "DELETE"
		let (data, response) = try await httpClient.data(for: request)
		try Self.validate(response: response, data: data)
	}

	func fetchStoryTimeline(id: String) async throws -> StoryTimelineResponse {
		try await editorialRead(Self.storyPath(id) + "/timeline")
	}

	private static func storyPath(_ id: String) -> String {
		itemPath(prefix: "api/v1/stories", id: id, suffix: "")
	}

	private func editorialRead<Response: Decodable & Sendable>(
		_ path: String, query: [URLQueryItem] = [],
	) async throws -> Response {
		let url = try encodedEndpointURL(path: path)
		let request = makeAuthorizedRequest(url: query.isEmpty ? url : url.appending(queryItems: query))
		let (data, response) = try await httpClient.data(for: request)
		try Self.validate(response: response, data: data)
		return try await Self.decodeOffMain(Response.self, from: data)
	}
}
