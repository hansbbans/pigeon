import Foundation
import Testing
import WebKit
@testable import PigeonReader

@MainActor
struct ReaderViewExtractorTests {
	@Test
	func readabilityExtractsArticleAndStripsActiveContent() async throws {
		let html = """
		<!doctype html>
		<html onload="window.__pigeonRootHandler = true" style="color:red"><head><title>Readable title</title><meta property="og:image" content="/images/lead.jpg"></head>
		<body>
			<nav>Site navigation that should not be part of the story.</nav>
			<article>
				<h1>Readable title</h1>
				<p onclick="alert('bad')">The first paragraph has <strong>useful structure</strong>.</p>
				<p><a href="/related">A relative link</a></p>
				<img src="/images/inline.jpg" alt="Inline image">
				<script>window.__pigeonTestScript = true</script>
				<iframe src="https://evil.example/embed"></iframe>
				<form action="https://evil.example"><input value="secret"></form>
			</article>
		</body></html>
		"""
		let extractor = ReaderViewExtractor(
			httpClient: MockHTTPClient(responseData: Data(html.utf8)),
		)
		let document = try await extractor.extract(from: try #require(URL(string: "https://example.com/articles/story")))

		#expect(document.title == "Readable title")
		#expect(document.contentHTML.contains("<strong>useful structure</strong>"))
		#expect(document.contentHTML.contains("https://example.com/related"))
		#expect(document.contentHTML.contains("https://example.com/images/inline.jpg"))
		#expect(document.contentHTML.contains("script") == false)
		#expect(document.contentHTML.contains("iframe") == false)
		#expect(document.contentHTML.contains("form") == false)
		#expect(document.contentHTML.contains("onclick") == false)
		#expect(document.leadImageURL == URL(string: "https://example.com/images/lead.jpg"))
	}

	@Test
	func hostileSourceCannotExecuteHandlersOrRequestSubresourcesBeforeSanitization() async throws {
		let handler = RecordingURLSchemeHandler()
		let extractor = ReaderViewExtractor(
			httpClient: MockHTTPClient(),
			sessionFactory: {
				ReaderViewExtractionSession(urlSchemeHandlers: ["pigeon-test": handler])
			},
		)
		let html = """
		<!doctype html>
		<html onload="document.title='html-handler-ran'"><head><title>Safe title</title>
		<style>@import url('pigeon-test://tracker/style.css');</style></head>
		<body>
			<div style="display:none">Unsubscribe and account navigation</div>
			<article>
				<script>document.title = 'script-ran'</script>
				<svg onload="document.title='svg-handler-ran'"><image href="pigeon-test://tracker/svg"></image></svg>
				<img src="pigeon-test://tracker/pixel" onload="document.title='image-handler-ran'" onerror="document.title='image-error-ran'">
				<p>The story body remains readable while hostile handlers and resource requests are removed before extraction.</p>
			</article>
		</body></html>
		"""

		let document = try await extractor.extract(
			html: html,
			title: nil,
			baseURL: URL(string: "pigeon-test://reader/story")!,
		)

		#expect(document.title == "Safe title")
		#expect(document.contentHTML.contains("story body remains readable"))
		#expect(handler.requestedURLs().isEmpty)
	}

	@Test
	func extractsReadableArticleFromFeedHTMLWhenTheOriginalPageIsMissing() async throws {
		let extractor = ReaderViewExtractor(
			httpClient: MockHTTPClient(responseData: Data(), statusCode: 404),
		)
		let document = try await extractor.extract(
			html: "<p>The cheapest fat loss tool most people sleep on is a walk after meals.</p><p>Consistency matters more than intensity for this habit.</p>",
			title: "4 Minute Fridays",
			baseURL: URL(string: "https://example.com/newsletter"),
		)

		#expect(document.contentHTML.contains("cheapest fat loss tool"))
		#expect(document.title == "4 Minute Fridays" || document.contentHTML.contains("4 Minute Fridays"))
	}

	@Test
	func keepsHiddenChromeHiddenSoNewsletterPagesStillExtract() async throws {
		let hiddenChrome = String(repeating: "Unsubscribe manage account privacy terms login share comment follow us. ", count: 20)
		let html = """
		<!doctype html>
		<html><head><title>4 Minute Fridays</title></head>
		<body>
			<div style="display:none">\(hiddenChrome)</div>
			<article>
				<h1>4 Minute Fridays</h1>
				<p>The cheapest fat loss tool most people sleep on is a walk after meals.</p>
				<p>What your poop says about your health is mostly about consistency and color.</p>
				<p>The toothpaste I use every day is just a fluoride paste without extra claims.</p>
			</article>
		</body></html>
		"""
		let extractor = ReaderViewExtractor(
			httpClient: MockHTTPClient(responseData: Data(html.utf8)),
		)
		let document = try await extractor.extract(from: try #require(URL(string: "https://example.com/p/4-minute-fridays")))

		#expect(document.contentHTML.contains("cheapest fat loss tool"))
		#expect(document.contentHTML.contains("Unsubscribe manage account") == false)
	}

	@Test
	func readabilityFailureIsDeterministicWhenThePageHasNoUsableArticle() async throws {
		let extractor = ReaderViewExtractor(
			httpClient: MockHTTPClient(responseData: Data("<html><head></head><body></body></html>".utf8)),
		)
		let url = try #require(URL(string: "https://example.com/empty"))

		await #expect(throws: ReaderViewError.extractionFailed) {
			try await extractor.extract(from: url)
		}
	}

	@Test
	func resolvesRelativeReaderViewContentAgainstTheFinalRedirectURL() async throws {
		let html = """
		<html><head><title>Redirected story</title></head><body>
		<article>
			<h1>Redirected story</h1>
			<p>A <a href="related">relative link</a> stays attached to the final page.</p>
			<img src="images/inline.jpg" alt="Inline image">
		</article>
		</body></html>
		"""
		let finalURL = try #require(URL(string: "https://news.example/archives/2026/story"))
		let extractor = ReaderViewExtractor(
			httpClient: MockHTTPClient(responseData: Data(html.utf8), responseURL: finalURL),
		)

		let document = try await extractor.extract(from: try #require(URL(string: "https://news.example/short-link")))

		#expect(document.contentHTML.contains("https://news.example/archives/2026/related"))
		#expect(document.contentHTML.contains("https://news.example/archives/2026/images/inline.jpg"))
	}

	@Test
	func concurrentExtractionsUseIndependentNavigationSessions() async throws {
		let firstURL = try #require(URL(string: "https://example.com/first"))
		let secondURL = try #require(URL(string: "https://example.com/second"))
		let client = RoutingHTTPClient(responses: [
			firstURL: Data("<html><head><title>First story</title></head><body><article><h1>First story</h1><p>First body.</p></article></body></html>".utf8),
			secondURL: Data("<html><head><title>Second story</title></head><body><article><h1>Second story</h1><p>Second body.</p></article></body></html>".utf8),
		])
		let extractor = ReaderViewExtractor(httpClient: client)

		async let first = extractor.extract(from: firstURL)
		async let second = extractor.extract(from: secondURL)
		let (firstDocument, secondDocument) = try await (first, second)

		#expect(firstDocument.title == "First story")
		#expect(firstDocument.contentHTML.contains("First body."))
		#expect(secondDocument.title == "Second story")
		#expect(secondDocument.contentHTML.contains("Second body."))
	}
}

/// X serves a JavaScript-only page to anything but a browser, so a post is
/// read through FxTwitter's JSON API and rendered by Defuddle, which turns an
/// X Article into the full article rather than the post that links it.
@MainActor
struct ReaderViewXPostTests {
	private static let postURL = URL(string: "https://x.com/loftnotes/status/2100000000000000001?a=Zi1c-H-cGlF8ruO2IEc&s=12")!
	private static let apiURL = URL(string: "https://api.fxtwitter.com/loftnotes/status/2100000000000000001")!

	/// FxTwitter's answer for a post that is an X Article, cut down to the
	/// fields Defuddle reads. The body is Draft.js blocks plus an entity map.
	private static func articlePayload() throws -> Data {
		let opening = "Homing pigeons find their way back over hundreds of miles, and a new field study explains how they keep their bearings in fog."
		let linkText = "a new field study"
		let linkOffset = try opening.distance(from: opening.startIndex, to: #require(opening.range(of: linkText)).lowerBound)
		func block(_ key: String, _ type: String, _ text: String, styles: [[String: Any]] = [], entities: [[String: Any]] = []) -> [String: Any] {
			["key": key, "type": type, "text": text, "data": [String: Any](), "inlineStyleRanges": styles, "entityRanges": entities]
		}
		func image(_ id: String, _ url: String) -> [String: Any] {
			["media_id": id, "media_info": ["__typename": "ApiImage", "original_img_url": url]]
		}
		let blocks: [[String: Any]] = [
			block("a1", "unstyled", opening,
				styles: [["style": "Bold", "offset": 0, "length": 13]],
				entities: [["key": 0, "offset": linkOffset, "length": linkText.count]]),
			block("a2", "header-two", "How they navigate"),
			block("a3", "atomic", " ", entities: [["key": 1, "offset": 0, "length": 1]]),
			block("a4", "unordered-list-item", "The earth's magnetic field"),
			block("a5", "unordered-list-item", "The position of the sun"),
			block("a6", "unstyled", "Young birds learn the route on short training flights before they are trusted with a long race across open country."),
			block("a7", "header-two", "What fanciers say"),
			block("a8", "unstyled", "Fanciers still argue about which cue matters most, but every loft agrees that a well rested bird flies home faster."),
		]
		let entityMap: [[String: Any]] = [
			["key": "0", "value": ["type": "LINK", "data": ["url": "https://research.example/pigeon-fog-study"]]],
			["key": "1", "value": ["type": "MEDIA", "data": ["mediaItems": [["mediaId": "202"]]]]],
		]
		let article: [String: Any] = [
			"id": "2100000000000000100",
			// X keeps the trailing space authors leave in titles.
			"title": "How homing pigeons find their way ",
			"preview_text": "Homing pigeons find their way back over hundreds of miles",
			"created_at": "2026-12-17T20:46:29.000Z",
			"cover_media": image("201", "https://pbs.twimg.com/media/loft-cover.jpg"),
			"media_entities": [image("202", "https://pbs.twimg.com/media/loft-map.jpg")],
			"content": ["blocks": blocks, "entityMap": entityMap],
		]
		let payload: [String: Any] = [
			"code": 200,
			"message": "OK",
			"tweet": [
				"id": "2100000000000000001",
				"url": "https://x.com/loftnotes/status/2100000000000000001",
				"text": "Field notes on how homing pigeons get home https://x.com/i/article/2100000000000000100",
				"author": ["name": "Loft Notes", "screen_name": "loftnotes"],
				"created_at": "Wed Dec 17 20:48:00 +0000 2026",
				"article": article,
			],
		]
		return try JSONSerialization.data(withJSONObject: payload)
	}

	@Test
	func postWithAnXArticleSavesTheWholeArticle() async throws {
		let client = XPostHTTPClient(responses: [Self.apiURL: .json(try Self.articlePayload())])
		let document = try await ReaderViewExtractor(httpClient: client).extract(from: Self.postURL)

		#expect(document.title == "How homing pigeons find their way")
		#expect(document.byline == "@loftnotes")
		#expect(document.siteName == "X (Twitter)")
		#expect(document.extractor == .defuddle)
		#expect(document.publishedAt == ISO8601DateFormatter().date(from: "2026-12-17T00:00:00Z"))
		#expect(document.contentHTML.contains("<h2>How they navigate</h2>"))
		#expect(document.contentHTML.contains("well rested bird flies home faster"))
		#expect(document.contentHTML.contains("<li>The position of the sun</li>"))
		#expect(document.contentHTML.contains("https://research.example/pigeon-fog-study"))
		#expect(document.contentHTML.contains("https://pbs.twimg.com/media/loft-map.jpg"))
		#expect(document.contentHTML.contains("x.com/i/article") == false)
		#expect(document.leadImageURL == URL(string: "https://pbs.twimg.com/media/loft-cover.jpg"))
		#expect(document.textContent?.contains("Young birds learn the route") == true)
		// Only the API is asked; X's JavaScript page has nothing to read.
		#expect(await client.requestedURLs() == [Self.apiURL])
	}

	@Test
	func shortLinkThatLandsOnAPostReadsThePost() async throws {
		let shortLink = try #require(URL(string: "https://t.co/pigeon"))
		let client = XPostHTTPClient(
			responses: [Self.apiURL: .json(try Self.articlePayload())],
			redirects: [shortLink: Self.postURL],
		)
		let document = try await ReaderViewExtractor(httpClient: client).extract(from: shortLink)

		#expect(document.title == "How homing pigeons find their way")
		#expect(document.contentHTML.contains("well rested bird flies home faster"))
		#expect(await client.requestedURLs() == [shortLink, Self.apiURL])
	}

	@Test
	func shortPostWithoutAnArticleSavesThePostText() async throws {
		let post = """
		{"code":200,"message":"OK","tweet":{"id":"42","url":"https://x.com/loftnotes/status/42","text":"Pigeons are underrated.","author":{"name":"Loft Notes","screen_name":"loftnotes"},"created_at":"Wed Dec 17 20:48:00 +0000 2026"}}
		"""
		// Every link form reaches Defuddle as x.com/<handle>/status/<id>, the only form its X extractor reads.
		for (link, api) in [
			("https://mobile.twitter.com/loftnotes/statuses/42", "https://api.fxtwitter.com/loftnotes/status/42"),
			("https://twitter.com/loftnotes/status/42/photo/1", "https://api.fxtwitter.com/loftnotes/status/42"),
			("https://x.com/i/web/status/42", "https://api.fxtwitter.com/i/status/42"),
		] {
			let client = XPostHTTPClient(responses: [try #require(URL(string: api)): .json(Data(post.utf8))])
			let document = try await ReaderViewExtractor(httpClient: client).extract(from: try #require(URL(string: link)))

			#expect(document.contentHTML.contains("Pigeons are underrated."), "\(link)")
			#expect(document.title == "Post by @loftnotes on X", "\(link)")
			#expect(document.byline == "@loftnotes", "\(link)")
		}
	}

	@Test
	func failedLookupThrowsInsteadOfSavingXsJavaScriptPage() async throws {
		for response in [
			XPostHTTPClient.Response.json(Data(#"{"code":404,"message":"NOT_FOUND"}"#.utf8)),
			.json(Data(#"{"code":404,"message":"NOT_FOUND"}"#.utf8), status: 404),
			.html("<!doctype html><html><body><p>JavaScript is not available. We have detected that JavaScript is disabled in this browser.</p></body></html>"),
			.json(Data(#"{"code":200,"message":"OK","tweet":{"id":"1","text":"","author":{"screen_name":"loftnotes"}}}"#.utf8)),
		] {
			let client = XPostHTTPClient(responses: [Self.apiURL: response])
			await #expect(throws: ReaderViewError.self, "\(response)") {
				_ = try await ReaderViewExtractor(httpClient: client).extract(from: Self.postURL)
			}
		}
	}

	@Test
	func onlyPostLinksAreReadAsPosts() throws {
		let expectations: [(String, String?)] = [
			("https://x.com/loftnotes/status/2100000000000000001?s=12", "https://api.fxtwitter.com/loftnotes/status/2100000000000000001"),
			("https://www.x.com/loftnotes/status/7", "https://api.fxtwitter.com/loftnotes/status/7"),
			("https://twitter.com/loftnotes/status/7#reply", "https://api.fxtwitter.com/loftnotes/status/7"),
			("https://mobile.twitter.com/Loft_Notes/statuses/7", "https://api.fxtwitter.com/Loft_Notes/status/7"),
			("https://x.com/loftnotes/status/7/photo/1", "https://api.fxtwitter.com/loftnotes/status/7"),
			("https://x.com/i/web/status/7", "https://api.fxtwitter.com/i/status/7"),
			("https://X.COM./loftnotes/status/7", "https://api.fxtwitter.com/loftnotes/status/7"),
			("https://x.com/loftnotes", nil),
			("https://x.com/i/article/2100000000000000100", nil),
			("https://x.com/loftnotes/status/seven", nil),
			("https://notx.com/loftnotes/status/7", nil),
			("https://example.com/loftnotes/status/7", nil),
			("http://x.com/loftnotes/status/7", "https://api.fxtwitter.com/loftnotes/status/7"),
		]
		for (link, api) in expectations {
			let post = XPostSource.post(for: try #require(URL(string: link)))
			#expect(post?.apiURL == api.flatMap(URL.init(string:)), "\(link)")
			#expect(post?.url.absoluteString == api?.replacingOccurrences(of: "https://api.fxtwitter.com/", with: "https://x.com/"), "\(link)")
		}
	}
}

private actor XPostHTTPClient: HTTPClient {
	enum Response: Sendable, CustomStringConvertible {
		case json(Data, status: Int = 200)
		case html(String)

		var description: String {
			switch self {
			case let .json(data, status): "\(status) \(String(decoding: data, as: UTF8.self))"
			case let .html(html): "200 \(html.prefix(40))"
			}
		}
	}

	private let responses: [URL: Response]
	/// Short links: answered with X's JavaScript page, as seen from the address they land on.
	private let redirects: [URL: URL]
	private var requested: [URL] = []

	init(responses: [URL: Response], redirects: [URL: URL] = [:]) {
		self.responses = responses
		self.redirects = redirects
	}

	func requestedURLs() -> [URL] {
		requested
	}

	func data(for request: URLRequest) async throws -> (Data, URLResponse) {
		guard let url = request.url else { throw URLError(.badURL) }
		requested.append(url)
		if let landing = redirects[url] {
			let shell = Data("<!doctype html><html><body><p>JavaScript is not available.</p></body></html>".utf8)
			guard let http = HTTPURLResponse(url: landing, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/html"]) else {
				throw URLError(.badServerResponse)
			}
			return (shell, http)
		}
		guard let response = responses[url] else { throw URLError(.fileDoesNotExist) }
		let (data, status, type): (Data, Int, String) = switch response {
		case let .json(data, status): (data, status, "application/json")
		case let .html(html): (Data(html.utf8), 200, "text/html; charset=utf-8")
		}
		guard let http = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": type]) else {
			throw URLError(.badServerResponse)
		}
		return (data, http)
	}
}

private actor RoutingHTTPClient: HTTPClient {
	private let responses: [URL: Data]

	init(responses: [URL: Data]) {
		self.responses = responses
	}

	func data(for request: URLRequest) async throws -> (Data, URLResponse) {
		guard let url = request.url, let data = responses[url] else {
			throw URLError(.fileDoesNotExist)
		}
		guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/html"]) else {
			throw URLError(.badServerResponse)
		}
		return (data, response)
	}
}

@MainActor
private final class RecordingURLSchemeHandler: NSObject, WKURLSchemeHandler {
	private var urls: [URL] = []

	func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
		if let url = urlSchemeTask.request.url {
			urls.append(url)
		}
		urlSchemeTask.didFinish()
	}

	func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}

	func requestedURLs() -> [URL] {
		urls
	}
}

private final class ReaderFixturesBundleToken {}

@MainActor
struct ReaderViewDefuddleTests {
	private static func fixture(_ name: String) throws -> String {
		if let bundled = Bundle(for: ReaderFixturesBundleToken.self).url(
			forResource: name,
			withExtension: "html",
			subdirectory: "reader",
		) {
			return try String(contentsOf: bundled, encoding: .utf8)
		}
		let repoRoot = URL(fileURLWithPath: #filePath)
			.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
			.deletingLastPathComponent().deletingLastPathComponent()
		return try String(contentsOf: repoRoot.appending(path: "test/fixtures/reader/\(name).html"), encoding: .utf8)
	}

	private static let essayURL = URL(string: "https://essays.example/2025/restoring-libraries")!

	@Test
	func defuddleIsPreferredAndReturnsMetadata() async throws {
		let document = try await ReaderViewExtractor().extract(html: try Self.fixture("essay-footnotes"), title: nil, baseURL: Self.essayURL)

		#expect(document.extractor == .defuddle)
		#expect((document.wordCount ?? 0) > 300)
		#expect(document.siteName == "Example Essays")
		#expect(document.byline == "Ada Reader")
		#expect(document.publishedAt == ISO8601DateFormatter().date(from: "2025-04-02T00:00:00Z"))
		#expect(document.contentHTML.contains("volunteers over many seasons"))
		#expect(document.contentHTML.contains("Get new essays by email") == false)
	}

	@Test
	func codeBlocksSurviveDefuddle() async throws {
		let document = try await ReaderViewExtractor().extract(html: try Self.fixture("code-post"), title: nil, baseURL: URL(string: "https://code.example/dates"))

		#expect(document.extractor == .defuddle)
		#expect(document.contentHTML.contains("<pre>"))
		#expect(document.contentHTML.contains("fromisoformat"))
	}

	@Test
	func fallsBackToReadabilityWhenDefuddleResourceMissing() async throws {
		let extractor = ReaderViewExtractor(defuddleSourceProvider: { nil })
		let document = try await extractor.extract(html: try Self.fixture("substack-post"), title: nil, baseURL: URL(string: "https://ledger.example/p/shipping"))

		#expect(document.extractor == .readability)
		#expect(document.contentHTML.contains("Underwriters price each voyage"))
		#expect((document.wordCount ?? 0) > 100)
	}

	@Test
	func fallsBackToReadabilityWhenDefuddleReturnsThinContentOrRecordsAnError() async throws {
		for fake in [
			"window.Defuddle = class { parse() { return { content: '<p>hi</p>' }; } };",
			"window.Defuddle = class { constructor() { this._parseErrors = new Set(['TypeError']); } parse() { return { content: '<p>' + 'whole page '.repeat(40) + '</p>' }; } };",
			"window.Defuddle = class { parse() { throw new Error('boom'); } };",
		] {
			let extractor = ReaderViewExtractor(defuddleSourceProvider: { fake })
			let document = try await extractor.extract(html: try Self.fixture("essay-footnotes"), title: nil, baseURL: Self.essayURL)
			#expect(document.extractor == .readability, "\(fake)")
			#expect(document.contentHTML.contains("volunteers over many seasons"))
		}
	}

	@Test
	func scriptRenderedPageStillFailsCleanly() async throws {
		await #expect(throws: ReaderViewError.self) {
			_ = try await ReaderViewExtractor().extract(html: try Self.fixture("thin-script-page"), title: nil, baseURL: URL(string: "https://app.example/"))
		}
	}

	@Test
	func metadataTagsReachTheExtractorButRefreshMetaCannotRequest() async throws {
		let handler = RecordingURLSchemeHandler()
		let extractor = ReaderViewExtractor(
			httpClient: MockHTTPClient(),
			sessionFactory: { ReaderViewExtractionSession(urlSchemeHandlers: ["pigeon-test": handler]) },
		)
		let html = try Self.fixture("essay-footnotes").replacingOccurrences(
			of: "<meta charset=\"utf-8\">",
			with: "<meta charset=\"utf-8\"><meta http-equiv=\"refresh\" content=\"0;url=pigeon-test://tracker/refresh\">",
		)
		let document = try await extractor.extract(html: html, title: nil, baseURL: URL(string: "pigeon-test://essays/story")!)

		#expect(document.byline == "Ada Reader")
		#expect(handler.requestedURLs().isEmpty)
	}
}
