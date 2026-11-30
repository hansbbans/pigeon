import SwiftUI
import Testing
@testable import PigeonReader

struct ReaderSplitLayoutTests {
	@Test(arguments: [
		(744.0, false), // iPad mini, portrait
		(834.0, false), // iPad Pro 11-inch, portrait
		(1032.0, false), // iPad Pro 13-inch, portrait
		(1133.0, true), // iPad mini, landscape
		(1194.0, true), // iPad Pro 11-inch, landscape
		(1376.0, true), // iPad Pro 13-inch, landscape
	])
	func threeColumnsNeedRoomForAStoryColumn(width: Double, fits: Bool) {
		#expect(ReaderSplitLayout.fitsThreeColumns(windowWidth: width) == fits)
	}

	@Test func aWideWindowTilesAllThreeColumns() {
		#expect(ReaderSplitLayout.columnVisibility(fitsThreeColumns: true, isReadingStory: false) == .all)
		#expect(ReaderSplitLayout.columnVisibility(fitsThreeColumns: true, isReadingStory: true) == .all)
	}

	@Test func aNarrowWindowShowsTheListOrTheStory() {
		#expect(ReaderSplitLayout.columnVisibility(fitsThreeColumns: false, isReadingStory: false) == .doubleColumn)
		#expect(ReaderSplitLayout.columnVisibility(fitsThreeColumns: false, isReadingStory: true) == .detailOnly)
	}

	@Test(arguments: [NavigationSplitViewVisibility.all, .doubleColumn, .detailOnly])
	func choosingAListShowsItInANarrowWindow(from visibility: NavigationSplitViewVisibility) {
		#expect(ReaderSplitLayout.columnVisibilityAfterChoosingList(visibility, fitsThreeColumns: false) == .doubleColumn)
		#expect(ReaderSplitLayout.columnVisibilityAfterChoosingList(visibility, fitsThreeColumns: true) == visibility)
	}

	@Test(arguments: [NavigationSplitViewVisibility.all, .doubleColumn, .detailOnly])
	func openingAStoryGivesItANarrowWindow(from visibility: NavigationSplitViewVisibility) {
		#expect(ReaderSplitLayout.columnVisibilityAfterOpeningStory(visibility, fitsThreeColumns: false) == .detailOnly)
		#expect(ReaderSplitLayout.columnVisibilityAfterOpeningStory(visibility, fitsThreeColumns: true) == visibility)
	}
}
