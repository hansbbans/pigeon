import Foundation

enum ReaderViewExtractorKind: String, Sendable {
	case defuddle
	case readability
}

struct ReaderViewDocument: Equatable, Sendable {
	let title: String?
	let byline: String?
	let excerpt: String?
	let contentHTML: String
	let leadImageURL: URL?
	let wordCount: Int?
	let publishedAt: Date?
	let siteName: String?
	let extractor: ReaderViewExtractorKind
	/// Plain text of the extraction, uploaded with Read It Later saves for search.
	let textContent: String?

	init(
		title: String? = nil,
		byline: String? = nil,
		excerpt: String? = nil,
		contentHTML: String,
		leadImageURL: URL? = nil,
		wordCount: Int? = nil,
		publishedAt: Date? = nil,
		siteName: String? = nil,
		extractor: ReaderViewExtractorKind = .readability,
		textContent: String? = nil,
	) throws {
		let trimmedContent = contentHTML.trimmingCharacters(in: .whitespacesAndNewlines)
		guard trimmedContent.isEmpty == false else {
			throw ReaderViewError.extractionFailed
		}
		self.title = title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
		self.byline = byline?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
		self.excerpt = excerpt?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
		self.contentHTML = trimmedContent
		self.leadImageURL = leadImageURL?.safeWebURL
		self.wordCount = wordCount.flatMap { $0 >= 0 ? $0 : nil }
		self.publishedAt = publishedAt
		self.siteName = siteName?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
		self.extractor = extractor
		self.textContent = textContent?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
	}

	init(payload: [String: Any]) throws {
		let content = payload["content"] as? String ?? ""
		let leadImageURL = (payload["leadImageURL"] as? String).flatMap(URL.init(string:))
		try self.init(
			title: payload["title"] as? String,
			byline: payload["byline"] as? String,
			excerpt: payload["excerpt"] as? String,
			contentHTML: content,
			leadImageURL: leadImageURL,
			wordCount: (payload["wordCount"] as? NSNumber)?.intValue,
			publishedAt: ReaderPublishedDate.normalize(payload["published"] as? String),
			siteName: payload["site"] as? String,
			extractor: (payload["extractor"] as? String).flatMap(ReaderViewExtractorKind.init(rawValue:)) ?? .readability,
			textContent: payload["text"] as? String,
		)
	}
}

enum ReaderViewError: Error, LocalizedError, Equatable, Sendable {
	case invalidURL
	case invalidResponse
	case httpStatus(Int)
	case responseTooLarge
	case unsupportedContent
	case readabilityUnavailable
	case extractionFailed

	var errorDescription: String? {
		switch self {
		case .invalidURL:
			"Reader View needs a valid original web address."
		case .invalidResponse:
			"The original page returned an unexpected response."
		case let .httpStatus(status) where status == 404:
			"The original page was not found (HTTP 404). The web version of this newsletter may have expired or moved."
		case let .httpStatus(status):
			"The original page could not be loaded (HTTP \(status))."
		case .responseTooLarge:
			"The original page is too large to prepare safely."
		case .unsupportedContent:
			"The original address did not return an HTML page."
		case .readabilityUnavailable:
			"Reader View is unavailable in this build."
		case .extractionFailed:
			"Pigeon could not find a readable article on that page."
		}
	}
}

enum ReaderViewLoadState: Equatable, Sendable {
	case idle
	case loading
	case loaded
	case unavailable
	case failed(String)
	case fallback(String)
}

enum ReaderViewDocumentOwnership {
	/// Apply an extracted document only to the story that requested it.
	static func shouldApply(extractedArticleID: String, visibleArticleID: String) -> Bool {
		extractedArticleID == visibleArticleID
	}

	/// Hide a leftover document or error from the previous story until the new extract finishes.
	static func presentedState(
		stored: ReaderViewLoadState,
		documentArticleID: String?,
		visibleArticleID: String,
	) -> ReaderViewLoadState {
		guard let documentArticleID, documentArticleID != visibleArticleID else {
			return stored
		}
		switch stored {
		case .idle, .loading:
			return stored
		case .loaded, .unavailable, .failed, .fallback:
			return .loading
		}
	}
}

private extension String {
	var nilIfEmpty: String? {
		isEmpty ? nil : self
	}
}
