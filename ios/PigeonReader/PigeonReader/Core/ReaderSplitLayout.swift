import SwiftUI

/// Which of Reeder's three columns a regular-width window shows.
///
/// Library (ideal 280pt), list (ideal 340pt) and story need about 1100pt: an
/// iPad mini in landscape (1133pt) tiles all three. A narrower window (any
/// iPad in portrait, 744 to 1032pt, or a large iPhone in landscape) left the
/// story a sliver beside the library and the list, so it shows one thing at a
/// time, the way Mail does in portrait: the list until a story opens, then the
/// story across the window. The sidebar button brings the list back over the
/// story, and the library over the list.
nonisolated enum ReaderSplitLayout {
	static let minimumWidthForThreeColumns: CGFloat = 1100

	static func fitsThreeColumns(windowWidth: CGFloat) -> Bool {
		windowWidth >= minimumWidthForThreeColumns
	}

	/// The columns after the window's width, the open story or a choice
	/// changed. A wide window tiles all three when it opens or widens and
	/// otherwise keeps what the sidebar button left. A narrow window shows the
	/// open story, or else the list, closing whatever covered it.
	/// `previouslyFit` is nil the first time.
	static func columnVisibility(
		current: NavigationSplitViewVisibility,
		fitsThreeColumns: Bool,
		previouslyFit: Bool?,
		isReadingStory: Bool,
	) -> NavigationSplitViewVisibility {
		if fitsThreeColumns {
			return previouslyFit == true ? current : .all
		}
		return isReadingStory ? .detailOnly : .doubleColumn
	}
}
