import Foundation

nonisolated enum ReaderSidebarCoordinateSpace {
	static let name = "reader-sidebar-coordinate-space"
}

nonisolated enum ReaderSidebarAccessibility {
	static let sidebar = "reader-sidebar"
	/// The Feeds label: a drop target that takes a feed out of its folders.
	static let feedsGroup = "reader-sidebar-feeds-group"

	static func item(_ id: String) -> String {
		"reader-sidebar-item-\(id)"
	}

	static func folderToggle(_ id: String) -> String {
		"reader-sidebar-folder-toggle-\(id)"
	}
}
