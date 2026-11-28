import Foundation

nonisolated struct ReaderNavigationState: Codable, Equatable, Sendable {
	var items: [ReaderNavigationItem]
	var expandedFolderIDs: Set<String>

	init(items: [ReaderNavigationItem] = [], expandedFolderIDs: Set<String> = []) {
		self.items = items
		self.expandedFolderIDs = expandedFolderIDs
	}

	private enum CodingKeys: String, CodingKey {
		case items
		case expandedFolderIDs
	}

	init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		items = Self.addingMissingLastSevenDaysSection(
			Self.addingMissingSavedSection(try container.decode([ReaderNavigationItem].self, forKey: .items)),
		)
		expandedFolderIDs = try container.decode(Set<String>.self, forKey: .expandedFolderIDs)
	}

	/// Navigation cached by builds before Read It Later has no saved row. Add it
	/// below Starred so the section shows before the next navigation load.
	static func addingMissingSavedSection(_ items: [ReaderNavigationItem]) -> [ReaderNavigationItem] {
		addingMissingSection(.saved, after: .starred, to: items)
	}

	/// Navigation cached by builds before Last 7 Days has no row for it. Add
	/// it right after Today, with no count until the next navigation load.
	static func addingMissingLastSevenDaysSection(_ items: [ReaderNavigationItem]) -> [ReaderNavigationItem] {
		addingMissingSection(.lastSevenDays, after: .today, to: items)
	}

	private static func addingMissingSection(
		_ section: ReaderSection,
		after anchor: ReaderSection,
		to items: [ReaderNavigationItem],
	) -> [ReaderNavigationItem] {
		// Real navigation always carries every smart section; partial lists are
		// deliberate (tests, fixtures) and stay as they are.
		let sections = Set(items.compactMap(\.smartSection))
		guard sections.isSuperset(of: [.forYou, .unread, .starred, .today]),
			sections.contains(section) == false,
			let anchorIndex = items.lastIndex(where: { $0.smartSection == anchor }) else {
			return items
		}
		var result = items
		result.insert(.smart(section), at: anchorIndex + 1)
		return result
	}

	static var initial: Self {
		Self(items: ReaderSection.allCases.map { ReaderNavigationItem.smart($0) })
	}

	var smartItems: [ReaderNavigationItem] {
		items.filter { $0.kind == .smart }
	}

	var folderItems: [ReaderNavigationItem] {
		items.filter { $0.kind == .folder }
	}

	var uncategorizedFeedItems: [ReaderNavigationItem] {
		items.filter { $0.kind == .feed && $0.parentID == nil }
	}

	func children(of folderID: String) -> [ReaderNavigationItem] {
		items.filter { $0.kind == .feed && $0.parentID == folderID }
	}

	func item(withID id: String) -> ReaderNavigationItem? {
		items.first { $0.id == id }
	}

	func replacingCount(for itemID: String, with count: Int) -> Self {
		var copy = self
		copy.items = items.map { item in
			guard item.id == itemID || (item.kind == .feed || item.kind == .folder) && item.streamID == itemID else {
				return item
			}
			return item.replacingUnreadCount(count)
		}
		return copy
	}

	func replacingCounts(_ counts: [String: Int]) -> Self {
		var copy = self
		copy.items = items.map { item in
			guard let count = counts[item.id] ?? counts[item.streamID] else {
				return item
			}
			return item.replacingUnreadCount(count)
		}
		return copy
	}

	mutating func toggleFolder(_ folderID: String) {
		if expandedFolderIDs.contains(folderID) {
			expandedFolderIDs.remove(folderID)
		} else if folderItems.contains(where: { $0.id == folderID }) {
			expandedFolderIDs.insert(folderID)
		}
	}

	mutating func expandFolder(_ folderID: String) {
		if folderItems.contains(where: { $0.id == folderID }) {
			expandedFolderIDs.insert(folderID)
		}
	}

	mutating func preserveExpansion(from previous: Self) {
		expandedFolderIDs = previous.expandedFolderIDs.intersection(Set(folderItems.map(\.id)))
	}
}
