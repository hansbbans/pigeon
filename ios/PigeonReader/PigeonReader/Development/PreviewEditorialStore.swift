#if DEBUG
import Foundation

/// State is per preview session so mutations survive a trip back through the stack.
actor PreviewEditorialStore {
	private let now = "2026-12-19T12:00:00.000Z"
	private var completed = Set<String>()
	private var sequence = 1
	private var stories: [[String: Any]] = [[
		"id": "story-1", "title": "The future of reading", "keywords": ["reading", "design"],
		"cadence": "material_changes", "status": "active", "createdAt": "2026-12-17T12:00:00Z",
		"updatedAt": "2026-12-17T12:00:00Z", "totalMatchesCount": 2, "newUpdatesCount": 1, "weeklyDigestReady": false,
	]]

	func data(for request: URLRequest, articles: [Recommendation]) throws -> Data? {
		guard let url = request.url, url.path.hasPrefix("/api/v1/") else { return nil }
		let path = url.path
		let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
		func param(_ name: String) -> String? { query.first { $0.name == name }?.value }
		let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any] ?? [:]
		func json(_ value: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: value) }
		let first = articles.first
		let id = first?.id ?? "preview-1"
		let title = first?.title ?? "Reading in the city"
		let source = first?.source ?? "Daily Review"
		let other = articles.dropFirst().first
		let peer = other?.id ?? "preview-2"
		let peerSource = other?.source ?? "Design Weekly"
		let peerTitle = other?.title ?? "The quiet page"
		switch path {
		case "/api/v1/edition", "/api/v1/edition/complete":
			let budget = body["budget"] as? Int ?? Int(param("budget") ?? "") ?? 15
			let date = body["date"] as? String ?? param("date") ?? "2026-12-19"
			let key = "\(date)-\(budget)"
			if path.hasSuffix("/complete") { completed.insert(key) }
			if param("refresh") == "1" { completed.remove(key) }
			let picks = articles.prefix(4).map { article -> [String: Any] in
				["id": article.id, "readerId": article.readerId, "source": article.source, "title": article.title,
				 "feedKey": article.feedKey, "receivedAt": now, "isRead": article.isRead, "isStarred": article.isStarred,
				 "isPaywalled": false, "estimatedMinutes": 3, "readingMinutes": 3, "score": 85,
				 "originalURL": article.originalURL?.absoluteString ?? "https://example.com/reading",
				 "matchedTopics": ["Design"], "explanation": "A closer look at a topic you follow.",
				 "discovery": ["exploring": false, "coverage": article.id == id ? [["id": peer, "source": peerSource]] : []]]
			}
			let core = articles.prefix(3)
			let read = core.count(where: \.isRead)
			var sections: [String: Any] = ["worthKnowing": Array(picks.dropFirst().prefix(1)), "forLater": Array(picks.dropFirst(3))]
			sections["lead"] = picks.first
			sections["unexpected"] = picks.dropFirst(2).first
			var result: [String: Any] = ["date": date, "budgetMinutes": budget, "generatedAt": now, "totalNewArticles": 12,
				"totalSources": 6, "estimatedMinutes": core.count * 3, "totalCount": core.count, "completedCount": read,
				"isCaughtUp": completed.contains(key) || read == core.count, "sections": sections]
			if completed.contains(key) { result["completedAt"] = now }
			return try json(result)
		case let path where path.hasSuffix("/whats-new"):
			let item = url.deletingLastPathComponent().lastPathComponent
			guard item == id else {
				return try json(["itemId": item, "hasPriorReading": false, "newDevelopments": [],
					"contributingCount": 0, "repeatedCount": 0, "repeatedItems": []])
			}
			return try json(["itemId": item, "hasPriorReading": true,
				"baseline": ["itemId": peer, "source": peerSource, "title": peerTitle, "readAt": now],
				"newDevelopments": [["itemId": id, "source": source, "title": title, "publishedAt": now,
					"originalURL": "https://example.com/reading", "text": "The new edition is available today.", "kind": "update"]],
				"contributingCount": 1, "repeatedCount": 1,
				"repeatedItems": [["itemId": peer, "source": peerSource, "title": peerTitle, "publishedAt": now]]])
		case "/api/v1/whats-new/batch":
			var items: [String: Any] = [:]
			if (body["itemIds"] as? [String])?.contains(id) == true {
				items[id] = ["baselineItemId": peer, "baselineTitle": peerTitle, "baselineReadAt": now,
					"newDevelopmentsCount": 1, "repeatedCount": 1, "isMostlyRepeated": false]
			}
			return try json(["items": items])
		case "/api/v1/best-links":
			let firstLinker = ["itemId": id, "source": source, "feedKey": "daily", "itemTitle": title]
			var citation = firstLinker
			citation["receivedAt"] = now
			citation["contextSnippet"] = "An unusually thoughtful guide to reading on a screen."
			let link: [String: Any] = ["canonicalUrl": "https://example.com/reading", "url": "https://example.com/reading",
				"title": "Designing a better reading experience", "domain": "example.com", "recommendationCount": 2,
				"firstLinkedAt": now, "lastLinkedAt": now, "firstLinkedBy": firstLinker, "isSaved": false, "score": 2.5,
				"citations": [citation, ["itemId": peer, "feedKey": "weekly", "source": peerSource,
					"itemTitle": peerTitle, "receivedAt": now, "contextSnippet": "Worth keeping for the section on typography."]]]
			return try json(["generatedAt": now, "windowDays": Int(param("days") ?? "") ?? 14,
				"minSources": Int(param("minSources") ?? "") ?? 2, "links": [link]])
		case "/api/v1/stories":
			if request.httpMethod == "POST" {
				sequence += 1
				var story: [String: Any] = ["id": "story-\(sequence)", "title": body["title"] ?? title,
					"keywords": body["keywords"] ?? ["reading"], "cadence": body["cadence"] ?? "material_changes",
					"status": "active", "createdAt": now, "updatedAt": now, "newUpdatesCount": 0]
				story["seedItemId"] = body["fromItemId"]
				stories.insert(story, at: 0)
				return try json(story)
			}
			return try json(["generatedAt": now, "stories": stories])
		case let path where path.hasPrefix("/api/v1/stories/"):
			let key = url.pathComponents[4]
			guard let index = stories.firstIndex(where: { $0["id"] as? String == key }) else { return nil }
			if request.httpMethod == "DELETE" {
				stories.remove(at: index)
				return try json(["deleted": key])
			}
			if request.httpMethod == "PATCH" {
				for field in ["title", "keywords", "cadence", "status"] where body[field] != nil {
					stories[index][field] = body[field]
				}
				if body["markViewed"] as? Bool == true || body["status"] as? String == "resolved" {
					stories[index]["lastViewedAt"] = now
					stories[index]["newUpdatesCount"] = 0
				}
				return try json(stories[index])
			}
			let fresh = stories[index]["newUpdatesCount"] as? Int == 1
			let events: [[String: Any]] = [
				["itemId": id, "readerId": first?.readerId ?? id, "feedKey": "daily", "source": source,
				 "title": title, "receivedAt": now, "isRead": false, "isStarred": false, "milestoneKind": "origin",
				 "keyExcerpt": "The first edition arrives.", "isMaterial": true, "isNew": fresh],
				["itemId": peer, "readerId": other?.readerId ?? peer, "feedKey": "weekly", "source": peerSource,
				 "title": peerTitle, "receivedAt": now, "isRead": false, "isStarred": false, "milestoneKind": "recap",
				 "isMaterial": false, "isNew": false],
			]
			return try json(["story": stories[index], "generatedAt": now, "sourcesCount": 2, "articlesCount": 2,
				"materialCount": 1, "recapCount": 1, "events": events,
				"openQuestions": [["text": "What happens next?", "itemId": id, "source": source, "publishedAt": now]]])
		default: return nil
		}
	}
}
#endif
