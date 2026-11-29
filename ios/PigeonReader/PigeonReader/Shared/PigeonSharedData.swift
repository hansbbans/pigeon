import Foundation

nonisolated enum PigeonSharedData {
	static let appGroup = "group.com.hans.pigeon.reader"
	static let widgetSnapshotKey = "pigeon.widget.snapshot.v1"
	static let pendingFeedURLKey = "pigeon.pending-feed-url.v1"

	static var defaults: UserDefaults {
		UserDefaults(suiteName: appGroup) ?? .standard
	}
}

nonisolated struct PigeonWidgetArticle: Codable, Equatable, Identifiable, Sendable {
	let id: String
	let title: String
	let source: String
	let receivedAt: Date
	let deepLink: URL
}

nonisolated struct PigeonWidgetSnapshot: Codable, Equatable, Sendable {
	let generatedAt: Date
	let unreadCount: Int
	let starredCount: Int
	let recent: [PigeonWidgetArticle]
	let forYou: [PigeonWidgetArticle]

	static let empty = Self(generatedAt: .distantPast, unreadCount: 0, starredCount: 0, recent: [], forYou: [])

	static func load() -> Self {
		guard let data = PigeonSharedData.defaults.data(forKey: PigeonSharedData.widgetSnapshotKey),
			let value = try? JSONDecoder().decode(Self.self, from: data) else { return .empty }
		return value
	}

	func save() {
		guard let data = try? JSONEncoder().encode(self) else { return }
		PigeonSharedData.defaults.set(data, forKey: PigeonSharedData.widgetSnapshotKey)
	}
}

extension URL {
	nonisolated var isSafeWebURL: Bool {
		guard let scheme = scheme?.lowercased(), scheme == "http" || scheme == "https" else {
			return false
		}
		return host != nil
	}

	nonisolated var safeWebURL: URL? {
		isSafeWebURL ? self : nil
	}
}

nonisolated enum PendingFeedStore {
	static func save(_ url: URL, defaults: UserDefaults = PigeonSharedData.defaults) {
		guard url.isSafeWebURL else { return }
		defaults.set(url.absoluteString, forKey: PigeonSharedData.pendingFeedURLKey)
	}

	static func consume(defaults: UserDefaults = PigeonSharedData.defaults) -> URL? {
		guard let raw = defaults.string(forKey: PigeonSharedData.pendingFeedURLKey) else { return nil }
		defaults.removeObject(forKey: PigeonSharedData.pendingFeedURLKey)
		return URL(string: raw)
	}

	@discardableResult
	static func remove(
		matching url: URL,
		defaults: UserDefaults = PigeonSharedData.defaults,
	) -> Bool {
		guard defaults.string(forKey: PigeonSharedData.pendingFeedURLKey) == url.absoluteString else {
			return false
		}
		defaults.removeObject(forKey: PigeonSharedData.pendingFeedURLKey)
		return true
	}
}
