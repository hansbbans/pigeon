import SwiftUI
import Testing
@testable import PigeonReader

struct ReaderSplitLayoutTests {
	@Test(arguments: [
		(744.0, false), // iPad mini, portrait
		(834.0, false), // iPad Pro 11-inch, portrait
		(956.0, false), // iPhone Pro Max, landscape
		(1032.0, false), // iPad Pro 13-inch, portrait
		(1133.0, true), // iPad mini, landscape
		(1194.0, true), // iPad Pro 11-inch, landscape
		(1376.0, true), // iPad Pro 13-inch, landscape
	])
	func threeColumnsNeedRoomForAStoryColumn(width: Double, fits: Bool) {
		#expect(ReaderSplitLayout.fitsThreeColumns(windowWidth: width) == fits)
	}

	@Test(arguments: [nil, false] as [Bool?])
	func aWindowThatOpensOrWidensTilesAllThreeColumns(previouslyFit: Bool?) {
		for isReadingStory in [false, true] {
			#expect(
				ReaderSplitLayout.columnVisibility(
					current: .detailOnly,
					fitsThreeColumns: true,
					previouslyFit: previouslyFit,
					isReadingStory: isReadingStory,
				) == .all
			)
		}
	}

	@Test(arguments: [NavigationSplitViewVisibility.all, .doubleColumn, .detailOnly])
	func aWideWindowKeepsWhatTheSidebarButtonLeft(current: NavigationSplitViewVisibility) {
		#expect(
			ReaderSplitLayout.columnVisibility(
				current: current,
				fitsThreeColumns: true,
				previouslyFit: true,
				isReadingStory: true,
			) == current
		)
	}

	@Test(arguments: [NavigationSplitViewVisibility.all, .doubleColumn, .detailOnly], [nil, false, true] as [Bool?])
	func aNarrowWindowShowsTheOpenStoryOrElseTheList(current: NavigationSplitViewVisibility, previouslyFit: Bool?) {
		#expect(
			ReaderSplitLayout.columnVisibility(
				current: current,
				fitsThreeColumns: false,
				previouslyFit: previouslyFit,
				isReadingStory: true,
			) == .detailOnly
		)
		#expect(
			ReaderSplitLayout.columnVisibility(
				current: current,
				fitsThreeColumns: false,
				previouslyFit: previouslyFit,
				isReadingStory: false,
			) == .doubleColumn
		)
	}
}
