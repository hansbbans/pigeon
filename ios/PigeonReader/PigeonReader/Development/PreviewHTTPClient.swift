#if DEBUG
import Foundation

private actor PreviewPersonalizationStore {
	private var monitoredTopics: [String] = []

	func snapshotData() -> Data {
		let snapshot = PersonalizationSnapshot(
			exportedAt: Date(timeIntervalSince1970: 1_786_272_000),
			policy: PersonalizationPolicy(
				plainLanguageSummary: "Pigeon learns from confirmed reading signals and the topics you choose to monitor.",
				confirmedSignals: [
					PersonalizationSignal(name: "Reading", effect: "Longer reading increases similar recommendations."),
					PersonalizationSignal(name: "Stars", effect: "Starred stories increase similar recommendations."),
				],
				confirmationRule: "Only confirmed interactions affect your recommendations.",
				retention: "Confirmed history is retained until you delete it or reset personalization.",
			),
			history: [],
			monitoredTopics: monitoredTopics,
		)
		let encoder = JSONEncoder()
		encoder.dateEncodingStrategy = .iso8601
		return (try? encoder.encode(snapshot)) ?? Data("{}".utf8)
	}

	func update(topics: [String]) throws -> Data {
		monitoredTopics = try PersonalizationTopicRules.validated(topics)
		return snapshotData()
	}

	func reset() -> Data {
		monitoredTopics = []
		return snapshotData()
	}
}

/// Transcripts the preview "server" holds, by item id: what the app uploaded.
private actor PreviewTranscriptStore {
	private var bodies: [String: Data] = [:]

	func body(for itemID: String) -> Data? { bodies[itemID] }

	func store(_ body: Data, for itemID: String) { bodies[itemID] = body }
}

private nonisolated struct PreviewPersonalizationTopicsUpdate: Decodable, Sendable {
	let monitoredTopics: [String]
}

private nonisolated struct PreviewRecommendationsResponse: Encodable, Sendable {
	let generatedAt: Date
	let view: String
	let items: [Recommendation]
}

struct PreviewHTTPClient: HTTPClient {
	actor MarkReadProgressGate {
		private var isReleased = true

		func hold() { isReleased = false }

		func wait() async throws {
			while isReleased == false {
				try await Task.sleep(for: .milliseconds(50))
			}
		}

		func release() { isReleased = true }
	}

	nonisolated static let markReadProgressGate = MarkReadProgressGate()

	/// A stable UUID per saved URL, like the Worker's.
	nonisolated static func savedItemID(for url: String) -> String {
		let hex = Array(url.sha256Hex)
		return [hex[0..<8], hex[8..<12], hex[12..<16], hex[16..<20], hex[20..<32]].map { String($0) }.joined(separator: "-")
	}
	private let recommendations: [Recommendation]
	private let personalizationStore: PreviewPersonalizationStore
	private let editorial = PreviewEditorialStore()
	private let transcriptStore = PreviewTranscriptStore()

	init(recommendations: [Recommendation] = []) {
		self.recommendations = recommendations
		self.personalizationStore = PreviewPersonalizationStore()
	}

	nonisolated func data(for request: URLRequest) async throws -> (Data, URLResponse) {
		guard let fallbackURL = URL(string: "https://pigeon.preview") else {
			throw PigeonError.invalidServerURL
		}
		let url = request.url ?? fallbackURL
		if let data = try await editorial.data(for: request, articles: recommendations),
			let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) {
			return (data, response)
		}
		if let fixture = try PreviewCardsFixture.data(for: request),
			let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) {
			return (fixture, response)
		}
		if ProcessInfo.processInfo.arguments.contains("-reader-motion-stress-fixture"),
			let fixture = try PreviewMotionStreamFixture.data(for: request),
			let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) {
			return (fixture, response)
		}
		if ProcessInfo.processInfo.arguments.contains("-reader-paging-fixture"),
			url.path == "/reader/api/0/stream/items/contents" {
			let form = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
			let ids = URLComponents(string: "https://pigeon.preview/?\(form)")?.queryItems?.filter { $0.name == "i" }.compactMap(\.value) ?? []
			let items: [[String: Any]] = ids.map { id in
				let number = Int(id.replacingOccurrences(of: "paging-", with: "")) ?? 0
				return ["id": id, "title": "Paging story \(number)", "published": 1_786_272_000 - number,
					"summary": ["content": "<p>Deterministic paging and return-position fixture \(number).</p>"],
					"origin": ["streamId": "feed/1", "title": "Dense Discovery"], "categories": []]
			}
			guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
				throw PigeonError.invalidResponse
			}
			return (try JSONSerialization.data(withJSONObject: ["id": "feed/1", "items": items]), response)
		}
		let data: Data
		var statusCode = 200
		switch url.path {
		case "/api/v1/saved":
			// Read It Later saves: a deterministic item per URL, pending until
			// the app uploads its extraction.
			let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any]
			let savedURL = body?["url"] as? String ?? ""
			data = try JSONSerialization.data(withJSONObject: [
				"id": Self.savedItemID(for: savedURL),
				"readerId": "tag:google.com,2005:reader/item/0000000000000a01",
				"url": savedURL,
				"state": YouTubeVideo(url: URL(string: savedURL)) == nil ? "pending" : "done",
				"created": true,
			])
			statusCode = 201
		case "/api/v1/recommendations":
			let response = PreviewRecommendationsResponse(
				generatedAt: Date(timeIntervalSince1970: 1_786_276_800),
				view: "preview",
				items: recommendations,
			)
			let encoder = JSONEncoder()
			encoder.dateEncodingStrategy = .iso8601
			data = try encoder.encode(response)
		case "/api/v1/personalization":
			switch request.httpMethod {
			case "PUT":
				do {
					let update = try JSONDecoder().decode(
						PreviewPersonalizationTopicsUpdate.self,
						from: request.httpBody ?? Data(),
					)
					data = try await personalizationStore.update(topics: update.monitoredTopics)
				} catch {
					data = Data(error.localizedDescription.utf8)
					statusCode = 400
				}
			case "DELETE":
				let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
				if queryItems.contains(where: { $0.name == "all" && $0.value == "1" }) {
					data = await personalizationStore.reset()
				} else {
					data = await personalizationStore.snapshotData()
				}
			default:
				data = await personalizationStore.snapshotData()
			}
		case "/app/status":
			data = Data(Self.syncHealthFixture.utf8)
		case "/app/status/retry":
			data = Data("{\"feed_key\":\"design-weekly\",\"queued_at\":\"2026-08-15T14:30:00.000Z\"}".utf8)
		case "/reader/api/0/subscription/list":
			if ProcessInfo.processInfo.arguments.contains("-reader-paging-fixture") {
				// Refreshing navigation must preserve the selected paging feed.
				data = try JSONSerialization.data(withJSONObject: ["subscriptions": [[
					"id": "feed/1", "title": "Dense Discovery",
					"categories": [["id": "user/-/label/Design", "label": "Design"]],
					"url": "https://pigeon.preview/feed/dense-discovery",
				]]])
			} else if ProcessInfo.processInfo.arguments.contains("-reader-navigation-fixture") {
				data = try JSONSerialization.data(withJSONObject: [
					"subscriptions": Self.navigationFixtureSubscriptions,
				])
			} else {
				data = Data("{\"subscriptions\":[]}".utf8)
			}
		case "/reader/api/0/unread-count":
			if ProcessInfo.processInfo.arguments.contains("-reader-navigation-fixture") {
				data = try JSONSerialization.data(withJSONObject: [
					"unreadcounts": Self.navigationFixtureUnreadCounts,
				])
			} else {
				data = Data("{\"unreadcounts\":[]}".utf8)
			}
		case "/reader/api/0/stream/items/ids":
			if ProcessInfo.processInfo.arguments.contains("-reader-mark-read-progress-fixture") {
				// Let the UI test observe pending feedback before completing lookup.
				try await Self.markReadProgressGate.wait()
			}
			if ProcessInfo.processInfo.arguments.contains("-reader-navigation-fixture") {
				let stream = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "s" }?.value
				if stream == "feed/navigation-1-2" {
					let navigationError = ProcessInfo.processInfo.arguments.contains("-reader-navigation-error")
					try await Task.sleep(for: .seconds(navigationError ? 2 : 5))
					if navigationError {
						statusCode = 503
					}
				}
				let refreshFixture = ProcessInfo.processInfo.arguments.contains("-reader-folder-refresh-fixture")
				let itemIDs: [String] = switch stream {
				case "user/-/label/Folder 01" where refreshFixture:
					[
						"tag:google.com,2005:reader/item/0000000000000001",
						"tag:google.com,2005:reader/item/0000000000000005",
					]
				case "feed/navigation-1-1":
					refreshFixture
						? [
							"tag:google.com,2005:reader/item/0000000000000001",
							"tag:google.com,2005:reader/item/0000000000000005",
						]
						: ["tag:google.com,2005:reader/item/0000000000000001"]
				case "feed/navigation-1-3": ["tag:google.com,2005:reader/item/0000000000000002"]
				case "user/-/state/com.google/starred": recommendations.filter(\.isStarred).map(\.readerId)
				case "user/-/state/com.google/reading-list": recommendations.filter { $0.isRead == false }.prefix(2).map(\.readerId)
				default: []
				}
				data = try JSONSerialization.data(withJSONObject: ["itemRefs": itemIDs.map { ["id": $0] }])
			} else if ProcessInfo.processInfo.arguments.contains("-reader-paging-fixture") {
				let next = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.name == "c" } == true
				let range = next ? 13...24 : 1...12
				var payload: [String: Any] = ["itemRefs": range.map { ["id": "paging-\($0)"] }]
				if next == false { payload["continuation"] = "second-page" }
				data = try JSONSerialization.data(withJSONObject: payload)
			} else if ProcessInfo.processInfo.arguments.contains("-reader-folder-read-data") {
				let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
				let stream = query.first { $0.name == "s" }?.value
				let isSecondPage = query.contains { $0.name == "c" }
				let isFeed = stream?.hasPrefix("feed/") == true
				let items = isFeed
					? recommendations.enumerated().filter { "feed/\($0.offset + 1)" == stream }.map(\.element)
					: (isSecondPage ? Array(recommendations.dropFirst().prefix(1)) : Array(recommendations.prefix(1)))
				var page: [String: Any] = ["itemRefs": items.map { ["id": $0.readerId] }]
				if isFeed == false, isSecondPage == false { page["continuation"] = "folder-mark-read-next" }
				data = try JSONSerialization.data(withJSONObject: page)
			} else if ProcessInfo.processInfo.arguments.contains("-reader-today-data") {
				data = try JSONSerialization.data(withJSONObject: [
					"itemRefs": recommendations.map { ["id": $0.readerId] },
				])
			} else if URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(where: {
				$0.name == "s" && $0.value == "user/-/state/com.google/reading-list"
			}) == true {
				let excludesRead = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains {
					$0.name == "xt" && $0.value == "user/-/state/com.google/read"
				} == true
				let itemRefs = recommendations.filter { excludesRead == false || $0.isRead == false }
					.map { ["id": $0.readerId] }
				data = try JSONSerialization.data(withJSONObject: ["itemRefs": itemRefs])
			} else {
				data = Data("{\"itemRefs\":[]}".utf8)
			}
		case "/reader/api/0/stream/items/contents":
			if ProcessInfo.processInfo.arguments.contains("-reader-navigation-fixture"),
				ProcessInfo.processInfo.arguments.contains("-reader-folder-refresh-fixture") {
				let form = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
				let ids = URLComponents(string: "https://pigeon.preview/?\(form)")?.queryItems?.filter { $0.name == "i" }.compactMap(\.value) ?? []
				let items: [[String: Any]] = ids.compactMap { id in
					switch id {
					case "tag:google.com,2005:reader/item/0000000000000001":
						return [
							"id": id,
							"title": "Designing calmer tools after refresh",
							"published": 1_786_272_200,
							"summary": ["content": "<p>The cached story now has its revised body.</p>"],
							"content": ["content": "<p>The cached story now has its revised body.</p>"],
							"origin": ["streamId": "user/-/label/Folder 01", "title": "Folder 01", "htmlUrl": "https://example.com"],
						]
					case "tag:google.com,2005:reader/item/0000000000000005":
						return [
							"id": id,
							"title": "A new story arrived while you were away",
							"published": 1_786_272_201,
							"summary": ["content": "<p>A new story appeared during the automatic refresh.</p>"],
							"content": ["content": "<p>A new story appeared during the automatic refresh.</p>"],
							"origin": ["streamId": "user/-/label/Folder 01", "title": "Folder 01", "htmlUrl": "https://example.com"],
						]
					default: return nil
					}
				}
				data = try JSONSerialization.data(withJSONObject: [
					"id": "user/-/label/Folder 01",
					"items": items,
				])
			} else {
				let showsFolderRead = ProcessInfo.processInfo.arguments.contains("-reader-folder-read-data")
				if showsFolderRead || ProcessInfo.processInfo.arguments.contains("-reader-today-data") {
					let form = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
					let requestedIDs = Set((URLComponents(string: "https://pigeon.preview/?\(form)")?.queryItems ?? [])
						.filter { $0.name == "i" }.compactMap(\.value))
					let items = showsFolderRead ? recommendations.filter { requestedIDs.contains($0.readerId) } : recommendations
					data = try JSONSerialization.data(withJSONObject: [
						"id": "user/-/state/com.google/reading-list",
						"items": items.map { article -> [String: Any] in
							let streamID = showsFolderRead
								? "feed/\((recommendations.firstIndex(where: { $0.id == article.id }) ?? 0) + 1)"
								: "feed/\(article.feedKey)"
							return [
								"id": article.readerId,
								"categories": article.isRead ? ["user/-/state/com.google/read"] : [],
								"title": article.title,
								"published": Int(article.receivedAt.timeIntervalSince1970),
								"summary": ["content": article.html],
								"alternate": [["href": article.originalURL?.absoluteString ?? ""]],
								"origin": ["streamId": streamID, "title": article.source],
							]
						},
					])
				} else {
					data = Data("{\"items\":[]}".utf8)
				}
			}
		case "/feeds/youtube/search":
			let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?
				.queryItems?
				.first(where: { $0.name == "q" })?.value?.lowercased()
			data = Data((query == "mkbhd" || query == "@mkbhd"
				? Self.youtubeSearchFixture
				: Self.youtubeEmptySearchFixture).utf8)
		case "/reader/api/0/subscription/quickadd":
			let requestedURL = URLComponents(url: url, resolvingAgainstBaseURL: false)?
				.queryItems?
				.first(where: { $0.name == "quickadd" })?.value
			if requestedURL == Self.youtubeQuickAddURL {
				data = Data(Self.youtubeQuickAddFixture.utf8)
			} else {
				data = Data("Unexpected preview subscription URL".utf8)
				statusCode = 400
			}
		case "/reader/api/0/subscription/edit":
			if ProcessInfo.processInfo.arguments.contains("-reader-show-add-feed") {
				let rawBody = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
				let form = URLComponents(string: "https://pigeon.preview/?\(rawBody)")?.queryItems ?? []
				let hasExpectedFeed = form.contains {
					$0.name == "s" && $0.value == "feed/youtube/UCBJycsmduvYEL83R_U4JriQ"
				}
				let hasExpectedFolder = form.contains {
					$0.name == "a" && $0.value == "user/-/label/Creators"
				}
				if hasExpectedFeed && hasExpectedFolder {
					data = Data()
				} else {
					data = Data("Unexpected preview folder assignment".utf8)
					statusCode = 400
				}
			} else {
				data = Data()
			}
		case let path where path.hasPrefix("/api/v1/items/") && path.hasSuffix("/transcript"):
			// YouTube transcripts: stores what the app uploads and serves it back.
			let encodedID = String(path.dropFirst("/api/v1/items/".count).dropLast("/transcript".count))
			let itemID = encodedID.removingPercentEncoding ?? encodedID
			if request.httpMethod == "PUT", let body = request.httpBody,
				let transcript = try? JSONDecoder().decode(YouTubeTranscript.self, from: body) {
				await transcriptStore.store(body, for: itemID)
				data = try JSONSerialization.data(withJSONObject: [
					"itemId": itemID, "updated": true, "language": transcript.language ?? "",
					"segmentCount": transcript.segments.count, "chapterCount": transcript.chapters?.count ?? 0, "bytes": body.count,
				])
			} else if let body = await transcriptStore.body(for: itemID) {
				data = Data(#"{"itemId":"\#(itemID)","updatedAt":"2026-11-01T11:00:00.000Z","transcript":"#.utf8) + body + Data("}".utf8)
			} else {
				data = Data(#"{"error":"No transcript is stored for this item","code":"transcript_not_found"}"#.utf8)
				statusCode = 404
			}
		case let path where path.hasPrefix("/api/v1/saved/") && path.hasSuffix("/content"):
			let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any]
			let itemID = String(path.dropFirst("/api/v1/saved/".count).dropLast("/content".count))
			data = try JSONSerialization.data(withJSONObject: [
				"id": itemID,
				"readerId": "tag:google.com,2005:reader/item/0000000000000a01",
				"url": "https://pigeon.preview/saved",
				"state": body?["failed"] as? Bool == true ? "failed" : "done",
				"updated": true,
			])
		case let path where path.hasPrefix("/saved/"):
			// A page the Read It Later fixture extracts in the background.
			data = Data("""
			<!doctype html><html><head><title>The quiet craft of editing</title></head>
			<body><article><h1>The quiet craft of editing</h1>
			<p>Editing is the art of leaving out. Every sentence that survives has to earn its place on the page.</p>
			<p>Good editors read slowly, cut patiently, and give the writer's voice more room rather than less.</p>
			</article></body></html>
			""".utf8)
		default:
			if ProcessInfo.processInfo.arguments.contains("-reader-reader-success"), url.path == "/design" {
				data = Data("""
				<!doctype html><html><head><title>Reader View proof</title></head>
				<body><nav>Preview navigation</nav><article>
				<h1>Reader View proof</h1><p>This is a deterministic Reader View success fixture.</p>
				<p><a href="/reader-related">A relative Reader View link</a> remains interactive.</p>
				</article></body></html>
				""".utf8)
			} else {
				data = Data("<html><head></head><body></body></html>".utf8)
			}
		}
		guard let response = HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil, headerFields: nil) else {
			throw PigeonError.invalidResponse
		}
		return (data, response)
	}

	nonisolated private static var navigationFixtureSubscriptions: [[String: Any]] {
		let stress = ProcessInfo.processInfo.arguments.contains("-reader-motion-stress-fixture")
		let folderCount = stress ? 100 : 6
		let feedCount = stress ? 30 : 6
		return (1...folderCount).flatMap { folderNumber in
			let folderTitle = String(format: "Folder %02d", folderNumber)
			return (1...feedCount).map { feedNumber in
				let feedID = "feed/navigation-\(folderNumber)-\(feedNumber)"
				return [
					"id": feedID,
					"title": String(format: "Feed %02d.%02d", folderNumber, feedNumber),
					"categories": [["id": "navigation-folder-\(folderNumber)", "label": folderTitle]],
					"url": "https://pigeon.preview/\(feedID)",
				]
			}
		}
	}

	nonisolated private static var navigationFixtureUnreadCounts: [[String: Any]] {
		let stress = ProcessInfo.processInfo.arguments.contains("-reader-motion-stress-fixture")
		let folderCount = stress ? 100 : 6
		let feedCount = stress ? 30 : 6
		var counts: [[String: Any]] = [
			["id": "user/-/state/com.google/reading-list", "count": 2],
			["id": "user/-/state/com.google/starred", "count": 1],
		]
		for folderNumber in 1...folderCount {
			counts.append(["id": "navigation-folder-\(folderNumber)", "count": 6])
			for feedNumber in 1...feedCount {
				counts.append(["id": "feed/navigation-\(folderNumber)-\(feedNumber)", "count": 1])
			}
		}
		return counts
	}

	nonisolated private static let syncHealthFixture = """
	{
	  "syncHealth": {
	    "generatedAt": "2026-08-15T14:30:00.000Z",
	    "dueCount": 1,
	    "backedOffCount": 0,
	    "leasedCount": 0,
	    "healthyCount": 2,
	    "feeds": [{
	      "feedKey": "design-weekly",
	      "title": "Design Weekly",
	      "host": "design.example.com",
	      "state": "failing",
	      "lastAttemptAt": "2026-08-15T14:20:00.000Z",
	      "lastSuccessAt": "2026-08-14T14:20:00.000Z",
	      "nextFetchAt": "2026-08-15T14:30:00.000Z",
	      "retryAt": null,
	      "consecutiveFailures": 1,
	      "httpStatus": 503,
	      "outcome": "http_error",
	      "durationMs": 520,
	      "error": "HTTP 503",
	      "canRetry": true
	    }],
	    "recentActivity": [{
	      "feedKey": "design-weekly",
	      "title": "Design Weekly",
	      "attemptedAt": "2026-08-15T14:20:00.000Z",
	      "outcome": "http_error",
	      "httpStatus": 503,
	      "durationMs": 520,
	      "itemsProcessed": 0,
	      "errorCode": "http_503",
	      "error": "HTTP 503",
	      "retryAt": null
	    }]
	  }
	}
	"""

	nonisolated private static let youtubeSearchFixture = """
	{
	  "channels": [{
	    "id": "UCBJycsmduvYEL83R_U4JriQ",
	    "title": "Marques Brownlee",
	    "description": "",
	    "channelUrl": "https://www.youtube.com/@mkbhd",
	    "feedUrl": "https://www.youtube.com/feeds/videos.xml?channel_id=UCBJycsmduvYEL83R_U4JriQ",
	    "thumbnailUrl": null
	  }],
	  "mode": "handle",
	  "message": null
	}
	"""

	nonisolated private static let youtubeEmptySearchFixture = """
	{
	  "channels": [],
	  "mode": "search",
	  "message": null
	}
	"""

	nonisolated private static let youtubeQuickAddURL = "https://www.youtube.com/feeds/videos.xml?channel_id=UCBJycsmduvYEL83R_U4JriQ"

	nonisolated private static let youtubeQuickAddFixture = """
	{
	  "query": "https://www.youtube.com/feeds/videos.xml?channel_id=UCBJycsmduvYEL83R_U4JriQ",
	  "numResults": 1,
	  "streamId": "feed/youtube/UCBJycsmduvYEL83R_U4JriQ",
	  "streamName": "Marques Brownlee",
	  "isNew": true
	}
	"""
}

/// A DEBUG-only HTTP fixture for proving launch ordering with the real reader
/// model. It returns bounded Reader API pages immediately while deliberately
/// holding the unrelated incremental sync request open.
nonisolated struct LaunchFixtureHTTPClient: HTTPClient {
	private static let syncHoldNanoseconds: UInt64 = 30_000_000_000

	let scenario: PreviewData.LaunchFixtureScenario
	let articles: [Recommendation]

	init(scenario: PreviewData.LaunchFixtureScenario, articles: [Recommendation]) {
		self.scenario = scenario
		self.articles = articles
	}

	nonisolated func data(for request: URLRequest) async throws -> (Data, URLResponse) {
		guard let fallbackURL = URL(string: "https://pigeon.launch-fixture") else {
			throw PigeonError.invalidServerURL
		}
		let url = request.url ?? fallbackURL
		print("[LaunchFixture] \(scenario.rawValue) request \(url.path)")

		if url.path == "/api/v1/sync" {
			switch scenario {
			case .emptyColdToday, .cachedSelectedList:
				// This is the unrelated full/incremental sync. Keep it pending long
				// enough for a screenshot or UI assertion to prove the visible page
				// arrived first.
				try await Task.sleep(nanoseconds: Self.syncHoldNanoseconds)
			case .replayFailure:
				break
			}
			return try Self.response(data: Self.completeSyncPageData, url: url)
		}

		if url.path == "/api/v1/mutations", scenario == .replayFailure {
			throw PigeonError.server(
				statusCode: 503,
				message: "{\"error\":\"Launch fixture replay failed\"}",
			)
		}

		let data: Data
		switch url.path {
		case "/api/v1/recommendations":
			let payload = PreviewRecommendationsResponse(
				generatedAt: Date(timeIntervalSince1970: 1_788_000_000),
				view: "launch-fixture",
				items: articles,
			)
			let encoder = JSONEncoder()
			encoder.dateEncodingStrategy = .iso8601
			data = try encoder.encode(payload)
		case "/reader/api/0/subscription/list":
			data = Data(Self.subscriptionListData.utf8)
		case "/reader/api/0/unread-count":
			data = try JSONSerialization.data(withJSONObject: [
				"unreadcounts": [
					["id": "feed/launch-fixture", "count": articles.count],
					["id": "user/-/state/com.google/reading-list", "count": articles.count],
				],
			])
		case "/reader/api/0/stream/items/ids":
			data = try JSONSerialization.data(withJSONObject: [
				"itemRefs": articles.map { ["id": $0.readerId] },
				"continuation": NSNull(),
			])
		case "/reader/api/0/stream/items/contents":
			data = try Self.streamContentsData(for: articles)
		default:
			data = Data("{}".utf8)
		}
		return try Self.response(data: data, url: url)
	}

	private static let completeSyncPageData = Data(
		"{\"cursor\":\"launch-fixture-cursor\",\"hasMore\":false,\"changes\":[]}".utf8,
	)

	private static let subscriptionListData = """
	{"subscriptions":[{"id":"feed/launch-fixture","title":"Launch Fixture Reads","categories":[],"url":"https://pigeon.launch-fixture/feed/launch-fixture","sourceUrl":"https://example.invalid/launch-fixture","htmlUrl":"https://example.invalid/launch-fixture","iconUrl":null}]}
	"""

	private static func streamContentsData(for articles: [Recommendation]) throws -> Data {
		let items: [[String: Any]] = articles.map { article in
			var item: [String: Any] = [
				"id": article.readerId,
				"categories": [
					article.isRead ? "user/-/state/com.google/read" : "",
					article.isStarred ? "user/-/state/com.google/starred" : "",
				].filter { $0.isEmpty == false },
				"title": article.title,
				"published": Int(article.receivedAt.timeIntervalSince1970),
				"summary": ["content": article.html],
				"alternate": [["href": article.originalURL?.absoluteString ?? "https://example.invalid/launch-fixture"]],
				"origin": [
					"streamId": "feed/\(article.feedKey)",
					"title": article.source,
					"htmlUrl": "https://example.invalid/launch-fixture",
				],
			]
			if let author = article.author {
				item["author"] = author
			}
			return item
		}
		return try JSONSerialization.data(withJSONObject: [
			"id": "user/-/state/com.google/reading-list",
			"items": items,
		])
	}

	private static func response(data: Data, url: URL) throws -> (Data, URLResponse) {
		guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
			throw PigeonError.invalidResponse
		}
		return (data, response)
	}
}
#endif
