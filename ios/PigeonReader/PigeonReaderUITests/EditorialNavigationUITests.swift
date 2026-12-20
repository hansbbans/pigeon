import XCTest

@MainActor
final class EditorialNavigationUITests: XCTestCase {
	private let app = XCUIApplication()

	private func launch(look: String) {
		continueAfterFailure = false
		app.launchEnvironment["PIGEON_UI_TEST_LOOK"] = look
		app.launchArguments = ["-reader-sample-data", "-reader-reset-reader-state", "-reader-show-sidebar"]
		app.launchWithoutAnimations()
	}

	private func element(_ id: String) -> XCUIElement {
		app.descendants(matching: .any)[id].firstMatch
	}

	func testCardsEditionOpensReaderAndFollowSheet() throws {
		try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "Exercises the compact home stack")
		launch(look: "cards")
		XCTAssertTrue(element("editorial-edition").waitForExistence(timeout: 12))
		XCTAssertTrue(element("editorial-stories").exists)
		XCTAssertTrue(element("editorial-links").exists)
		element("editorial-edition").tap()
		let lead = element("edition-article-preview-1")
		XCTAssertTrue(lead.waitForExistence(timeout: 8))
		lead.tap()
		XCTAssertTrue(element("article-whats-new").waitForExistence(timeout: 8))
		element("article-whats-new").tap()
		XCTAssertTrue(app.staticTexts["The new edition is available today."].waitForExistence(timeout: 5))
		app.buttons["article-reader-more"].tap()
		app.buttons["article-follow-story"].tap()
		XCTAssertTrue(element("confirm-follow-story").waitForExistence(timeout: 5))
		element("confirm-follow-story").tap()
		XCTAssertTrue(element("confirm-follow-story").waitForNonExistence(timeout: 5))
		let back = app.navigationBars["Dense Discovery"].buttons["BackButton"].firstMatch
		XCTAssertTrue(back.waitForExistence(timeout: 5))
		back.tap()
		XCTAssertTrue(lead.waitForExistence(timeout: 5))
	}

	func testLibraryShowsLinksAndStoryTimeline() throws {
		try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "Exercises the compact library stack")
		launch(look: "reeder")
		XCTAssertTrue(element("editorial-links").waitForExistence(timeout: 12))
		XCTAssertTrue(element("editorial-edition").exists)
		element("editorial-links").tap()
		XCTAssertTrue(app.staticTexts["Designing a better reading experience"].waitForExistence(timeout: 5))
		app.buttons["Close"].tap()
		element("editorial-stories").tap()
		let story = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "The future of reading")).firstMatch
		XCTAssertTrue(story.waitForExistence(timeout: 5))
		story.tap()
		XCTAssertTrue(app.staticTexts["Open Questions"].waitForExistence(timeout: 5))
		let caughtUp = app.buttons["Mark Caught Up"]
		XCTAssertTrue(caughtUp.isEnabled)
		caughtUp.tap()
		XCTAssertTrue(caughtUp.wait(for: \.isEnabled, toEqual: false, timeout: 5))
	}
}
