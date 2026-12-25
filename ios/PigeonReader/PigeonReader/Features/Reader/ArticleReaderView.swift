import Foundation
import SwiftUI
import UIKit

struct ArticleReaderView: View {
	let article: Recommendation
	var isEditorial = false
	@State private var citation: EditorialArticle?
	@State private var followSeed: Recommendation?
	@Environment(ReaderAppModel.self) private var model
	@Environment(\.horizontalSizeClass) private var horizontalSizeClass
	@Environment(\.openURL) private var openURL
	@Environment(\.scenePhase) private var scenePhase
	@Environment(\.accessibilityReduceMotion) private var reduceMotion
	@State private var selectedMode = ReaderMode.feedContent
	@State private var activeArticleID: String?
	@State private var readerDocument: ReaderViewDocument?
	@State private var readerDocumentArticleID: String?
	@State private var readerViewArticleID: String?
	@State private var readerViewState = ReaderViewLoadState.idle
	@State private var scrollPosition = ScrollPosition()
	@State private var pendingRestoredDepth: Double?
	@State private var pendingReaderAnchor: ReaderAnchorRequest?
	@State private var readerLayouts: [String: ReaderHTMLLayout] = [:]
	@State private var readerAnchors: [String: ReaderScrollAnchor] = [:]
	@State private var outerScrollOffset: CGFloat = 0
	@State private var articleBodyFrameMinY: CGFloat?
	@State private var articleBodyContentOrigin: CGFloat?
	@State private var isScrollInteractionActive = false
	@State private var isUserScrolling = false
	@State private var boundaryPullController = ReaderBoundaryPullController()
	@State private var boundaryNavigationInProgress = false
	@State private var modeResolutionArticleID: String?
	@State private var restoredModeForArticle: ReaderMode?
	@State private var isArticleBodyLaidOut = false
	@State private var isShowingReadingSettings = false
	@State private var saveConfirmation: ReaderSaveConfirmation?
	@State private var isShowingSavedOriginal = false

	private var currentArticle: Recommendation {
		model.article(withId: article.id) ?? article
	}

	private var isShowingArticleBody: Bool {
		switch readerMode(for: currentArticle) {
		case .feedContent, .readerView:
			true
		case .website:
			false
		}
	}

	var body: some View {
		let current = currentArticle
		let visibleMode = readerMode(for: current)
		VStack(spacing: 0) {
			compactBackBar
			if visibleMode == .website, let originalURL = current.safeOriginalURL {
				VStack(spacing: 0) {
					ScrollView {
						readerHeader(for: current, mode: visibleMode)
							.padding(.horizontal)
							.padding(.vertical, 16)
					}
					.scrollBounceBehavior(.basedOnSize)
					.frame(maxHeight: 320)
					Divider()

					ArticleWebsiteView(articleID: current.id, url: originalURL)
						.frame(maxWidth: .infinity, maxHeight: .infinity)
				}
			} else {
				ReaderBoundaryPullContainer(controller: boundaryPullController) {
					GeometryReader { geometry in
						let margin = model.readerTypography.horizontalMargin
						let columnWidth = min(
							max(geometry.size.width, 1),
							model.readerTypography.columnWidth + (margin * 2),
						)
						ScrollView(.vertical) {
							VStack(alignment: .leading, spacing: 18) {
								readerHeader(for: current, mode: visibleMode)

								Divider()

								articleContent(for: current)
							}
							.padding(.horizontal, margin)
							.padding(.vertical, 24)
							.frame(width: columnWidth, alignment: .leading)
							.frame(maxWidth: .infinity, alignment: .center)
							.clipped()
							.background {
								ReaderBoundarySwipeRecognizer(
									boundaryState: { boundaryPullController.boundaryState },
									onPullBegan: { startedAt, direction in
										beginBoundaryPull(
											startedAt: startedAt,
											direction: direction,
											article: current,
										)
									},
									onPullChanged: { startedAt, direction, translationX, translationY in
										updateBoundaryPull(
											startedAt: startedAt,
											direction: direction,
											translationX: translationX,
											translationY: translationY,
											article: current,
										)
									},
									onPullEnded: { startedAt, direction, translationX, translationY in
										endBoundaryPull(
											startedAt: startedAt,
											direction: direction,
											translationX: translationX,
											translationY: translationY,
											article: current,
										)
									},
									onPullCancelled: cancelBoundaryPull,
								)
							}
						}
						.accessibilityIdentifier("article-reader-scroll-view")
						.coordinateSpace(name: ReaderScrollCoordinateSpace.name)
						.scrollPosition($scrollPosition)
						.scrollBounceBehavior(.basedOnSize, axes: .horizontal)
						.onScrollGeometryChange(for: ArticleScrollGeometry.self) { geometry in
							ArticleScrollGeometry(geometry)
						} action: { _, geometry in
							boundaryPullController.boundaryState = geometry.boundaryState
							outerScrollOffset = geometry.offset
							updateReaderAnchor(
								for: current,
								mode: visibleMode,
								geometry: geometry,
							)
							if restorePendingReaderAnchor(for: current, mode: visibleMode, geometry: geometry) {
								return
							}
							let isBodyLaidOut = isArticleBodyLaidOut && isShowingArticleBody
							if let pendingRestoredDepth {
								if geometry.maximumOffset > 1,
									pendingReaderAnchor == nil,
									isScrollInteractionActive == false {
									scrollPosition.scrollTo(y: pendingRestoredDepth * geometry.maximumOffset)
									self.pendingRestoredDepth = nil
									return
								}
								guard ArticleReadingProgress.shouldConsumePendingRestoredDepth(
									pendingDepth: pendingRestoredDepth,
									maximumOffset: Double(geometry.maximumOffset),
									isBodyLaidOut: isBodyLaidOut,
								) else {
									return
								}
								self.pendingRestoredDepth = nil
							}
							let depth = ArticleReadingProgress.depth(
								offset: Double(geometry.offset),
								maximumOffset: Double(geometry.maximumOffset),
								contentHeight: Double(geometry.contentHeight),
								isBodyLaidOut: isBodyLaidOut,
							)
							// Restoring a far-away page or reflowing text is not a
							// reading gesture. Keep the existing short-story policy.
							let canScroll = geometry.maximumOffset > 1
							if isBodyLaidOut && (isUserScrolling || !canScroll) {
								model.recordScrollDepth(itemId: current.id, depth: depth, canScroll: canScroll)
								if isUserScrolling && canScroll {
									model.recordReaderMovement(depth, for: current)
								}
							}
						}
						.onScrollPhaseChange { _, phase in
							isScrollInteractionActive = phase != .idle
							isUserScrolling = phase == .interacting || phase == .decelerating
							if phase == .tracking || phase == .interacting {
								pendingReaderAnchor = nil
								pendingRestoredDepth = nil
							}
							if phase == .idle {
								_ = restorePendingReaderAnchor(for: current, mode: visibleMode, geometry: nil)
							}
						}
					}
					.id(current.id)
					.background(readerBackground)
				}
			}
		}
		.background(readerBackground)
		.readerThemeColorScheme(
			ReaderThemeColorSchemePlacement.resolve(
				theme: model.readerTypography.theme,
				isCompactReader: isCompactReader,
			)
		)
		.navigationTitle(current.source)
		.navigationBarTitleDisplayMode(.inline)
		.navigationBarBackButtonHidden(!isEditorial)
		.background {
			if isCompactReader && !isEditorial {
				ReaderBackSwipeRecognizer(onBack: showFeedIfCompact)
			}
		}
		.safeAreaInset(edge: .bottom, spacing: 0) {
			ArticleReaderControlsBar(
				article: current,
				barBackground: readerBarBackground,
				onShowReadingControls: showReadingSettings,
				onSaveConfirmation: { confirmation in
					withAnimation(ReaderMotion.animation(reduceMotion: reduceMotion)) {
						saveConfirmation = confirmation
					}
				},
			)
				.id(current.id)
				// The inset sits outside the reader's environment-only override on
				// iPad, so the bar takes the theme's scheme itself (Sepia stays light).
				.readerThemeColorScheme(
					ReaderThemeColorSchemePlacement.resolve(
						theme: model.readerTypography.theme,
						isCompactReader: isCompactReader,
					)
				)
		}
		.toolbar {
			ToolbarItem(placement: .topBarTrailing) {
				Menu("More", systemImage: "ellipsis.circle") {
					if !isEditorial {
						Button("Previous story", systemImage: "chevron.up") {
							navigateFromBoundary(.previous, from: current)
						}
						.disabled(model.canNavigateArticle(.previous) == false)
						Button("Next story", systemImage: "chevron.down") {
							navigateFromBoundary(.next, from: current)
						}
						.disabled(model.canNavigateArticle(.next) == false)
						Divider()
					}
					Button("Follow Story", systemImage: "bookmark.circle") { followSeed = current }
					.accessibilityIdentifier("article-follow-story")
					Button(
						current.isStarred ? "Unstar" : "Star",
						systemImage: current.isStarred ? "star.fill" : "star",
					) {
						toggleStar(for: current)
					}
					.keyboardShortcut("s", modifiers: .command)
					.accessibilityIdentifier("article-reader-star")

					Divider()
					Button("Suggest more like this", systemImage: "plus.circle") {
						Task { await model.recordPreference(.moreLikeThis, for: current) }
					}

					Menu("Preferences", systemImage: "hand.thumbsup") {
						ArticlePreferenceActions(article: current)
					}

					if !isEditorial {
						Divider()
						Button("Settings", systemImage: "gearshape") {
							model.isShowingSettings = true
						}
						.keyboardShortcut(",", modifiers: .command)
					}
				}
				.accessibilityIdentifier("article-reader-more")
			}
		}
		.sheet(item: $citation) { route in
			NavigationStack {
				EditorialReader(id: route.id)
					.toolbar {
						ToolbarItem(placement: .cancellationAction) {
							Button("Close", systemImage: "xmark") { citation = nil }
						}
					}
			}
		}
		.sheet(item: $followSeed) { seed in
			FollowStorySheet(article: seed)
		}
		.sheet(isPresented: $isShowingReadingSettings) {
			ReaderReadingSettingsView(settings: model.readerTypography)
		}
		.fullScreenCover(isPresented: $isShowingSavedOriginal) {
			if let url = current.safeOriginalURL {
				SafariView(url: url, onDone: { isShowingSavedOriginal = false })
					.ignoresSafeArea()
			}
		}
		.task(id: ArticleReaderModeResolutionIdentity(
			articleID: current.id,
			feedKey: current.feedKey,
			hasOriginalURL: current.safeOriginalURL != nil,
		)) {
			let restoredMode = ReaderMode.displayMode(
				stored: model.readerMode(for: current.feedKey),
				hasOriginalURL: current.safeOriginalURL != nil,
			)
			let isYouTubeVideo = YouTubeVideo(url: current.safeOriginalURL) != nil
			modeResolutionArticleID = current.id
			restoredModeForArticle = restoredMode
			selectedMode = restoredMode
			readerDocument = nil
			readerDocumentArticleID = nil
			readerViewArticleID = nil
			readerViewState = isYouTubeVideo || current.safeOriginalURL == nil ? .unavailable : .idle
		}
		.task(id: readerRequestID(for: current)) {
			isArticleBodyLaidOut = false
			resetReaderViewState(for: current)
			await loadReaderViewIfNeeded(for: current)
		}
		.task(id: "reader-prewarm-\(current.id)") {
			if !isEditorial { await prepareNextArticle(after: current) }
		}
		.task(id: model.readerPreparation.contentIdentity(for: current)) {
			if let previousArticleID = activeArticleID,
				previousArticleID != current.id,
				let previousArticle = model.article(withId: previousArticleID) {
				persistReaderAnchors(for: previousArticle)
			}
			let activeKeys = Set([ReaderMode.feedContent, .readerView].map { readerContentKey(article: current, mode: $0) })
			readerLayouts = readerLayouts.filter { activeKeys.contains($0.key) }
			readerAnchors = readerAnchors.filter { activeKeys.contains($0.key) }
			activeArticleID = current.id
			isUserScrolling = false
			boundaryNavigationInProgress = false
			boundaryPullController.cancel()
			saveConfirmation = nil
			scrollPosition = ScrollPosition()
			outerScrollOffset = 0
			articleBodyFrameMinY = nil
			articleBodyContentOrigin = nil
			queuePendingAnchor(for: current, mode: readerMode(for: current))
			pendingRestoredDepth = model.articleScrollOffset(for: current)
			await model.recordExplicitOpen(for: current)
		}
		.onChange(of: ArticleReaderContentIdentity(articleID: current.id, mode: selectedMode), initial: true) { previous, currentIdentity in
			scrollPosition = ScrollPosition()
			pendingRestoredDepth = ArticleReaderContentIdentity.pendingRestoredDepth(
				previous: previous,
				current: currentIdentity,
				savedDepth: model.articleScrollOffset(for: current),
				preserveSavedDepth: modeResolutionArticleID != currentIdentity.articleID
					|| restoredModeForArticle == currentIdentity.mode,
			)
		}
		.onPreferenceChange(ArticleBodyLayoutKey.self) { isLaidOut in
			isArticleBodyLaidOut = isLaidOut
		}
		.task(id: ReadingMonitorID(articleID: current.id, isActive: isReadingVisible)) {
			guard isReadingVisible else {
				return
			}
			await model.monitorActiveReading(for: current.id)
		}
		.onChange(of: selectedMode) { _, newMode in
			persistReaderAnchors(for: current)
			saveConfirmation = nil
			boundaryPullController.cancel()
			readerLayouts.removeValue(forKey: readerContentKey(article: current, mode: newMode))
			articleBodyFrameMinY = nil
			articleBodyContentOrigin = nil
			outerScrollOffset = 0
			queuePendingAnchor(for: current, mode: newMode)
			if newMode == .readerView && YouTubeVideo(url: current.safeOriginalURL) != nil {
				return
			}
			model.setReaderMode(newMode, for: current)
			if newMode != .readerView {
				readerViewState = newMode == .feedContent ? .idle : .unavailable
			}
		}
		.modifier(ReaderSaveConfirmationModifier(confirmation: $saveConfirmation))
		.onDisappear {
			persistReaderAnchors(for: current)
			boundaryPullController.cancel()
			saveConfirmation = nil
		}
	}

	private func readerHeader(for article: Recommendation, mode: ReaderMode) -> some View {
		VStack(alignment: .leading, spacing: 12) {
			ArticleReaderHeaderView(
				article: article,
				selectedMode: mode,
				hasOriginalURL: article.safeOriginalURL != nil,
				textScale: model.readerTypography.textScale,
				canUseReaderView: YouTubeVideo(url: article.safeOriginalURL) == nil,
				onSelectMode: selectMode,
				onOpenOriginal: openOriginal,
			)
			WhatsNewCardView(article: article) { source in
				model.pauseActiveReading(for: article.id)
				citation = source
			}
		}
	}

	private func articleBody(
		for article: Recommendation,
		content: String,
		fallbackText: String,
		leadImageURL: URL? = nil,
		mode: ReaderMode,
		preparedBody: PreparedReaderBody? = nil,
	) -> some View {
		ArticleBodyView(
			content: content,
			fallbackText: fallbackText,
			baseURL: article.safeOriginalURL,
			leadImageURL: leadImageURL,
			textScale: model.readerTypography.textScale,
			lineHeight: model.readerTypography.lineHeight,
			theme: model.readerTypography.theme,
			remoteImagePolicy: model.readerTypography.remoteImagePolicy,
			imageProxySession: model.session,
			preparedBody: preparedBody,
			openedDestination: openInlineDestination,
			saveForLater: saveInlineDestination,
			onHTMLLayout: { layout in
				handleReaderLayout(layout, article: article, mode: mode)
			},
			onBodyFrameChange: { minY in
				handleArticleBodyFrameChange(minY, article: article, mode: mode)
			},
		)
		.id(ArticleBodyLayoutIdentity(articleID: article.id, content: content))
	}

	private func queuePendingAnchor(for article: Recommendation, mode: ReaderMode) {
		guard model.canRestoreLocalAnchor(for: article) else {
			pendingReaderAnchor = nil
			return
		}
		let key = readerContentKey(article: article, mode: mode)
		if let anchor = readerAnchors[key] ?? model.readerPreparation.scrollAnchor(for: article, mode: mode.rawValue) {
			pendingReaderAnchor = ReaderAnchorRequest(key: key, anchor: anchor)
		} else {
			pendingReaderAnchor = nil
		}
	}

	@ViewBuilder
	private func articleContent(for article: Recommendation) -> some View {
		switch readerMode(for: article) {
		case .feedContent where article.isSaved && article.isSavedVideo == false && article.savedState != .done:
			SavedArticleExtractionView(
				article: article,
				onOpenOriginal: { isShowingSavedOriginal = true },
				onRetry: { model.retrySavedExtraction(article) },
			)
			.task(id: article.id) {
				model.prioritizeSavedExtraction(for: article)
			}
		case .feedContent:
			VStack(alignment: .leading, spacing: 18) {
				if let video = YouTubeVideo(url: article.safeOriginalURL) {
					YouTubeVideoSection(
						article: article,
						video: video,
						playbackAllowed: isReadingVisible,
						textScale: model.readerTypography.textScale,
						onOpenYouTube: openOriginal,
						onOpenLink: openYouTubeLink,
					)
				}
				if article.hasReadableHTML == false, model.articleIDsLoadingBody.contains(article.id) {
					HStack(spacing: 10) {
						ProgressView()
						Text("Loading the story…")
							.foregroundStyle(.pigeonSecondary)
					}
					.frame(maxWidth: .infinity, alignment: .leading)
					.accessibilityElement(children: .combine)
					.accessibilityIdentifier("article-body-loading")
				} else {
					articleBody(
						for: article,
						content: article.html,
						fallbackText: article.text ?? article.title,
						mode: .feedContent,
						preparedBody: model.readerPreparation.preparedBody(for: article),
					)
				}
			}
			.task(id: article.id) {
				await model.ensureArticleBody(for: article)
			}
		case .readerView:
			readerViewContent(for: article)
		case .website:
			EmptyView()
		}
	}

	@ViewBuilder
	private func readerViewContent(for article: Recommendation) -> some View {
		// A new title must never briefly display the previous story's document
		// while its request task is being replaced.
		let visibleState: ReaderViewLoadState = readerViewArticleID == article.id ? readerViewState : .loading
		switch visibleState {
		case .idle:
			Color.clear
				.frame(maxWidth: .infinity, minHeight: 1)
		case .loading:
			ReaderPreparationPlaceholder()
		case .unavailable:
			ContentUnavailableView(
				"Reader View unavailable",
				systemImage: "book.pages",
				description: Text("This article does not have an original web address."),
			)
		case .failed(let message):
			readerViewFailure(message: message, article: article, showingFeedContent: false)
		case .fallback(let message):
			readerViewFailure(message: message, article: article, showingFeedContent: true)
		case .loaded:
			if let readerDocument,
				ReaderViewDocumentOwnership.shouldApply(
					extractedArticleID: readerDocumentArticleID ?? "",
					visibleArticleID: article.id,
				) {
				VStack(alignment: .leading, spacing: 12) {
					if let byline = readerDocument.byline {
						Text(byline)
							.font(.subheadline)
							.foregroundStyle(.pigeonSecondary)
					}
					// ArticleBodyView prepares once off the main actor, keyed by
					// exact HTML and source URL. Scroll updates reuse that body.
					articleBody(
						for: article,
						content: readerDocument.contentHTML,
						fallbackText: readerDocument.excerpt ?? article.text ?? article.title,
						leadImageURL: readerDocument.leadImageURL,
						mode: .readerView,
					)
				}
				.accessibilityElement(children: .contain)
				.accessibilityIdentifier("reader-view-loaded-content")
			} else {
				Text("Reader View returned no article content.")
					.foregroundStyle(.pigeonSecondary)
			}
		}
	}

	private func readerRequestID(for article: Recommendation) -> String {
		readerContentKey(article: article, mode: selectedMode)
	}

	private func readerMode(for article: Recommendation) -> ReaderMode {
		if selectedMode == .readerView, YouTubeVideo(url: article.safeOriginalURL) != nil {
			return .feedContent
		}
		return selectedMode
	}

	private func selectMode(_ mode: ReaderMode) {
		let isYouTubeVideo = YouTubeVideo(url: currentArticle.safeOriginalURL) != nil
		guard mode == .feedContent
			|| (mode == .website && currentArticle.safeOriginalURL != nil)
			|| (mode == .readerView && isYouTubeVideo == false && currentArticle.safeOriginalURL != nil) else {
			return
		}
		selectedMode = mode
	}

	private func applyReaderViewOutcome(
		_ state: ReaderViewLoadState,
		document: ReaderViewDocument? = nil,
		for article: Recommendation,
	) {
		guard ReaderViewDocumentOwnership.shouldApply(
			extractedArticleID: article.id,
			visibleArticleID: currentArticle.id,
		) else {
			return
		}
		if let document {
			readerDocument = document
		}
		readerDocumentArticleID = article.id
		readerViewArticleID = article.id
		readerViewState = state
	}

	private func loadReaderViewIfNeeded(for article: Recommendation) async {
		guard selectedMode == .readerView, YouTubeVideo(url: article.safeOriginalURL) == nil else {
			return
		}
		guard article.safeOriginalURL != nil else {
			applyReaderViewOutcome(.unavailable, for: article)
			return
		}
		if let cached = model.readerPreparation.cachedReaderDocument(for: article) {
			guard isEditorial || model.selectedArticleID == article.id, selectedMode == .readerView else { return }
			readerDocument = cached
			readerDocumentArticleID = article.id
			readerViewArticleID = article.id
			readerViewState = .loaded
			return
		}

		readerViewState = .loading
		do {
			let document = try await model.loadReaderView(for: article)
			try Task.checkCancellation()
			applyReaderViewOutcome(.loaded, document: document, for: article)
		} catch is CancellationError {
			return
		} catch {
			let hasFeedContent = article.html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
			let failureState: ReaderViewLoadState = hasFeedContent
				? .fallback(error.localizedDescription)
				: .failed(error.localizedDescription)
			applyReaderViewOutcome(failureState, for: article)
		}
	}

	private func resetReaderViewState(for article: Recommendation) {
		readerViewArticleID = article.id
		readerDocumentArticleID = article.id
		readerDocument = model.readerPreparation.cachedReaderDocument(for: article)
		readerViewState = article.safeOriginalURL != nil
			&& YouTubeVideo(url: article.safeOriginalURL) == nil
			? (readerDocument == nil ? .idle : .loaded)
			: .unavailable
	}

	private func prepareNextArticle(after article: Recommendation) async {
		guard let next = model.articleTarget(for: .next, from: article) else {
			return
		}
		await model.readerPreparation.prepare(article: next)
	}

	private func readerContentKey(article: Recommendation, mode: ReaderMode) -> String {
		"\(model.readerPreparation.contentIdentity(for: article))|\(mode.rawValue)"
	}

	private func updateReaderAnchor(
		for article: Recommendation,
		mode: ReaderMode,
		geometry: ArticleScrollGeometry,
	) {
		let key = readerContentKey(article: article, mode: mode)
		guard pendingReaderAnchor?.key != key,
			let bodyFrameMinY = articleBodyFrameMinY,
			let layout = readerLayouts[key],
			let anchor = layout.anchor(at: Double(-bodyFrameMinY)) else {
			return
		}
		readerAnchors[key] = anchor
		_ = geometry
	}

	@discardableResult
	private func restorePendingReaderAnchor(
		for article: Recommendation,
		mode: ReaderMode,
		geometry: ArticleScrollGeometry?,
	) -> Bool {
		guard isScrollInteractionActive == false,
			let request = pendingReaderAnchor,
			request.key == readerContentKey(article: article, mode: mode),
			let layout = readerLayouts[request.key] else {
			return false
		}
		guard let target = layout.documentOffset(for: request.anchor) else {
			if layout.anchors.isEmpty == false {
				pendingReaderAnchor = nil
			}
			return false
		}
		guard let bodyFrameMinY = articleBodyFrameMinY else {
			return false
		}

		let currentOffset = geometry?.offset ?? outerScrollOffset
		let bodyOrigin = bodyFrameMinY + currentOffset
		scrollPosition.scrollTo(y: max(bodyOrigin + CGFloat(target), 0))
		pendingReaderAnchor = nil
		pendingRestoredDepth = nil
		return true
	}

	private func handleReaderLayout(
		_ layout: ReaderHTMLLayout,
		article: Recommendation,
		mode: ReaderMode,
	) {
		guard isEditorial || model.selectedArticleID == article.id else {
			return
		}
		let key = readerContentKey(article: article, mode: mode)
		let previousLayout = readerLayouts[key]
		guard previousLayout != layout else {
			return
		}
		readerLayouts[key] = layout

		if pendingReaderAnchor?.key == key {
			if layout.anchors.isEmpty {
				pendingReaderAnchor = nil
			} else {
				_ = restorePendingReaderAnchor(for: article, mode: mode, geometry: nil)
			}
			return
		}

		guard let previousLayout,
			previousLayout.anchors.isEmpty == false,
			layout.anchors.isEmpty == false,
			let anchor = readerAnchors[key]
				?? model.readerPreparation.scrollAnchor(for: article, mode: mode.rawValue) else {
			return
		}
		pendingReaderAnchor = ReaderAnchorRequest(key: key, anchor: anchor)
		_ = restorePendingReaderAnchor(for: article, mode: mode, geometry: nil)
	}

	private func handleArticleBodyFrameChange(
		_ minY: CGFloat,
		article: Recommendation,
		mode: ReaderMode,
	) {
		guard isEditorial || model.selectedArticleID == article.id else {
			return
		}
		let contentOrigin = minY + outerScrollOffset
		let didContentMove = articleBodyContentOrigin.map { abs($0 - contentOrigin) > 0.5 } ?? false
		articleBodyFrameMinY = minY
		articleBodyContentOrigin = contentOrigin
		let key = readerContentKey(article: article, mode: mode)
		if pendingReaderAnchor?.key != key {
			if didContentMove, isScrollInteractionActive == false, let previousAnchor = readerAnchors[key] {
				pendingReaderAnchor = ReaderAnchorRequest(key: key, anchor: previousAnchor)
			} else if let layout = readerLayouts[key], let anchor = layout.anchor(at: Double(-minY)) {
				readerAnchors[key] = anchor
			}
		}
		_ = restorePendingReaderAnchor(for: article, mode: mode, geometry: nil)
	}

	private func persistReaderAnchors(for article: Recommendation) {
		for mode in [ReaderMode.feedContent, .readerView] {
			let key = readerContentKey(article: article, mode: mode)
			guard let anchor = readerAnchors[key] else { continue }
			model.readerPreparation.cacheScrollAnchor(anchor, for: article, mode: mode.rawValue)
		}
	}

	@ViewBuilder
	private func readerViewFailure(message: String, article: Recommendation, showingFeedContent: Bool) -> some View {
		VStack(alignment: .leading, spacing: 12) {
			Label("Reader View unavailable", systemImage: "exclamationmark.triangle")
				.font(.headline)
			Text(message)
				.foregroundStyle(.pigeonSecondary)
			Button("Use Feed Content") {
				selectMode(.feedContent)
			}
			.buttonStyle(.borderedProminent)
			if showingFeedContent {
				articleBody(
					for: article,
					content: article.html,
					fallbackText: article.text ?? article.title,
					mode: .feedContent,
					preparedBody: model.readerPreparation.preparedBody(for: article),
				)
			}
		}
		.frame(maxWidth: .infinity, alignment: .leading)
	}

	private func beginBoundaryPull(
		startedAt: ReaderBoundaryNavigationState,
		direction: ReaderBoundaryNavigationDirection,
		article: Recommendation,
	) {
		guard !isEditorial, boundaryNavigationInProgress == false,
			boundaryPullController.state == nil,
			startedAt.isAtTop || startedAt.isAtBottom else {
			return
		}
		boundaryPullController.begin(
			articleID: article.id,
			direction: direction,
			preview: boundaryPreview(for: direction, from: article),
		)
	}

	private func updateBoundaryPull(
		startedAt: ReaderBoundaryNavigationState,
		direction: ReaderBoundaryNavigationDirection,
		translationX: CGFloat,
		translationY: CGFloat,
		article: Recommendation,
	) {
		guard boundaryPullController.articleID == article.id,
			boundaryPullController.direction == direction else {
			cancelBoundaryPull()
			return
		}
		let didArm = boundaryPullController.update(
			articleID: article.id,
			direction: direction,
			translationX: Double(translationX),
			translationY: Double(translationY),
			preview: boundaryPreview(for: direction, from: article),
		)
		if didArm {
			let feedback = UIImpactFeedbackGenerator(style: .soft)
			feedback.prepare()
			feedback.impactOccurred()
		}
		_ = startedAt
	}

	private func endBoundaryPull(
		startedAt: ReaderBoundaryNavigationState,
		direction: ReaderBoundaryNavigationDirection,
		translationX: CGFloat,
		translationY: CGFloat,
		article: Recommendation,
	) {
		guard boundaryPullController.articleID == article.id,
			boundaryPullController.direction == direction,
			let pullState = boundaryPullController.state,
			pullState.shouldCommit,
			let preview = boundaryPullController.preview else {
			cancelBoundaryPull()
			return
		}

		let currentPreview = boundaryPreview(for: direction, from: article)
		guard currentPreview.isReady,
			currentPreview.articleID == preview.articleID,
			currentPreview.articleID == model.articleTarget(for: direction, from: article)?.id else {
			cancelBoundaryPull()
			return
		}

		guard ReaderBoundaryNavigation.direction(
			startedAt: startedAt,
			translationX: Double(translationX),
			translationY: Double(translationY),
		) == direction else {
			cancelBoundaryPull()
			return
		}

		navigateFromBoundary(direction, from: article, expectedTargetID: currentPreview.articleID)
	}

	private func cancelBoundaryPull() {
		guard boundaryPullController.state != nil else { return }
		withAnimation(ReaderMotion.animation(reduceMotion: reduceMotion)) {
			boundaryPullController.cancel()
		}
	}

	private func boundaryPreview(
		for direction: ReaderBoundaryNavigationDirection,
		from article: Recommendation,
	) -> ReaderBoundaryPullPreview {
		let target = model.articleTarget(for: direction, from: article)
		return ReaderBoundaryPullPreview(
			direction: direction,
			articleID: target?.id,
			title: target?.title,
			isReady: target != nil,
		)
	}

	private func navigateFromBoundary(
		_ direction: ReaderBoundaryNavigationDirection,
		from current: Recommendation,
		expectedTargetID: String? = nil,
	) {
		guard boundaryNavigationInProgress == false else {
			return
		}
		guard let target = model.articleTarget(for: direction, from: current),
			expectedTargetID == nil || expectedTargetID == target.id else {
			return
		}
		persistReaderAnchors(for: current)

		withAnimation(ReaderMotion.animation(reduceMotion: reduceMotion)) {
			boundaryNavigationInProgress = true
			pendingRestoredDepth = model.articleScrollOffset(for: target)
			scrollPosition = ScrollPosition()
			_ = boundaryPullController.finish()
			_ = model.navigateArticle(direction, from: current)
		}
	}

	private func toggleStar(for article: Recommendation) {
		let animation = ReaderMotion.animation(reduceMotion: reduceMotion)
		let feedback = UIImpactFeedbackGenerator(style: .soft)
		feedback.prepare()
		feedback.impactOccurred()
		Task {
			await model.setStarred(
				article,
				starred: !article.isStarred,
				animation: reduceMotion ? nil : animation,
				offersUndo: true,
			)
		}
	}

	private func showReadingSettings() {
		isShowingReadingSettings = true
	}

	private func openOriginal() {
		guard let url = currentArticle.safeOriginalURL, let destination = OutboundDestination(url: url) else {
			return
		}
		Task { await model.recordOutboundClick(itemId: currentArticle.id, destinationHost: destination.host) }
		openURL(url)
	}

	private func openYouTubeLink(_ url: URL) {
		guard let destination = OutboundDestination(url: url), url.user == nil, url.password == nil else {
			return
		}
		Task { await model.recordOutboundClick(itemId: currentArticle.id, destinationHost: destination.host) }
		openURL(url)
	}

	private func openInlineDestination(_ destination: OutboundDestination) {
		Task {
			await model.recordOutboundClick(itemId: currentArticle.id, destinationHost: destination.host)
		}
	}

	/// Saves a link from the article to Read It Later. The reader stays put
	/// and shows a toast; it never navigates.
	private func saveInlineDestination(_ destination: OutboundDestination) async throws -> SaveForLaterOutcome {
		let articleID = currentArticle.id
		let outcome = try await model.saveForLater(destination.url, sourceArticleID: articleID)
		guard isEditorial || model.selectedArticleID == articleID else {
			return outcome
		}
		withAnimation(ReaderMotion.animation(reduceMotion: reduceMotion)) {
			saveConfirmation = ReaderSaveConfirmation(message: outcome.confirmationMessage, isSuccess: outcome.isSuccess)
		}
		return outcome
	}

	private var isCompactReader: Bool {
		horizontalSizeClass != .regular
	}

	private var isReadingVisible: Bool {
		ReadingMonitorID.isVisible(scenePhase: scenePhase, isEditorial: isEditorial,
			column: model.preferredCompactColumn, citation: citation)
	}

	@ViewBuilder
	private var compactBackBar: some View {
		if isCompactReader && !isEditorial {
			HStack {
				Button(action: showFeedIfCompact) {
					Label(model.selectedCollection.title, systemImage: "chevron.backward")
				}
				.accessibilityIdentifier("article-back-to-feed")
				.accessibilityLabel(ReaderAccessibilityText.backToFeed(for: model.selectedCollection.title))
				Spacer(minLength: 0)
			}
			.padding(.horizontal, 16)
			.padding(.vertical, 10)
			.frame(maxWidth: .infinity, alignment: .leading)
			.background(readerBarBackground)
		}
	}

	private func showFeedIfCompact() {
		guard isCompactReader else {
			return
		}
		model.showFeedColumn()
	}

	private var readerBackground: Color {
		switch model.readerTypography.theme {
		case .sepia:
			PigeonPalette.sepiaBackground
		case .darkGray:
			PigeonPalette.darkGrayBackground
		case .system, .light, .dark:
			Color(uiColor: .systemBackground)
		}
	}

	/// Sepia's toolbars take the page colour so the chrome matches the page;
	/// other themes keep the system bar material.
	private var readerBarBackground: AnyShapeStyle {
		model.readerTypography.theme == .sepia ? AnyShapeStyle(PigeonPalette.sepiaBackground) : AnyShapeStyle(.bar)
	}
}

private struct ReaderAnchorRequest: Equatable {
	let key: String
	let anchor: ReaderScrollAnchor
}

private struct ReaderPreparationPlaceholder: View {
	var body: some View {
		Text("Preparing Reader View")
			.font(.footnote)
			.foregroundStyle(.tertiary)
			.frame(maxWidth: .infinity, minHeight: 96)
			.accessibilityIdentifier("Preparing Reader View")
	}
}

private struct ArticleScrollGeometry: Equatable {
	let offset: CGFloat
	let maximumOffset: CGFloat
	let visibleMinY: CGFloat
	let visibleMaxY: CGFloat
	let contentHeight: CGFloat

	init(_ geometry: ScrollGeometry) {
		offset = geometry.contentOffset.y
		maximumOffset = max(
			geometry.contentSize.height + geometry.contentInsets.bottom - geometry.containerSize.height,
			0,
		)
		visibleMinY = geometry.visibleRect.minY
		visibleMaxY = geometry.visibleRect.maxY
		contentHeight = geometry.contentSize.height
	}

	var boundaryState: ReaderBoundaryNavigationState {
		let boundaryTolerance = 2.0
		return ReaderBoundaryNavigationState(
			isAtTop: offset <= boundaryTolerance || visibleMinY <= boundaryTolerance,
			isAtBottom: offset >= maximumOffset - boundaryTolerance || visibleMaxY >= contentHeight - boundaryTolerance,
		)
	}
}
