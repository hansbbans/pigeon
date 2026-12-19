import Foundation

// Preserve the wire spelling of timestamps. Older feed entries can carry SQLite
// dates, while the edition key is a UTC calendar day, never a local instant.
nonisolated struct DailyEditionBudget: RawRepresentable, Codable, CaseIterable, Hashable, Sendable {
	let rawValue: Int
	var title: String { "\(rawValue) min" }

	// The server may return budgets beyond the choices offered by this picker.
	static let five = Self(rawValue: 5)
	static let fifteen = Self(rawValue: 15)
	static let thirty = Self(rawValue: 30)
	static let allCases = [five, fifteen, thirty]
}

nonisolated struct DailyEditionResponse: Codable, Hashable, Sendable {
	let date: String
	let budgetMinutes: DailyEditionBudget
	let generatedAt: String
	let completedAt: String?
	let totalNewArticles: Int
	let totalSources: Int
	let estimatedMinutes: Int
	let totalCount: Int
	let completedCount: Int
	let isCaughtUp: Bool
	let sections: DailyEditionSections

	var dateline: String {
		guard let day = try? Date.ISO8601FormatStyle().year().month().day().parse(date) else { return date }
		var format = Date.FormatStyle.dateTime.weekday(.wide).month(.wide).day().year()
		format.timeZone = .gmt
		return day.formatted(format)
	}
}

nonisolated struct DailyEditionSections: Codable, Hashable, Sendable {
	let lead: DailyEditionStory?
	let worthKnowing: [DailyEditionStory]
	let unexpected: DailyEditionStory?
	let forLater: [DailyEditionStory]
}

nonisolated struct DailyEditionStory: Codable, Hashable, Sendable, Identifiable {
	let id: String
	let readerId: String
	let feedKey: String
	let source: String
	let author: String?
	let title: String
	let originalURL: String?
	let receivedAt: String
	let isRead: Bool
	let isStarred: Bool
	let isPaywalled: Bool
	let wordCount: Int?
	let mediaKind: String?
	let durationSeconds: Int?
	let estimatedMinutes: Int
	let readingMinutes: Int
	let score: Double
	let explanation: String
	let matchedTopics: [String]
	let followedStoryTitle: String?
	let discovery: RecommendationDiscovery
}

nonisolated struct WhatsNewResponse: Codable, Hashable, Sendable {
	let itemId: String
	let hasPriorReading: Bool
	let baseline: WhatsNewBaseline?
	let newDevelopments: [WhatsNewDevelopment]
	let contributingCount: Int
	let repeatedCount: Int
	let repeatedItems: [WhatsNewRepeatedItem]
	let summaryLine: String?

	func shouldShow(for id: String) -> Bool {
		itemId == id && hasPriorReading && (!newDevelopments.isEmpty || repeatedCount > 0)
	}
}

nonisolated struct WhatsNewBaseline: Codable, Hashable, Sendable {
	let itemId: String
	let title: String
	let source: String
	let originalURL: String?
	let readAt: String
}

nonisolated struct WhatsNewDevelopment: Codable, Hashable, Sendable {
	let itemId: String
	let title: String
	let source: String
	let originalURL: String?
	let publishedAt: String
	let text: String
	let kind: String
}

nonisolated struct WhatsNewRepeatedItem: Codable, Hashable, Sendable {
	let itemId: String
	let title: String
	let source: String
	let originalURL: String?
	let publishedAt: String
}

nonisolated struct WhatsNewBadge: Codable, Hashable, Sendable {
	let baselineItemId: String
	let baselineTitle: String
	let baselineReadAt: String
	let newDevelopmentsCount: Int
	let repeatedCount: Int
	let isMostlyRepeated: Bool
}

nonisolated struct WhatsNewBatchResponse: Codable, Hashable, Sendable {
	let items: [String: WhatsNewBadge]
}

nonisolated struct BestLinksResponse: Codable, Hashable, Sendable {
	let generatedAt: String
	let windowDays: Int
	let minSources: Int
	let links: [BestLinkItem]
}

nonisolated struct BestLinkItem: Codable, Hashable, Sendable, Identifiable {
	let canonicalUrl: String
	let url: String
	let domain: String
	let title: String
	let recommendationCount: Int
	let firstLinkedAt: String
	let lastLinkedAt: String
	let firstLinkedBy: BestLinkFirstLinker
	let isSaved: Bool
	let score: Double
	let citations: [BestLinkCitation]

	var id: String { canonicalUrl }
}

nonisolated struct BestLinkCitation: Codable, Hashable, Sendable {
	let itemId: String
	let feedKey: String
	let source: String
	let itemTitle: String
	let receivedAt: String
	let anchorText: String?
	let contextSnippet: String?
}

nonisolated struct BestLinkFirstLinker: Codable, Hashable, Sendable {
	let feedKey: String
	let source: String
	let itemId: String
	let itemTitle: String
}

nonisolated enum StoryCadence: String, Codable, Sendable, CaseIterable {
	case materialChanges = "material_changes"
	case weeklyEdition = "weekly_edition"
	case releaseOnly = "release_only"
	case untilResolved = "until_resolved"

	init(from decoder: Decoder) throws {
		self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .materialChanges
	}

	var label: String {
		switch self {
		case .materialChanges: "Material Changes"
		case .weeklyEdition: "Weekly Edition"
		case .releaseOnly: "Releases Only"
		case .untilResolved: "Until Resolved"
		}
	}
}

nonisolated enum StoryStatus: Codable, Hashable, Sendable {
	case active, paused, resolved, unknown(String)

	enum Group: String, CaseIterable {
		case active = "Active", paused = "Paused", resolved = "Resolved", other = "Other"
	}

	var group: Group {
		switch self {
		case .active: .active
		case .paused: .paused
		case .resolved: .resolved
		case .unknown: .other
		}
	}

	init(from decoder: Decoder) throws {
		let value = try decoder.singleValueContainer().decode(String.self)
		switch value {
		case "active": self = .active
		case "paused": self = .paused
		case "resolved": self = .resolved
		default: self = .unknown(value)
		}
	}

	func encode(to encoder: Encoder) throws {
		var container = encoder.singleValueContainer()
		switch self {
		case .active: try container.encode("active")
		case .paused: try container.encode("paused")
		case .resolved: try container.encode("resolved")
		case .unknown(let value): try container.encode(value)
		}
	}
}

nonisolated struct FollowedStoriesResponse: Codable, Hashable, Sendable {
	let generatedAt: String
	let stories: [FollowedStory]
}

nonisolated struct FollowedStory: Codable, Hashable, Identifiable, Sendable {
	let id: String
	let title: String
	let keywords: [String]
	let seedItemId: String?
	let cadence: StoryCadence
	let status: StoryStatus
	let resolvedAt: String?
	let lastViewedAt: String?
	let createdAt: String
	let updatedAt: String
	// Only GET computes the timeline statistics.
	let totalMatchesCount: Int?
	let newUpdatesCount: Int?
	let weeklyDigestReady: Bool?
}

nonisolated struct StoryTimelineResponse: Codable, Hashable, Sendable {
	let story: FollowedStory
	let generatedAt: String
	let sourcesCount: Int
	let articlesCount: Int
	let materialCount: Int
	let recapCount: Int
	let openQuestions: [StoryOpenQuestion]
	let events: [StoryTimelineEvent]

	func visibleEvents(showRecaps: Bool) -> [StoryTimelineEvent] {
		showRecaps ? events : events.filter(\.isMaterial)
	}
}

nonisolated enum StoryMilestone: String, Codable, Sendable {
	case origin, release, development, perspective, recap

	init(from decoder: Decoder) throws {
		self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .development
	}
}

nonisolated struct StoryTimelineEvent: Codable, Hashable, Sendable, Identifiable {
	let itemId: String
	let readerId: String
	let feedKey: String
	let source: String
	let title: String
	let originalURL: String?
	let receivedAt: String
	let isRead: Bool
	let isStarred: Bool
	let milestoneKind: StoryMilestone
	let keyExcerpt: String?
	let isMaterial: Bool
	let isNew: Bool
	var id: String { itemId }
}

nonisolated struct StoryOpenQuestion: Codable, Hashable, Sendable {
	let text: String
	let itemId: String
	let source: String
	let publishedAt: String
}
