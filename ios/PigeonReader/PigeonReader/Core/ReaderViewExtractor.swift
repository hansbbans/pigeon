import Foundation
import WebKit

@MainActor
protocol ReaderViewExtracting {
	func extract(from url: URL) async throws -> ReaderViewDocument
	func extract(html: String, title: String?, baseURL: URL?) async throws -> ReaderViewDocument
}

typealias ReaderViewExtractionSessionFactory = @MainActor () -> ReaderViewExtractionSession

@MainActor
final class ReaderViewExtractor: NSObject, ReaderViewExtracting {
	private static let maximumResponseBytes = 5_000_000

	private let httpClient: any HTTPClient
	private let sessionFactory: ReaderViewExtractionSessionFactory
	private let defuddleSourceProvider: @MainActor () -> String?

	init(
		httpClient: any HTTPClient = URLSessionHTTPClient(),
		sessionFactory: @escaping ReaderViewExtractionSessionFactory = { ReaderViewExtractionSession() },
		defuddleSourceProvider: @escaping @MainActor () -> String? = { ReaderViewExtractor.bundledDefuddleSource() },
	) {
		self.httpClient = httpClient
		self.sessionFactory = sessionFactory
		self.defuddleSourceProvider = defuddleSourceProvider
		super.init()
	}

	func extract(from url: URL) async throws -> ReaderViewDocument {
		guard let destination = OutboundDestination(url: url) else {
			throw ReaderViewError.invalidURL
		}
		if let post = XPostSource.post(for: destination.url) {
			return try await extractXPost(post)
		}

		var request = URLRequest(url: destination.url)
		request.httpMethod = "GET"
		request.setValue("text/html,application/xhtml+xml;q=0.9", forHTTPHeaderField: "Accept")
		request.setValue("Pigeon Reader/1.0", forHTTPHeaderField: "User-Agent")
		let (data, response) = try await httpClient.data(for: request)
		try Task.checkCancellation()
		guard let httpResponse = response as? HTTPURLResponse,
			let responseURL = httpResponse.url,
			let finalDestination = OutboundDestination(url: responseURL),
			["http", "https"].contains(responseURL.scheme?.lowercased()) else {
			throw ReaderViewError.invalidResponse
		}
		// A short link (t.co and the like) that lands on an X post.
		if let post = XPostSource.post(for: finalDestination.url) {
			return try await extractXPost(post)
		}
		guard 200..<300 ~= httpResponse.statusCode else {
			throw ReaderViewError.httpStatus(httpResponse.statusCode)
		}
		guard data.count <= Self.maximumResponseBytes else {
			throw ReaderViewError.responseTooLarge
		}
		if let mimeType = httpResponse.mimeType?.lowercased(), mimeType.contains("html") == false {
			throw ReaderViewError.unsupportedContent
		}
		let sourceHTML = String(decoding: data, as: UTF8.self)
		return try await extract(html: sourceHTML, title: nil, baseURL: finalDestination.url)
	}

	/// X's own page is a JavaScript shell with nothing to read, so the post
	/// comes from FxTwitter's API and Defuddle renders it: the whole article
	/// when the post is an X Article, the post's text otherwise.
	private func extractXPost(_ post: XPostSource.Post) async throws -> ReaderViewDocument {
		var request = URLRequest(url: post.apiURL, timeoutInterval: 20)
		request.httpMethod = "GET"
		request.setValue("application/json", forHTTPHeaderField: "Accept")
		request.setValue("Pigeon Reader/1.0", forHTTPHeaderField: "User-Agent")
		let (data, response) = try await httpClient.data(for: request)
		try Task.checkCancellation()
		guard let httpResponse = response as? HTTPURLResponse else {
			throw ReaderViewError.invalidResponse
		}
		guard 200..<300 ~= httpResponse.statusCode else {
			throw ReaderViewError.httpStatus(httpResponse.statusCode)
		}
		guard data.count <= Self.maximumResponseBytes else {
			throw ReaderViewError.responseTooLarge
		}
		guard XPostSource.isPost(data) else {
			throw ReaderViewError.unsupportedContent
		}
		return try await extract(
			html: "<!doctype html><html><head></head><body></body></html>",
			title: nil,
			baseURL: post.url,
			xPostPayload: String(decoding: data, as: UTF8.self),
		)
	}

	func extract(html: String, title: String?, baseURL: URL?) async throws -> ReaderViewDocument {
		try await extract(html: html, title: title, baseURL: baseURL, xPostPayload: nil)
	}

	/// `xPostPayload` is FxTwitter's JSON for an X post. Defuddle then runs its
	/// asynchronous X extractor, whose one request is answered from the payload;
	/// the shell's CSP still blocks every real request.
	private func extract(html: String, title: String?, baseURL: URL?, xPostPayload: String?) async throws -> ReaderViewDocument {
		let sourceHTML = html.trimmingCharacters(in: .whitespacesAndNewlines)
		guard sourceHTML.isEmpty == false else {
			throw ReaderViewError.extractionFailed
		}
		let extractionBaseURL = baseURL ?? URL(string: "https://pigeon.invalid/")!
		let wrappedHTML = Self.wrappedSourceHTML(sourceHTML, title: title)

		let session = sessionFactory()
		try await session.loadExtractionShell(baseURL: extractionBaseURL)
		try Task.checkCancellation()
		let readabilitySource = try Self.readabilitySource()
		try await session.evaluateScript(readabilitySource + "\nwindow.__PigeonReadability = Readability;\nnull;")
		// Defuddle is preferred; without it (or if it fails to load) Readability runs alone.
		if let defuddleSource = defuddleSourceProvider() {
			try? await session.evaluateScript(defuddleSource + "\nwindow.__PigeonDefuddle = Defuddle;\nnull;")
		}
		try Task.checkCancellation()
		let script = try Self.extractionScript(html: wrappedHTML, baseURL: extractionBaseURL, xPostPayload: xPostPayload)
		let serialized = xPostPayload == nil
			? try await session.evaluateJavaScript(script)
			: try await session.evaluateAsyncJavaScript(script)
		guard let serializedPayload = serialized,
			let payloadData = serializedPayload.data(using: .utf8),
			let payloadObject = try? JSONSerialization.jsonObject(with: payloadData, options: [.fragmentsAllowed]),
			let payload = payloadObject as? [String: Any] else {
			throw ReaderViewError.extractionFailed
		}
		try Task.checkCancellation()
		let content = StructuredHTMLSanitizer.sanitize(
			html: payload["content"] as? String ?? "",
			baseURL: baseURL,
		)
		var sanitizedPayload = payload
		sanitizedPayload["content"] = content
		if sanitizedPayload["title"] == nil, let title, title.isEmpty == false {
			sanitizedPayload["title"] = title
		}
		return try ReaderViewDocument(payload: sanitizedPayload)
	}

	private static func wrappedSourceHTML(_ html: String, title: String?) -> String {
		let looksLikeDocument = html.range(of: "<html", options: [.caseInsensitive]) != nil
			|| html.range(of: "<!doctype", options: [.caseInsensitive]) != nil
		guard looksLikeDocument == false else {
			return html
		}
		let escapedTitle = (title ?? "Article")
			.replacingOccurrences(of: "&", with: "&amp;")
			.replacingOccurrences(of: "<", with: "&lt;")
			.replacingOccurrences(of: ">", with: "&gt;")
		return """
		<!doctype html><html><head><title>\(escapedTitle)</title></head><body><article>\(html)</article></body></html>
		"""
	}

	private static let defuddleSource = bundledScript(named: "Defuddle")
	private static let readabilityScript = bundledScript(named: "Readability")

	/// The bundled Defuddle.js, read from disk once per process.
	static func bundledDefuddleSource() -> String? {
		defuddleSource
	}

	private static func readabilitySource() throws -> String {
		guard let readabilityScript else {
			throw ReaderViewError.readabilityUnavailable
		}
		return readabilityScript
	}

	private static func bundledScript(named name: String) -> String? {
		let bundles = [Bundle(for: ResourceBundleMarker.self), Bundle.main]
		guard let url = bundles.compactMap({ $0.url(forResource: name, withExtension: "js") }).first else {
			return nil
		}
		return try? String(contentsOf: url, encoding: .utf8)
	}

	private static func extractionScript(html: String, baseURL: URL, xPostPayload: String? = nil) throws -> String {
		guard let htmlData = try? JSONSerialization.data(withJSONObject: [html]),
			let encodedHTML = String(data: htmlData, encoding: .utf8)?.dropFirst().dropLast(),
			let baseData = try? JSONSerialization.data(withJSONObject: [baseURL.absoluteString]),
			let encodedBaseURL = String(data: baseData, encoding: .utf8)?.dropFirst().dropLast(),
			let payloadData = try? JSONSerialization.data(withJSONObject: [xPostPayload.map { $0 as Any } ?? NSNull()]),
			let encodedXPostPayload = String(data: payloadData, encoding: .utf8)?.dropFirst().dropLast() else {
			throw ReaderViewError.extractionFailed
		}
		let isXPost = xPostPayload != nil

		return """
		(\(isXPost ? "async function" : "function")() {
			\(StructuredHTMLJavaScript.sanitizationFunctions)
			const rawHTML = \(encodedHTML);
			const baseURL = \(encodedBaseURL);
			const source = document.implementation.createHTMLDocument("");
			source.documentElement.innerHTML = rawHTML;
			const metaImage = source.querySelector('meta[property="og:image"], meta[name="twitter:image"]');
			const metadataImage = metaImage ? __pigeonSafeURL(metaImage.getAttribute("content"), baseURL) : null;
			__pigeonPrepareSource(source.documentElement);
			const working = document.implementation.createHTMLDocument("");
			working.documentElement.replaceWith(working.importNode(source.documentElement, true));
			const textLength = (markup) => { const probe = working.createElement("template"); probe.innerHTML = markup; return (probe.content.textContent || "").trim().length; };
			const xPostPayload = \(encodedXPostPayload);
			const defuddleOptions = { url: baseURL };
			if (xPostPayload !== null) {
				defuddleOptions.fetch = async (requestURL) => {
					if (/^https:\\/\\/api\\.fxtwitter\\.com\\//.test(String(requestURL))) {
						return new Response(xPostPayload, { status: 200, headers: { "Content-Type": "application/json" } });
					}
					throw new TypeError("Reader extraction makes no network requests");
				};
			}
			// A short post is still the whole post; there is no page chrome here to mistake for it.
			const minimumTextLength = xPostPayload === null ? 80 : 1;
			let article = null;
			if (typeof window.__PigeonDefuddle === "function") {
				try {
					// Defuddle catches its own internal errors and returns the whole page body;
					// it records them in _parseErrors (debug.errors only in debug mode, which logs).
					const defuddle = new window.__PigeonDefuddle(working.cloneNode(true), defuddleOptions);
					const result = \(isXPost ? "await defuddle.parseAsync()" : "defuddle.parse()");
					const failed = (defuddle._parseErrors && defuddle._parseErrors.size > 0)
						|| Boolean(result && result.debug && result.debug.errors && result.debug.errors.length);
					if (!failed && result && typeof result.content === "string" && textLength(result.content) >= minimumTextLength) {
						article = {
							title: result.title || null,
							byline: result.author || null,
							excerpt: result.description || null,
							content: result.content,
							wordCount: Number.isFinite(result.wordCount) ? result.wordCount : null,
							published: typeof result.published === "string" ? result.published : null,
							site: result.site || null,
							image: result.image ? __pigeonSafeURL(result.image, baseURL) : null,
							extractor: "defuddle",
						};
					}
				} catch (_) {
					article = null;
				}
			}
			if (!article) {
				article = new window.__PigeonReadability(working, { debug: false, charThreshold: 0 }).parse();
				if (article) {
					article.wordCount = ((article.textContent || "").match(/\\S+/g) || []).length;
					article.published = article.publishedTime || null;
					article.site = article.siteName || null;
					article.extractor = "readability";
				}
			}
			if (!article || !article.content) {
				const fallbackRoot = working.querySelector("article, [role='main'], main, .post-content, .article-content, .entry-content, .prose, .beehiiv-post");
				const fallbackText = fallbackRoot && (fallbackRoot.innerText || "").trim();
				if (fallbackRoot && fallbackText && fallbackText.length >= 80) {
					article = {
						title: working.title || null,
						byline: null,
						excerpt: null,
						content: fallbackRoot.outerHTML,
						wordCount: (fallbackText.match(/\\S+/g) || []).length,
						published: null,
						site: null,
						extractor: "readability",
					};
				}
			}
			if (!article || !article.content) return null;
			const output = working.createElement("template");
			output.innerHTML = article.content;
			__pigeonSanitizeRoot(output.content, baseURL);
			const firstImage = output.content.querySelector("img");
			const contentImage = firstImage ? __pigeonSafeURL(firstImage.getAttribute("src") || firstImage.getAttribute("data-src"), baseURL) : null;
			return {
				title: article.title || working.title || null,
				byline: article.byline || null,
				excerpt: article.excerpt || null,
				content: output.innerHTML,
				leadImageURL: metadataImage || article.image || contentImage || null,
				wordCount: article.wordCount,
				published: article.published,
				site: article.site,
				extractor: article.extractor,
				text: (output.content.textContent || "").replace(/\\s+/g, " ").trim(),
			};
		})()
		"""
	}
}

@MainActor
final class ReaderViewExtractionSession: NSObject, WKNavigationDelegate {
	private let webView: WKWebView
	private var navigationContinuation: CheckedContinuation<Void, Error>?
	private var activeNavigation: WKNavigation?
	private var serializedJavaScriptContinuation: CheckedContinuation<String?, Error>?
	private var activeSerializedJavaScriptID: UInt = 0
	private var voidJavaScriptContinuation: CheckedContinuation<Void, Error>?
	private var activeVoidJavaScriptID: UInt = 0
	private var nextJavaScriptID: UInt = 0

	init(urlSchemeHandlers: [String: any WKURLSchemeHandler] = [:]) {
		let configuration = WKWebViewConfiguration()
		configuration.websiteDataStore = .nonPersistent()
		configuration.defaultWebpagePreferences.allowsContentJavaScript = true
		configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
		for (scheme, handler) in urlSchemeHandlers {
			configuration.setURLSchemeHandler(handler, forURLScheme: scheme)
		}
		webView = WKWebView(frame: .zero, configuration: configuration)
		super.init()
		webView.navigationDelegate = self
		webView.isHidden = true
	}

	func loadExtractionShell(baseURL: URL) async throws {
		try await withTaskCancellationHandler(operation: {
			try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
				guard Task.isCancelled == false else {
					continuation.resume(throwing: CancellationError())
					return
				}
				navigationContinuation = continuation
				activeNavigation = webView.loadHTMLString(
					"<!doctype html><html><head><meta name=\"viewport\" content=\"width=device-width\"><meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; base-uri 'none'; child-src 'none'; connect-src 'none'; font-src 'none'; frame-src 'none'; img-src 'none'; media-src 'none'; object-src 'none'; style-src 'unsafe-inline'; script-src 'none'; form-action 'none'\"></head><body></body></html>",
					baseURL: baseURL,
				)
			}
		}, onCancel: { [weak self] in
			Task { @MainActor [weak self] in
				self?.cancelNavigation()
			}
		})
	}

	func evaluateJavaScript(_ script: String) async throws -> String? {
		try await withTaskCancellationHandler(operation: {
			try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String?, Error>) in
				guard Task.isCancelled == false else {
					continuation.resume(throwing: CancellationError())
					return
				}
				nextJavaScriptID &+= 1
				let evaluationID = nextJavaScriptID
				activeSerializedJavaScriptID = evaluationID
				serializedJavaScriptContinuation = continuation
				webView.evaluateJavaScript("JSON.stringify((\(script)))") { [weak self] result, error in
					self?.finishSerializedJavaScript(id: evaluationID, result: result, error: error)
				}
			}
		}, onCancel: { [weak self] in
			Task { @MainActor [weak self] in
				self?.cancelSerializedJavaScript()
			}
		})
	}

	/// Like `evaluateJavaScript`, for a script that evaluates to a promise.
	func evaluateAsyncJavaScript(_ script: String) async throws -> String? {
		try await withTaskCancellationHandler(operation: {
			try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String?, Error>) in
				guard Task.isCancelled == false else {
					continuation.resume(throwing: CancellationError())
					return
				}
				nextJavaScriptID &+= 1
				let evaluationID = nextJavaScriptID
				activeSerializedJavaScriptID = evaluationID
				serializedJavaScriptContinuation = continuation
				webView.callAsyncJavaScript("return JSON.stringify(await (\(script)));", in: nil, in: .page) { [weak self] result in
					switch result {
					case let .success(value):
						self?.finishSerializedJavaScript(id: evaluationID, result: value, error: nil)
					case let .failure(error):
						self?.finishSerializedJavaScript(id: evaluationID, result: nil, error: error)
					}
				}
			}
		}, onCancel: { [weak self] in
			Task { @MainActor [weak self] in
				self?.cancelSerializedJavaScript()
			}
		})
	}

	func evaluateScript(_ script: String) async throws {
		try await withTaskCancellationHandler(operation: {
			try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
				guard Task.isCancelled == false else {
					continuation.resume(throwing: CancellationError())
					return
				}
				nextJavaScriptID &+= 1
				let evaluationID = nextJavaScriptID
				activeVoidJavaScriptID = evaluationID
				voidJavaScriptContinuation = continuation
				webView.evaluateJavaScript(script) { [weak self] _, error in
					self?.finishVoidJavaScript(id: evaluationID, error: error)
				}
			}
		}, onCancel: { [weak self] in
			Task { @MainActor [weak self] in
				self?.cancelVoidJavaScript()
			}
		})
	}

	func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
		finishNavigation(navigation: navigation, result: .success(()))
	}

	func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
		finishNavigation(navigation: navigation, result: .failure(ReaderViewError.invalidResponse))
	}

	func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
		finishNavigation(navigation: navigation, result: .failure(ReaderViewError.invalidResponse))
	}

	private func finishNavigation(navigation: WKNavigation?, result: Result<Void, Error>) {
		guard let activeNavigation, let navigation, activeNavigation === navigation else { return }
		guard let continuation = navigationContinuation else { return }
		self.activeNavigation = nil
		navigationContinuation = nil
		continuation.resume(with: result)
	}

	private func cancelNavigation() {
		guard let activeNavigation else { return }
		webView.stopLoading()
		finishNavigation(navigation: activeNavigation, result: .failure(CancellationError()))
	}

	private func finishSerializedJavaScript(id: UInt, result: Any?, error: Error?) {
		guard activeSerializedJavaScriptID == id else { return }
		guard let continuation = serializedJavaScriptContinuation else { return }
		activeSerializedJavaScriptID = 0
		serializedJavaScriptContinuation = nil
		if let error {
			continuation.resume(throwing: error)
		} else if let result = result as? String {
			continuation.resume(returning: result)
		} else {
			continuation.resume(returning: nil)
		}
	}

	private func cancelSerializedJavaScript() {
		guard serializedJavaScriptContinuation != nil else { return }
		webView.stopLoading()
		let evaluationID = activeSerializedJavaScriptID
		finishSerializedJavaScript(id: evaluationID, result: nil, error: CancellationError())
	}

	private func finishVoidJavaScript(id: UInt, error: Error?) {
		guard activeVoidJavaScriptID == id else { return }
		guard let continuation = voidJavaScriptContinuation else { return }
		activeVoidJavaScriptID = 0
		voidJavaScriptContinuation = nil
		if let error {
			continuation.resume(throwing: error)
		} else {
			continuation.resume()
		}
	}

	private func cancelVoidJavaScript() {
		guard voidJavaScriptContinuation != nil else { return }
		webView.stopLoading()
		let evaluationID = activeVoidJavaScriptID
		finishVoidJavaScript(id: evaluationID, error: CancellationError())
	}
}

private final class ResourceBundleMarker: NSObject {}
