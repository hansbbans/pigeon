import SwiftUI

/// Which of Reeder's three columns a regular-width window shows.
///
/// Library (ideal 280pt), list (ideal 340pt) and story need about 1100pt: an
/// iPad mini in landscape (1133pt) tiles all three. A narrower window (an iPad
/// mini in portrait at 744pt, an 11-inch at 834pt, a 13-inch at 1032pt) left
/// the story a sliver beside the library and the list, so it shows one thing
/// at a time, the way Mail does in portrait: the list until a story opens,
/// then the story across the window. The sidebar button brings the list back
/// over the story, and the library over the list.
nonisolated enum ReaderSplitLayout {
	static let minimumWidthForThreeColumns: CGFloat = 1100

	static func fitsThreeColumns(windowWidth: CGFloat) -> Bool {
		windowWidth >= minimumWidthForThreeColumns
	}

	/// The columns for a window that opens, rotates or is resized across the
	/// threshold.
	static func columnVisibility(fitsThreeColumns: Bool, isReadingStory: Bool) -> NavigationSplitViewVisibility {
		if fitsThreeColumns { return .all }
		return isReadingStory ? .detailOnly : .doubleColumn
	}

	/// A list chosen in a narrow window replaces whatever covered it: the
	/// library it was chosen from, or the story it was opened over.
	static func columnVisibilityAfterChoosingList(
		_ visibility: NavigationSplitViewVisibility,
		fitsThreeColumns: Bool,
	) -> NavigationSplitViewVisibility {
		fitsThreeColumns ? visibility : .doubleColumn
	}

	/// A story opened in a narrow window takes the window.
	static func columnVisibilityAfterOpeningStory(
		_ visibility: NavigationSplitViewVisibility,
		fitsThreeColumns: Bool,
	) -> NavigationSplitViewVisibility {
		fitsThreeColumns ? visibility : .detailOnly
	}
}
