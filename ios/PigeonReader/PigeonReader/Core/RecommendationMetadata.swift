import Foundation

/// Reads only `content` from a For You answer. Servers that predate
/// `content=none` ignore the parameter and answer with a page of full bodies,
/// which leaves it nil.
nonisolated struct RecommendationContentProbe: Decodable, Sendable {
	let content: String?

	var isBodiless: Bool { content == "none" }
}

/// For You's ranked pool without bodies: the server's answer to
/// `recommendations?view=for-you&content=none`.
nonisolated struct RecommendationMetadataResponse: Decodable, Sendable {
	let items: [RecommendationMetadata]
}

/// Which For You stories can reuse a body the app already holds. A cached copy
/// counts only at the server's current `contentVersion`, matched through any of
/// the story's id forms, so a copy held at an older version in one list cannot
/// stand in for the current body.
nonisolated struct ForYouBodyPlan: Sendable {
	/// The ranking without repeated ids, in server order.
	let ranked: [RecommendationMetadata]
	/// Reusable cached copies by story id.
	let reusedBodies: [String: Recommendation]
	/// Ids of the stories whose body must be downloaded, in ranked order.
	let missingIDs: [String]

	init(metadata: [RecommendationMetadata], cachedRecommendations: [[Recommendation]]) {
		var seenIDs = Set<String>()
		ranked = metadata.filter { seenIDs.insert($0.id).inserted }

		var cachedBodies: [String: Recommendation] = [:]
		for collection in cachedRecommendations {
			for cached in collection where cached.html.isEmpty == false {
				guard let version = cached.contentVersion else { continue }
				for alias in ReaderArticleIdentity.aliases(id: cached.id, readerID: cached.readerId) {
					cachedBodies[Self.key(alias: alias, version: version)] = cached
				}
			}
		}

		var reusedBodies: [String: Recommendation] = [:]
		var missingIDs: [String] = []
		for item in ranked {
			if let version = item.contentVersion,
				let cached = ReaderArticleIdentity.aliases(id: item.id, readerID: item.readerId)
					.lazy.compactMap({ cachedBodies[Self.key(alias: $0, version: version)] }).first {
				reusedBodies[item.id] = cached
			} else {
				missingIDs.append(item.id)
			}
		}
		self.reusedBodies = reusedBodies
		self.missingIDs = missingIDs
	}

	private static func key(alias: String, version: String) -> String {
		"\(alias)\u{1F}\(version)"
	}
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
	let discovery: RecommendationDiscovery?
	let contentVersion: String?
	let length: ArticleLength?

	private enum CodingKeys: String, CodingKey {
		case id, readerId, feedKey, source, author, title, originalURL, receivedAt
		case isRead, isStarred, score, confidence, sampleCount, explanation, learningState, discovery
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
		discovery = try container.decodeIfPresent(RecommendationDiscovery.self, forKey: .discovery)
		contentVersion = try container.decodeIfPresent(String.self, forKey: .contentVersion)
		length = ArticleLength(
			wordCount: try container.decodeIfPresent(Int.self, forKey: .wordCount),
			mediaKind: try container.decodeIfPresent(String.self, forKey: .mediaKind),
			durationSeconds: try container.decodeIfPresent(Int.self, forKey: .durationSeconds),
		)
	}

	/// This story's ranking and list fields with the body of a
	/// `library/articles` payload, labelled with the version that payload names
	/// (an older server sends none: the body is the one the server holds now,
	/// so it takes the version the ranking reported).
	func recommendation(withBodyFrom payload: IncrementalSyncPayload) -> Recommendation {
		Recommendation(
			id: id,
			readerId: readerId,
			feedKey: feedKey,
			source: source,
			author: author,
			title: title,
			html: payload.html ?? "",
			text: payload.text,
			originalURL: originalURL,
			receivedAt: receivedAt,
			isRead: isRead,
			isStarred: isStarred,
			score: score,
			confidence: confidence,
			sampleCount: sampleCount,
			explanation: explanation,
			learningState: learningState,
			discovery: discovery,
			isBodyPruned: payload.isBodyPruned,
			contentVersion: payload.contentVersion ?? contentVersion,
			isPaywalled: payload.isPaywalled,
			length: length ?? payload.length,
			saved: payload.savedMetadata,
			hasTranscript: payload.hasTranscript,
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
			discovery: discovery,
			isBodyPruned: body.isBodyPruned,
			contentVersion: body.contentVersion,
			isPaywalled: body.isPaywalled,
			length: length ?? body.length,
			saved: body.saved,
			hasTranscript: body.hasTranscript,
		)
	}
}
