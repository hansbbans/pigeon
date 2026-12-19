import SwiftUI

struct ReadingMonitorID: Equatable {
	let articleID: String
	let isActive: Bool

	static func isVisible(
		scenePhase: ScenePhase, isEditorial: Bool, column: NavigationSplitViewColumn, citation: EditorialArticle?,
	) -> Bool {
		scenePhase == .active && citation == nil && (isEditorial || column != .sidebar)
	}
}
