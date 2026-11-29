import Foundation

enum ReaderModeIdentity {
	static func aliases(
		for feedID: String,
		navigationItems: [ReaderNavigationItem],
		subscriptions: [FeedSubscription] = [],
	) -> [String] {
		var seen = Set<String>()
		var aliases: [String] = []

		func append(_ value: String?) {
			guard let value else {
				return
			}
			let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
			guard trimmed.isEmpty == false, seen.insert(trimmed).inserted else {
				return
			}
			aliases.append(trimmed)
		}

		append(feedID)

		for item in navigationItems where item.kind == .feed {
			guard itemMatches(item, feedID: feedID) else {
				continue
			}
			append(item.streamID)
			append(item.feedKey)
		}

		for subscription in subscriptions {
			guard subscription.id == feedID || subscription.feedKey == feedID else {
				continue
			}
			append(subscription.id)
			append(subscription.feedKey)
		}

		return aliases
	}

	private static func itemMatches(_ item: ReaderNavigationItem, feedID: String) -> Bool {
		item.id == feedID
			|| item.streamID == feedID
			|| item.feedKey == feedID
			|| item.id.hasPrefix("\(feedID)::")
	}
}

struct ReaderModeStore {
	static let defaultArticleViewKey = "pigeon.reader.default-article-view.v1"

	private let defaults: UserDefaults
	private let keyPrefix = "pigeon.reader.mode."

	init(defaults: UserDefaults = .standard) {
		self.defaults = defaults
	}

	var defaultArticleView: ReaderMode {
		guard let rawValue = defaults.string(forKey: Self.defaultArticleViewKey),
			let mode = ReaderMode(rawValue: rawValue),
			ReaderMode.defaultArticleViewChoices.contains(mode) else {
			return .feedContent
		}
		return mode
	}

	func setDefaultArticleView(_ mode: ReaderMode) {
		let normalizedMode = ReaderMode.defaultArticleViewChoices.contains(mode) ? mode : .feedContent
		defaults.set(normalizedMode.rawValue, forKey: Self.defaultArticleViewKey)
	}

	func mode(for feedID: String, session: PigeonSession? = nil) -> ReaderMode {
		mode(for: [feedID], session: session)
	}

	func mode(for feedIDs: [String], session: PigeonSession? = nil) -> ReaderMode {
		storedMode(for: feedIDs, session: session) ?? defaultArticleView
	}

	func storedMode(for feedIDs: [String], session: PigeonSession? = nil) -> ReaderMode? {
		for feedID in uniqueFeedIDs(feedIDs) {
			if let rawValue = defaults.string(forKey: key(for: feedID, session: session)),
				let stored = ReaderMode(rawValue: rawValue) {
				return stored
			}
		}
		return nil
	}

	func setMode(_ mode: ReaderMode, for feedID: String, session: PigeonSession? = nil) {
		setMode(mode, for: [feedID], session: session)
	}

	func setMode(_ mode: ReaderMode, for feedIDs: [String], session: PigeonSession? = nil) {
		for feedID in uniqueFeedIDs(feedIDs) {
			defaults.set(mode.rawValue, forKey: key(for: feedID, session: session))
		}
	}

	private func uniqueFeedIDs(_ feedIDs: [String]) -> [String] {
		var seen = Set<String>()
		var unique: [String] = []
		for feedID in feedIDs {
			let trimmed = feedID.trimmingCharacters(in: .whitespacesAndNewlines)
			guard trimmed.isEmpty == false, seen.insert(trimmed).inserted else {
				continue
			}
			unique.append(trimmed)
		}
		return unique
	}

	private func key(for feedID: String, session: PigeonSession?) -> String {
		if let session {
			return keyPrefix + session.storageIdentity + "." + feedID
		}
		return keyPrefix + feedID
	}
}
