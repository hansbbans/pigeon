import XCTest

extension XCUIApplication {
	/// Launches with UIKit and SwiftUI animations off so XCTest does not wait
	/// for transitions to settle. Motion tests keep animations and call launch().
	func launchWithoutAnimations() {
		if launchArguments.contains("-reader-disable-animations") == false {
			launchArguments.append("-reader-disable-animations")
		}
		launch()
	}
}

@MainActor
final class PigeonReaderUITests: XCTestCase {
	private var app: XCUIApplication!

	private var articleList: XCUIElement {
		app.collectionViews.matching(NSPredicate(format: "identifier BEGINSWITH %@", "collection-pane-")).firstMatch
	}

	override func setUp() async throws {
		continueAfterFailure = false
		app = XCUIApplication()
		// These tests exercise the library list; PigeonHomeTilesUITests covers the tile home.
		app.launchEnvironment["PIGEON_UI_TEST_HOME"] = "list"
		// Each test launches once. Tests that need another fixture replace or
		// extend these arguments; the rest call launchShowingArticle().
		app.launchArguments = [
			"-reader-sample-data",
			"-reader-show-article",
			"-reader-reset-reader-state",
		]
	}

	private func launchShowingArticle() {
		app.launchWithoutAnimations()
		XCTAssertTrue(app.staticTexts["Designing calmer tools for people who read every day"].waitForExistence(timeout: 15))
	}

	override func tearDown() async throws {
		if (testRun?.failureCount ?? 0) > 0 {
			let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
			screenshot.name = "Reader failure"
			screenshot.lifetime = .keepAlways
			add(screenshot)
			if app.state == .runningForeground {
				let hierarchy = XCTAttachment(string: app.debugDescription)
				hierarchy.name = "Reader accessibility hierarchy"
				hierarchy.lifetime = .keepAlways
				add(hierarchy)
			}
		}
	}

	func testTodayLoadsWithoutRefreshAndShowsLiveUnreadCount() throws {
		app.launchArguments = [
			"-reader-sample-data",
			"-reader-today-data",
			"-reader-reset-reader-state",
		]
		app.launchWithoutAnimations()

		let list = articleList
		XCTAssertTrue(list.waitForExistence(timeout: 10))
		XCTAssertTrue(app.navigationBars["Today (2)"].waitForExistence(timeout: 5))
		XCTAssertFalse(app.staticTexts["Loading stories"].exists)
		let firstStory = app.buttons.containing(NSPredicate(
			format: "label CONTAINS %@",
			"Designing calmer tools for people who read every day",
		)).firstMatch
		XCTAssertTrue(firstStory.waitForExistence(timeout: 5))
		attachScreenshot(named: "today-loaded-unread-count")

		firstStory.press(forDuration: 1)
		let markRead = app.buttons["Mark Read"]
		XCTAssertTrue(markRead.waitForExistence(timeout: 5))
		markRead.tap()
		XCTAssertTrue(app.navigationBars["Today (1)"].waitForExistence(timeout: 5))

		let more = app.buttons["article-list-more"]
		XCTAssertTrue(more.waitForExistence(timeout: 5))
		more.tap()
		let readActions = app.buttons["Read actions"]
		XCTAssertTrue(readActions.waitForExistence(timeout: 5))
		readActions.tap()
		let markAll = app.buttons["Mark All as Read"]
		XCTAssertTrue(markAll.waitForExistence(timeout: 5))
		markAll.tap()
		XCTAssertTrue(app.navigationBars["Today (0)"].waitForExistence(timeout: 5))
		XCTAssertFalse(app.staticTexts["Loading stories"].exists)
		attachScreenshot(named: "today-zero-unread-count")
	}

	func testLinkedImageAndExistingLinkChoice() throws {
		launchShowingArticle()
		try tapLinkedImage()
		attachScreenshot(named: "linked-image-dialog")

		XCTAssertTrue(app.buttons["View image"].waitForExistence(timeout: 5))
		XCTAssertTrue(app.buttons["Open link"].exists)
		app.buttons["Open link"].tap()
		XCTAssertTrue(app.buttons["Open in Browser"].waitForExistence(timeout: 5))
		XCTAssertTrue(app.buttons["Read It Later"].exists)
		attachScreenshot(named: "linked-image-link-choice")
	}

	func testFolderMarkAllReadClearsEveryFeedBadge() throws {
		app.launchArguments = [
			"-reader-sample-data", "-reader-folder-read-data",
			"-reader-show-sidebar", "-reader-reset-reader-state",
		]
		app.launchWithoutAnimations()

		let firstFeed = app.buttons["Dense Discovery"]
		let secondFeed = app.buttons["Marginal Revolution"]
		let unrelatedFeed = app.buttons["Stratechery"]
		XCTAssertTrue(revealSidebar(containing: firstFeed))
		XCTAssertEqual(firstFeed.value as? String, "1 unread")
		XCTAssertEqual(secondFeed.value as? String, "1 unread")
		XCTAssertEqual(sidebarValue(of: unrelatedFeed), "1 unread")
		attachScreenshot(named: "folder-feed-badges-before-mark-all")

		app.staticTexts["Design"].tap()
		XCTAssertTrue(app.navigationBars["Design"].firstMatch.waitForExistence(timeout: 5))
		XCTAssertTrue(app.staticTexts["Designing calmer tools for people who read every day"].waitForExistence(timeout: 5))
		let more = app.buttons["article-list-more"]
		XCTAssertTrue(more.waitForExistence(timeout: 5))
		more.tap()
		let readActions = app.buttons["Read actions"]
		XCTAssertTrue(readActions.waitForExistence(timeout: 5))
		readActions.tap()
		let markAll = app.buttons["Mark All as Read"]
		XCTAssertTrue(markAll.waitForExistence(timeout: 5))
		markAll.tap()

		if firstFeed.exists == false, app.buttons["Show Sidebar"].exists {
			app.buttons["Show Sidebar"].tap()
		}
		XCTAssertTrue(revealSidebar(containing: firstFeed))
		let cleared = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "0 unread"), object: firstFeed)
		XCTAssertEqual(XCTWaiter.wait(for: [cleared], timeout: 5), .completed)
		attachScreenshot(named: "folder-feed-badges-after-mark-all")
		XCTAssertEqual(firstFeed.value as? String, "0 unread")
		XCTAssertEqual(secondFeed.value as? String, "0 unread")
		XCTAssertEqual(sidebarValue(of: unrelatedFeed), "1 unread")
	}

	func testFolderListsStoriesByFeedByDefault() throws {
		app.launchArguments = [
			"-reader-sample-data", "-reader-folder-read-data",
			"-reader-show-sidebar", "-reader-reset-reader-state",
		]
		app.launchWithoutAnimations()

		let folder = app.staticTexts["Design"]
		XCTAssertTrue(revealSidebar(containing: folder))
		folder.tap()
		XCTAssertTrue(app.navigationBars["Design"].firstMatch.waitForExistence(timeout: 5))
		// Both feeds' stories arrive (the second on the next page), each under its feed's label.
		let firstLabel = app.descendants(matching: .any)["article-feed-section-feed/1"]
		let secondLabel = app.descendants(matching: .any)["article-feed-section-feed/2"]
		XCTAssertTrue(firstLabel.waitForExistence(timeout: 10))
		XCTAssertTrue(secondLabel.waitForExistence(timeout: 10))
		XCTAssertLessThan(firstLabel.frame.minY, secondLabel.frame.minY)
		attachScreenshot(named: "folder-by-feed")
	}

	func testFeedMarkReadShowsProgressWhileCompleting() throws {
		try verifyMarkAllReadProgress(isFeed: true)
	}

	func testFolderMarkReadShowsProgressAfterMenuCloses() throws {
		try verifyMarkAllReadProgress(isFeed: false)
	}

	private func verifyMarkAllReadProgress(isFeed: Bool) throws {
		app.launchArguments = [
			"-reader-sample-data", "-reader-folder-read-data", "-reader-mark-read-progress-fixture",
			"-reader-show-sidebar", "-reader-reset-reader-state",
		]
		app.launchWithoutAnimations()
		let feed = app.buttons["Dense Discovery"]
		XCTAssertTrue(revealSidebar(containing: feed))
		if isFeed { feed.tap() } else { app.staticTexts["Design"].tap() }
		XCTAssertTrue(app.navigationBars[isFeed ? "Dense Discovery" : "Design"].firstMatch.waitForExistence(timeout: 5))
		XCTAssertTrue(app.staticTexts["Designing calmer tools for people who read every day"].waitForExistence(timeout: 8))
		XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "pigeon://ui-test/hold-mark-read")))
		if isFeed {
			app.buttons["article-list-mark-read"].tap()
		} else {
			app.buttons["article-list-more"].tap()
			app.buttons["Read actions"].tap()
			app.buttons["Mark All as Read"].tap()
		}
		let progress = app.descendants(matching: .any)["article-list-mark-read-progress"].firstMatch
		XCTAssertTrue(progress.waitForExistence(timeout: 2))
		if isFeed { XCTAssertFalse(app.buttons["article-list-mark-read"].isEnabled) }
		attachScreenshot(named: isFeed ? "feed-mark-read-pending" : "folder-mark-read-pending")
		XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "pigeon://ui-test/complete-mark-read")))
		XCTAssertTrue(progress.waitForNonExistence(timeout: 15))
		XCTAssertTrue(revealSidebar(containing: feed))
		XCTAssertEqual(feed.value as? String, "0 unread")
	}

	func testFeedMarkReadIsAvailableInNavigationAndCanBeUndone() throws {
		app.launchArguments = [
			"-reader-sample-data", "-reader-folder-read-data",
			"-reader-show-sidebar", "-reader-reset-reader-state",
		]
		app.launchWithoutAnimations()

		let feed = app.buttons["Dense Discovery"]
		XCTAssertTrue(revealSidebar(containing: feed))
		XCTAssertEqual(feed.value as? String, "1 unread")
		let unread = app.descendants(matching: .any)["reader-sidebar-item-unread"].firstMatch
		// This fixture also includes an unread YouTube story outside these feeds.
		XCTAssertEqual(unread.value as? String, "4 unread")
		feed.tap()
		XCTAssertTrue(app.navigationBars["Dense Discovery"].waitForExistence(timeout: 5))
		XCTAssertTrue(app.staticTexts["Designing calmer tools for people who read every day"].waitForExistence(timeout: 5))
		let markRead = app.buttons["article-list-mark-read"]
		XCTAssertTrue(markRead.waitForExistence(timeout: 5))
		XCTAssertTrue(markRead.isHittable)
		XCTAssertTrue(markRead.isEnabled)
		attachScreenshot(named: "feed-direct-mark-read")
		markRead.tap()
		let disabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == false"), object: markRead)
		XCTAssertEqual(XCTWaiter.wait(for: [disabled], timeout: 5), .completed)
		XCTAssertTrue(app.staticTexts["No unread stories"].waitForExistence(timeout: 5))
		XCTAssertTrue(revealSidebar(containing: feed))
		XCTAssertEqual(unread.value as? String, "3 unread")
		feed.tap()

		app.buttons["article-list-more"].tap()
		app.buttons["Read actions"].tap()
		let undo = app.buttons["Undo Mark All as Read"]
		XCTAssertTrue(undo.waitForExistence(timeout: 5))
		undo.tap()
		let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: markRead)
		XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 5), .completed)
		XCTAssertTrue(app.staticTexts["Designing calmer tools for people who read every day"].waitForExistence(timeout: 5))
		XCTAssertTrue(revealSidebar(containing: feed))
		XCTAssertEqual(unread.value as? String, "4 unread")
		feed.tap()
		markRead.tap()

		XCTAssertTrue(revealSidebar(containing: feed))
		XCTAssertEqual(feed.value as? String, "0 unread")
		XCTAssertEqual(app.buttons["Marginal Revolution"].value as? String, "1 unread")
		XCTAssertEqual(unread.value as? String, "3 unread")
		XCTAssertEqual(sidebarValue(of: app.buttons["Stratechery"]), "1 unread")
		attachScreenshot(named: "feed-direct-mark-read-updated-counts")
	}

	func testLinkedImageOpensZoomViewer() throws {
		launchShowingArticle()
		try tapLinkedImage()
		app.buttons["View image"].tap()
		XCTAssertTrue(app.navigationBars["Article image"].waitForExistence(timeout: 5))
		attachScreenshot(named: "linked-image-zoom")
	}

	func testImageViewerZoomAndCloseAreAvailableWithoutGestures() throws {
		app.launchArguments += ["-reader-image-fixture"]
		app.launchWithoutAnimations()
		try tapLinkedImage()
		app.buttons["View image"].tap()
		let close = app.buttons["image-viewer-close"]
		XCTAssertTrue(close.waitForExistence(timeout: 5))
		let zoomIn = app.buttons["image-viewer-zoom-in"]
		XCTAssertTrue(zoomIn.waitForExistence(timeout: 5))
		zoomIn.tap()
		let reset = app.buttons["image-viewer-reset-zoom"]
		let zoomed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: reset)
		XCTAssertEqual(XCTWaiter.wait(for: [zoomed], timeout: 5), .completed)
		app.swipeDown()
		XCTAssertTrue(close.exists, "Panning a zoomed image must keep the viewer open")
		reset.tap()
		close.tap()
		XCTAssertTrue(app.scrollViews["article-reader-scroll-view"].waitForExistence(timeout: 5))
	}

	func testImageViewerDoubleTapZoomsAndFittedImageCanDismissDownward() throws {
		app.launchArguments += ["-reader-image-fixture"]
		app.launchWithoutAnimations()
		try tapLinkedImage()
		app.buttons["View image"].tap()
		let image = app.descendants(matching: .any)["image-viewer-image"]
		XCTAssertTrue(image.waitForExistence(timeout: 5))
		image.doubleTap()
		let reset = app.buttons["image-viewer-reset-zoom"]
		let zoomed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: reset)
		XCTAssertEqual(XCTWaiter.wait(for: [zoomed], timeout: 5), .completed)
		reset.tap()
		let fitted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == false"), object: reset)
		XCTAssertEqual(XCTWaiter.wait(for: [fitted], timeout: 5), .completed)
		image.swipeDown()
		let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.buttons["image-viewer-close"])
		XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 5), .completed)
	}

	func testNormalLinkUsesExistingLinkChoice() throws {
		launchShowingArticle()
		try tapNormalLink()
		attachScreenshot(named: "normal-link-choice")
		XCTAssertTrue(app.buttons["Open in Browser"].waitForExistence(timeout: 5))
		XCTAssertTrue(app.buttons["Read It Later"].exists)
	}

	func testModeMenuWebsiteAndBackToFeedContent() throws {
		launchShowingArticle()
		let mode = app.buttons["Feed Content"]
		XCTAssertTrue(mode.waitForExistence(timeout: 5))
		mode.tap()
		app.buttons["Website"].tap()
		XCTAssertTrue(app.buttons["Website"].waitForExistence(timeout: 10))
		attachScreenshot(named: "website-mode")

		app.buttons["Website"].tap()
		app.buttons["Feed Content"].tap()
		XCTAssertTrue(app.buttons["Feed Content"].waitForExistence(timeout: 5))
		attachScreenshot(named: "feed-content-after-website")
	}

	func testDefaultArticleViewSettingOffersOnlyFeedContentAndReaderView() throws {
		openSettings()
		let picker = app.descendants(matching: .any)["default-article-view-picker"]
		for _ in 0..<6 {
			if picker.exists { break }
			app.swipeUp()
		}
		XCTAssertTrue(picker.waitForExistence(timeout: 5))
		XCTAssertTrue(picker.label.contains("Feed Content"))

		picker.tap()
		XCTAssertTrue(app.buttons["Feed Content"].waitForExistence(timeout: 5))
		XCTAssertTrue(app.buttons["Reader View"].exists)
		XCTAssertFalse(app.buttons["Website"].exists)

		app.buttons["Reader View"].tap()
		XCTAssertTrue(picker.waitForExistence(timeout: 5))
		XCTAssertTrue(picker.label.contains("Reader View"))
	}

	func testReaderViewSuccess() throws {
		app.launchArguments = [
			"-reader-sample-data",
			"-reader-show-article",
			"-reader-reset-reader-state",
			"-reader-reader-success",
		]
		app.launchWithoutAnimations()
		XCTAssertTrue(app.staticTexts["Designing calmer tools for people who read every day"].waitForExistence(timeout: 15))
		app.buttons["Feed Content"].tap()
		app.buttons["Reader View"].tap()
		XCTAssertTrue(app.otherElements["reader-view-loaded-content"].waitForExistence(timeout: 30))
		XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 5))
		XCTAssertFalse(app.staticTexts["Preparing Reader View"].exists)
		XCTAssertFalse(app.staticTexts["Reader View unavailable"].exists)
		attachScreenshot(named: "reader-view-success")
	}

	func testUnreadSmartViewShowsItsCountAndOnlyUnreadStories() throws {
		app.launchArguments = [
			"-reader-sample-data",
			"-reader-show-sidebar",
			"-reader-reset-reader-state",
		]
		app.launchWithoutAnimations()

		let unread = app.descendants(matching: .any)["reader-sidebar-item-unread"].firstMatch
		if unread.waitForExistence(timeout: 2) == false {
			let showSidebar = app.navigationBars.buttons.firstMatch
			XCTAssertTrue(showSidebar.waitForExistence(timeout: 5))
			showSidebar.tap()
		}
		XCTAssertTrue(unread.waitForExistence(timeout: 10))
		XCTAssertEqual(unread.value as? String, "3 unread")
		unread.tap()

		XCTAssertTrue(app.navigationBars["Unread"].waitForExistence(timeout: 5))
		XCTAssertTrue(app.staticTexts["Designing calmer tools for people who read every day"].waitForExistence(timeout: 5))
		XCTAssertTrue(app.staticTexts["A short note on cities, attention, and useful density"].exists)
		XCTAssertTrue(app.staticTexts["A practical guide to making better videos"].exists)
		XCTAssertFalse(app.staticTexts["The durable advantage of software with a clear point of view"].exists)
		attachScreenshot(named: "unread-smart-view")
	}

	func testReaderViewExplicitFallback() throws {
		launchShowingArticle()
		app.buttons["Feed Content"].tap()
		app.buttons["Reader View"].tap()
		// The original page fixture is empty, but feed HTML is still readable.
		XCTAssertTrue(app.otherElements["reader-view-loaded-content"].waitForExistence(timeout: 30))
		XCTAssertFalse(app.staticTexts["Preparing Reader View"].exists)
		XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 5))
		attachScreenshot(named: "reader-view-fallback")
	}

	func testYouTubeArticleShowsEmbeddedPlayerAndOpenFallback() throws {
		app.launchArguments = [
			"-reader-sample-data",
			"-reader-show-youtube",
			"-reader-reset-reader-state",
		]
		app.launchWithoutAnimations()

		XCTAssertTrue(app.staticTexts["A practical guide to making better videos"].waitForExistence(timeout: 15))
		XCTAssertTrue(app.otherElements["youtube-player-dQw4w9WgXcQ"].waitForExistence(timeout: 10))
		let playerWebView = app.webViews["youtube-webview-dQw4w9WgXcQ"]
		XCTAssertTrue(playerWebView.waitForExistence(timeout: 10))
		XCTAssertGreaterThanOrEqual(playerWebView.frame.height, 200)
		XCTAssertTrue(app.buttons["Open in YouTube"].waitForExistence(timeout: 5))
		// The embedded WKWebView may show YouTube's player or its local failure
		// surface depending on network availability; either path keeps the
		// explicit Open in YouTube action available.
		attachScreenshot(named: "youtube-player")
	}

	func testAddFeedSearchSelectsAndSavesYouTubeChannel() throws {
		app.launchArguments = [
			"-reader-sample-data",
			"-reader-show-add-feed",
			"-reader-reset-reader-state",
		]
		app.launchWithoutAnimations()

		XCTAssertTrue(app.navigationBars["Add Feed"].waitForExistence(timeout: 10))
		let field = app.textFields["add-feed-url"]
		XCTAssertTrue(field.waitForExistence(timeout: 5))
		field.tap()
		field.typeText("mkbhd")

		let result = app.buttons["youtube-channel-result-UCBJycsmduvYEL83R_U4JriQ"]
		XCTAssertTrue(result.waitForExistence(timeout: 10))
		XCTAssertTrue(app.staticTexts["Marques Brownlee"].exists)
		XCTAssertTrue(app.staticTexts["@mkbhd"].exists)
		let add = app.buttons["add-feed"]
		XCTAssertFalse(add.isEnabled)
		result.tap()
		XCTAssertTrue(add.isEnabled)

		// Editing the query removes the prior selection/results before the next
		// debounced response can arrive.
		field.tap()
		field.typeText("x")
		XCTAssertFalse(result.exists)
		XCTAssertFalse(add.isEnabled)
		field.typeText(XCUIKeyboardKey.delete.rawValue)
		XCTAssertTrue(result.waitForExistence(timeout: 10))

		result.tap()
		XCTAssertTrue(add.isEnabled)
		let folder = app.textFields["add-feed-new-folder"]
		XCTAssertTrue(folder.waitForExistence(timeout: 5))
		folder.tap()
		folder.typeText("Creators")
		add.tap()

		XCTAssertTrue(app.navigationBars["For You"].waitForExistence(timeout: 10))
		attachScreenshot(named: "youtube-channel-search-add")
	}

	func testSyncHealthShowsFeedDiagnosticsAndManualRetry() throws {
		openSettings()
		let syncHealth = app.buttons["Sync Health"]
		XCTAssertTrue(syncHealth.waitForExistence(timeout: 5))
		syncHealth.tap()

		XCTAssertTrue(app.navigationBars["Sync Health"].waitForExistence(timeout: 5))
		XCTAssertTrue(app.staticTexts["Design Weekly"].waitForExistence(timeout: 5))
		XCTAssertTrue(app.staticTexts["design.example.com"].exists)
		XCTAssertTrue(app.staticTexts["HTTP 503"].exists)
		let retry = app.buttons["Retry Design Weekly now"]
		XCTAssertTrue(retry.exists)
		retry.tap()
		XCTAssertTrue(app.staticTexts["Design Weekly"].waitForExistence(timeout: 5))
		attachScreenshot(named: "sync-health")
	}

	func testPlatformDeliveryAndImportSettingsAreReachable() throws {
		openSettings()
		XCTAssertTrue(app.buttons["Stale Feeds"].waitForExistence(timeout: 5))
		XCTAssertTrue(app.buttons["Feed Notifications"].exists)
		XCTAssertTrue(app.buttons["Import OPML"].exists)
		XCTAssertTrue(app.switches["Refresh on Low Data Mode"].exists)

		app.buttons["Feed Notifications"].tap()
		XCTAssertTrue(app.navigationBars["Feed Notifications"].waitForExistence(timeout: 5))
		XCTAssertTrue(app.switches["Dense Discovery"].exists)
		attachScreenshot(named: "platform-delivery-settings")
	}

	func testPersonalizationExportCanBeCopiedThroughTheShareSheet() throws {
		openSettings()
		let personalization = app.buttons["Signals, History, and Privacy"]
		XCTAssertTrue(revealSettingsRow(personalization))
		personalization.tap()
		XCTAssertTrue(app.navigationBars["Personalization"].waitForExistence(timeout: 5))
		let export = app.buttons["Export Personalization Data"]
		XCTAssertTrue(revealSettingsRow(export))
		export.tap()

		let copy = app.cells["Copy"]
		XCTAssertTrue(copy.waitForExistence(timeout: 10))
		attachScreenshot(named: "personalization-export-share-sheet")
		copy.tap()
		XCTAssertTrue(copy.waitForNonExistence(timeout: 5))
		XCTAssertTrue(app.navigationBars["Personalization"].exists)
	}

	func testPersonalizationTopicsCanBeAddedRemovedAndReset() throws {
		openSettings()

		let personalization = app.buttons["Signals, History, and Privacy"]
		XCTAssertTrue(
			revealSettingsRow(personalization),
			"The Personalization settings row should be reachable by scrolling the Settings form.",
		)
		personalization.tap()
		XCTAssertTrue(app.navigationBars["Personalization"].waitForExistence(timeout: 5))

		let topicInput = app.textFields["monitored-topic-input"]
		XCTAssertTrue(topicInput.waitForExistence(timeout: 5))
		topicInput.tap()
		topicInput.typeText("SwiftUI")
		app.buttons["Add Topic"].tap()

		let swiftUITopic = app.descendants(matching: .any)["monitored-topic-SwiftUI"]
		XCTAssertTrue(swiftUITopic.waitForExistence(timeout: 10))
		XCTAssertTrue(app.staticTexts["Topics saved."].waitForExistence(timeout: 5))
		attachScreenshot(named: "personalization-topic-added")

		let remove = app.buttons["Remove SwiftUI"]
		XCTAssertTrue(remove.waitForExistence(timeout: 5))
		remove.tap()
		XCTAssertTrue(swiftUITopic.waitForNonExistence(timeout: 5))

		topicInput.tap()
		topicInput.typeText("Design systems")
		app.buttons["Add Topic"].tap()
		let designTopic = app.descendants(matching: .any)["monitored-topic-Design systems"]
		XCTAssertTrue(designTopic.waitForExistence(timeout: 10))

		let reset = app.buttons["Reset All Preferences"]
		XCTAssertTrue(revealSettingsRow(reset))
		reset.tap()
		let confirmReset = app.sheets.buttons["Reset All Preferences"]
		XCTAssertTrue(confirmReset.waitForExistence(timeout: 5))
		confirmReset.tap()
		XCTAssertTrue(revealSettingsRow(app.staticTexts["Preferences reset."], swipeDown: true))
		XCTAssertTrue(designTopic.waitForNonExistence(timeout: 10))
		attachScreenshot(named: "personalization-topics-reset")
	}

	func testPersonalizationTopicsCanBeAddedRemovedAndRestored() throws {
		openSettings()

		let personalization = app.buttons["Signals, History, and Privacy"]
		XCTAssertTrue(
			revealSettingsRow(personalization),
			"The Personalization settings row should be reachable by scrolling the Settings form.",
		)
		personalization.tap()
		XCTAssertTrue(app.navigationBars["Personalization"].waitForExistence(timeout: 5))

		let input = app.textFields["monitored-topic-input"]
		XCTAssertTrue(input.waitForExistence(timeout: 5))
		input.tap()
		input.typeText("SwiftUI")
		app.buttons["Add Topic"].tap()
		let swiftUITopic = app.descendants(matching: .any)["monitored-topic-SwiftUI"]
		XCTAssertTrue(swiftUITopic.waitForExistence(timeout: 10))
		XCTAssertTrue(app.staticTexts["Topics saved."].waitForExistence(timeout: 10))

		// Return to Settings and open the screen again so the view must reload the
		// saved server-backed snapshot instead of reusing its local state.
		app.navigationBars.buttons.firstMatch.tap()
		XCTAssertTrue(revealSettingsRow(personalization))
		personalization.tap()
		XCTAssertTrue(app.navigationBars["Personalization"].waitForExistence(timeout: 5))
		XCTAssertTrue(swiftUITopic.waitForExistence(timeout: 10))

		app.buttons["Remove SwiftUI"].tap()
		XCTAssertTrue(app.staticTexts["Topics saved."].waitForExistence(timeout: 10))
		XCTAssertTrue(swiftUITopic.waitForNonExistence(timeout: 10))

		app.navigationBars.buttons.firstMatch.tap()
		XCTAssertTrue(revealSettingsRow(personalization))
		personalization.tap()
		XCTAssertTrue(app.navigationBars["Personalization"].waitForExistence(timeout: 5))
		XCTAssertTrue(app.staticTexts["No monitored topics"].waitForExistence(timeout: 10))
	}

	func testSidebarAddFeedOpensTheSubscribeSheet() throws {
		app.launchArguments = [
			"-reader-sample-data",
			"-reader-show-sidebar",
			"-reader-reset-reader-state",
		]
		app.launchWithoutAnimations()

		let addFeed = app.descendants(matching: .any)["add-feed"]
		XCTAssertTrue(revealSidebar(containing: addFeed))
		addFeed.tap()

		XCTAssertTrue(app.navigationBars["Add Feed"].waitForExistence(timeout: 5))
		XCTAssertTrue(app.textFields["add-feed-url"].waitForExistence(timeout: 5))
		XCTAssertTrue(app.buttons["Add"].exists)
		app.buttons["Cancel"].tap()
		XCTAssertTrue(app.navigationBars["Add Feed"].waitForNonExistence(timeout: 3))
		attachScreenshot(named: "sidebar-add-feed")
	}

	func testLongPressFeedAssignsExistingAndCreatesNewFolder() throws {
		app.launchArguments = [
			"-reader-sample-data",
			"-reader-show-sidebar",
			"-reader-reset-reader-state",
		]
		app.launchWithoutAnimations()

		let feed = app.staticTexts["Stratechery"]
		XCTAssertTrue(revealSidebar(containing: feed))
		feed.press(forDuration: 1.2)
		let editFeed = app.buttons["Edit Feed"]
		XCTAssertTrue(editFeed.waitForExistence(timeout: 5))
		editFeed.tap()

		XCTAssertTrue(app.navigationBars["Edit Feed"].waitForExistence(timeout: 5))
		let designFolder = app.switches["Design"]
		XCTAssertTrue(designFolder.waitForExistence(timeout: 5))
		designFolder.tap()
		let newFolder = app.textFields["new-feed-folder-name"]
		XCTAssertTrue(newFolder.exists)
		newFolder.tap()
		newFolder.typeText("Reading")
		app.buttons["save-feed-folders"].tap()

		// Folder rows, not their texts: a folder with nothing unread shows no
		// count, and its title is then the row itself to accessibility.
		XCTAssertTrue(app.buttons["reader-sidebar-item-user/-/label/Reading"].waitForExistence(timeout: 5))
		XCTAssertTrue(app.buttons["reader-sidebar-item-user/-/label/Design"].exists)
		XCTAssertFalse(app.navigationBars["Edit Feed"].exists)
		attachScreenshot(named: "feed-folder-edit")
	}

	func testLongPressFolderRenamesAndDeletesFromTheSidebar() throws {
		app.launchArguments = [
			"-reader-sample-data",
			"-reader-show-sidebar",
			"-reader-reset-reader-state",
		]
		app.launchWithoutAnimations()

		let folder = app.staticTexts["Design"]
		XCTAssertTrue(revealSidebar(containing: folder))
		folder.press(forDuration: 1.2)

		let renameFolder = app.buttons["Rename Folder"]
		XCTAssertTrue(renameFolder.waitForExistence(timeout: 5))
		XCTAssertTrue(app.buttons["Delete Folder"].exists)
		renameFolder.tap()

		XCTAssertTrue(app.navigationBars["Rename Folder"].waitForExistence(timeout: 5))
		let nameField = app.textFields["rename-folder-name"]
		XCTAssertTrue(nameField.waitForExistence(timeout: 5))
		XCTAssertEqual(nameField.value as? String, "Design")
		app.buttons["Cancel"].tap()
		XCTAssertTrue(app.navigationBars["Rename Folder"].waitForNonExistence(timeout: 5))

		XCTAssertTrue(folder.waitForExistence(timeout: 5))
		folder.press(forDuration: 1.2)
		let deleteFolder = app.buttons["Delete Folder"]
		XCTAssertTrue(deleteFolder.waitForExistence(timeout: 5))
		deleteFolder.tap()
		let confirmDelete = app.buttons["confirm-delete-folder"].firstMatch.exists
			? app.buttons["confirm-delete-folder"].firstMatch
			: app.buttons["Delete Folder"].firstMatch
		XCTAssertTrue(confirmDelete.waitForExistence(timeout: 5))
		confirmDelete.tap()

		XCTAssertTrue(app.staticTexts["Design"].waitForNonExistence(timeout: 5))
		XCTAssertTrue(app.staticTexts["Dense Discovery"].waitForExistence(timeout: 5))
		attachScreenshot(named: "folder-sidebar-actions")
	}

	func testRenameFolderValidationErrorStaysVisibleInTheSheet() throws {
		app.launchArguments = [
			"-reader-sample-data",
			"-reader-show-sidebar",
			"-reader-reset-reader-state",
		]
		app.launchWithoutAnimations()

		let folder = app.staticTexts["Design"]
		XCTAssertTrue(revealSidebar(containing: folder))
		folder.press(forDuration: 1.2)
		let renameFolder = app.buttons["Rename Folder"]
		XCTAssertTrue(renameFolder.waitForExistence(timeout: 5))
		renameFolder.tap()

		XCTAssertTrue(app.navigationBars["Rename Folder"].waitForExistence(timeout: 5))
		let nameField = app.textFields["rename-folder-name"]
		XCTAssertTrue(nameField.waitForExistence(timeout: 5))
		nameField.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
		let existingName = nameField.value as? String ?? ""
		for _ in 0..<existingName.count {
			nameField.typeText(XCUIKeyboardKey.delete.rawValue)
		}
		nameField.typeText("Technology")
		XCTAssertEqual(nameField.value as? String, "Technology")
		app.buttons["Save"].tap()

		XCTAssertTrue(app.staticTexts["A folder with that name already exists."].waitForExistence(timeout: 5))
		XCTAssertTrue(app.otherElements["library-editor-error"].exists)
		XCTAssertTrue(app.navigationBars["Rename Folder"].exists)
	}

	func testLongPressFeedOffersRenameAndUnsubscribe() throws {
		app.launchArguments = [
			"-reader-sample-data",
			"-reader-show-sidebar",
			"-reader-reset-reader-state",
		]
		app.launchWithoutAnimations()

		let feed = app.staticTexts["Stratechery"]
		XCTAssertTrue(revealSidebar(containing: feed))
		feed.press(forDuration: 1.2)

		let renameFeed = app.buttons["Rename Feed"]
		XCTAssertTrue(renameFeed.waitForExistence(timeout: 5))
		XCTAssertTrue(app.buttons["Unsubscribe"].exists)
		renameFeed.tap()

		XCTAssertTrue(app.navigationBars["Rename Feed"].waitForExistence(timeout: 5))
		let nameField = app.textFields["rename-feed-name"]
		XCTAssertTrue(nameField.waitForExistence(timeout: 5))
		XCTAssertEqual(nameField.value as? String, "Stratechery")
		app.buttons["Cancel"].tap()
		XCTAssertTrue(app.navigationBars["Rename Feed"].waitForNonExistence(timeout: 5))

		XCTAssertTrue(feed.waitForExistence(timeout: 5))
		feed.press(forDuration: 1.2)
		let unsubscribe = app.buttons["Unsubscribe"]
		XCTAssertTrue(unsubscribe.waitForExistence(timeout: 5))
		unsubscribe.tap()
		let confirm = app.buttons["confirm-unsubscribe-feed"].firstMatch.exists
			? app.buttons["confirm-unsubscribe-feed"].firstMatch
			: app.buttons["Unsubscribe"].firstMatch
		XCTAssertTrue(confirm.waitForExistence(timeout: 5))
		confirm.tap()

		XCTAssertTrue(app.staticTexts["Stratechery"].waitForNonExistence(timeout: 5))
		XCTAssertTrue(app.staticTexts["For You"].waitForExistence(timeout: 5))
		XCTAssertTrue(app.staticTexts["Design"].waitForExistence(timeout: 5))
		attachScreenshot(named: "feed-sidebar-actions")
	}

	func testAccessibilityTextKeepsCoreReadingActionsReachable() throws {
		app.launchArguments = [
			"-reader-sample-data",
			"-reader-show-article",
			"-reader-reset-reader-state",
			"-UIPreferredContentSizeCategoryName",
			"UICTContentSizeCategoryAccessibilityXL",
		]
		app.launchWithoutAnimations()

		XCTAssertTrue(app.staticTexts["Designing calmer tools for people who read every day"].waitForExistence(timeout: 15))
		XCTAssertFalse(app.buttons["Find in Article"].exists)
		XCTAssertFalse(app.buttons["Next Unread"].exists)
		XCTAssertTrue(app.descendants(matching: .any)["article-back-to-feed"].waitForExistence(timeout: 5))
		XCTAssertTrue(app.descendants(matching: .any)["article-reader-controls"].waitForExistence(timeout: 5))
		XCTAssertTrue(app.buttons["Share"].exists)
		let readButton = app.buttons["Mark unread"].exists ? app.buttons["Mark unread"] : app.buttons["Mark read"]
		XCTAssertTrue(readButton.exists)
		XCTAssertFalse(app.buttons["Unstar"].exists)
		XCTAssertFalse(app.buttons["Star"].exists)
		XCTAssertTrue(app.buttons["More like this"].exists)
		XCTAssertTrue(app.buttons["article-read-it-later"].exists)
		XCTAssertFalse(app.buttons["Larger text"].exists)
		XCTAssertFalse(app.buttons["Smaller text"].exists)
		attachScreenshot(named: "accessibility-large-text-reader")
	}

	func testManualReadOffersUndoAndRestoresTheStory() throws {
		try launchFeedList()
		let title = "Designing calmer tools for people who read every day"
		XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 10))
		// The leading swipe keeps the read action.
		app.staticTexts[title].swipeRight()
		let markRead = app.buttons["Mark Read"]
		XCTAssertTrue(markRead.waitForExistence(timeout: 5))
		markRead.tap()
		let undo = app.buttons["reader-undo-action"]
		XCTAssertTrue(undo.waitForExistence(timeout: 5))
		XCTAssertTrue(app.staticTexts["Marked read"].exists)
		undo.tap()
		XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 5))
		XCTAssertFalse(app.buttons["reader-undo-action"].exists)
	}

	func testReaderStarCanBeUndoneWithoutLeavingTheStory() throws {
		launchShowingArticle()
		app.buttons["article-reader-more"].tap()
		let unstar = app.buttons["Unstar"]
		XCTAssertTrue(unstar.waitForExistence(timeout: 5))
		unstar.tap()
		XCTAssertTrue(app.buttons["reader-undo-action"].waitForExistence(timeout: 5))
		app.buttons["reader-undo-action"].tap()
		XCTAssertTrue(app.scrollViews["article-reader-scroll-view"].exists)
		app.buttons["article-reader-more"].tap()
		XCTAssertTrue(app.buttons["Unstar"].waitForExistence(timeout: 5))
	}

	func testOlderStoriesLoadAsTheListApproachesItsEnd() throws {
		launchPagingFixture()
		let nextPage = app.staticTexts["Paging story 13"]
		for _ in 0..<12 {
			if nextPage.isHittable { break }
			app.swipeUp()
		}
		XCTAssertTrue(nextPage.waitForExistence(timeout: 10))
		XCTAssertTrue(nextPage.isHittable)
	}

	func testReturningToTheListKeepsTheSameRowPosition() throws {
		launchPagingFixture()
		let story = app.staticTexts["Paging story 10"]
		for _ in 0..<8 {
			if story.isHittable { break }
			app.swipeUp()
		}
		XCTAssertTrue(story.isHittable)
		let previousY = story.frame.minY
		story.tap()
		XCTAssertTrue(app.scrollViews["article-reader-scroll-view"].waitForExistence(timeout: 5))
		// Compact navigation needs Back; iPad can keep both columns visible.
		if app.buttons["article-list-more"].isHittable == false {
			let back = app.buttons["article-back-to-feed"]
			XCTAssertTrue(back.waitForExistence(timeout: 5))
			back.tap()
		}
		let restored = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
			story.isHittable && abs(story.frame.minY - previousY) < 4
		}, object: nil)
		XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 5), .completed)
	}

	private func launchPagingFixture() {
		app.launchArguments = ["-reader-sample-data", "-reader-paging-fixture", "-reader-reset-reader-state"]
		app.launchWithoutAnimations()
		XCTAssertTrue(app.staticTexts["Paging story 1"].waitForExistence(timeout: 10))
	}

	func testArticleReaderKeepsActionsOnTheBottomBar() throws {
		launchShowingArticle()
		XCTAssertTrue(app.staticTexts["Designing calmer tools for people who read every day"].waitForExistence(timeout: 15))
		XCTAssertTrue(app.descendants(matching: .any)["article-reader-controls"].waitForExistence(timeout: 5))
		XCTAssertTrue(app.buttons["Share"].exists)
		XCTAssertTrue(app.buttons["More like this"].exists)
		XCTAssertTrue(app.buttons["article-read-it-later"].exists)
		XCTAssertFalse(app.buttons["Star"].exists)
		XCTAssertFalse(app.buttons["Unstar"].exists)
		attachScreenshot(named: "article-bottom-controls")
	}

	func testFeedRowSuccessfulSaveKeepsTheListInteractive() throws {
		try launchFeedList()

		let article = app.staticTexts["Designing calmer tools for people who read every day"]
		XCTAssertTrue(article.waitForExistence(timeout: 10))
		// The trailing swipe offers both save and star actions.
		article.swipeLeft()
		let save = app.buttons["Read It Later"]
		XCTAssertTrue(save.waitForExistence(timeout: 5))
		XCTAssertTrue(app.buttons["Unstar"].exists)
		save.tap()

		XCTAssertTrue(app.staticTexts["Saved to Read It Later"].waitForExistence(timeout: 5))
		XCTAssertFalse(app.alerts.firstMatch.exists)
		app.buttons["Dismiss confirmation"].tap()
		article.tap()
		XCTAssertTrue(app.scrollViews["article-reader-scroll-view"].waitForExistence(timeout: 5))
	}

	func testListMoreMenuKeepsSecondaryActionsReachable() throws {
		try launchFeedList()
		app.buttons["article-list-more"].tap()

		XCTAssertTrue(app.buttons["article-list-sort"].waitForExistence(timeout: 5))
		XCTAssertTrue(app.buttons["article-list-density"].exists)
		XCTAssertTrue(app.buttons["Read actions"].exists)
		XCTAssertTrue(app.buttons["Refresh"].exists)
		app.buttons["Settings"].tap()
		XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
	}

	/// Expanding Sort inside More must stay open long enough to pick an order,
	/// even while the library refreshes underneath it.
	func testMoreMenuSortSubmenuStaysOpenDuringBackgroundRefresh() throws {
		try launchFeedList(additionalArguments: ["-reader-background-refresh-fixture"])
		try assertSortSubmenuStaysOpenAndPicksNewest()
	}

	func testFrontPageMoreMenuSortSubmenuStaysOpenDuringBackgroundRefresh() throws {
		try launchFeedList(additionalArguments: [
			"-reader-background-refresh-fixture",
			"-pigeon.reader.home-layout.v1", "front-page",
		])
		try assertSortSubmenuStaysOpenAndPicksNewest()
	}

	private func assertSortSubmenuStaysOpenAndPicksNewest() throws {
		let more = app.buttons["article-list-more"]
		XCTAssertTrue(more.waitForExistence(timeout: 5))
		more.tap()
		let sort = app.buttons["article-list-sort"]
		XCTAssertTrue(sort.waitForExistence(timeout: 5))
		sort.tap()

		let newest = app.buttons["Newest to Oldest"]
		XCTAssertTrue(newest.waitForExistence(timeout: 5), "Sort must expand to its orders.")
		for _ in 0..<6 {
			Thread.sleep(forTimeInterval: 0.5)
			XCTAssertTrue(newest.exists, "Sort collapsed before an order could be chosen.")
		}
		newest.tap()
		XCTAssertTrue(newest.waitForNonExistence(timeout: 5), "Choosing an order closes the menu.")

		more.tap()
		XCTAssertTrue(sort.waitForExistence(timeout: 5))
		sort.tap()
		XCTAssertTrue(newest.waitForExistence(timeout: 5))
		XCTAssertTrue(newest.isSelected, "The chosen order must be the selected one.")
	}

	func testImageRichThumbnailPermissionStaysOnTheListAndResetsAfterDisplayChanges() throws {
		try launchFeedList(additionalArguments: [
			"-pigeon.reader.timeline-density", "image-rich",
			"-pigeon.reader.remote-images", "blocked",
		])
		let loadImage = app.buttons["image-rich-ask-before-loading"].firstMatch
		XCTAssertTrue(loadImage.waitForExistence(timeout: 10), "Background image discovery must expose the permission button.")
		XCTAssertTrue(loadImage.isHittable)
		XCTAssertTrue(articleList.exists)
		XCTAssertFalse(app.scrollViews["article-reader-scroll-view"].exists)
		attachScreenshot(named: "image-rich-thumbnail-awaiting-permission")

		loadImage.tap()
		XCTAssertTrue(loadImage.waitForNonExistence(timeout: 5), "Revealing an image must consume its permission button.")
		// This proves the row action without depending on the publisher response.
		XCTAssertTrue(articleList.exists)
		XCTAssertTrue(app.navigationBars["For You"].exists)
		XCTAssertFalse(app.scrollViews["article-reader-scroll-view"].exists)

		app.buttons["article-list-more"].tap()
		app.buttons["article-list-density"].tap()
		let comfortable = app.buttons["Comfortable"]
		XCTAssertTrue(comfortable.waitForExistence(timeout: 5))
		comfortable.tap()
		XCTAssertTrue(loadImage.waitForNonExistence(timeout: 5))
		app.buttons["article-list-more"].tap()
		app.buttons["article-list-density"].tap()
		let imageRich = app.buttons["Image Rich"]
		XCTAssertTrue(imageRich.waitForExistence(timeout: 5))
		imageRich.tap()
		XCTAssertTrue(loadImage.waitForExistence(timeout: 10), "Returning to image-rich rows must ask again after permission was revoked.")
		XCTAssertTrue(articleList.exists)
		XCTAssertFalse(app.scrollViews["article-reader-scroll-view"].exists)
		attachScreenshot(named: "image-rich-thumbnail-permission-restored")
	}

	func testDisplayMenuSwitchesBetweenCardsAndReeder() throws {
		// The UI-test reset starts in Reeder, so For You opens as the list.
		try launchFeedList()
		XCTAssertTrue(articleList.waitForExistence(timeout: 10))

		chooseLook("Cards")
		// For You in Cards is the Front Page. The collection pane identifier
		// lands on its scroll container, as it does on Reeder's list.
		let frontPage = app.scrollViews.matching(NSPredicate(format: "identifier BEGINSWITH %@", "collection-pane-")).firstMatch
		XCTAssertTrue(frontPage.waitForExistence(timeout: 5))
		XCTAssertFalse(articleList.exists, "Cards replaces the Reeder rows.")
		let story = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "front-page-story-")).firstMatch
		XCTAssertTrue(story.waitForExistence(timeout: 5))
		attachScreenshot(named: "cards-look-for-you")

		story.tap()
		XCTAssertTrue(app.scrollViews["article-reader-scroll-view"].waitForExistence(timeout: 5))
		let back = app.descendants(matching: .any)["article-back-to-feed"]
		XCTAssertTrue(back.waitForExistence(timeout: 5))
		back.tap()
		XCTAssertTrue(frontPage.waitForExistence(timeout: 5), "Returning from a story keeps the chosen look.")

		chooseLook("Reeder")
		XCTAssertTrue(articleList.waitForExistence(timeout: 5))
		XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "front-page-story-")).firstMatch.exists)
		// The opened story is now read, so For You's unread filter has dropped it from Reeder.
		XCTAssertTrue(app.staticTexts["A short note on cities, attention, and useful density"].waitForExistence(timeout: 5))
	}

	private func chooseLook(_ title: String) {
		app.buttons["article-list-more"].tap()
		app.buttons["article-list-density"].tap()
		let option = app.buttons[title]
		XCTAssertTrue(option.waitForExistence(timeout: 5))
		option.tap()
	}

	/// The core save path: a link in an article goes to Read It Later and the
	/// reader stays on the article.
	func testInlineReadItLaterSaveDoesNotInterruptReading() throws {
		app.launchWithoutAnimations()
		try tapNormalLink()
		let readItLater = app.buttons["Read It Later"]
		XCTAssertTrue(readItLater.waitForExistence(timeout: 5))
		readItLater.tap()

		XCTAssertTrue(app.staticTexts["Saved to Read It Later"].waitForExistence(timeout: 5))
		XCTAssertFalse(app.alerts.firstMatch.exists)
		XCTAssertTrue(app.scrollViews["article-reader-scroll-view"].exists)
		XCTAssertTrue(app.staticTexts["Designing calmer tools for people who read every day"].exists)
		attachScreenshot(named: "inline-read-it-later-toast")
	}

	func testLongPressingALinkOffersReadItLaterFirst() throws {
		launchShowingArticle()
		let link = app.links["Read the design notes"]
		guard waitForHittableReaderTarget(link, description: "the normal fixture link") else { return }
		link.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.2)

		let readItLater = app.buttons["Read It Later"]
		XCTAssertTrue(readItLater.waitForExistence(timeout: 5))
		XCTAssertTrue(app.buttons["Open in Browser"].exists)
		XCTAssertTrue(app.buttons["Copy Link"].exists)
		XCTAssertTrue(app.buttons["Share…"].exists)
		XCTAssertLessThan(readItLater.frame.minY, app.buttons["Open in Browser"].frame.minY, "Read It Later leads the menu")
		attachScreenshot(named: "link-long-press-menu")
		readItLater.tap()

		XCTAssertTrue(app.staticTexts["Saved to Read It Later"].waitForExistence(timeout: 5))
		XCTAssertTrue(app.scrollViews["article-reader-scroll-view"].exists)
	}

	func testReadItLaterListFiltersSortsAndArchives() throws {
		app.launchArguments = ["-reader-sample-data", "-reader-show-saved", "-reader-reset-reader-state"]
		app.launchWithoutAnimations()

		let slow = app.staticTexts["Slow software, and why it lasts"]
		let short = app.staticTexts["Notes on short reads"]
		let video = app.staticTexts["How typefaces are drawn"]
		let archived = app.staticTexts["A field guide to margins"]
		XCTAssertTrue(app.navigationBars["Read It Later"].waitForExistence(timeout: 10))
		XCTAssertTrue(slow.waitForExistence(timeout: 10))
		XCTAssertTrue(short.exists)
		XCTAssertTrue(video.exists)
		XCTAssertFalse(archived.exists, "Archive is a separate filter")
		attachScreenshot(named: "read-it-later-list")

		chooseSavedOption(menu: "saved-filter", option: "Video")
		XCTAssertTrue(video.waitForExistence(timeout: 5))
		XCTAssertTrue(slow.waitForNonExistence(timeout: 5))
		chooseSavedOption(menu: "saved-filter", option: "All")
		XCTAssertTrue(slow.waitForExistence(timeout: 5))

		chooseSavedOption(menu: "saved-sort", option: "Shortest First")
		XCTAssertTrue(short.waitForExistence(timeout: 5))
		XCTAssertLessThan(short.frame.minY, slow.frame.minY, "Shortest First puts the two-minute read above the long essay")
		chooseSavedOption(menu: "saved-sort", option: "Longest First")
		let reordered = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in slow.frame.minY < short.frame.minY }, object: nil)
		XCTAssertEqual(XCTWaiter.wait(for: [reordered], timeout: 5), .completed)

		slow.press(forDuration: 1)
		let archive = app.buttons["Archive"]
		XCTAssertTrue(archive.waitForExistence(timeout: 5))
		XCTAssertTrue(app.buttons["Remove"].exists)
		XCTAssertTrue(app.buttons["Copy Link"].exists)
		archive.tap()
		XCTAssertTrue(slow.waitForNonExistence(timeout: 5))

		chooseSavedOption(menu: "saved-filter", option: "Archive")
		XCTAssertTrue(slow.waitForExistence(timeout: 5))
		XCTAssertTrue(archived.exists)
		XCTAssertFalse(short.exists)
	}

	func testReadItLaterLeadingSwipeArchivesAndUnarchives() throws {
		app.launchArguments = ["-reader-sample-data", "-reader-show-saved", "-reader-reset-reader-state"]
		app.launchWithoutAnimations()

		let short = app.staticTexts["Notes on short reads"]
		XCTAssertTrue(short.waitForExistence(timeout: 10))
		short.swipeRight()
		let archive = app.buttons["Archive"]
		XCTAssertTrue(archive.waitForExistence(timeout: 5), "The leading swipe marks a saved item read")
		archive.tap()
		XCTAssertTrue(short.waitForNonExistence(timeout: 5))

		chooseSavedOption(menu: "saved-filter", option: "Archive")
		XCTAssertTrue(short.waitForExistence(timeout: 5))
		short.swipeRight()
		let unarchive = app.buttons["Unarchive"]
		XCTAssertTrue(unarchive.waitForExistence(timeout: 5))
		unarchive.tap()
		XCTAssertTrue(short.waitForNonExistence(timeout: 5))
	}

	func testPendingSavedItemPreparesThenShowsTheArticle() throws {
		app.launchArguments = ["-reader-sample-data", "-reader-show-saved", "-reader-reset-reader-state"]
		app.launchWithoutAnimations()
		let pending = app.staticTexts["The quiet craft of editing"]
		XCTAssertTrue(pending.waitForExistence(timeout: 10))
		pending.tap()

		XCTAssertTrue(app.scrollViews["article-reader-scroll-view"].waitForExistence(timeout: 5))
		XCTAssertTrue(app.staticTexts["Editing is the art of leaving out. Every sentence that survives has to earn its place on the page."].waitForExistence(timeout: 15))
		XCTAssertFalse(app.descendants(matching: .any)["saved-preparing"].exists)
		// A short page that fits on screen is not archived just by opening it.
		XCTAssertTrue(app.buttons["Archive"].exists, "Saved items archive instead of marking read")
		attachScreenshot(named: "saved-item-extracted")
	}

	private func chooseSavedOption(menu: String, option: String) {
		let button = app.buttons[menu]
		XCTAssertTrue(button.waitForExistence(timeout: 5))
		button.tap()
		let choice = app.buttons[option]
		XCTAssertTrue(choice.waitForExistence(timeout: 5), "Missing \(option) in \(menu)")
		choice.tap()
	}

	func testReadingControlsSheetReturnsToTheOpenArticle() throws {
		launchShowingArticle()
		app.buttons["reader-reading-controls"].tap()
		XCTAssertTrue(app.navigationBars["Reading controls"].waitForExistence(timeout: 5))
		app.buttons["Increase text size"].tap()
		app.buttons["Done"].tap()

		let reader = app.scrollViews["article-reader-scroll-view"]
		XCTAssertTrue(reader.waitForExistence(timeout: 5))
		XCTAssertTrue(reader.staticTexts["Designing calmer tools for people who read every day"].exists)
		XCTAssertFalse(app.navigationBars["Reading controls"].exists)
	}

	func testReadingControlsSwitchTheTypefaceAndKeepTheChoice() throws {
		launchShowingArticle()
		app.buttons["reader-reading-controls"].tap()
		XCTAssertTrue(app.navigationBars["Reading controls"].waitForExistence(timeout: 5))
		let typeface = app.buttons["reader-reading-typeface"]
		XCTAssertTrue(typeface.waitForExistence(timeout: 5))
		XCTAssertTrue(typeface.label.contains("Geist Serif") || (typeface.value as? String) == "Geist Serif", "default: \(typeface.label)")
		typeface.tap()
		app.buttons["Bookerly"].firstMatch.tap()
		XCTAssertTrue(app.buttons["reader-reading-typeface"].label.contains("Bookerly") || (app.buttons["reader-reading-typeface"].value as? String) == "Bookerly")
		app.buttons["Done"].tap()

		let reader = app.scrollViews["article-reader-scroll-view"]
		XCTAssertTrue(reader.waitForExistence(timeout: 5))
		XCTAssertTrue(reader.staticTexts["Designing calmer tools for people who read every day"].exists)

		app.terminate()
		app.launchArguments = ["-reader-sample-data", "-reader-show-article"]
		app.launchWithoutAnimations()
		app.buttons["reader-reading-controls"].tap()
		let restored = app.buttons["reader-reading-typeface"]
		XCTAssertTrue(restored.waitForExistence(timeout: 5))
		XCTAssertTrue(restored.label.contains("Bookerly") || (restored.value as? String) == "Bookerly", "kept after relaunch: \(restored.label)")
	}

	func testReaderMoreMenuProvidesAnAlternativeToThePullGesture() throws {
		launchShowingArticle()
		app.buttons["article-reader-more"].tap()
		app.buttons["Next story"].tap()
		let reader = app.scrollViews["article-reader-scroll-view"]
		XCTAssertTrue(reader.staticTexts["A short note on cities, attention, and useful density"].waitForExistence(timeout: 5))
	}

	func testSearchSurvivesOpeningAnArticleOnCompact() throws {
		app.launchArguments = [
			"-reader-sample-data",
			"-reader-reset-reader-state",
		]
		app.launchWithoutAnimations()

		let forYou = app.staticTexts["For You"]
		if forYou.waitForExistence(timeout: 3) {
			forYou.tap()
		}
		let list = articleList
		XCTAssertTrue(list.waitForExistence(timeout: 10) || app.searchFields.firstMatch.waitForExistence(timeout: 10))

		let search = app.searchFields.firstMatch
		XCTAssertTrue(search.waitForExistence(timeout: 10))
		search.tap()
		search.typeText("calmer")
		let result = app.staticTexts["Designing calmer tools for people who read every day"]
		XCTAssertTrue(result.waitForExistence(timeout: 10))
		result.tap()

		let back = app.descendants(matching: .any)["article-back-to-feed"]
		XCTAssertTrue(back.waitForExistence(timeout: 5))
		back.tap()

		XCTAssertTrue(search.waitForExistence(timeout: 5))
		let query = (search.value as? String) ?? search.placeholderValue
		XCTAssertTrue(
			search.value as? String == "calmer" || app.staticTexts["calmer"].exists,
			"Opening a compact article must not remount the list and clear search. Observed: \(String(describing: query))",
		)
		attachScreenshot(named: "search-survives-compact-article")
	}

	func testBackFromOpenedArticleReturnsToTheFeed() throws {
		launchShowingArticle()
		XCTAssertTrue(app.staticTexts["Designing calmer tools for people who read every day"].waitForExistence(timeout: 15))
		let back = app.descendants(matching: .any)["article-back-to-feed"]
		XCTAssertTrue(back.waitForExistence(timeout: 5))
		back.tap()

		let feed = articleList
		XCTAssertTrue(feed.waitForExistence(timeout: 5) || app.buttons["Filter"].waitForExistence(timeout: 5))
		attachScreenshot(named: "back-from-article-to-feed")
	}

	func testLeadingEdgeSwipeFromOpenedArticleReturnsToTheFeed() throws {
		launchShowingArticle()
		let reader = app.scrollViews["article-reader-scroll-view"]
		XCTAssertTrue(reader.waitForExistence(timeout: 5))
		XCTAssertTrue(app.descendants(matching: .any)["article-back-to-feed"].waitForExistence(timeout: 5))

		let start = reader.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.45))
		let end = reader.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.45))
		start.press(forDuration: 0.05, thenDragTo: end)

		let feed = articleList
		XCTAssertTrue(
			feed.waitForExistence(timeout: 5) || app.buttons["Filter"].waitForExistence(timeout: 5),
			"A leading-edge swipe must return to the feed, not only the back button",
		)
		attachScreenshot(named: "swipe-back-from-article-to-feed")
	}

	func testReaderBoundarySwipeMovesWithinDisplayedCollection() throws {
		launchShowingArticle()
		let reader = app.scrollViews["article-reader-scroll-view"]
		XCTAssertTrue(reader.waitForExistence(timeout: 5))
		// On iPad, the article list remains visible beside the reader. Scope the
		// assertions to the reader so a visible list row is not mistaken for the
		// currently selected article.
		let nextTitle = reader.staticTexts["A short note on cities, attention, and useful density"]
		let currentTitle = reader.staticTexts["Designing calmer tools for people who read every day"]
		XCTAssertFalse(nextTitle.exists)

		reader.swipeUp()
		XCTAssertFalse(nextTitle.exists, "An ordinary scroll that starts away from the boundary must not navigate")

		// First reach the bottom of the long sample article. The next fresh upward
		// swipe starts at that boundary and selects the next displayed article.
		for _ in 0..<11 where nextTitle.exists == false {
			reader.swipeUp()
		}

		if nextTitle.waitForExistence(timeout: 1) == false {
			// Use one explicit touch drag after reaching the bottom so this test
			// exercises the reader's boundary recognizer, not a programmatic route.
			let start = reader.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
			let end = reader.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15))
			start.press(forDuration: 0.1, thenDragTo: end)
		}

		XCTAssertTrue(nextTitle.waitForExistence(timeout: 5))
		XCTAssertFalse(currentTitle.exists)

		reader.swipeDown()

		XCTAssertTrue(currentTitle.waitForExistence(timeout: 5))
		XCTAssertFalse(nextTitle.exists)
	}

	func testArticleBackSwipeReturnsToFeedView() throws {
		launchShowingArticle()
		let reader = app.scrollViews["article-reader-scroll-view"]
		XCTAssertTrue(reader.waitForExistence(timeout: 5))

		// A compact NavigationSplitView uses the article as a pushed detail. Start
		// at the reader's leading edge so this exercises the system back gesture,
		// not the reader's vertical boundary navigation.
		let start = reader.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
		let end = reader.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
		start.press(forDuration: 0.1, thenDragTo: end)

		XCTAssertTrue(app.navigationBars["For You"].waitForExistence(timeout: 5))
		XCTAssertFalse(reader.exists)
	}

	func testLongArticleMarksReadOnlyAfterScrollingWithAfterSixtyPercentSetting() throws {
		app.launchArguments = [
			"-reader-sample-data", "-reader-show-article",
			"-reader-reset-reader-state", "-reader-mark-read-on-scroll",
		]
		app.launchWithoutAnimations()
		let reader = app.scrollViews["article-reader-scroll-view"]
		XCTAssertTrue(reader.waitForExistence(timeout: 5))
		XCTAssertTrue(reader.staticTexts["The quiet craft of a good reading surface"].waitForExistence(timeout: 10))
		XCTAssertTrue(app.buttons["Mark read"].exists, "Loading the top of a long article must not count as fully read")
		let markedRead = app.buttons["Mark unread"]
		for _ in 0..<3 where markedRead.exists == false {
			reader.swipeUp()
		}
		XCTAssertTrue(markedRead.waitForExistence(timeout: 5), "Reading progress must continue after initial position restoration")
		XCTAssertTrue(reader.staticTexts["Designing calmer tools for people who read every day"].exists)
	}

	func testShortArticleMarksReadAfterBodyLayoutWithAfterSixtyPercentSetting() throws {
		app.launchArguments = [
			"-reader-sample-data",
			"-reader-show-short-article",
			"-reader-reset-reader-state",
			"-reader-mark-read-on-scroll",
		]
		app.launchWithoutAnimations()

		XCTAssertTrue(app.staticTexts["A short note on cities, attention, and useful density"].waitForExistence(timeout: 15))
		XCTAssertTrue(app.scrollViews["article-reader-scroll-view"].waitForExistence(timeout: 5))
		XCTAssertTrue(
			app.buttons["Mark unread"].waitForExistence(timeout: 15),
			"A laid-out article that fits onscreen should count as fully read for After 60% Read.",
		)
	}

	private func tapLinkedImage() throws {
		let image = app.images["A notebook beside a cup of coffee"]
		guard waitForHittableReaderTarget(image, description: "the linked fixture image") else { return }
		image.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
		let readyActions = ["View image", "Open link"].map { title in
			XCTNSPredicateExpectation(
				predicate: NSPredicate(format: "exists == true AND hittable == true"),
				object: app.buttons[title],
			)
		}
		XCTAssertEqual(XCTWaiter.wait(for: readyActions, timeout: 5), .completed,
			"The linked-image menu actions must be ready before choosing an action.")
	}

	private func launchFeedList(additionalArguments: [String] = []) throws {
		app.launchArguments = [
			"-reader-sample-data",
			"-reader-show-sidebar",
			"-reader-reset-reader-state",
		]
		app.launchArguments += additionalArguments
		app.launchWithoutAnimations()

		// On an iPad, Home covers a split view whose list already reads "For You",
		// so the bar alone does not mean the list can be used.
		let more = app.buttons["article-list-more"]
		if app.navigationBars["For You"].exists == false || (more.exists && more.isHittable == false) {
			let forYou = app.buttons.matching(identifier: "reader-sidebar-item-forYou")
			XCTAssertTrue(forYou.firstMatch.waitForExistence(timeout: 5))
			(forYou.allElementsBoundByIndex.first { $0.isHittable } ?? forYou.firstMatch).tap()
		}
		XCTAssertTrue(app.navigationBars["For You"].waitForExistence(timeout: 10))
		XCTAssertTrue(app.staticTexts["Designing calmer tools for people who read every day"].waitForExistence(timeout: 10))
	}

	private func openSettings() {
		app.launchArguments = [
			"-reader-sample-data",
			"-reader-show-sidebar",
			"-reader-reset-reader-state",
		]
		app.launchWithoutAnimations()
		// The library keeps Settings in its More menu.
		let more = app.buttons["library-more"]
		XCTAssertTrue(revealSidebar(containing: more))
		more.tap()
		let settings = app.buttons["Settings"]
		XCTAssertTrue(settings.waitForExistence(timeout: 5))
		settings.tap()
	}

	private func revealSettingsRow(_ target: XCUIElement, timeout: TimeInterval = 15, swipeDown: Bool = false) -> Bool {
		let deadline = Date().addingTimeInterval(timeout)
		func rowIsVisible() -> Bool {
			guard target.exists, target.isHittable else { return false }
			let top = app.navigationBars.allElementsBoundByIndex
				.filter(\.isHittable).map { $0.frame.maxY }.max() ?? app.frame.minY
			let viewport = CGRect(
				x: app.frame.minX + 8, y: top + 8,
				width: app.frame.width - 16, height: app.frame.maxY - top - 24,
			)
			let center = CGPoint(x: target.frame.midX, y: target.frame.midY)
			return viewport.contains(center)
		}

		while Date() < deadline {
			if rowIsVisible() { return true }
			if swipeDown { app.swipeDown() } else { app.swipeUp() }
			RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15))
		}

		return rowIsVisible()
	}

	/// Reads a sidebar row's value, scrolling it into the lazy list when the
	/// views above it (Read It Later included) push it below the fold.
	private func sidebarValue(of row: XCUIElement) -> String? {
		let sidebar = app.collectionViews["reader-sidebar"].exists ? app.collectionViews["reader-sidebar"] : app.collectionViews.firstMatch
		var swipes = 0
		while row.exists == false, swipes < 4 {
			sidebar.swipeUp(velocity: .slow)
			swipes += 1
		}
		let value = row.value as? String
		for _ in 0..<swipes { sidebar.swipeDown(velocity: .slow) }
		return value
	}

	private func revealSidebar(containing target: XCUIElement, timeout: TimeInterval = 10) -> Bool {
		let deadline = Date().addingTimeInterval(timeout)
		let backButton = app.buttons["BackButton"]

		while Date() < deadline {
			if target.exists {
				return true
			}
			let showSidebar = app.buttons["Show Sidebar"]
			if showSidebar.exists, showSidebar.isHittable {
				showSidebar.tap()
				continue
			}
			if backButton.waitForExistence(timeout: 1), backButton.isHittable {
				backButton.tap()
			} else {
				// On the library list itself. It is lazy, so a row below the fold
				// is not in the hierarchy until it scrolls into view.
				app.swipeUp()
			}
			RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
		}

		return target.exists
	}

	private func tapNormalLink() throws {
		let normalLink = app.links["Read the design notes"]
		guard waitForHittableReaderTarget(normalLink, description: "the normal fixture link") else { return }
		normalLink.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
		XCTAssertFalse(
			app.buttons["View image"].exists || app.buttons["Open link"].exists,
			"The normal-link helper hit the linked-image dialog; the fixture target should be accessible directly.",
		)
	}

	private func waitForHittableReaderTarget(_ target: XCUIElement, description: String) -> Bool {
		let reader = app.scrollViews["article-reader-scroll-view"]
		guard reader.waitForExistence(timeout: 5) else {
			XCTFail("The article reader did not appear while waiting for \(description).")
			return false
		}
		let webView = app.webViews.firstMatch
		guard webView.waitForExistence(timeout: 5) else {
			XCTFail("The article WebView did not appear while waiting for \(description).")
			return false
		}
		let deadline = Date().addingTimeInterval(20)
		var lastScrolledTargetFrame: CGRect?

		while Date() < deadline {
			if target.exists {
				// Do not scroll the outer reader until the WebView has reported a
				// full article-sized frame. While it is still collapsed during
				// HTML measurement, a swipe can be interpreted as article-boundary
				// navigation and replace the rich fixture with another article.
				let readerFrame = reader.frame
				let webViewFrame = webView.frame
				let targetFrame = target.frame
				let usableReaderFrame = visibleReaderFrame(reader)
				// Validate the same point we will tap. Requiring the entire image
				// to fit can oscillate between scroll positions even with its center visible.
				let tapPoint = CGPoint(x: targetFrame.midX, y: targetFrame.midY)
				let targetIsUsable = targetFrame.isEmpty == false
					&& target.isHittable && usableReaderFrame.contains(tapPoint)
				if targetIsUsable, webViewFrame.contains(tapPoint) {
					return true
				}
				if webViewFrame.height > readerFrame.height, targetFrame.isEmpty == false {
					if (tapPoint.y < usableReaderFrame.minY || tapPoint.y > usableReaderFrame.maxY),
						lastScrolledTargetFrame != targetFrame {
						// A full swipe can move the center from below the controls to
						// above the navigation bar, then repeat in the other direction.
						// Move toward the visible center without release momentum.
						let maximumDrag = usableReaderFrame.height * 0.35
						let displacement = min(maximumDrag, max(-maximumDrag, usableReaderFrame.midY - tapPoint.y))
						let start = reader.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(
							dx: usableReaderFrame.midX - readerFrame.minX,
							dy: usableReaderFrame.midY - readerFrame.minY,
						))
						let end = start.withOffset(CGVector(dx: 0, dy: displacement))
						start.press(forDuration: 0.01, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.15)
						lastScrolledTargetFrame = targetFrame
					}
				}
			}

			RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
		}

		XCTFail("Timed out waiting for \(description) to finish rendering and become hittable.")
		return false
	}

	private func visibleReaderFrame(_ reader: XCUIElement) -> CGRect {
		var frame = reader.frame
		let controls = app.otherElements["article-reader-controls"]
		guard controls.exists else { return frame }
		let controlsFrame = controls.frame
		guard controlsFrame.minY > frame.minY, controlsFrame.minY < frame.maxY else { return frame }
		frame.size.height = controlsFrame.minY - frame.minY
		return frame
	}

	private func attachScreenshot(named name: String) {
		let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
		attachment.name = name
		attachment.lifetime = .keepAlways
		add(attachment)
	}
}

/// Launch-order proofs for the opt-in DEBUG real-model fixture. Each test waits
/// for visible ArticleList content while the fixture's /sync request remains
/// held for 30 seconds; no refresh action is used to make the content appear.
@MainActor
final class PigeonReaderRealStartupUITests: XCTestCase {
	private var app: XCUIApplication!

	private var articleList: XCUIElement {
		app.collectionViews.matching(NSPredicate(format: "identifier BEGINSWITH %@", "collection-pane-")).firstMatch
	}

	override func setUp() async throws {
		continueAfterFailure = false
		app = XCUIApplication()
		// These tests exercise the library list; PigeonHomeTilesUITests covers the tile home.
		app.launchEnvironment["PIGEON_UI_TEST_HOME"] = "list"
		XCUIDevice.shared.orientation = .portrait
	}

	override func tearDown() async throws {
		if (testRun?.failureCount ?? 0) > 0 {
			let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
			screenshot.name = "Startup failure"
			screenshot.lifetime = .keepAlways
			add(screenshot)
			if app.state == .runningForeground {
				let hierarchy = XCTAttachment(string: app.debugDescription)
				hierarchy.name = "Startup accessibility hierarchy"
				hierarchy.lifetime = .keepAlways
				add(hierarchy)
			}
		}
	}

	func testEmptyColdTodayShowsArticleBeforeFullSyncCompletes() throws {
		launch()
		assertHomeIsVisible()
		app.buttons["Today"].tap()

		let story = app.staticTexts["Cold-start story appears before sync finishes"]
		XCTAssertTrue(story.waitForExistence(timeout: 8))
		XCTAssertTrue(app.navigationBars["Today (1)"].waitForExistence(timeout: 2))
		XCTAssertTrue(articleList.exists)
		XCTAssertFalse(app.staticTexts["Loading stories"].exists)
		attachScreenshot(named: "real-startup-empty-cold-today-before-sync")
	}

	func testCachedSelectedListShowsSavedArticlesDuringSlowSync() throws {
		launch(with: "-reader-real-startup-cached-selected-list")
		assertHomeIsVisible()
		let todayCount = XCTNSPredicateExpectation(
			predicate: NSPredicate(format: "value == %@", "2 unread"),
			object: app.buttons["Today"],
		)
		XCTAssertEqual(XCTWaiter.wait(for: [todayCount], timeout: 5), .completed)
		attachScreenshot(named: "home-live-counts-before-sync")
		let feed = app.buttons["Launch Fixture Reads"]
		XCTAssertTrue(feed.waitForExistence(timeout: 5))
		feed.tap()

		let firstStory = app.staticTexts["Saved story remains visible during slow updates"]
		XCTAssertTrue(firstStory.waitForExistence(timeout: 8))
		XCTAssertTrue(app.staticTexts["A second saved story proves the list is real"].exists)
		XCTAssertFalse(app.staticTexts["Loading stories"].exists)
		attachScreenshot(named: "real-startup-cached-selected-list-during-sync")
	}

	func testReplayFailureKeepsCachedArticlesVisible() throws {
		launch(with: "-reader-real-startup-replay-failure")
		assertHomeIsVisible()
		XCTAssertTrue(app.staticTexts["Launch fixture replay failed (503)."].waitForExistence(timeout: 8))
		let feed = app.buttons["Launch Fixture Reads"]
		XCTAssertTrue(feed.waitForExistence(timeout: 5))
		feed.tap()

		let visibleStory = app.staticTexts["A second saved story proves the list is real"]
		XCTAssertTrue(visibleStory.waitForExistence(timeout: 8))
		XCTAssertFalse(app.staticTexts["Saved story remains visible during slow updates"].exists)
		XCTAssertFalse(app.staticTexts["Loading stories"].exists)
		attachScreenshot(named: "real-startup-replay-failure-with-cached-list")
	}

	func testForYouLoadsFromHomeBeforeFullSyncCompletes() throws {
		launch()
		assertHomeIsVisible()
		app.buttons["For You"].tap()

		let story = app.staticTexts["Cold-start story appears before sync finishes"]
		XCTAssertTrue(story.waitForExistence(timeout: 8))
		XCTAssertTrue(articleList.exists)
		XCTAssertFalse(app.staticTexts["Loading stories"].exists)
		attachScreenshot(named: "real-startup-for-you-from-home")
	}

	func testCachedStartupShowsSavedHomeAndRestoresStories() throws {
		XCUIDevice.shared.orientation = .portrait
		assertCachedStartupShowsSavedHomeAndRestoresStories()
	}

	func testIPadLandscapeStartupShowsSavedHomeAndRestoresStories() throws {
		try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad landscape startup coverage")
		XCUIDevice.shared.orientation = .landscapeLeft
		defer { XCUIDevice.shared.orientation = .portrait }
		assertCachedStartupShowsSavedHomeAndRestoresStories()
	}

	private func assertCachedStartupShowsSavedHomeAndRestoresStories(file: StaticString = #filePath, line: UInt = #line) {
		app.launchArguments = [
			"-reader-real-startup", "-reader-real-startup-cached-selected-list",
			"-reader-delay-initial-snapshot", "-reader-reset-reader-state",
		]
		app.launchWithoutAnimations()
		attachScreenshot(named: "cached-startup-saved-home")

		let loading = app.descendants(matching: .any)["library-startup-loading"].firstMatch
		let homes = app.buttons.matching(identifier: "For You")
		XCTAssertTrue(homes.firstMatch.waitForExistence(timeout: 2), file: file, line: line)
		guard let home = homes.allElementsBoundByIndex.first(where: { $0.isHittable }) else {
			return XCTFail("The saved Home control is not visible.", file: file, line: line)
		}
		XCTAssertTrue(home.isHittable, file: file, line: line)
		XCTAssertFalse(loading.exists, file: file, line: line)
		XCTAssertFalse(app.staticTexts["No recommendations yet"].exists, file: file, line: line)
		XCTAssertFalse(app.staticTexts["No stories yet"].exists, file: file, line: line)

		let feeds = app.buttons.matching(identifier: "Launch Fixture Reads")
		XCTAssertTrue(feeds.firstMatch.waitForExistence(timeout: 2), file: file, line: line)
		// The landscape split view remains mounted beneath Home. Interact
		// with the visible control instead of an offscreen duplicate.
		guard let feed = feeds.allElementsBoundByIndex.first(where: { $0.isHittable }) else {
			return XCTFail("The saved feed is not available on Home.", file: file, line: line)
		}
		XCTAssertFalse(loading.exists, file: file, line: line)
		XCTAssertEqual(feed.value as? String, "2 unread", file: file, line: line)
		XCTAssertTrue(app.buttons.matching(identifier: "For You").allElementsBoundByIndex.contains(where: { $0.isHittable }), file: file, line: line)
		attachScreenshot(named: "cached-startup-home-with-saved-feeds")
		feed.tap()
		let firstSavedStory = app.staticTexts["Saved story remains visible during slow updates"]
		// The loading placeholder hides its "Loading stories" text from
		// accessibility and is exposed as one element with this identifier.
		let loadingPlaceholder = app.descendants(matching: .any)["collection-loading-placeholder"]
		let selectedFeedReady = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
			loadingPlaceholder.exists || firstSavedStory.exists
		}, object: nil)
		XCTAssertEqual(XCTWaiter.wait(for: [selectedFeedReady], timeout: 2), .completed, file: file, line: line)
		XCTAssertTrue(
			firstSavedStory.waitForExistence(timeout: 20),
			file: file, line: line,
		)
		XCTAssertTrue(app.staticTexts["A second saved story proves the list is real"].exists, file: file, line: line)
		attachScreenshot(named: "cached-startup-restored-stories")
	}

	private func assertHomeIsVisible(file: StaticString = #filePath, line: UInt = #line) {
		// The loading screen shares the Pigeon title, so wait for an actual
		// Home control before checking that startup has completed.
		let homeReady = XCTNSPredicateExpectation(
			predicate: NSPredicate(format: "isHittable == true"),
			object: app.buttons["For You"],
		)
		XCTAssertEqual(XCTWaiter.wait(for: [homeReady], timeout: 8), .completed, file: file, line: line)
		XCTAssertTrue(app.buttons["Today"].isHittable, file: file, line: line)
		XCTAssertFalse(app.scrollViews["article-reader-scroll-view"].exists, file: file, line: line)
		attachScreenshot(named: "home-on-launch")
	}

	private func launch(with extraArgument: String? = nil) {
		var arguments = ["-reader-real-startup", "-reader-reset-reader-state"]
		if let extraArgument {
			arguments.append(extraArgument)
		}
		app.launchArguments = arguments
		app.launchWithoutAnimations()
	}

	private func attachScreenshot(named name: String) {
		let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
		attachment.name = name
		attachment.lifetime = .keepAlways
		add(attachment)
	}
}

@MainActor
final class PigeonDeepLinkUITests: XCTestCase {
	private var app: XCUIApplication!
	private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

	override func setUp() async throws {
		continueAfterFailure = false
		if springboard.alerts.buttons["Cancel"].firstMatch.exists {
			springboard.alerts.buttons["Cancel"].firstMatch.tap()
		}
		app = XCUIApplication()
		// These tests exercise the library list; PigeonHomeTilesUITests covers the tile home.
		app.launchEnvironment["PIGEON_UI_TEST_HOME"] = "list"
		app.launchArguments = ["-reader-sample-data", "-reader-show-sidebar", "-reader-reset-reader-state"]
		app.launchWithoutAnimations()
		XCTAssertTrue(app.buttons["reader-sidebar-item-forYou"].waitForExistence(timeout: 15))
	}

	override func tearDown() async throws {
		if (testRun?.failureCount ?? 0) > 0 {
			attachScreenshot("deep-link-failure")
			for (name, application) in [("Pigeon", app!), ("SpringBoard", springboard)] {
				let attachment = XCTAttachment(string: application.debugDescription)
				attachment.name = "\(name) deep-link hierarchy"
				attachment.lifetime = .keepAlways
				add(attachment)
			}
		}
	}

	func testRealURLsOpenFeedFolderAndArticle() throws {
		try openDeepLink("pigeon://feed/feed/1")
		XCTAssertTrue(app.navigationBars["Dense Discovery"].waitForExistence(timeout: 10))
		attachScreenshot("real-feed-deep-link")
		try openDeepLink("pigeon://folder/user/-/label/Design")
		XCTAssertTrue(app.navigationBars["Design"].waitForExistence(timeout: 10))
		attachScreenshot("real-folder-deep-link")
		try openDeepLink("pigeon://article/preview-1?collection=forYou")
		XCTAssertTrue(app.descendants(matching: .any)["article-back-to-feed"].waitForExistence(timeout: 10))
		XCTAssertTrue(app.staticTexts["Designing calmer tools for people who read every day"].exists)
		attachScreenshot("real-article-deep-link")
		try openDeepLink("pigeon://feed/feed/1", fromBackground: false)
		XCTAssertTrue(app.navigationBars["Dense Discovery"].waitForExistence(timeout: 10))
		XCTAssertFalse(app.descendants(matching: .any)["article-back-to-feed"].exists)
		attachScreenshot("real-foreground-feed-deep-link")
	}

	func testRealURLPreservesALiteralPercentEncodedFolderName() throws {
		let folder = app.staticTexts["Design"]
		XCTAssertTrue(folder.waitForExistence(timeout: 5))
		folder.press(forDuration: 1.2)
		let rename = app.buttons["Rename Folder"]
		XCTAssertTrue(rename.waitForExistence(timeout: 5))
		rename.tap()
		let field = app.textFields["rename-folder-name"]
		XCTAssertTrue(field.waitForExistence(timeout: 5))
		field.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
		let existing = field.value as? String ?? ""
		field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.utf16.count) + "Design%2FHome")
		XCTAssertEqual(field.value as? String, "Design%2FHome")
		app.buttons["Save"].tap()
		XCTAssertTrue(app.staticTexts["Design%2FHome"].waitForExistence(timeout: 10))
		try openDeepLink("pigeon://folder/user/-/label/Design%252FHome")
		XCTAssertTrue(app.navigationBars["Design%2FHome"].waitForExistence(timeout: 10))
		attachScreenshot("real-literal-percent-folder-deep-link")
	}

	private func openDeepLink(_ text: String, fromBackground: Bool = true) throws {
		let url = try XCTUnwrap(URL(string: text))
		// Assert on SpringBoard's visible UI rather than XCUIApplication.state: under heavy
		// load the state report lags well behind the screen (CI run 41638484393 timed out
		// waiting for .runningBackground while the Home screen was already showing).
		let homeScreen = springboard.otherElements["Home screen icons"]
		if fromBackground {
			XCUIDevice.shared.press(.home)
			XCTAssertTrue(homeScreen.waitForExistence(timeout: 30), "Pressing Home should show the Home screen")
		}
		// Dispatch through the OS's registered URL handler. Safari's own animation
		// quiescence can otherwise add repeated minute-long waits to routing tests.
		// Do not activate Pigeon directly: the destination assertions prove URL delivery.
		XCUIDevice.shared.system.open(url)
		if fromBackground {
			XCTAssertTrue(homeScreen.waitForNonExistence(timeout: 30), "Pigeon should replace the Home screen after the system URL handoff")
		}
	}

	private func attachScreenshot(_ name: String) {
		let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
		attachment.name = name
		attachment.lifetime = .keepAlways
		add(attachment)
	}
}
