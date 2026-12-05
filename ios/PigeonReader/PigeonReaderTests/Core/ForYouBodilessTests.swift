import Foundation
import Testing
@testable import PigeonReader

/// For You asks for its ranked pool without bodies (`content=none`) and fetches
/// only bodies the app does not already hold at the server's version.
struct ForYouBodilessTests {
	private static let baseURL = URL(string: "https://pigeon.test")!

	@Test func fetchesOnlyBodiesThatAreMissingOrAtAnOlderVersion() async throws {
		let mock = BodilessForYouHTTPClient(
			metadata: [
				.init(index: 1, version: "2"),
				.init(index: 2, version: "6"),
				.init(index: 3, version: "0"),
				.init(index: 4, version: "1"),
			],
			bodyVersions: ["2": "6", "4": "1"],
		)
		let client = PigeonAPIClient(session: PigeonSession(baseURL: Self.baseURL, token: "token"), httpClient: mock)
		let cached = [
			// Current: reused.
			Self.cached(id: "story-1", readerID: Self.readerID(1), html: "<p>Cached one</p>", version: "2"),
			// Older version: fetched again.
			Self.cached(id: "story-2", readerID: Self.readerID(2), html: "<p>Stale two</p>", version: "5"),
			// Held by another list under its reader id only: reused through the alias.
			Self.cached(id: Self.readerID(3), readerID: Self.readerID(3), html: "<p>Cached three</p>", version: "0"),
			// A copy without a version can't be trusted.
			Self.cached(id: "story-4", readerID: Self.readerID(4), html: "<p>Unversioned four</p>", version: nil),
		]

		let items = try await client.recommendations(for: .forYou, cachedRecommendations: cached)

		#expect(items.map(\.id) == ["story-1", "story-2", "story-3", "story-4"])
		#expect(items.map(\.html) == ["<p>Cached one</p>", "<p>Fetched 2</p>", "<p>Cached three</p>", "<p>Fetched 4</p>"])
		#expect(items.map(\.contentVersion) == ["2", "6", "0", "1"])
		#expect(items.map(\.score) == [91, 92, 93, 94], "ranking fields come from the metadata, not the cached copy")
		#expect(items.map(\.title) == ["Ranked 1", "Ranked 2", "Ranked 3", "Ranked 4"])
		#expect(items.allSatisfy { $0.feedKey == "daily" && $0.readerId.hasPrefix("tag:google.com,2005:reader/item/") })

		let requests = await mock.requests()
		let recommendationRequests = requests.filter { $0.url.path == "/api/v1/recommendations" }
		#expect(recommendationRequests.count == 1)
		let query = URLComponents(url: try #require(recommendationRequests.first).url, resolvingAgainstBaseURL: false)?.queryItems ?? []
		#expect(query.first(where: { $0.name == "content" })?.value == "none")
		#expect(query.first(where: { $0.name == "view" })?.value == "for-you")
		let contentRequests = requests.filter { $0.url.path == "/reader/api/0/stream/items/contents" }
		#expect(contentRequests.count == 1)
		#expect(contentRequests.first.map { Self.formValues(from: $0.body, named: "i") } == [Self.readerID(2), Self.readerID(4)])
	}

	@Test func aFullyCachedPoolNeedsOneRequest() async throws {
		let metadata = (1...30).map { BodilessForYouHTTPClient.Item(index: $0, version: "3") }
		let mock = BodilessForYouHTTPClient(metadata: metadata, bodyVersions: [:])
		let client = PigeonAPIClient(session: PigeonSession(baseURL: Self.baseURL, token: "token"), httpClient: mock)
		let cached = (1...30).map { Self.cached(id: "story-\($0)", readerID: Self.readerID($0), html: "<p>Cached</p>", version: "3") }

		let items = try await client.recommendations(for: .forYou, cachedRecommendations: cached)

		#expect(items.count == 30)
		#expect(await mock.requests().count == 1)
	}

	@Test func anEmptyPoolNeedsNoBodyRequest() async throws {
		let mock = BodilessForYouHTTPClient(metadata: [], bodyVersions: [:])
		let client = PigeonAPIClient(session: PigeonSession(baseURL: Self.baseURL, token: "token"), httpClient: mock)
		#expect(try await client.recommendations(for: .forYou).isEmpty)
		#expect(await mock.requests().count == 1)
	}

	@Test func aServerWithoutTheModeStillPagesThroughBodies() async throws {
		// An older server ignores content=none and sends the first page of bodies.
		let mock = BodilessForYouHTTPClient(metadata: [], bodyVersions: [:], legacyPages: [
			try Self.legacyPage(ids: [1, 2], continuation: "page-two"),
			try Self.legacyPage(ids: [3], continuation: nil),
		])
		let client = PigeonAPIClient(session: PigeonSession(baseURL: Self.baseURL, token: "token"), httpClient: mock)

		let items = try await client.recommendations(for: .forYou)

		#expect(items.map(\.id) == ["legacy-1", "legacy-2", "legacy-3"])
		#expect(items.allSatisfy { $0.html == "<p>Legacy body</p>" })
		let queries = await mock.requests().map { URLComponents(url: $0.url, resolvingAgainstBaseURL: false)?.queryItems ?? [] }
		#expect(queries.count == 2)
		#expect(queries[0].first(where: { $0.name == "content" })?.value == "none")
		#expect(queries[1].contains(where: { $0.name == "content" }) == false, "continuations stay on the paged protocol")
		#expect(queries[1].first(where: { $0.name == "continuation" })?.value == "page-two")
	}

	@Test func aMissingBodyFailsTheLoadSoTheModelKeepsItsCache() async throws {
		let mock = BodilessForYouHTTPClient(metadata: [.init(index: 1, version: "1")], bodyVersions: [:], omittedBodyIDs: [Self.readerID(1)])
		let client = PigeonAPIClient(session: PigeonSession(baseURL: Self.baseURL, token: "token"), httpClient: mock)
		await #expect(throws: PigeonError.self) { try await client.recommendations(for: .forYou) }
	}

	// MARK: - Helpers

	nonisolated static func readerID(_ index: Int) -> String {
		let hex = String(index, radix: 16)
		return "tag:google.com,2005:reader/item/" + String(repeating: "0", count: 16 - hex.count) + hex
	}

	private static func cached(id: String, readerID: String, html: String, version: String?) -> Recommendation {
		Recommendation(
			id: id, readerId: readerID, feedKey: "daily", source: "Daily", title: "Old title",
			html: html, text: nil, originalURL: nil, receivedAt: Date(timeIntervalSince1970: 1_786_000_000),
			isRead: true, isStarred: false, score: 1, confidence: 0, sampleCount: 0, explanation: "", learningState: "",
			contentVersion: version,
		)
	}

	private static func legacyPage(ids: [Int], continuation: String?) throws -> Data {
		let items = ids.map { index in
			Recommendation(
				id: "legacy-\(index)", readerId: readerID(index), feedKey: "daily", source: "Daily", title: "Legacy \(index)",
				html: "<p>Legacy body</p>", text: nil, originalURL: nil, receivedAt: Date(timeIntervalSince1970: 1_786_000_000),
				isRead: false, isStarred: false, score: 70, confidence: 0, sampleCount: 0, explanation: "", learningState: "",
			)
		}
		let encoder = JSONEncoder()
		encoder.dateEncodingStrategy = .iso8601
		return try encoder.encode(RecommendationsResponse(generatedAt: Date(), view: "for-you", items: items, continuation: continuation))
	}

	nonisolated static func formValues(from body: Data?, named name: String) -> [String] {
		let rawBody = String(decoding: body ?? Data(), as: UTF8.self)
		let queryItems = URLComponents(string: "https://pigeon.test/?\(rawBody)")?.queryItems ?? []
		return queryItems.filter { $0.name == name }.compactMap(\.value)
	}
}

/// Serves `recommendations?content=none` and `stream/items/contents`, or legacy
/// For You pages when `legacyPages` is set (a server without the mode).
private actor BodilessForYouHTTPClient: HTTPClient {
	struct Item: Sendable {
		let index: Int
		let version: String
	}

	struct Request: Sendable {
		let url: URL
		let body: Data?
	}

	private let metadata: [Item]
	private let bodyVersions: [String: String]
	private var legacyPages: [Data]
	private let omittedBodyIDs: Set<String>
	private var captured: [Request] = []

	init(metadata: [Item], bodyVersions: [String: String], legacyPages: [Data] = [], omittedBodyIDs: Set<String> = []) {
		self.metadata = metadata
		self.bodyVersions = bodyVersions
		self.legacyPages = legacyPages
		self.omittedBodyIDs = omittedBodyIDs
	}

	func data(for request: URLRequest) async throws -> (Data, URLResponse) {
		guard let url = request.url,
			let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil),
			let notFound = HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil) else {
			throw PigeonError.invalidResponse
		}
		captured.append(Request(url: url, body: request.httpBody))
		switch url.path {
		case "/api/v1/recommendations":
			if legacyPages.isEmpty == false { return (legacyPages.removeFirst(), response) }
			let items = metadata.map { item in
				"""
				{"id":"story-\(item.index)","readerId":"\(ForYouBodilessTests.readerID(item.index))","feedKey":"daily","source":"Daily",\
				"title":"Ranked \(item.index)","originalURL":"https://example.com/\(item.index)","receivedAt":"2026-08-09T11:00:00.000Z",\
				"isRead":false,"isStarred":false,"wordCount":1200,"matchedTopics":[],"topicStrength":0,"score":\(90 + item.index),\
				"confidence":0.5,"sampleCount":3,"explanation":"Because","learningState":"Learning","contentVersion":"\(item.version)"}
				"""
			}.joined(separator: ",")
			let body = #"{"generatedAt":"2026-08-09T12:00:00.000Z","view":"for-you","content":"none","continuation":null,"totalCount":\#(metadata.count),"items":[\#(items)]}"#
			return (Data(body.utf8), response)
		case "/reader/api/0/stream/items/contents":
			let ids = ForYouBodilessTests.formValues(from: request.httpBody, named: "i").filter { omittedBodyIDs.contains($0) == false }
			let items = ids.map { id in
				let index = Int(id.split(separator: "/").last.map(String.init) ?? "", radix: 16) ?? 0
				let version = bodyVersions[String(index)] ?? "0"
				return #"{"id":"\#(id)","categories":[],"title":"Stream \#(index)","published":1786272000,"content":{"content":"<p>Fetched \#(index)</p>"},"alternate":[],"origin":{"streamId":"feed/7","title":"Daily","htmlUrl":"https://example.com"},"contentVersion":"\#(version)"}"#
			}.joined(separator: ",")
			return (Data(#"{"id":"items","updated":0,"items":[\#(items)]}"#.utf8), response)
		default:
			return (Data("not found".utf8), notFound)
		}
	}

	func requests() -> [Request] { captured }
}
