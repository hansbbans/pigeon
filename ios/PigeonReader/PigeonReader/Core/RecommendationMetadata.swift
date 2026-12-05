import Foundation

/// For You's ranked pool without bodies: the server's answer to
/// `recommendations?view=for-you&content=none`. Servers that predate the mode
/// ignore the parameter and answer with a page of full bodies, which leaves
/// `content` nil.
nonisolated struct RecommendationMetadataResponse: Decodable, Sendable {
	let content: String?
	let items: [RecommendationMetadata]

	var isBodiless: Bool { content == "none" }
}

/// One For You story's ranking and list fields, without its body. The body comes
/// from a cached copy at the same `contentVersion`, or from `stream/items/contents`.
nonisolated struct RecommendationMetadata: Decodable, Sendable {
	let id: String
	let readerId: String
	let feedKey: String
	let source: String
	let author: String?
	let title: String
	let originalURL: URL?
	let receivedAt: Date
	let isRead: Bool
	let isStarred: Bool
	let score: Int
	let confidence: Double
	let sampleCount: Int
	let explanation: String
	let learningState: String
	let contentVersion: String?
	let length: ArticleLength?

	private enum CodingKeys: String, CodingKey {
		case id, readerId, feedKey, source, author, title, originalURL, receivedAt
		case isRead, isStarred, score, confidence, sampleCount, explanation, learningState
		case contentVersion, wordCount, mediaKind, durationSeconds
	}

	init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		id = try container.decode(String.self, forKey: .id)
		readerId = try container.decode(String.self, forKey: .readerId)
		feedKey = try container.decode(String.self, forKey: .feedKey)
		source = try container.decode(String.self, forKey: .source)
		author = try container.decodeIfPresent(String.self, forKey: .author)
		title = try container.decode(String.self, forKey: .title)
		originalURL = try container.decodeIfPresent(URL.self, forKey: .originalURL)
		receivedAt = try container.decode(Date.self, forKey: .receivedAt)
		isRead = try container.decode(Bool.self, forKey: .isRead)
		isStarred = try container.decode(Bool.self, forKey: .isStarred)
		score = try container.decode(Int.self, forKey: .score)
		confidence = try container.decode(Double.self, forKey: .confidence)
		sampleCount = try container.decode(Int.self, forKey: .sampleCount)
		explanation = try container.decode(String.self, forKey: .explanation)
		learningState = try container.decode(String.self, forKey: .learningState)
		contentVersion = try container.decodeIfPresent(String.self, forKey: .contentVersion)
		length = ArticleLength(
			wordCount: try container.decodeIfPresent(Int.self, forKey: .wordCount),
			mediaKind: try container.decodeIfPresent(String.self, forKey: .mediaKind),
			durationSeconds: try container.decodeIfPresent(Int.self, forKey: .durationSeconds),
		)
	}

	/// This story's ranking and list fields with the body, its version and the
	/// body-derived flags of `body`.
	func recommendation(withBodyFrom body: Recommendation) -> Recommendation {
		Recommendation(
			id: id,
			readerId: readerId,
			feedKey: feedKey,
			source: source,
			author: author,
			title: title,
			html: body.html,
			text: body.text,
			originalURL: originalURL,
			receivedAt: receivedAt,
			isRead: isRead,
			isStarred: isStarred,
			score: score,
			confidence: confidence,
			sampleCount: sampleCount,
			explanation: explanation,
			learningState: learningState,
			isBodyPruned: body.isBodyPruned,
			contentVersion: body.contentVersion,
			isPaywalled: body.isPaywalled,
			length: length ?? body.length,
			saved: body.saved,
			hasTranscript: body.hasTranscript,
		)
	}
}
