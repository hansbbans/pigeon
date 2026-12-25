import Foundation
import Observation
import SwiftUI
import WidgetKit

struct PendingFeedRequest: Identifiable, Equatable {
	let id = UUID()
	let url: URL
}

nonisolated struct WidgetStarredCountResolver {
	static func resolve(
		cachedCount: Int?,
		knownStarredCount: Int,
		unreadBadge: Int,
		previousTotal: Int?,
		hasMore: Bool,
	) -> Int {
		let knownCount = max(knownStarredCount, unreadBadge)
		if hasMore {
			return max(previousTotal ?? 0, knownCount)
		}
		guard let cachedCount, cachedCount > 0 else {
			return knownCount
		}
		return max(cachedCount, knownStarredCount)
	}
}

@MainActor
@Observable
final class ReaderAppModel {
	private enum ReadBoundary: Sendable {
		case above
		case below
	}

	private struct ArticleFilterKey: Hashable {
		let sessionIdentity: String
		let collectionID: String
	}

	private struct BulkReadUndo: Sendable {
		let articles: [Recommendation]
		let title: String
		let collectionID: String
	}

	private struct BootstrapInteractionState {
		let selectedNavigationID: String
		let selectedArticleID: String?
		let selectedArticleIDs: [String: String]
		let preferredCompactColumn: NavigationSplitViewColumn
		let sidebarFilter: ReaderSidebarFilter
		let sortOrders: [String: ArticleSortOrder]
		let articleFilters: [ArticleFilterKey: ReaderArticleFilter]
		let timeBoxFilter: ReaderTimeBoxFilter
		let expandedFolderIDs: Set<String>
		let changedSortOrderIDs: Set<String>
		let changedArticleFilterKeys: Set<ArticleFilterKey>
		let changedSidebarFilter: Bool
	}

	private struct CollectionFreshness: Sendable {
		let updatedAt: Date
		let isCached: Bool
	}

	private struct OperationContext: Sendable, Equatable {
		let accountID: String
		let generation: UUID
		let preparationID: UUID?
	}

	private struct AccountOperationContext: Sendable, Equatable {
		let accountID: String
		let generation: UUID
	}

	private struct FeedPrewarmOperationContext: Sendable, Equatable {
		let accountID: String
		let libraryGeneration: UUID
		let collectionActivityGeneration: UUID
		let articleStateGeneration: UUID
		let preparationID: UUID?
		let selectedNavigationID: String
		let sidebarFilter: ReaderSidebarFilter
		let folderID: String
	}

	private struct PendingPrewarmPersistence {
		let id: UUID
		let task: Task<Bool, Never>
	}

	private struct MarkAllTargetPlan {
		let targets: [Recommendation]
		let completeArticles: [Recommendation]
		let feedItems: [ReaderNavigationItem]
		let reconciledCollections: Set<String>
	}

	private struct MarkAllReadIntentResolution {
		let articles: [Recommendation]
		let pendingReadIDs: Set<String>
		let protectedReadIDs: Set<String>
	}

	private struct OfflineSyncResult: Sendable {
		let canUseIncrementalReload: Bool
		let receivedChanges: Bool
	}

	private struct PendingArticleState: Sendable {
		var isRead: Bool?
		var isStarred: Bool?

		init(isRead: Bool? = nil, isStarred: Bool? = nil) {
			self.isRead = isRead
			self.isStarred = isStarred
		}
	}

	private struct PendingArticleStateRevision: Sendable {
		var read: Int?
		var starred: Int?

		init(read: Int? = nil, starred: Int? = nil) {
			self.read = read
			self.starred = starred
		}
	}

	private enum IncrementalReloadScope: Sendable {
		case full
		case collections(Set<String>)
	}

	private enum StaleFeedUndo: Sendable {
		case archive([String])
		case unarchive([String])
		case unsubscribe([FeedSubscription])
	}

	private(set) var storyMutations = StoryMutationQueue()
	var session: PigeonSession? {
		didSet {
			guard session != oldValue else { return }
			readerState?.stop()
			readerState = nil
			storyMutations.cancelAll()
			storyMutations = StoryMutationQueue()
		}
	}
	/// Account-scoped article IDs whose reader-mode word count was reported this launch.
	private var reportedWordCountIDs: Set<String> = []
	var serverURLText = ""
	var password = ""
	private(set) var selectedNavigationID = ReaderSection.forYou.rawValue
	var selectedArticleID: String?
	/// Counts lists and stories chosen, including the ones already open, so a
	/// narrow split view closes the column covering a choice (`ReaderShellView`).
	/// Background changes to the selection do not count.
	private(set) var selectionRequestCount = 0
	var preferredCompactColumn: NavigationSplitViewColumn = .sidebar {
		didSet {
			if preferredCompactColumn != oldValue { scheduleRestorationSave() }
			// The stack above a folder is kept at Home and cleared by choosing
			// a list, so a swipe back from Home's edge never loses it midway.
		}
	}
	/// A feed opened from a folder's card, pushed above the folder in the
	/// Cards stack (`cardsPath`), so the system back button and the edge
	/// swipe return to the folder as it was left. `cardStackRootID` is that
	/// folder; both are cleared by choosing any other list.
	private var storedCardFeedPath: [ReaderCardFeedDestination] = []
	private var cardStackRootID: String?
	/// The stories each Reeder list has drawn in full this app session, so a
	/// story read in place keeps its height (`ReaderFullRowMemory`). Not
	/// observed: it only decides how a read row draws, and a row is in it
	/// before it can be read.
	@ObservationIgnored var fullRowMemory = ReaderFullRowMemory()
	/// How the selected list's page orders its stories, when that is not
	/// the sort (see `retainPresentedArticles`).
	private var presentedArticleOrder: ReaderPresentedArticleOrder?
	/// The start of the local day the app last saw. Moves on at midnight (see
	/// `handleLocalDayChange`), so pages built around today re-render.
	private(set) var localDayStart = ReaderLocalDayBounds.localDay(containing: .now).start
	var isConnecting = false
	var errorMessage: String?
	var settingsErrorMessage: String?
	var isShowingSettings = false
	var defaultArticleView: ReaderMode {
		didSet { readerModeStore.setDefaultArticleView(defaultArticleView) }
	}
	private(set) var subscriptions: [FeedSubscription] = []
	var isLoadingLibrary = false
	private(set) var navigation = ReaderNavigationState.initial {
		didSet { refreshArticleFeedDirectory() }
	}
	/// The sidebar's feeds, for folders shown By Feed. Recomputed on every
	/// navigation change but replaced (and folders re-sorted) only when a feed
	/// row's identity, title or icon changes, not on count updates.
	private(set) var articleFeedDirectory = ArticleFeedDirectory.empty
	private(set) var enabledSmartViewSections: Set<ReaderSection>
	private(set) var isLoadingNavigation = false
	/// Keeps the reader shell from treating the in-memory defaults as a loaded
	/// library before the persisted snapshot or the first live navigation load
	/// has resolved.
	private(set) var isInitialLibraryLoading = false
	/// A bounded startup projection is useful UI state, but it never represents
	/// a fully hydrated or authoritative offline library.
	private(set) var isShowingBootstrapSnapshot = false
	/// Identifies the session that supplied the currently visible bootstrap state.
	/// A session switch must never carry that state's live selection into another
	/// account while the canonical snapshot is still loading.
	private var bootstrapAccountID: String?
	var articleFilter: ReaderArticleFilter {
		get { articleFilter(for: selectedNavigationID) }
		set { setArticleFilter(newValue, for: selectedNavigationID) }
	}
	var sidebarFilter = ReaderSidebarFilter.all {
		didSet {
			if sidebarFilter != oldValue {
				invalidateSpeculativeFeedWork()
				if isApplyingRestoration == false,
					isShowingBootstrapSnapshot,
					hasAppliedRestorationSettings == false {
					bootstrapChangedSidebarFilter = true
				}
				scheduleRestorationSave()
			}
		}
	}

	private let sessionStore: any SessionStore
	private let httpClient: any HTTPClient
	private let readerModeStore: ReaderModeStore
	private let articleFilterStore: ReaderArticleFilterStore
	private let smartViewStore: ReaderSmartViewStore
	private let offlineStore: any OfflineLibraryStoring
	private let bootstrapProvider: (any OfflineLibraryBootstrapProviding)?
	private let mutationReplayer: OfflineMutationReplayer
	private let offlineSynchronizationEnabled: Bool
	private let offlineSyncDelay: @Sendable (UInt64) async throws -> Void
	let readerTypography: ReaderTypographySettings
	@ObservationIgnored private var readerState: ReaderStateSync?
	let keyboardShortcuts: ReaderKeyboardShortcutSettings
	let readerPreparation = ReaderPreparationStore()
	/// YouTube transcripts shown under the player.
	let transcripts: YouTubeTranscriptStore
	let listPositions = ReaderListPositionStore()
	private(set) var articleUndo: ReaderArticleUndo?
	private var articleMutationTask: Task<Void, Never>?
	private let readerViewExtractor: any ReaderViewExtracting
	private(set) var apiClient: PigeonAPIClient?
	private let collectionLoadCoordinator = ReaderCollectionLoadCoordinator()
	// An editorial article may be outside every loaded stream. Keep its live
	// read/star state only while the reader is on screen, outside restoration.
	private var editorialArticles: [String: Recommendation] = [:]
	private var articleCache: [String: [Recommendation]] = [:]
	private var canonicalArticleRecords: [String: Recommendation] = [:]
	private var pendingArticleStates: [String: PendingArticleState] = [:]
	private var pendingArticleStateRevisions: [String: PendingArticleStateRevision] = [:]
	// Keep the latest local value after a queued mutation is acknowledged. An
	// in-flight collection request may still carry an older server value.
	private var localArticleStates: [String: PendingArticleState] = [:]
	private var localRecommendationRejectionRevisions: [String: Int] = [:]
	private var localArticleStateRevisions: [String: PendingArticleStateRevision] = [:]
	private var nextPendingArticleStateRevision = 0
	/// Stories with a read or star change on screen that the store has not
	/// answered for yet, by ledger key. The outbox does not hold these, so
	/// nothing read from the store while one is listed may replace what is
	/// shown or correct the pending ledger for that story.
	private var unsettledArticleStateKeys: [String: Int] = [:]
	/// What a story's flag was before a change the store refused, kept while a
	/// newer change for the same flag is still unsettled. If that one is
	/// refused too, this is the state to return to, not the refused one.
	private var refusedArticleStateBaselines: [String: ArticleStateBaseline] = [:]
	/// Bumped whenever the ledgers are emptied, so a store answer from before
	/// then cannot touch what was built since.
	private var articleStateEpoch = 0
	private var sortOrders: [String: ArticleSortOrder] = [:]
	private var canonicalArticleOrder: [String: [String]] = [:]
	private var articleFilters: [ArticleFilterKey: ReaderArticleFilter] = [:]
	private var selectedArticleIDs: [String: String] = [:]
	private var detachedSelectedArticle: Recommendation?
	private var detachedSelectedArticleOrdering: [Recommendation] = []
	/// Rows that left the open list's read filter after being displayed. They stay
	/// in place until a deliberate re-filter (see `resetKeptArticles`).
	private var keptArticles = ReaderKeptArticles()
	private var keptSearchArticles = ReaderKeptArticles()
	private var inactiveSince: Date?
	private var loadingCollections: Set<String> = []
	private var activeLoadIDs: [String: UUID] = [:]
	private var streamContinuations: [String: String] = [:]
	private var seenStreamContinuations: [String: Set<String>] = [:]
	private var streamDayBounds: [String: ReaderLocalDayBounds] = [:]
	private var activeLoadMoreIDs: [String: UUID] = [:]
	private var loadingMoreCollections: Set<String> = []
	private var loadMoreErrors: [String: String] = [:]
	private var resolvedPaginationCollections: Set<String> = []
	private var activePrewarmFeedIDs: [String: UUID] = [:]
	private var unpersistedPrewarmCollectionIDs: Set<String> = []
	private var pendingPrewarmPersistence: [String: PendingPrewarmPersistence] = [:]
	private var collectionActivityGeneration = UUID()
	private var articleStateGeneration = UUID()
	/// Read It Later saves in flight, by URL, so rapid repeats send one request.
	private var inFlightSavedLinks: Set<String> = []
	private var isFlushingPendingSavedLinks = false
	private var locallySavedArticles: [String: Recommendation] = [:]
	private let savedExtraction: SavedExtractionCoordinator
	/// Links saved while offline, shared with the share extension.
	private let pendingSavedLinks: PendingSavedLinkQueue
	/// Item IDs with a queued `remove_saved`; snapshots must not bring them back.
	private var pendingSavedRemovalIDs: Set<String> = []
	private let savedPreferencesDefaults: UserDefaults
	private var savedPersistenceSyncID: UUID?
	/// Read It Later's Text/Video and length filters, persisted on this device.
	var savedListFilter: SavedListFilter {
		didSet {
			guard savedListFilter != oldValue else { return }
			savedListFilter.save(to: savedPreferencesDefaults)
			reconcileSelection(for: ReaderSection.saved.rawValue)
		}
	}
	/// Session-scoped Type and Length filters for regular collections (Read It
	/// Later keeps its own persisted `savedListFilter`).
	var timeBoxFilter = ReaderTimeBoxFilter() {
		didSet {
			guard timeBoxFilter != oldValue else { return }
			if selectedNavigationID != ReaderSection.saved.rawValue {
				resetKeptArticles(for: selectedNavigationID)
				reconcileSelection(for: selectedNavigationID)
			}
		}
	}
	var hasActiveTimeBoxFilter: Bool {
		timeBoxFilter.isDefault == false
	}
	func clearTimeBoxFilter() {
		timeBoxFilter = ReaderTimeBoxFilter()
	}
	private var engagement = EngagementAggregator()
	private var sentScrollThresholds: [String: Set<Int>] = [:]
	/// The reading monitor that owns each article's clock, so a monitor that
	/// unwinds late cannot stop the one that replaced it.
	private var readingMonitorIDs: [String: UUID] = [:]
	/// Impressions waiting for the next batched `reading-log` request.
	private var readingLogBuffer: [ReadingLogEvent] = []
	/// How long a backgrounded scene waits for analytics requests to finish.
	var analyticsBackgroundWaitLimit: Duration = .seconds(5)
	private var readingLogFlushTimer: Task<Void, Never>?
	/// Reading-log and final reading-time requests in flight. They never
	/// report errors; the scene background flush waits for them.
	private var silentAnalyticsSends: [UUID: Task<Void, Never>] = [:]
	/// Bumped when the app returns after `keptArticlesForegroundResetInterval`:
	/// lists then start a new impression session.
	private(set) var readingLogSessionEpoch = 0
	static let readingLogFlushThreshold = 50
	static let readingLogMaximumBatchSize = 200
	static let readingLogFlushInterval: Duration = .seconds(5)
	/// The unreported tail of a read is sent when reading stops, if it is at least this long.
	static let minimumFinalReadingDuration: TimeInterval = 1
	private var hasLoadedNavigation = false
	private var activeNavigationLoadID: UUID?
	private var activeNavigationLoadIDs: Set<UUID> = []
	private var activeLibraryLoadID: UUID?
	// Cache refreshes must not invalidate personalization mutations that are
	// already in flight, but changing accounts must invalidate them.
	private var sessionGeneration = UUID()
	private(set) var libraryGeneration = UUID()
	private var failedInitialLoadCollectionIDs: Set<String> = []
	private var completedInitialLoadCollectionIDs: Set<String> = []
	private var automaticDisplaySuppressionCollectionID: String?
	private var livePagesDuringOfflineSynchronization: [String: [Recommendation]] = [:]
	private var offlinePersistenceTask: Task<Bool, Never>?
	private var preparedOfflineAccountID: String?
	private var offlineSyncCursor: String?
	private var offlineCacheIntegrity = OfflineCacheIntegrity.needsBootstrap
	private var offlineRepairInProgress = false
	private var activeOfflinePreparationID: UUID?
	private var offlinePreparationTask: Task<Void, Never>?
	private var offlinePreparationTaskID: UUID?
	private var articleDownloadTask: Task<Void, Never>?
	private var articleDownloadTaskID: UUID?
	private static let articleBodyBatchSize = 20
	private var deferredInitialFeedPaginationCollectionID: String?
	private var isApplyingRestoration = false
	private var restorationSaveTask: Task<Void, Never>?
	private var hasAppliedLaunchSelectionReset = false
	private var hasAppliedRestorationSettings = false
	/// Tracks presentation changes made while a metadata-only bootstrap is
	/// visible. If the bootstrap omitted preferences, canonical restoration
	/// must merge around those live edits instead of replacing them.
	private var bootstrapChangedSortOrderIDs: Set<String> = []
	private var bootstrapChangedArticleFilterKeys: Set<ArticleFilterKey> = []
	private var bootstrapChangedSidebarFilter = false
	private var hasAppliedCompactColumnRestoration = false
	private var temporarilyUnavailableSelectedCollection: ReaderNavigationItem?
	private var restoredReaderModes: [String: String] = [:]
	private var articleScrollOffsets: [String: Double] = [:]
	private var collectionFreshness: [String: CollectionFreshness] = [:]
	private var activeSearchID: UUID?
	private var activeSearchScope: ReaderSearchScope?
	private var activeSearchCollectionID: String?
	private var bulkReadUndo: BulkReadUndo?
	private var activeMarkAllReadID: UUID?
	private(set) var markingAllReadCollectionID: String?
	private var scrollReadTriggered: Set<String> = []
	private(set) var searchResults: [Recommendation] = []
	/// Articles whose body is being fetched because the reader opened them.
	private(set) var articleIDsLoadingBody: Set<String> = []
	private(set) var articleListMutationRevision: UInt64 = 0
	private(set) var articleListMutationArticleID: String?
	var displayedSearchResults: [Recommendation] {
		let filter = articleFilter
		let base: [Recommendation]
		if keptSearchArticles.applies(to: selectedNavigationID, filter: filter) {
			base = searchResults.filter { filter.includes($0) || keptSearchArticles.contains($0) }
		} else {
			base = filter.filtering(searchResults)
		}
		guard selectedNavigationID != ReaderSection.saved.rawValue else { return base }
		return filteredByTimeBox(base)
	}
	var isSearchFilterEmpty: Bool {
		let hasFilter = articleFilter != .all
			|| (selectedNavigationID != ReaderSection.saved.rawValue && hasActiveTimeBoxFilter)
		return hasFilter
			&& searchResults.isEmpty == false
			&& displayedSearchResults.isEmpty
	}
	private(set) var isSearchingArticles = false
	private(set) var bulkReadUndoTitle: String?
	private(set) var offlineStorageStats = OfflineStorageStats.empty
	private(set) var isSynchronizingOfflineLibrary = false
	private(set) var isOffline = false
	private var isApplicationActive = false
	private var lifecycleRefreshTask: Task<Void, Never>?
	private var lifecycleRefreshTaskID: UUID?
	private var foregroundAppearanceTask: Task<Void, Never>?
	private var lastLifecycleRefreshFailureAt: Date?
	private var lastLifecycleRefreshFailureAccountID: String?
	private var lastOfflinePreparationFailureAt: Date?
	private var lastOfflinePreparationFailureAccountID: String?
	private static let lifecycleRetryInterval: TimeInterval = 60
	/// Coming back after this long is a fresh session: stories kept in place
	/// after being read leave the list.
	static let keptArticlesForegroundResetInterval: TimeInterval = 15 * 60
	private let sceneBackgroundTasks: any SceneBackgroundTaskRunning
	private var sceneBackgroundFlushTask: Task<Void, Never>?
	private var sceneBackgroundTaskID: SceneBackgroundTaskID?
	private var sceneBackgroundFlushIsRunning = false
	private var sceneBackgroundFlushID: UUID?
	private let prepareWidgetSnapshot: WidgetSnapshotBuilder.Prepare
	private let saveWidgetSnapshot: @MainActor (PigeonWidgetSnapshot) -> Void
	private let prepareCachedSnapshot: CachedLibrarySnapshotPreparation.Prepare
	private var widgetSnapshotGeneration = UUID()
	var offlineLibraryStatus: OfflineLibraryStatus {
		if isSynchronizingOfflineLibrary {
			return offlineRepairInProgress ? .repairing : .syncing
		}
		if isOffline {
			return .offline
		}
		if offlineStorageStats.pendingMutationCount > 0 {
			return .waitingToSync
		}
		switch offlineCacheIntegrity.state {
		case .needsBootstrap, .syncing:
			return offlineCacheIntegrity.lastError == nil ? .syncing : .syncFailed
		case .needsRepair:
			return .needsRepair
		case .complete:
			return offlineCacheIntegrity.navigation == .authoritative && offlineCacheIntegrity.lastError == nil
				? .upToDate
				: .syncFailed
		}
	}

	var offlineLibraryStatusTitle: String {
		switch offlineLibraryStatus {
		case .syncing: "Syncing…"
		case .repairing: "Repairing…"
		case .upToDate: "Up to date"
		case .waitingToSync: "Waiting to sync"
		case .offline: "Offline"
		case .syncFailed: "Sync failed"
		case .needsRepair: "Needs repair"
		}
	}
	private(set) var personalization: PersonalizationSnapshot?
	private(set) var isLoadingPersonalization = false
	private(set) var isUpdatingPersonalization = false
	private(set) var personalizationErrorMessage: String?
	private var activePersonalizationLoadID: UUID?
	private var activePersonalizationMutationID: UUID?
	var pendingFeedRequest: PendingFeedRequest?
	private(set) var staleFeedSnapshot: StaleFeedSnapshot?
	private(set) var isLoadingStaleFeeds = false
	private(set) var staleFeedUndoTitle: String?
	private var staleFeedUndo: StaleFeedUndo?
	private(set) var lastBackgroundRefreshAt: Date?
	var allowsLowDataBackgroundRefresh: Bool {
		didSet { UserDefaults.standard.set(allowsLowDataBackgroundRefresh, forKey: Self.lowDataBackgroundKey) }
	}
	private static let lowDataBackgroundKey = "pigeon.background.allows-low-data.v1"

	init(
		sessionStore: any SessionStore = KeychainSessionStore(),
		httpClient: any HTTPClient = URLSessionHTTPClient(),
		readerModeStore: ReaderModeStore = ReaderModeStore(),
		articleFilterStore: ReaderArticleFilterStore = ReaderArticleFilterStore(),
		smartViewStore: ReaderSmartViewStore = ReaderSmartViewStore(),
		offlineStore: any OfflineLibraryStoring = OfflineLibraryStore.shared,
		offlineSynchronizationEnabled: Bool = true,
		readerTypography: ReaderTypographySettings? = nil,
		keyboardShortcuts: ReaderKeyboardShortcutSettings? = nil,
		savedPreferencesDefaults: UserDefaults = .standard,
		pendingSavedLinks: PendingSavedLinkQueue = .shared,
		readerViewExtractor: (any ReaderViewExtracting)? = nil,
		transcriptFetcher: (any YouTubeTranscriptFetching)? = nil,
		bootstrapProvider: (any OfflineLibraryBootstrapProviding)? = nil,
		offlineSyncDelay: @escaping @Sendable (UInt64) async throws -> Void = { nanoseconds in
			try await Task.sleep(nanoseconds: nanoseconds)
		},
		sceneBackgroundTasks: any SceneBackgroundTaskRunning = UIApplicationSceneBackgroundTaskRunner.shared,
		prepareWidgetSnapshot: @escaping WidgetSnapshotBuilder.Prepare = WidgetSnapshotBuilder.prepare,
		saveWidgetSnapshot: @escaping @MainActor (PigeonWidgetSnapshot) -> Void = { $0.save() },
		prepareCachedSnapshot: @escaping CachedLibrarySnapshotPreparation.Prepare = CachedLibrarySnapshotPreparation.prepare,
	) {
		self.sessionStore = sessionStore
		self.httpClient = httpClient
		self.savedPreferencesDefaults = savedPreferencesDefaults
		self.pendingSavedLinks = pendingSavedLinks
		self.savedListFilter = SavedListFilter.load(from: savedPreferencesDefaults)
		self.readerModeStore = readerModeStore
		self.defaultArticleView = readerModeStore.defaultArticleView
		self.articleFilterStore = articleFilterStore
		self.smartViewStore = smartViewStore
		self.enabledSmartViewSections = smartViewStore.enabledSections
		self.offlineStore = offlineStore
		self.bootstrapProvider = bootstrapProvider ?? (offlineStore as? any OfflineLibraryBootstrapProviding)
		self.mutationReplayer = OfflineMutationReplayer(store: offlineStore)
		self.offlineSynchronizationEnabled = offlineSynchronizationEnabled
		self.offlineSyncDelay = offlineSyncDelay
		self.sceneBackgroundTasks = sceneBackgroundTasks
		self.prepareWidgetSnapshot = prepareWidgetSnapshot
		self.saveWidgetSnapshot = saveWidgetSnapshot
		self.prepareCachedSnapshot = prepareCachedSnapshot
		self.readerTypography = readerTypography ?? ReaderTypographySettings()
		self.keyboardShortcuts = keyboardShortcuts ?? ReaderKeyboardShortcutSettings()
		let extractor = readerViewExtractor ?? ReaderViewExtractor(httpClient: httpClient)
		self.readerViewExtractor = extractor
		self.transcripts = YouTubeTranscriptStore(fetcher: transcriptFetcher ?? YouTubeTranscriptFetcher())
		self.savedExtraction = SavedExtractionCoordinator(
			extractor: extractor,
			httpClient: httpClient,
			attempts: SavedExtractionAttemptStore(defaults: savedPreferencesDefaults),
		)
		self.allowsLowDataBackgroundRefresh = UserDefaults.standard.bool(forKey: Self.lowDataBackgroundKey)
		if let initialSmartView = ReaderSmartViewStore.configurableSections.first(where: enabledSmartViewSections.contains) {
			selectedNavigationID = initialSmartView.rawValue
		}
		if let savedSession = try? sessionStore.load() {
			if savedSession.baseURL.scheme?.lowercased() == "https" {
				session = savedSession
				serverURLText = savedSession.baseURL.absoluteString
				apiClient = PigeonAPIClient(session: savedSession, httpClient: httpClient)
			} else {
				try? sessionStore.remove()
				serverURLText = savedSession.baseURL.absoluteString
				errorMessage = PigeonError.invalidServerURL.localizedDescription
			}
		}
		isInitialLibraryLoading = offlineSynchronizationEnabled && session != nil
		if offlineSynchronizationEnabled,
			let session,
			let bootstrapProvider = self.bootstrapProvider,
			let snapshot = bootstrapProvider.loadBootstrapSnapshot(accountID: session.storageIdentity) {
			_ = applyBootstrapSnapshot(snapshot)
		}
		configureSavedExtraction()
	}

	var canConnect: Bool {
		!serverURLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !password.isEmpty && !isConnecting
	}

	var syncHealthService: (any SyncHealthServicing)? {
		apiClient
	}

	// These library projections keep the existing feed-management screens working while
	// navigation is sourced from the newer Reader API snapshot.
	var folders: [FeedFolder] {
		let names = Set(subscriptions.flatMap(\.folderNames))
		return names.map { name in
			FeedFolder(
				name: name,
				subscriptions: sortedSubscriptions(subscriptions.filter { $0.folderNames.contains(name) }),
			)
		}.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
	}

	var unfiledSubscriptions: [FeedSubscription] {
		sortedSubscriptions(subscriptions.filter { $0.categories.isEmpty })
	}

	var selectedSection: ReaderSection {
		get { ReaderSection(rawValue: selectedNavigationID) ?? .forYou }
		set { select(section: newValue) }
	}

	var selectedCollection: ReaderNavigationItem {
		if let item = navigation.item(withID: selectedNavigationID) {
			return item
		}
		if let temporarilyUnavailableSelectedCollection,
			temporarilyUnavailableSelectedCollection.id == selectedNavigationID {
			return temporarilyUnavailableSelectedCollection
		}
		return .smart(selectedSection)
	}

	var smartNavigationItems: [ReaderNavigationItem] {
		navigation.smartItems
	}

	var visibleSmartNavigationItems: [ReaderNavigationItem] {
		smartNavigationItems.filter { item in
			guard let section = item.smartSection else {
				return false
			}
			return section.isAlwaysVisible || enabledSmartViewSections.contains(section)
		}
	}

	var isForYouSmartViewEnabled: Bool {
		get { enabledSmartViewSections.contains(.forYou) }
		set { setSmartViewEnabled(newValue, for: .forYou) }
	}

	var isUnreadSmartViewEnabled: Bool {
		get { enabledSmartViewSections.contains(.unread) }
		set { setSmartViewEnabled(newValue, for: .unread) }
	}

	var isStarredSmartViewEnabled: Bool {
		get { enabledSmartViewSections.contains(.starred) }
		set { setSmartViewEnabled(newValue, for: .starred) }
	}

	var isTodaySmartViewEnabled: Bool {
		get { enabledSmartViewSections.contains(.today) }
		set { setSmartViewEnabled(newValue, for: .today) }
	}

	var isLastSevenDaysSmartViewEnabled: Bool {
		get { enabledSmartViewSections.contains(.lastSevenDays) }
		set { setSmartViewEnabled(newValue, for: .lastSevenDays) }
	}

	func canDisableSmartView(_ section: ReaderSection) -> Bool {
		!enabledSmartViewSections.contains(section) || enabledSmartViewSections.count > 1
	}

	var folderNavigationItems: [ReaderNavigationItem] {
		navigation.folderItems
	}

	var visibleFolderNavigationItems: [ReaderNavigationItem] {
		guard sidebarFilter == .unread else {
			return folderNavigationItems
		}
		return folderNavigationItems.filter { $0.unreadCount > 0 }
	}

	var uncategorizedFeedNavigationItems: [ReaderNavigationItem] {
		navigation.uncategorizedFeedItems
	}

	func feedNavigationItems(in folder: ReaderNavigationItem) -> [ReaderNavigationItem] {
		navigation.children(of: folder.id)
	}

	func visibleFeedNavigationItems(in folder: ReaderNavigationItem) -> [ReaderNavigationItem] {
		let feeds = feedNavigationItems(in: folder)
		guard sidebarFilter == .unread else {
			return feeds
		}
		return feeds.filter { $0.unreadCount > 0 }
	}

	/// Fetches a small, serial slice of visible folder feeds so the first screen
	/// is ready when the user opens one. Speculative work never changes selection
	/// or reports an error to the visible reader.
	func prewarmFeeds(in folder: ReaderNavigationItem) async {
		guard folder.kind == .folder,
			navigation.item(withID: folder.id)?.kind == .folder,
			let session,
			let apiClient,
			isOffline == false,
			isSynchronizingOfflineLibrary == false else {
			return
		}

		let eligibleFeeds = visibleFeedNavigationItems(in: folder).filter { feed in
			feed.id != selectedNavigationID
				&& articleCache[feed.id] == nil
				&& activeLoadIDs[feed.id] == nil
				&& activeLoadMoreIDs[feed.id] == nil
				&& activePrewarmFeedIDs[feed.id] == nil
		}
		let candidates = ReaderFeedPrewarmPlanner.feeds(in: folder, visibleFeeds: eligibleFeeds)
		guard candidates.isEmpty == false else { return }

		let context = FeedPrewarmOperationContext(
			accountID: session.storageIdentity,
			libraryGeneration: libraryGeneration,
			collectionActivityGeneration: collectionActivityGeneration,
			articleStateGeneration: articleStateGeneration,
			preparationID: activeOfflinePreparationID,
			selectedNavigationID: selectedNavigationID,
			sidebarFilter: sidebarFilter,
			folderID: folder.id,
		)

		for feed in candidates {
			guard Task.isCancelled == false else { return }
			guard articleCache[feed.id] == nil,
				activeLoadIDs[feed.id] == nil,
				activeLoadMoreIDs[feed.id] == nil,
				activePrewarmFeedIDs[feed.id] == nil,
				isCurrentPrewarmContext(context, feed: feed) else { continue }
			let requestID = UUID()
			activePrewarmFeedIDs[feed.id] = requestID
			do {
				try await prewarm(feed: feed, apiClient: apiClient, context: context, requestID: requestID)
			} catch is CancellationError {
				if activePrewarmFeedIDs[feed.id] == requestID { activePrewarmFeedIDs[feed.id] = nil }
				return
			} catch {
				// Speculative work is intentionally silent.
			}
			if activePrewarmFeedIDs[feed.id] == requestID { activePrewarmFeedIDs[feed.id] = nil }
		}

		guard Task.isCancelled == false,
			readerTypography.timelineDensity == .imageRich,
			readerTypography.remoteImagePolicy == .normal,
			candidates.allSatisfy({ isCurrentPrewarmContext(context, feed: $0) }) else { return }
		let perFeedLimit = max(1, ReaderFeedThumbnailPolicy.firstScreenLimit / candidates.count)
		let thumbnailArticles = candidates.flatMap { feed in Array(articles(for: feed).prefix(perFeedLimit)) }
		await ReaderFeedThumbnailStore.shared.prefetch(articles: thumbnailArticles, scope: context.accountID)
	}

	var visibleUncategorizedFeedNavigationItems: [ReaderNavigationItem] {
		guard sidebarFilter == .unread else {
			return uncategorizedFeedNavigationItems
		}
		return uncategorizedFeedNavigationItems.filter { $0.unreadCount > 0 }
	}

	func isFolderExpanded(_ folder: ReaderNavigationItem) -> Bool {
		navigation.expandedFolderIDs.contains(folder.id)
	}

	var articles: [Recommendation] {
		get { displayedArticles(for: selectedNavigationID) }
		set { setArticles(newValue, for: selectedNavigationID) }
	}

	var sortOrder: ArticleSortOrder {
		get { sortOrder(for: selectedNavigationID) }
		set { setSortOrder(newValue, for: selectedNavigationID) }
	}

	var selectedArticle: Recommendation? {
		guard let selectedArticleID else {
			return nil
		}
		if let detachedSelectedArticle,
			detachedSelectedArticle.id == selectedArticleID || detachedSelectedArticle.readerId == selectedArticleID {
			return detachedSelectedArticle
		}
		return article(withId: selectedArticleID)
	}

	/// The next and previous shortcuts can be single keys (J and K). They must
	/// not open stories behind the Settings sheet, an Add Feed sheet or Home.
	var canUseArticleShortcuts: Bool {
		isShowingSettings == false && pendingFeedRequest == nil && preferredCompactColumn != .sidebar
	}

	func canNavigateArticle(_ direction: ReaderBoundaryNavigationDirection) -> Bool {
		articleTarget(for: direction, from: selectedArticle) != nil
	}

	@discardableResult
	func navigateArticle(
		_ direction: ReaderBoundaryNavigationDirection,
		from current: Recommendation? = nil,
	) -> Recommendation? {
		guard let target = articleTarget(for: direction, from: current ?? selectedArticle) else {
			return nil
		}
		select(article: target)
		return target
	}

	var canUndoBulkRead: Bool { bulkReadUndo != nil }

	func canUndoBulkRead(in collection: ReaderNavigationItem) -> Bool {
		bulkReadUndo?.collectionID == collection.id
	}

	var isLoading: Bool {
		loadingCollections.contains(selectedNavigationID)
	}

	func isLoading(section: ReaderSection) -> Bool {
		loadingCollections.contains(section.rawValue)
	}

	func isLoading(collection: ReaderNavigationItem) -> Bool {
		loadingCollections.contains(collection.id)
	}

	/// Returns whether the selected collection has not produced a live result yet
	/// and its launch preparation is still reading/restoring the local library.
	/// The list uses this alongside the request-specific loading flag so a slow
	/// snapshot read does not look like a confirmed empty collection.
	func isInitialLoadPending(for collection: ReaderNavigationItem) -> Bool {
		guard allArticles(for: collection).isEmpty,
			failedInitialLoadCollectionIDs.contains(collection.id) == false,
			completedInitialLoadCollectionIDs.contains(collection.id) == false,
			selectedNavigationID == collection.id,
			loadingCollections.contains(collection.id) == false,
			offlinePreparationTask != nil || isSynchronizingOfflineLibrary || isShowingBootstrapSnapshot else {
			return loadingCollections.contains(collection.id)
		}
		return true
	}

	func hasFailedInitialLoad(for collection: ReaderNavigationItem) -> Bool {
		failedInitialLoadCollectionIDs.contains(collection.id)
	}

	func canLoadMore(collection: ReaderNavigationItem) -> Bool {
		streamContinuations[collection.id] != nil
	}

	func paginationToken(for collection: ReaderNavigationItem) -> String? {
		streamContinuations[collection.id]
	}

	func isLoadingMore(collection: ReaderNavigationItem) -> Bool {
		loadingMoreCollections.contains(collection.id)
	}

	func loadMoreError(for collection: ReaderNavigationItem) -> String? {
		loadMoreErrors[collection.id]
	}

	func connect() async {
		guard canConnect else {
			return
		}
		errorMessage = nil
		isConnecting = true
		defer { isConnecting = false }

		guard let url = URL(string: serverURLText.trimmingCharacters(in: .whitespacesAndNewlines)) else {
			errorMessage = PigeonError.invalidServerURL.localizedDescription
			return
		}

		do {
			let newSession = try await PigeonAPIClient.authenticate(baseURL: url, password: password, httpClient: httpClient)
			try sessionStore.save(newSession)
			sessionGeneration = UUID()
			resetInMemoryLibraryForAccountChange()
			session = newSession
			serverURLText = newSession.baseURL.absoluteString
			password = ""
			apiClient = PigeonAPIClient(session: newSession, httpClient: httpClient)
			isInitialLibraryLoading = offlineSynchronizationEnabled
			await prepareOfflineLibrary()
		} catch let error where isCancellation(error) {
			// Leaving the connection screen is a normal cancellation.
		} catch {
			errorMessage = error.localizedDescription
		}
	}

	func disconnect() {
		do {
			cancelPrewarmPersistence()
			invalidateSpeculativeFeedWork()
			articleStateGeneration = UUID()
			articleMutationTask?.cancel()
			articleMutationTask = nil
			offlinePreparationTask?.cancel()
			offlinePreparationTask = nil
			offlinePreparationTaskID = nil
			cancelArticleDownloads()
			articleIDsLoadingBody = []
			deferredInitialFeedPaginationCollectionID = nil
			invalidateCollectionLoads()
			collectionLoadCoordinator.removeAll()
			lifecycleRefreshTask?.cancel()
			lifecycleRefreshTask = nil
			lifecycleRefreshTaskID = nil
			foregroundAppearanceTask?.cancel()
			foregroundAppearanceTask = nil
			cancelSceneBackgroundFlush()
			savedExtraction.cancelAll()
			transcripts.reset()
			savedPersistenceSyncID = nil
			locallySavedArticles = [:]
			pendingSavedRemovalIDs = []
			sessionGeneration = UUID()
			libraryGeneration = UUID()
			try sessionStore.remove()
			session = nil
			apiClient = nil
			editorialArticles.removeAll()
			isInitialLibraryLoading = false
			isShowingBootstrapSnapshot = false
			bootstrapAccountID = nil
			articleCache = [:]
			canonicalArticleRecords = [:]
			pendingArticleStates = [:]
			pendingArticleStateRevisions = [:]
			unsettledArticleStateKeys = [:]
			refusedArticleStateBaselines = [:]
			articleStateEpoch += 1
			localArticleStates = [:]
			localRecommendationRejectionRevisions = [:]
			localArticleStateRevisions = [:]
			nextPendingArticleStateRevision = 0
			failedInitialLoadCollectionIDs.removeAll()
			completedInitialLoadCollectionIDs.removeAll()
			automaticDisplaySuppressionCollectionID = nil
			livePagesDuringOfflineSynchronization.removeAll()
			sortOrders = [:]
			canonicalArticleOrder = [:]
			articleFilters.removeAll()
			timeBoxFilter = ReaderTimeBoxFilter()
			selectedArticleIDs = [:]
			clearDetachedSelectedArticle()
			resetKeptArticles(handingOffOpenStory: false)
			resetStreamPagination()
			resolvedPaginationCollections.removeAll()
			subscriptions = []
			selectedArticleID = nil
			sidebarFilter = .all
			leaveCardsNavigation()
			selectedNavigationID = firstEnabledSmartSection.rawValue
			navigation = .initial
			temporarilyUnavailableSelectedCollection = nil
			isLoadingNavigation = false
			activeNavigationLoadID = nil
			activeNavigationLoadIDs.removeAll()
			activeLibraryLoadID = nil
			isLoadingLibrary = false
			hasLoadedNavigation = false
			preferredCompactColumn = .sidebar
			preparedOfflineAccountID = nil
			offlineSyncCursor = nil
			offlineCacheIntegrity = .needsBootstrap
			offlineRepairInProgress = false
			activeOfflinePreparationID = nil
			restoredReaderModes = [:]
			articleScrollOffsets = [:]
			collectionFreshness = [:]
			activeSearchID = nil
			activeSearchScope = nil
			activeSearchCollectionID = nil
			searchResults = []
			isSearchingArticles = false
			bulkReadUndo = nil
			bulkReadUndoTitle = nil
			activeMarkAllReadID = nil
			markingAllReadCollectionID = nil
			articleUndo = nil
			readerPreparation.reset()
			listPositions.reset()
			fullRowMemory.removeAll()
			scrollReadTriggered = []
			engagement = EngagementAggregator()
			sentScrollThresholds = [:]
			resetReadingLogForAccountChange()
			offlineStorageStats = .empty
			isSynchronizingOfflineLibrary = false
			isOffline = false
			personalization = nil
			isLoadingPersonalization = false
			isUpdatingPersonalization = false
			personalizationErrorMessage = nil
			activePersonalizationLoadID = nil
			activePersonalizationMutationID = nil
			pendingFeedRequest = nil
			staleFeedSnapshot = nil
			isLoadingStaleFeeds = false
			staleFeedUndo = nil
			staleFeedUndoTitle = nil
			lastBackgroundRefreshAt = nil
			writeWidgetSnapshot()
			errorMessage = nil
			settingsErrorMessage = nil
		} catch {
			errorMessage = error.localizedDescription
		}
	}

	func loadPersonalization() async {
		guard let apiClient,
			let context = personalizationContext(for: apiClient),
			isUpdatingPersonalization == false,
			activePersonalizationLoadID == nil else { return }
		let loadID = UUID()
		activePersonalizationLoadID = loadID
		isLoadingPersonalization = true
		personalizationErrorMessage = nil
		defer {
			if activePersonalizationLoadID == loadID {
				activePersonalizationLoadID = nil
				isLoadingPersonalization = false
			}
		}
		do {
			try Task.checkCancellation()
			let snapshot = try await apiClient.personalization()
			try Task.checkCancellation()
			guard isCurrentPersonalizationOperation(context), activePersonalizationLoadID == loadID else {
				return
			}
			personalization = snapshot
			settingsErrorMessage = nil
		} catch let error where isCancellation(error) {
			return
		} catch {
			guard isCurrentPersonalizationOperation(context), activePersonalizationLoadID == loadID else {
				return
			}
			personalizationErrorMessage = error.localizedDescription
			presentSettingsError(error)
		}
	}

	@discardableResult
	func saveMonitoredTopics(_ topics: [String]) async -> Bool {
		guard isUpdatingPersonalization == false,
			let apiClient,
			let context = personalizationContext(for: apiClient) else {
			return false
		}

		let normalizedTopics: [String]
		do {
			normalizedTopics = try PersonalizationTopicRules.validated(topics)
		} catch {
			personalizationErrorMessage = error.localizedDescription
			return false
		}

		let mutationID = UUID()
		// A GET started before this mutation must not overwrite the response we
		// are about to commit.
		activePersonalizationLoadID = nil
		isLoadingPersonalization = false
		activePersonalizationMutationID = mutationID
		isUpdatingPersonalization = true
		personalizationErrorMessage = nil
		defer {
			if activePersonalizationMutationID == mutationID {
				activePersonalizationMutationID = nil
				isUpdatingPersonalization = false
			}
		}

		do {
			let snapshot = try await apiClient.updatePersonalization(monitoredTopics: normalizedTopics)
			try Task.checkCancellation()
			guard isCurrentPersonalizationOperation(context), activePersonalizationMutationID == mutationID else {
				return false
			}
			personalization = snapshot
			settingsErrorMessage = nil
			invalidateForYouRecommendationLoad()
			await load(section: .forYou, force: true)
			guard isCurrentPersonalizationOperation(context), activePersonalizationMutationID == mutationID else {
				return false
			}
			return true
		} catch let error where isCancellation(error) {
			return false
		} catch {
			guard isCurrentPersonalizationOperation(context), activePersonalizationMutationID == mutationID else {
				return false
			}
			personalizationErrorMessage = error.localizedDescription
			presentSettingsError(error)
			return false
		}
	}

	@discardableResult
	func deletePersonalizationHistory(id: String) async -> Bool {
		guard isUpdatingPersonalization == false,
			let apiClient,
			let context = personalizationContext(for: apiClient) else {
			return false
		}
		let mutationID = UUID()
		activePersonalizationLoadID = nil
		isLoadingPersonalization = false
		activePersonalizationMutationID = mutationID
		isUpdatingPersonalization = true
		personalizationErrorMessage = nil
		defer {
			if activePersonalizationMutationID == mutationID {
				activePersonalizationMutationID = nil
				isUpdatingPersonalization = false
			}
		}

		do {
			try Task.checkCancellation()
			try await apiClient.deletePersonalizationHistory(id: id)
			let snapshot = try await apiClient.personalization()
			try Task.checkCancellation()
			guard isCurrentPersonalizationOperation(context), activePersonalizationMutationID == mutationID else {
				return false
			}
			personalization = snapshot
			settingsErrorMessage = nil
			invalidateForYouRecommendationLoad()
			await load(section: .forYou, force: true)
			guard isCurrentPersonalizationOperation(context), activePersonalizationMutationID == mutationID else {
				return false
			}
			return true
		} catch let error where isCancellation(error) {
			return false
		} catch {
			guard isCurrentPersonalizationOperation(context), activePersonalizationMutationID == mutationID else {
				return false
			}
			personalizationErrorMessage = error.localizedDescription
			presentSettingsError(error)
			return false
		}
	}

	@discardableResult
	func resetPersonalization() async -> Bool {
		guard isUpdatingPersonalization == false,
			let apiClient,
			let context = personalizationContext(for: apiClient) else {
			return false
		}
		let mutationID = UUID()
		activePersonalizationLoadID = nil
		isLoadingPersonalization = false
		activePersonalizationMutationID = mutationID
		isUpdatingPersonalization = true
		personalizationErrorMessage = nil
		defer {
			if activePersonalizationMutationID == mutationID {
				activePersonalizationMutationID = nil
				isUpdatingPersonalization = false
			}
		}

		do {
			try Task.checkCancellation()
			try await mutationReplayer.resetPersonalization(accountID: context.accountID, apiClient: apiClient)
			await refreshOfflineStorageStats()
			try Task.checkCancellation()
			guard isCurrentPersonalizationOperation(context), activePersonalizationMutationID == mutationID else {
				return false
			}
			let snapshot = try await apiClient.personalization()
			try Task.checkCancellation()
			guard isCurrentPersonalizationOperation(context), activePersonalizationMutationID == mutationID else {
				return false
			}
			personalization = snapshot
			settingsErrorMessage = nil
			invalidateForYouRecommendationLoad()
			await load(section: .forYou, force: true)
			guard isCurrentPersonalizationOperation(context), activePersonalizationMutationID == mutationID else {
				return false
			}
			return true
		} catch let error where isCancellation(error) {
			return false
		} catch {
			guard isCurrentPersonalizationOperation(context), activePersonalizationMutationID == mutationID else {
				return false
			}
			personalizationErrorMessage = error.localizedDescription
			presentSettingsError(error)
			return false
		}
	}

	func configurePlatformServices() {
		let background = BackgroundRefreshManager.shared
		background.refreshHandler = { [weak self] in
			guard let self else { return false }
			return await self.performBackgroundRefresh()
		}
		background.pathChangeHandler = { [weak self] in
			guard let self else { return }
			await self.handleNetworkRestored()
		}
		background.schedule()
		_ = ReaderNotificationManager.shared
		consumePendingFeedRequest()
	}

	func setApplicationActive(_ active: Bool) {
		isApplicationActive = active
		if active == false {
			cancelArticleDownloads()
			lifecycleRefreshTask?.cancel()
			lifecycleRefreshTask = nil
			lifecycleRefreshTaskID = nil
			foregroundAppearanceTask?.cancel()
			foregroundAppearanceTask = nil
		}
	}

	/// Scene-phase callbacks must return immediately. Heavy refresh, snapshot
	/// building, and persistence run on unstructured tasks so a background
	/// scene-update cannot stall on the main actor.
	func handleScenePhase(_ phase: ScenePhase, now: Date = .now) {
		switch SceneLifecyclePolicy.action(for: phase) {
		case .becomeActive:
			readerState?.refresh()
			if let inactiveSince,
				now.timeIntervalSince(inactiveSince) >= Self.keptArticlesForegroundResetInterval {
				resetKeptArticles()
				readingLogSessionEpoch &+= 1
			}
			inactiveSince = nil
			setApplicationActive(true)
			consumePendingFeedRequest()
			let appearanceTask = Task { await self.handleForegroundAppearance() }
			foregroundAppearanceTask = appearanceTask
		case .resignActive:
			inactiveSince = inactiveSince ?? now
			setApplicationActive(false)
			reportRemainingReadingForActiveArticles(at: now)
		case .flushInBackground:
			readerState?.refresh()
			inactiveSince = inactiveSince ?? now
			setApplicationActive(false)
			// Both only start a request; the background flush waits for them.
			reportRemainingReadingForActiveArticles(at: now)
			flushReadingLog()
			startSceneBackgroundFlush()
		}
	}

	func waitForSceneBackgroundFlush() async {
		await sceneBackgroundFlushTask?.value
	}

	private func handleForegroundAppearance() async {
		await handleLocalDayChange()
		await refreshForLifecycle()
	}

	private func startSceneBackgroundFlush() {
		guard sceneBackgroundFlushIsRunning == false else { return }
		sceneBackgroundFlushIsRunning = true
		let flushID = UUID()
		sceneBackgroundFlushID = flushID
		let taskID = sceneBackgroundTasks.beginTask(name: "pigeon.scene-background-flush") { [weak self] in
			self?.cancelSceneBackgroundFlush(id: flushID)
		}
		sceneBackgroundTaskID = taskID
		sceneBackgroundFlushTask = Task.detached { [weak self] in
			await self?.flushForSceneBackground()
			await self?.finishSceneBackgroundFlush(id: flushID)
		}
	}

	func flushForSceneBackground() async {
		guard Task.isCancelled == false else { return }
		scheduleRestorationSave()
		if unpersistedPrewarmCollectionIDs.isEmpty == false {
			await persistCollections(unpersistedPrewarmCollectionIDs)
		}
		guard Task.isCancelled == false else { return }
		await restorationSaveTask?.value
		_ = await offlinePersistenceTask?.value
		guard Task.isCancelled == false else { return }
		await writeWidgetSnapshotOffMain()
		guard Task.isCancelled == false else { return }
		await waitForSilentAnalyticsSends(atMost: analyticsBackgroundWaitLimit)
	}

	private func finishSceneBackgroundFlush(id: UUID) {
		guard sceneBackgroundFlushID == id else { return }
		if let sceneBackgroundTaskID {
			sceneBackgroundTasks.endTask(sceneBackgroundTaskID)
		}
		sceneBackgroundTaskID = nil
		sceneBackgroundFlushID = nil
		sceneBackgroundFlushTask = nil
		sceneBackgroundFlushIsRunning = false
	}

	private func cancelSceneBackgroundFlush(id: UUID? = nil) {
		guard let currentID = sceneBackgroundFlushID, id == nil || id == currentID else { return }
		sceneBackgroundFlushTask?.cancel()
		finishSceneBackgroundFlush(id: currentID)
	}

	func refreshForLifecycle() async {
		guard isApplicationActive,
			let accountID = session?.storageIdentity,
			BackgroundRefreshPolicy.shouldRefresh(
				pathIsSatisfied: BackgroundRefreshManager.shared.pathIsSatisfied,
				isConstrained: BackgroundRefreshManager.shared.pathIsConstrained,
				allowsLowDataMode: allowsLowDataBackgroundRefresh,
			) else {
			return
		}
		if let failureAccountID = lastLifecycleRefreshFailureAccountID,
			failureAccountID == accountID,
			let failureAt = lastLifecycleRefreshFailureAt,
			Date.now.timeIntervalSince(failureAt) < Self.lifecycleRetryInterval {
			return
		}
		if let lifecycleRefreshTask {
			await lifecycleRefreshTask.value
			return
		}

		let taskID = UUID()
		let task = Task { @MainActor [weak self] in
			guard let self else { return }
			await self.performLifecycleRefresh(accountID: accountID)
		}
		lifecycleRefreshTaskID = taskID
		lifecycleRefreshTask = task
		await task.value
		if lifecycleRefreshTaskID == taskID {
			lifecycleRefreshTask = nil
			lifecycleRefreshTaskID = nil
		}
	}

	private func handleNetworkRestored() async {
		guard isApplicationActive, session != nil else { return }
		readerState?.refresh()
		lastLifecycleRefreshFailureAt = nil
		lastLifecycleRefreshFailureAccountID = nil
		lastOfflinePreparationFailureAt = nil
		lastOfflinePreparationFailureAccountID = nil
		isOffline = false
		await refreshForLifecycle()
	}

	func performLifecycleRefresh(accountID: String) async {
		guard isApplicationActive, session?.storageIdentity == accountID else { return }
		let preparationFailureAtBefore = lastOfflinePreparationFailureAt
		await prepareOfflineLibrary(force: true)
		guard isApplicationActive, session?.storageIdentity == accountID else { return }
		if lastOfflinePreparationFailureAt != preparationFailureAtBefore {
			lastLifecycleRefreshFailureAccountID = accountID
			lastLifecycleRefreshFailureAt = .now
			return
		}
		guard isOffline == false else {
			lastLifecycleRefreshFailureAccountID = accountID
			lastLifecycleRefreshFailureAt = .now
			return
		}
		guard let apiClient,
			let context = operationContext(for: apiClient) else {
			return
		}
		let selectedCollectionToRefresh = selectedCollection
		let selectedCollectionID = selectedCollectionToRefresh.id
		let collectionRefreshed = await loadCollectionFromNetwork(
			collection: selectedCollectionToRefresh, force: true, now: .now,
		)
		guard Task.isCancelled == false,
			isApplicationActive,
			isCurrentOperation(context),
			selectedNavigationID == selectedCollectionID else {
			return
		}
		if isOffline || collectionRefreshed == false {
			isOffline = true
			lastLifecycleRefreshFailureAccountID = accountID
			lastLifecycleRefreshFailureAt = .now
		} else {
			lastLifecycleRefreshFailureAccountID = nil
			lastLifecycleRefreshFailureAt = nil
		}
	}

	func performBackgroundRefresh() async -> Bool {
		let background = BackgroundRefreshManager.shared
		guard BackgroundRefreshPolicy.shouldRefresh(
			pathIsSatisfied: background.pathIsSatisfied,
			isConstrained: background.pathIsConstrained,
			allowsLowDataMode: allowsLowDataBackgroundRefresh
		), let context = accountContext(), Task.isCancelled == false else { return false }
		let inMemoryIdentities = backgroundRefreshIdentities()
		let accountID = context.accountID
		let knownIDs = await Task.detached(priority: .utility) { [offlineStore] in
			let cachedSnapshot = try? await offlineStore.loadSnapshot(accountID: accountID)
			let cached = cachedSnapshot?.articlesByCollection.values.flatMap { $0 } ?? []
			return BackgroundRefreshArticlePlanner.knownIDs(
				inMemory: inMemoryIdentities,
				cached: cached.map(BackgroundRefreshArticleIdentity.init),
			)
		}.value
		guard isCurrentAccountOperation(context), Task.isCancelled == false else { return false }
		// The system allows a refresh task about 30 seconds and then terminates an
		// app that has not finished. The sync runs in a shared unstructured task
		// that never sees this task's cancellation, so forward it.
		await withTaskCancellationHandler {
			await self.prepareOfflineLibrary()
		} onCancel: {
			Task { @MainActor [weak self] in
				self?.cancelOfflinePreparationForExpiredBackgroundRefresh()
			}
		}
		guard isCurrentAccountOperation(context), Task.isCancelled == false, isOffline == false else { return false }
		let currentIdentities = backgroundRefreshIdentities()
		let newlyArrivedIdentities = await Task.detached(priority: .utility) {
			BackgroundRefreshArticlePlanner.newArticles(
				knownIDs: knownIDs,
				current: currentIdentities,
			)
		}.value
		let newlyArrived = newlyArrivedIdentities.compactMap { identity in
			article(withId: identity.id) ?? article(withId: identity.readerId)
		}
		let refreshedSubscriptions = subscriptions
		ReaderNotificationManager.shared.expandEnabledAliases(using: refreshedSubscriptions)
		for article in newlyArrived.prefix(20) {
			guard isCurrentAccountOperation(context), Task.isCancelled == false else { return false }
			await ReaderNotificationManager.shared.postNewArticle(article, subscriptions: refreshedSubscriptions)
		}
		guard isCurrentAccountOperation(context), Task.isCancelled == false else { return false }
		lastBackgroundRefreshAt = .now
		await writeWidgetSnapshotOffMain()
		// Last, so a refresh that runs out of time has already posted its
		// notifications. Expiry cancels this task, which ends the downloads.
		await downloadMissingArticles()
		return true
	}

	/// Stops a sync the expired background refresh can no longer wait for. Applied
	/// pages stay committed with their cursor, so the next refresh resumes there. A
	/// reader who has since opened the app keeps the sync they are waiting on.
	private func cancelOfflinePreparationForExpiredBackgroundRefresh() {
		guard isApplicationActive == false else { return }
		offlinePreparationTask?.cancel()
	}

	private func backgroundRefreshIdentities() -> [BackgroundRefreshArticleIdentity] {
		articleCache.values.flatMap { articles in
			articles.map(BackgroundRefreshArticleIdentity.init)
		}
	}

	func handleDeepLink(
		_ url: URL,
		pendingFeedDefaults: UserDefaults = PigeonSharedData.defaults,
	) async {
		guard let link = PigeonDeepLink(url: url), Task.isCancelled == false else { return }
		let context = accountContext()
		switch link {
		case .add(let url):
			PendingFeedStore.remove(matching: url, defaults: pendingFeedDefaults)
			presentPendingFeedRequest(url)
		case .feed(let id):
			guard let context else { return }
			if navigation.items.contains(where: { $0.kind == .feed && ($0.id == id || $0.streamID == id || $0.feedKey == id) }) == false {
				await prepareOfflineLibrary()
			}
			guard isCurrentAccountOperation(context), Task.isCancelled == false else { return }
			if let item = navigation.items.first(where: { $0.kind == .feed && ($0.id == id || $0.streamID == id || $0.feedKey == id) }) {
				select(item: item)
				await load(collection: item)
			}
		case .folder(let id):
			guard let context else { return }
			if navigation.folderItems.contains(where: { $0.id == id || $0.title == id || $0.streamID == id }) == false {
				await prepareOfflineLibrary()
			}
			guard isCurrentAccountOperation(context), Task.isCancelled == false else { return }
			if let item = navigation.folderItems.first(where: { $0.id == id || $0.title == id || $0.streamID == id }) {
				navigation.expandFolder(item.id)
				select(item: item)
				await load(collection: item)
			}
		case .article(let id, let requestedCollection):
			guard let context else { return }
			if article(withId: id) == nil { await prepareOfflineLibrary() }
			guard isCurrentAccountOperation(context), Task.isCancelled == false,
				let article = article(withId: id) else { return }
			if let item = collectionItem(for: article, preferredID: requestedCollection) {
				select(item: item)
				if articleCache[item.id] != nil {
					_ = preserveOpenArticle(article, in: item.id)
				} else {
					await load(collection: item)
				}
			}
			guard isCurrentAccountOperation(context), Task.isCancelled == false else { return }
			select(article: article)
		}
	}

	func consumePendingFeedRequest(defaults: UserDefaults = PigeonSharedData.defaults) {
		if let url = PendingFeedStore.consume(defaults: defaults) {
			presentPendingFeedRequest(url)
		}
	}

	private func presentPendingFeedRequest(_ url: URL) {
		guard pendingFeedRequest?.url != url else { return }
		pendingFeedRequest = PendingFeedRequest(url: url)
	}

	func handleNotificationAction(_ action: ReaderNotificationAction) async {
		guard let context = accountContext(), Task.isCancelled == false else { return }
		let articleID: String
		switch action {
		case .open(let id), .markRead(let id), .star(let id): articleID = id
		}
		if article(withId: articleID) == nil { await prepareOfflineLibrary() }
		guard isCurrentAccountOperation(context), Task.isCancelled == false,
			let article = article(withId: articleID) else { return }
		switch action {
		case .open:
			await handleDeepLink(PigeonDeepLink.article(articleID, collection: nil).url)
		case .markRead:
			await setRead(article, read: true)
		case .star:
			await setStarred(article, starred: true)
		}
		guard isCurrentAccountOperation(context), Task.isCancelled == false else { return }
		await writeWidgetSnapshotOffMain()
	}

	@discardableResult
	func writeWidgetSnapshot() -> PigeonWidgetSnapshot {
		widgetSnapshotGeneration = UUID()
		let snapshot = makeWidgetSnapshot()
		saveWidgetSnapshot(snapshot)
		reloadWidgetTimelines()
		return snapshot
	}

	@discardableResult
	func writeWidgetSnapshotOffMain() async -> PigeonWidgetSnapshot {
		let generation = UUID()
		widgetSnapshotGeneration = generation
		let accountID = session?.storageIdentity
		let sessionGeneration = self.sessionGeneration
		let input = captureWidgetSnapshotInput()
		let snapshot = await prepareWidgetSnapshot(input)
		guard Task.isCancelled == false,
			widgetSnapshotGeneration == generation,
			self.sessionGeneration == sessionGeneration,
			session?.storageIdentity == accountID else { return snapshot }
		// The expensive library traversal runs off-actor. Commit only the bounded
		// widget payload here so sign-out and newer snapshots cannot race the save.
		saveWidgetSnapshot(snapshot)
		reloadWidgetTimelines()
		return snapshot
	}

	func makeWidgetSnapshot() -> PigeonWidgetSnapshot {
		WidgetSnapshotBuilder.make(captureWidgetSnapshotInput())
	}

	private func captureWidgetSnapshotInput(now: Date = .now) -> WidgetSnapshotInput {
		WidgetSnapshotInput(
			// The widget's recent stories are feed stories; Read It Later stays out.
			articlesByCollection: articleCache.filter { $0.key != ReaderSection.saved.rawValue }.mapValues { articles in
				articles.filter { $0.isSaved == false }.map(WidgetSnapshotArticleRecord.init)
			},
			unreadCount: navigation.item(withID: ReaderSection.unread.rawValue)?.unreadCount,
			starredUnreadCount: navigation.item(withID: ReaderSection.starred.rawValue)?.unreadCount,
			starredHasMore: streamContinuations[ReaderSection.starred.rawValue] != nil,
			previousStarredCount: PigeonWidgetSnapshot.load().starredCount,
			generatedAt: now,
		)
	}

	private func reloadWidgetTimelines() {
		WidgetCenter.shared.reloadAllTimelines()
	}

	func exportPersonalization() async -> String? {
		guard let apiClient, let context = accountContext(for: apiClient) else { return nil }
		do {
			try Task.checkCancellation()
			let exported = try await apiClient.exportPersonalization()
			try Task.checkCancellation()
			guard isCurrentAccountOperation(context) else { return nil }
			return exported
		} catch let error where isCancellation(error) {
			return nil
		} catch {
			guard isCurrentAccountOperation(context) else { return nil }
			presentSettingsError(error)
			return nil
		}
	}

	/// Pull-to-refresh on the sidebar and Home. A rebuild carries on in the
	/// background instead of holding the spinner; otherwise this waits for
	/// the sync, which is quick.
	func refreshLibrary() async {
		readerState?.refresh()
		if isOfflineRebuildPending {
			startOfflinePreparationInBackground()
			return
		}
		await prepareOfflineLibrary()
	}

	private var isOfflineRebuildPending: Bool {
		offlineSynchronizationEnabled && session != nil && apiClient != nil
			&& (offlineCacheIntegrity.requiresFullRebuild || offlineRepairInProgress)
	}

	// MARK: - Article bodies

	/// A rebuild lists articles without their bodies. While the app is open,
	/// fetch them in the background, unread and newest first, so they are
	/// there to read offline. One download runs at a time.
	func startArticleDownloadsIfNeeded() {
		guard isApplicationActive, articleDownloadTask == nil, offlineSynchronizationEnabled, apiClient != nil else {
			return
		}
		let taskID = UUID()
		articleDownloadTaskID = taskID
		articleDownloadTask = Task(priority: .utility) { @MainActor [weak self] in
			await self?.downloadMissingArticles()
			guard let self, self.articleDownloadTaskID == taskID else { return }
			self.articleDownloadTask = nil
			self.articleDownloadTaskID = nil
		}
	}

	private func cancelArticleDownloads() {
		articleDownloadTask?.cancel()
		articleDownloadTask = nil
		articleDownloadTaskID = nil
	}

	/// Fetches missing bodies batch by batch until none are left. Stops when
	/// cancelled, on the first error (the next preparation tries again), when
	/// the network rules out background work, or when the account changes.
	func downloadMissingArticles() async {
		guard offlineSynchronizationEnabled, let apiClient, let context = accountContext(for: apiClient) else { return }
		// The store drops an id once it is fetched or reported missing. Should
		// one come back anyway, this run does not ask for it twice.
		var handled: Set<String> = []
		while Task.isCancelled == false, isCurrentAccountOperation(context), allowsArticleBodyDownloads {
			// Ask past the handled ids, so a few that stay queued (a body that
			// sanitizes to nothing) cannot hide the rest.
			guard let queued = try? await offlineStore.articleIDsNeedingFetch(
				accountID: context.accountID,
				limit: handled.count + Self.articleBodyBatchSize,
			) else { return }
			let ids = Array(queued.filter { handled.contains($0) == false }.prefix(Self.articleBodyBatchSize))
			guard ids.isEmpty == false, Task.isCancelled == false, isCurrentAccountOperation(context) else { return }
			guard let answered = try? await fetchArticleBodies(ids: ids, apiClient: apiClient, context: context),
				answered.isEmpty == false else {
				return
			}
			handled.formUnion(answered)
		}
	}

	/// Opening an article the phone holds without its body fetches that
	/// body first; the reader shows progress while it loads.
	func ensureArticleBody(for article: Recommendation) async {
		guard article.hasReadableHTML == false,
			articleIDsLoadingBody.contains(article.id) == false,
			offlineSynchronizationEnabled,
			let apiClient,
			let context = accountContext(for: apiClient) else {
			return
		}
		articleIDsLoadingBody.insert(article.id)
		defer { articleIDsLoadingBody.remove(article.id) }
		_ = try? await fetchArticleBodies(ids: [article.id], apiClient: apiClient, context: context)
	}

	/// Fetches one batch, stores it, and fills the copies on screen. Returns
	/// the ids the server answered for, with a body or as missing; ids it
	/// trimmed from the batch stay queued.
	private func fetchArticleBodies(
		ids: [String],
		apiClient: PigeonAPIClient,
		context: AccountOperationContext,
	) async throws -> Set<String> {
		let (response, _) = try await withTransientSyncRetry(initialLimit: ids.count) { limit in
			try await apiClient.libraryArticles(ids: Array(ids.prefix(limit)))
		}
		_ = try await storeArticleBodies(response, context: context)
		guard isCurrentAccountOperation(context) else { return [] }
		return Set(response.articles.compactMap(\.id)).union(response.missing)
	}

	private func storeArticleBodies(
		_ response: LibraryArticlesResponse, context: AccountOperationContext,
	) async throws -> [Recommendation] {
		guard isCurrentAccountOperation(context) else { return [] }
		let stored = try await offlineStore.applyFetchedArticles(
			response.articles,
			accountID: context.accountID,
			dayBounds: ReaderLocalDayBounds.localDay(containing: .now),
		)
		try await offlineStore.markArticlesUnavailable(ids: response.missing, accountID: context.accountID)
		guard isCurrentAccountOperation(context) else { return [] }
		fillLoadedBodies(stored)
		return stored
	}

	// Google Reader stream responses use the tag as both identifiers. The
	// synced library keeps the native item ID needed for comparisons and seeds.
	func editorialItemID(for article: Recommendation) async -> String? {
		guard article.id.hasPrefix("tag:google.com,2005:reader/item/") else { return article.id }
		guard let context = accountContext(),
			let stored = try? await offlineStore.cachedArticle(identifier: article.readerId, accountID: context.accountID),
			isCurrentAccountOperation(context), stored.id != article.readerId else { return nil }
		return stored.id
	}

	func openEditorialArticle(id: String) async throws -> Recommendation {
		guard let apiClient, let context = accountContext(for: apiClient) else { throw PigeonError.authenticationFailed }
		let revisions = localArticleStateRevisions
		var article = article(withId: id)
		if article?.hasReadableHTML != true,
			let cached = try? await offlineStore.cachedArticle(identifier: id, accountID: context.accountID) {
			article = cached
		}
		if article?.hasReadableHTML != true {
			let response = try await apiClient.libraryArticles(ids: [id])
			let stored = try await storeArticleBodies(response, context: context)
			article = stored.first { $0.id == id } ?? article
		}
		// A body lookup can outlive a tap or its acknowledgement. Read the
		// latest flags after suspension, then overlay pending and in-flight edits.
		await refreshPendingArticleStates(accountID: context.accountID)
		try Task.checkCancellation()
		guard isCurrentAccountOperation(context), var article else { throw PigeonError.invalidResponse }
		if let current = self.article(withId: id) ?? knownInMemoryArticle(matching: article)
			?? self.article(withId: article.readerId) {
			article.isRead = current.isRead
			article.isStarred = current.isStarred
		}
		guard let reconciled = preserveArticleStatesChangedSince(
			applyPendingArticleStates([article]), since: revisions
		).first else { throw PigeonError.invalidResponse }
		editorialArticles[id] = reconciled
		return reconciled
	}

	func closeEditorialArticle(id: String) {
		editorialArticles[id] = nil
	}

	private var allowsArticleBodyDownloads: Bool {
		BackgroundRefreshPolicy.shouldRefresh(
			pathIsSatisfied: BackgroundRefreshManager.shared.pathIsSatisfied,
			isConstrained: BackgroundRefreshManager.shared.pathIsConstrained,
			allowsLowDataMode: allowsLowDataBackgroundRefresh,
		)
	}

	/// Gives in-memory copies that lack a body the fetched one. Read and
	/// starred state stay as they are in memory, which may be newer.
	private func fillLoadedBodies(_ fetched: [Recommendation]) {
		let bodies = fetched.filter(\.hasReadableHTML)
		guard bodies.isEmpty == false else { return }
		func filled(_ existing: Recommendation) -> Recommendation {
			guard existing.hasReadableHTML == false,
				let body = bodies.first(where: { articlesMatch($0, existing) }) else {
				return existing
			}
			return existing.replacingBody(
				html: body.html,
				text: body.text,
				isBodyPruned: body.isBodyPruned,
				isPaywalled: body.isPaywalled,
			)
		}
		for (collectionID, articles) in articleCache
		where articles.contains(where: { article in bodies.contains { articlesMatch($0, article) } }) {
			articleCache[collectionID] = articles.map(filled)
		}
		if searchResults.contains(where: { article in bodies.contains { articlesMatch($0, article) } }) {
			searchResults = searchResults.map(filled)
		}
		for body in bodies {
			updateKeptArticles(matching: body) { $0 = filled($0) }
		}
		if let detachedSelectedArticle {
			self.detachedSelectedArticle = filled(detachedSelectedArticle)
		}
	}

	// MARK: - Read It Later

	/// Saves a link to Read It Later without leaving the article. A save the
	/// server cannot take right now is queued and sent after the next sync, so
	/// a link is never lost. Repeats of an in-flight URL send nothing.
	///
	/// `sourceArticleID` is the article the link was saved from. Once the save
	/// lands it is credited like following the link: For You learns from it.
	/// A save that is queued or refused credits nothing.
	func saveForLater(_ url: URL, title: String? = nil, sourceArticleID: String? = nil) async throws -> SaveForLaterOutcome {
		guard let destination = OutboundDestination(url: url), url.user == nil, url.password == nil else {
			throw SaveForLaterError(message: "This link can’t be saved.")
		}
		let key = destination.url.absoluteString
		guard inFlightSavedLinks.insert(key).inserted else { return .alreadySaving }
		defer { inFlightSavedLinks.remove(key) }
		guard let apiClient, let context = accountContext(for: apiClient) else {
			pendingSavedLinks.enqueue(url: destination.url, title: title)
			return .queued
		}
		// Leaving the article cancels the caller; the save itself must still land.
		let request = Task { @MainActor in try await apiClient.saveLink(url: destination.url, title: title) }
		do {
			let response = try await request.value
			if isCurrentAccountOperation(context) {
				applySavedResponse(response, title: title)
				if let sourceArticleID {
					// The client of the account that saved, even if the account changes before it is sent.
					let event = EngagementEvent(itemId: sourceArticleID, type: .outboundLink, destinationHost: destination.host)
					Task { try? await apiClient.sendEngagement([event]) }
				}
			}
			return .saved
		} catch {
			if case let PigeonError.server(statusCode, _) = error,
				SavedLinkFailure.classify(statusCode: statusCode) == .rejected {
				throw SaveForLaterError(message: error.localizedDescription)
			}
			pendingSavedLinks.enqueue(url: destination.url, title: title)
			return .queued
		}
	}

	/// Sends links saved while offline, by the app or the share extension.
	/// Stops at the first failure that a later try could fix.
	func flushPendingSavedLinks() async {
		guard isFlushingPendingSavedLinks == false,
			let apiClient,
			let context = accountContext(for: apiClient) else { return }
		let links = pendingSavedLinks.all()
		guard links.isEmpty == false else { return }
		isFlushingPendingSavedLinks = true
		defer { isFlushingPendingSavedLinks = false }
		var finished = Set<String>()
		for link in links {
			guard isCurrentAccountOperation(context) else { break }
			do {
				// A cancelled caller (a sync that was superseded) must not abort a
				// request already on its way; the link stays queued if it fails.
				let request = Task { @MainActor in try await apiClient.saveLink(url: link.url, title: link.title) }
				let response = try await request.value
				finished.insert(link.id)
				if isCurrentAccountOperation(context) {
					applySavedResponse(response, title: link.title, receivedAt: link.createdAt)
				}
			} catch {
				if case let PigeonError.server(statusCode, _) = error,
					SavedLinkFailure.classify(statusCode: statusCode) == .rejected {
					finished.insert(link.id)
					continue
				}
				break
			}
		}
		pendingSavedLinks.remove(ids: finished)
	}

	/// Launch and post-sync work: send queued saves, then extract pending items.
	func processSavedItems() async {
		await flushPendingSavedLinks()
		sweepPendingSavedItems()
	}

	/// Queues every pending saved item for background extraction.
	func sweepPendingSavedItems() {
		guard let session, apiClient != nil else { return }
		let targets = (articleCache[ReaderSection.saved.rawValue] ?? [])
			.filter { $0.savedState == .pending }
			.compactMap(savedExtractionTarget)
		guard targets.isEmpty == false else { return }
		savedExtraction.enqueue(targets, scope: session.storageIdentity)
	}

	func isExtractingSavedItem(_ id: String) -> Bool {
		savedExtraction.isExtracting(id)
	}

	/// Opening a pending item moves it to the front of the queue. It keeps its
	/// attempt count, so a page that always fails still reaches the limit.
	func prioritizeSavedExtraction(for article: Recommendation) {
		guard article.savedState == .pending,
			let session,
			let target = savedExtractionTarget(for: article) else { return }
		savedExtraction.prioritize(target, scope: session.storageIdentity)
	}

	/// "Try again" on an item whose extraction failed.
	func retrySavedExtraction(_ article: Recommendation) {
		guard let session, let target = savedExtractionTarget(for: article) else { return }
		updateSavedArticle(article.id) { $0.updatingSaved(saved: SavedArticleMetadata.with(state: .pending, from: $0.saved)) }
		savedExtraction.retry(target, scope: session.storageIdentity)
	}

	/// Archive is the read flag.
	func setArchived(_ article: Recommendation, archived: Bool) async {
		await setRead(article, read: archived, offersUndo: true)
	}

	/// Deletes the saved item everywhere. The removal is queued like any other
	/// mutation, so it reaches the server once the device is online.
	@discardableResult
	func removeSaved(_ article: Recommendation) async -> Bool {
		guard article.isSaved else { return false }
		guard SavedItems.isRemovableItemID(article.id) else {
			errorMessage = "This item can’t be removed until Pigeon finishes syncing."
			return false
		}
		let mutation = OfflineMutation(kind: .removeSaved, itemIds: [article.id])
		guard await enqueueOfflineMutation(mutation) else { return false }
		let current = self.article(withId: article.id) ?? article
		if current.isRead == false {
			// Read It Later and, for a starred item, Starred lose an unread row.
			applyNavigationCountDeltas(navigationCountDeltas(for: current, fromRead: false, toRead: true))
		}
		pendingSavedRemovalIDs.formUnion(ReaderArticleIdentity.aliases(id: article.id, readerID: article.readerId))
		locallySavedArticles[article.id] = nil
		for collectionID in articleCache.keys {
			guard let articles = articleCache[collectionID], articles.contains(where: { articlesMatch($0, article) }) else { continue }
			articleCache[collectionID] = articles.filter { articlesMatch($0, article) == false }
		}
		for alias in ReaderArticleIdentity.aliases(id: article.id, readerID: article.readerId) {
			canonicalArticleRecords[alias] = nil
		}
		if selectedArticleID == article.id || selectedArticleID == article.readerId {
			selectedArticleID = nil
			selectedArticleIDs[selectedNavigationID] = nil
			if preferredCompactColumn == .detail {
				preferredCompactColumn = .content
			}
		}
		if let accountID = session?.storageIdentity {
			try? await offlineStore.removeArticles(ids: [article.id], accountID: accountID)
		}
		Task { await replayPendingMutations() }
		return true
	}

	private func savedExtractionTarget(for article: Recommendation) -> SavedExtractionCoordinator.Target? {
		guard let url = article.safeOriginalURL else { return nil }
		return SavedExtractionCoordinator.Target(itemID: article.id, url: url, isVideo: article.isSavedVideo)
	}

	private func configureSavedExtraction() {
		transcripts.apiProvider = { [weak self] in self?.apiClient }
		savedExtraction.uploaderProvider = { [weak self] in self?.apiClient }
		savedExtraction.onOutcome = { [weak self] target, outcome in
			self?.applySavedExtractionOutcome(outcome, for: target)
		}
	}

	private func applySavedExtractionOutcome(_ outcome: SavedExtractionCoordinator.Outcome, for target: SavedExtractionCoordinator.Target) {
		switch outcome {
		case .done(let content):
			updateSavedArticle(target.itemID) { $0.applyingSavedContent(content) }
			scheduleSavedPersistenceSync()
		case .failed:
			updateSavedArticle(target.itemID) { $0.updatingSaved(saved: SavedArticleMetadata.with(state: .failed, from: $0.saved)) }
			scheduleSavedPersistenceSync()
		case .willRetry:
			return
		}
	}

	/// Shows a save immediately; the next sync brings the server's copy.
	private func applySavedResponse(_ response: SavedItemResponse, title: String?, receivedAt: Date = .now) {
		let savedID = ReaderSection.saved.rawValue
		let existing = article(withId: response.id) ?? article(withId: response.readerId)
		let state = response.extractionState ?? .pending
		if state == .pending, let session {
			// A re-save of a failed link is pending again: give it fresh attempts.
			savedExtraction.resetAttempts(itemID: response.id, scope: session.storageIdentity)
			if let existing, existing.id != response.id {
				savedExtraction.resetAttempts(itemID: existing.id, scope: session.storageIdentity)
			}
		}
		let article: Recommendation
		if let existing {
			article = existing.updatingSaved(
				receivedAt: receivedAt,
				isRead: false,
				saved: SavedArticleMetadata.with(state: state, from: existing.saved),
			)
		} else {
			article = Recommendation.savedPlaceholder(response: response, title: title, receivedAt: receivedAt, state: state)
		}
		locallySavedArticles[article.id] = article
		var articles = (articleCache[savedID] ?? []).filter { articlesMatch($0, article) == false }
		articles.append(article)
		setArticles(articles, for: savedID)
		for collectionID in articleCache.keys where collectionID != savedID {
			guard let cached = articleCache[collectionID], cached.contains(where: { articlesMatch($0, article) }) else { continue }
			articleCache[collectionID] = cached.map { articlesMatch($0, article) ? article : $0 }
		}
		refreshSavedNavigationCount()
		if article.savedState == .pending, let session, let target = savedExtractionTarget(for: article) {
			savedExtraction.enqueue([target], scope: session.storageIdentity)
		}
		scheduleSavedPersistenceSync()
	}

	/// Saves made this session that the offline library has not synced yet.
	/// A snapshot reload must not make them vanish from the list.
	private func reapplyLocallySavedArticles() {
		let savedID = ReaderSection.saved.rawValue
		// The saved list is the whole sync-backed feed, so its unread rows are the count.
		defer { refreshSavedNavigationCount() }
		dropPendingSavedRemovals()
		guard locallySavedArticles.isEmpty == false, let articles = articleCache[savedID] else { return }
		var missing: [Recommendation] = []
		for (id, local) in locallySavedArticles {
			if articles.contains(where: { articlesMatch($0, local) }) {
				locallySavedArticles[id] = nil
			} else {
				missing.append(local)
			}
		}
		guard missing.isEmpty == false else { return }
		setArticles(articles + missing, for: savedID)
	}

	/// A removal waits in the outbox until the server confirms it; until then a
	/// snapshot or page that still has the item must not show it again.
	private func dropPendingSavedRemovals() {
		guard pendingSavedRemovalIDs.isEmpty == false else { return }
		for collectionID in articleCache.keys {
			guard let articles = articleCache[collectionID] else { continue }
			let kept = articles.filter { isPendingSavedRemoval($0) == false }
			if kept.count != articles.count {
				articleCache[collectionID] = kept
			}
		}
	}

	private func isPendingSavedRemoval(_ article: Recommendation) -> Bool {
		pendingSavedRemovalIDs.isEmpty == false
			&& ReaderArticleIdentity.aliases(id: article.id, readerID: article.readerId).isDisjoint(with: pendingSavedRemovalIDs) == false
	}

	private func updateSavedArticle(_ itemID: String, _ transform: (Recommendation) -> Recommendation) {
		guard let current = article(withId: itemID) else { return }
		let updated = transform(current)
		guard updated != current else { return }
		if locallySavedArticles[current.id] != nil {
			locallySavedArticles[current.id] = updated
		}
		for alias in ReaderArticleIdentity.aliases(id: updated.id, readerID: updated.readerId) {
			canonicalArticleRecords[alias] = updated
		}
		for collectionID in articleCache.keys {
			guard let cached = articleCache[collectionID], cached.contains(where: { articlesMatch($0, current) }) else { continue }
			articleCache[collectionID] = cached.map { articlesMatch($0, current) ? updated : $0 }
		}
		updateKeptArticles(matching: current) { $0 = updated }
	}

	private func refreshSavedNavigationCount() {
		guard let saved = articleCache[ReaderSection.saved.rawValue] else { return }
		updateNavigationCount(for: ReaderSection.saved.rawValue, to: saved.count(where: { $0.isRead == false }))
	}

	/// Read It Later is sync-backed: its list is the offline library's saved
	/// membership, never a Google Reader stream (whose items lack the UUID that
	/// removal needs).
	private func loadSavedCollection(context: AccountOperationContext) async {
		let savedID = ReaderSection.saved.rawValue
		defer {
			if isCurrentAccountOperation(context) {
				completedInitialLoadCollectionIDs.insert(savedID)
				failedInitialLoadCollectionIDs.remove(savedID)
			}
		}
		if offlineSynchronizationEnabled {
			if let snapshot = try? await offlineStore.loadSnapshot(accountID: context.accountID, collectionIDs: [savedID]) {
				guard isCurrentAccountOperation(context) else { return }
				setArticles(snapshot.articlesByCollection[savedID] ?? [], for: savedID)
				collectionFreshness[savedID] = CollectionFreshness(updatedAt: snapshot.lastSyncAt ?? .now, isCached: true)
			}
		} else if articleCache[savedID] == nil {
			setArticles([], for: savedID)
		}
		reapplyLocallySavedArticles()
		refreshSavedNavigationCount()
		sweepPendingSavedItems()
	}

	/// Persist local saves and extractions through a sync shortly after the
	/// last one, coalescing a burst of saves into one sync.
	///
	/// A newer request only supersedes one still waiting out its delay; a sync
	/// that has started is never cancelled (that would abort its queue flush).
	private func scheduleSavedPersistenceSync() {
		guard offlineSynchronizationEnabled else { return }
		let requestID = UUID()
		savedPersistenceSyncID = requestID
		Task { @MainActor [weak self] in
			try? await Task.sleep(for: .seconds(3))
			guard let self, self.savedPersistenceSyncID == requestID else { return }
			self.savedPersistenceSyncID = nil
			await self.prepareOfflineLibrary()
		}
	}

	/// Read It Later's list after its filters: Unread/Archive is the collection's
	/// read filter; Text/Video and length are `savedListFilter`.
	private func filteredSavedArticles(_ articles: [Recommendation]) -> [Recommendation] {
		let filter = savedListFilter
		guard filter.isDefault == false else { return articles }
		return articles.filter { filter.includes($0, minutes: SavedLength.minutes(for: $0)) }
	}

	/// Regular collections' Type and Length filters. Skips body estimation when
	/// only filtering by Type (length == .any).
	private func filteredByTimeBox(_ articles: [Recommendation]) -> [Recommendation] {
		let filter = timeBoxFilter
		guard filter.isDefault == false else { return articles }
		let needsMinutes = filter.length != .any
		return articles.filter {
			filter.includes($0, minutes: needsMinutes ? ReadingLength.minutes(for: $0) : nil)
		}
	}

	func readerMode(for feedID: String) -> ReaderMode {
		let aliases = readerModeAliases(for: feedID)
		for alias in aliases {
			if let rawValue = restoredReaderModes[alias], let mode = ReaderMode(rawValue: rawValue) {
				return mode
			}
		}
		if let session, let stored = readerModeStore.storedMode(for: aliases, session: session) {
			return stored
		}
		return readerModeStore.storedMode(for: aliases) ?? defaultArticleView
	}

	func setReaderMode(_ mode: ReaderMode, for feedID: String) {
		guard let session else { return }
		let aliases = readerModeAliases(for: feedID)
		for alias in aliases {
			restoredReaderModes[alias] = mode.rawValue
		}
		readerModeStore.setMode(mode, for: aliases, session: session)
		scheduleRestorationSave()
	}

	func setReaderMode(_ mode: ReaderMode, for article: Recommendation) {
		guard ReaderMode.shouldPersistSelection(hasOriginalURL: article.safeOriginalURL != nil) else {
			return
		}
		setReaderMode(mode, for: article.feedKey)
	}

	private func readerModeAliases(for feedID: String) -> [String] {
		ReaderModeIdentity.aliases(
			for: feedID,
			navigationItems: navigation.items,
			subscriptions: subscriptions,
		)
	}

	func startReaderStateSync() {
		guard offlineSynchronizationEnabled, let apiClient, let session, session == apiClient.session else { return }
		if readerState == nil {
			readerState = ReaderStateSync(
				accountID: session.storageIdentity, defaults: savedPreferencesDefaults,
				settings: readerTypography, exchange: apiClient.exchangeReaderState,
			)
		}
		readerState?.refresh()
	}

	func articleScrollOffset(for article: Recommendation) -> Double {
		readerState?.position(for: article) ?? articleScrollOffset(for: article.id)
	}

	func canRestoreLocalAnchor(for article: Recommendation) -> Bool {
		guard let synced = readerState?.position(for: article) else { return true }
		guard let local = articleScrollOffsets[article.id] else { return false }
		return abs(local - synced) < 0.01
	}

	func recordReaderMovement(_ depth: Double, for article: Recommendation) {
		guard depth.isFinite else { return }
		readerState?.moved(to: depth, in: article)
		setArticleScrollOffset(depth, for: article.id)
	}

	func articleScrollOffset(for articleID: String) -> Double {
		min(max(articleScrollOffsets[articleID] ?? 0, 0), 1)
	}

	func setArticleScrollOffset(_ offset: Double, for articleID: String) {
		let normalized = min(max(offset, 0), 1)
		guard abs((articleScrollOffsets[articleID] ?? 0) - normalized) >= 0.01 else { return }
		articleScrollOffsets[articleID] = normalized
		scheduleRestorationSave()
	}

	func prepareOfflineLibrary(force: Bool = false) async {
		guard offlineSynchronizationEnabled, session != nil, apiClient != nil else { return }
		if force {
			lastOfflinePreparationFailureAt = nil
			lastOfflinePreparationFailureAccountID = nil
		}
		if let offlinePreparationTask {
			await offlinePreparationTask.value
			return
		}
		await beginOfflinePreparationTask().value
		await processSavedItems()
	}

	/// Starts a forced offline preparation without waiting for it, unless one
	/// is already running. The task is registered before this returns, so a
	/// caller that awaits `prepareOfflineLibrary()` next joins it.
	private func startOfflinePreparationInBackground() {
		guard offlineSynchronizationEnabled, session != nil, apiClient != nil, offlinePreparationTask == nil else {
			return
		}
		lastOfflinePreparationFailureAt = nil
		lastOfflinePreparationFailureAccountID = nil
		let task = beginOfflinePreparationTask()
		Task { @MainActor [weak self] in
			await task.value
			await self?.processSavedItems()
		}
	}

	private func beginOfflinePreparationTask() -> Task<Void, Never> {
		let taskID = UUID()
		let task = Task { @MainActor [weak self] in
			guard let self else { return }
			await self.performOfflineLibraryPreparation()
			if self.offlinePreparationTaskID == taskID {
				self.offlinePreparationTask = nil
				self.offlinePreparationTaskID = nil
				self.startArticleDownloadsIfNeeded()
			}
		}
		offlinePreparationTaskID = taskID
		offlinePreparationTask = task
		return task
	}

	/// Shows the selected list from its own cached rows while the whole library
	/// is still being read. Reading every cached story, bodies included, is most
	/// of the time between a cold launch and the first list; one collection is a
	/// small part of it. The full snapshot replaces these rows when it lands.
	private func publishSelectedCollectionPreview(
		accountID: String,
		preparationID: UUID,
		generation: UUID,
	) async {
		let collectionID = selectedNavigationID
		// A day window's saved rows may be from an earlier day; only the full load
		// prunes them.
		guard ReaderSection(rawValue: collectionID)?.usesDayWindow != true else { return }
		func canPublish() -> Bool {
			isCurrentOfflinePreparation(accountID: accountID, preparationID: preparationID, generation: generation)
				&& isShowingBootstrapSnapshot
				&& bootstrapAccountID == accountID
				&& selectedNavigationID == collectionID
				&& articleCache[collectionID]?.isEmpty != false
		}
		guard canPublish(),
			let snapshot = try? await offlineStore.loadSnapshot(accountID: accountID, collectionIDs: [collectionID]),
			canPublish(),
			let rows = snapshot.articlesByCollection[collectionID], rows.isEmpty == false else { return }
		let ordering = cachedSnapshotOrdering(
			snapshot,
			initialSortOrders: sortOrders,
			initialCanonicalOrder: canonicalArticleOrder,
		)
		let prepared = await prepareCachedSnapshot([collectionID: rows], ordering)
		guard canPublish(), let articles = prepared[collectionID], articles.isEmpty == false else { return }
		articleCache[collectionID] = applyPendingArticleStates(articles)
	}

	private func captureBootstrapInteractionState() -> BootstrapInteractionState {
		BootstrapInteractionState(
			selectedNavigationID: selectedNavigationID,
			selectedArticleID: selectedArticleID,
			selectedArticleIDs: selectedArticleIDs,
			preferredCompactColumn: preferredCompactColumn,
			sidebarFilter: sidebarFilter,
			sortOrders: sortOrders,
			articleFilters: articleFilters,
			timeBoxFilter: timeBoxFilter,
			expandedFolderIDs: navigation.expandedFolderIDs,
			changedSortOrderIDs: bootstrapChangedSortOrderIDs,
			changedArticleFilterKeys: bootstrapChangedArticleFilterKeys,
			changedSidebarFilter: bootstrapChangedSidebarFilter,
		)
	}

	private func restoreBootstrapInteractionState(_ state: BootstrapInteractionState) {
		selectedNavigationID = state.selectedNavigationID
		selectedArticleID = state.selectedArticleID
		selectedArticleIDs = state.selectedArticleIDs
		preferredCompactColumn = state.preferredCompactColumn
		sidebarFilter = state.sidebarFilter
		sortOrders = state.sortOrders
		articleFilters = state.articleFilters
		timeBoxFilter = state.timeBoxFilter
		navigation.expandedFolderIDs = state.expandedFolderIDs
			.intersection(Set(navigation.folderItems.map(\.id)))
		bootstrapChangedSortOrderIDs = state.changedSortOrderIDs
		bootstrapChangedArticleFilterKeys = state.changedArticleFilterKeys
		bootstrapChangedSidebarFilter = state.changedSidebarFilter
	}

	private func performOfflineLibraryPreparation() async {
		guard offlineSynchronizationEnabled, let session, let apiClient else { return }
		let accountID = session.storageIdentity
		let isInitialPreparation = preparedOfflineAccountID != accountID
		let preparationID = UUID()
		activeOfflinePreparationID = preparationID
		livePagesDuringOfflineSynchronization.removeAll()
		var preparationGeneration = libraryGeneration
		var requiresFullRebuild = offlineCacheIntegrity.requiresFullRebuild
		var fullRebuildStartedAt: Date?
		var snapshotLoadFailureMessage: String?
		var dayWindowIDsToPersistAfterRestore = Set<String>()
		if preparedOfflineAccountID != accountID {
			let preservedBootstrapInteraction = isShowingBootstrapSnapshot
				&& bootstrapAccountID == accountID
				? captureBootstrapInteractionState()
				: nil
			resetInMemoryLibraryForAccountChange()
			if let bootstrapProvider,
				let bootstrap = bootstrapProvider.loadBootstrapSnapshot(accountID: accountID) {
				_ = applyBootstrapSnapshot(bootstrap)
			}
			if let preservedBootstrapInteraction {
				restoreBootstrapInteractionState(preservedBootstrapInteraction)
			}
			// A newly selected account has no trusted local cursor. Keep the
			// bootstrap rebuild requirement from the reset state, including when
			// loading that account's snapshot failed.
			requiresFullRebuild = offlineCacheIntegrity.requiresFullRebuild
			// The account reset invalidates any prior preparation. Re-establish this
			// call's ownership after the reset before awaiting the snapshot.
			activeOfflinePreparationID = preparationID
			preparationGeneration = libraryGeneration
			await publishSelectedCollectionPreview(
				accountID: accountID,
				preparationID: preparationID,
				generation: preparationGeneration,
			)
			guard isCurrentOfflinePreparation(
				accountID: accountID,
				preparationID: preparationID,
				generation: preparationGeneration,
			) else { return }
			do {
				var readAtRevision = await settledArticleStateRevision()
				var snapshot = try await offlineStore.loadSnapshot(accountID: accountID)
				guard isCurrentOfflinePreparation(
					accountID: accountID,
					preparationID: preparationID,
					generation: preparationGeneration,
				) else { return }
				offlineCacheIntegrity = snapshot.integrity
				requiresFullRebuild = snapshot.integrity.requiresFullRebuild
				var appliedSnapshot = await applyCachedSnapshot(
					snapshot, readAtRevision: readAtRevision, preservingCurrentSelection: isInitialPreparation,
				)
				// The preview makes stories tappable while the library is still being
				// read, and a read or star change in that window invalidates the snapshot
				// being applied. The change is already in the store, so read it again
				// rather than leave the shell on its bootstrap until the next launch.
				var snapshotRetries = 0
				while appliedSnapshot == nil, snapshotRetries < 3, Task.isCancelled == false,
					isCurrentOfflinePreparation(
						accountID: accountID,
						preparationID: preparationID,
						generation: preparationGeneration,
					) {
					snapshotRetries += 1
					readAtRevision = await settledArticleStateRevision()
					snapshot = try await offlineStore.loadSnapshot(accountID: accountID)
					guard isCurrentOfflinePreparation(
						accountID: accountID,
						preparationID: preparationID,
						generation: preparationGeneration,
					) else { return }
					offlineCacheIntegrity = snapshot.integrity
					requiresFullRebuild = snapshot.integrity.requiresFullRebuild
					appliedSnapshot = await applyCachedSnapshot(
						snapshot, readAtRevision: readAtRevision, preservingCurrentSelection: isInitialPreparation,
					)
				}
				guard let dayWindowIDsToSave = appliedSnapshot,
					isCurrentOfflinePreparation(accountID: accountID, preparationID: preparationID) else { return }
				dayWindowIDsToPersistAfterRestore.formUnion(dayWindowIDsToSave)
				if snapshot.isEmpty == false {
					// A persisted navigation payload, subscription list, or article
					// cache is enough to render the known local state. Network repair
					// must not hold the initial shell gate.
					isInitialLibraryLoading = false
				}
				preparationGeneration = libraryGeneration
				preparedOfflineAccountID = accountID
			} catch {
				guard isCurrentOfflinePreparation(
					accountID: accountID,
					preparationID: preparationID,
					generation: preparationGeneration,
				) else { return }
				snapshotLoadFailureMessage = error.localizedDescription
				errorMessage = snapshotLoadFailureMessage
				// A cache read failure must not keep a healthy live page from rendering.
				// Continue with a bootstrap sync and leave the cache error visible.
				preparedOfflineAccountID = accountID
			}
		}

		isSynchronizingOfflineLibrary = true
		offlineRepairInProgress = requiresFullRebuild
		let synchronizationNow = Date.now
		let dayBounds = ReaderLocalDayBounds.localDay(containing: synchronizationNow)
		var shouldReleaseInitialLibraryLoadingAtEnd = false
		defer {
			if activeOfflinePreparationID == preparationID {
				if shouldReleaseInitialLibraryLoadingAtEnd {
					isInitialLibraryLoading = false
				}
				isSynchronizingOfflineLibrary = false
				offlineRepairInProgress = false
				livePagesDuringOfflineSynchronization.removeAll()
			}
		}
		do {
			let selectedCollectionForInitialLoad = selectedCollection
			let shouldLoadInitialCollection = shouldPrioritizeInitialCollectionLoad(selectedCollectionForInitialLoad)
			automaticDisplaySuppressionCollectionID = shouldLoadInitialCollection
				? selectedCollectionForInitialLoad.id
				: nil
			if shouldLoadInitialCollection {
				// Render the selected page before unrelated replay, repair, sync,
				// navigation, or subscription work can delay it.
				await load(collection: selectedCollectionForInitialLoad, force: true, now: synchronizationNow)
				guard isCurrentOfflinePreparation(
					accountID: accountID,
					preparationID: preparationID,
					generation: preparationGeneration,
				) else { return }
			}
			if dayWindowIDsToPersistAfterRestore.isEmpty == false {
				// Snapshot cleanup is allowed to wait behind the first page, but it
				// must never prevent that page request from starting.
				await persistCollections(dayWindowIDsToPersistAfterRestore)
				guard isCurrentOfflinePreparation(
					accountID: accountID,
					preparationID: preparationID,
					generation: preparationGeneration,
				) else { return }
			}
			var mutationReplayFailureMessage: String?
			var mutationReplayFailureIsConnectivity: Bool?
			var replayedMutationCount = 0
			do {
				replayedMutationCount = try await mutationReplayer.replay(accountID: accountID, apiClient: apiClient)
			} catch let error where isCancellation(error) {
				throw error
			} catch {
				// A queued mutation is durable and remains in the outbox after a
				// failed replay. It must not prevent the visible collection from
				// loading; the next refresh/launch can retry the mutation.
				mutationReplayFailureMessage = error.localizedDescription
				mutationReplayFailureIsConnectivity = isConnectivityFailure(error)
			}
			guard isCurrentOfflinePreparation(
				accountID: accountID,
				preparationID: preparationID,
				generation: preparationGeneration,
			) else { return }
			if let mutationReplayFailureMessage {
				shouldReleaseInitialLibraryLoadingAtEnd = true
				isOffline = mutationReplayFailureIsConnectivity ?? false
				// Treat a replay failure as a failed preparation even when the
				// server is reachable. Lifecycle refresh can be launched alongside
				// the initial task; it must not immediately clear this durable
				// failure by starting a second selected-page load.
				lastOfflinePreparationFailureAccountID = accountID
				lastOfflinePreparationFailureAt = Date.now
				let selectedCollectionAfterReplayFailure = selectedCollection
				if shouldPrioritizeInitialCollectionLoad(selectedCollectionAfterReplayFailure) {
					await load(collection: selectedCollectionAfterReplayFailure, force: true, now: synchronizationNow)
				}
				guard isCurrentOfflinePreparation(
					accountID: accountID,
					preparationID: preparationID,
					generation: preparationGeneration,
				) else { return }
				if errorMessage == nil {
					errorMessage = mutationReplayFailureMessage
				}
				await refreshOfflineStorageStats(
					accountID: accountID,
					preparationID: preparationID,
					generation: preparationGeneration,
				)
				return
			}
			let selectedCollectionAfterReplay = selectedCollection
			if shouldRefreshInitialCollectionAfterReplay(
				selectedCollectionAfterReplay,
				replayedMutationCount: replayedMutationCount,
			) {
				// Replaying queued reads can hide every item in the prefetched
				// personalized page. Fetch once more before unrelated sync work so
				// the unread view does not remain empty until a manual refresh.
				await load(collection: selectedCollectionAfterReplay, force: true, now: synchronizationNow)
				guard isCurrentOfflinePreparation(
					accountID: accountID,
					preparationID: preparationID,
					generation: preparationGeneration,
				) else { return }
			}
			let syncResult: OfflineSyncResult
			if requiresFullRebuild {
				// Keep the canonical last-readable cache intact until replay has
				// succeeded and the first page is already visible. A rebuild an
				// earlier attempt left part-way resumes instead of starting over.
				let rebuild = try await offlineStore.beginOrResumeFullRebuild(
					accountID: accountID,
					at: synchronizationNow,
					maxAge: Self.listingRebuildMaxAge,
				)
				fullRebuildStartedAt = rebuild.startedAt
				guard isCurrentOfflinePreparation(
					accountID: accountID,
					preparationID: preparationID,
					generation: preparationGeneration,
				) else {
					await abandonFullRebuildIfNeeded(
						accountID: accountID,
						preparationID: preparationID,
						startedAt: rebuild.startedAt,
					)
					return
				}
				offlineSyncCursor = nil
				hasLoadedNavigation = false
				offlineCacheIntegrity = OfflineCacheIntegrity(
					formatVersion: OfflineCacheIntegrity.currentFormatVersion,
					state: .syncing,
					navigation: .unverified,
					lastAttemptAt: synchronizationNow,
					lastSuccessAt: offlineCacheIntegrity.lastSuccessAt,
					lastError: nil,
					invalidChangeCount: offlineCacheIntegrity.invalidChangeCount,
					lastPageHasMore: nil,
				)
				let listed: Bool
				do {
					listed = try await rebuildFromLibraryListing(
						accountID: accountID,
						apiClient: apiClient,
						preparationID: preparationID,
						resumeContinuation: rebuild.listingContinuation,
						dayBounds: dayBounds,
					)
				} catch PigeonError.server(statusCode: 400, _) where rebuild.listingContinuation?.isEmpty == false {
					// The server no longer accepts the saved continuation (its
					// format changed, say). Start the listing over rather than
					// retry it until the stage expires.
					let restartedAt = Date.now
					try await offlineStore.beginFullRebuild(accountID: accountID, at: restartedAt)
					fullRebuildStartedAt = restartedAt
					offlineSyncCursor = nil
					listed = try await rebuildFromLibraryListing(
						accountID: accountID,
						apiClient: apiClient,
						preparationID: preparationID,
						resumeContinuation: nil,
						dayBounds: dayBounds,
					)
				}
				if listed {
					if rebuild.listingContinuation == "" {
						offlineSyncCursor = rebuild.stagedCursor
					}
					// A stage can wait up to a day to be resumed. Bring it up to
					// date from the listing's snapshot cursor before it replaces
					// the library, so nothing read or changed since comes back.
					syncResult = try await synchronizeIncrementally(
						accountID: accountID,
						apiClient: apiClient,
						preparationID: preparationID,
						fullRebuild: true,
						catchingUpFrom: offlineSyncCursor,
						dayBounds: dayBounds,
						preservingCurrentSelection: isInitialPreparation,
					)
				} else {
					syncResult = try await synchronizeIncrementally(
						accountID: accountID,
						apiClient: apiClient,
						preparationID: preparationID,
						fullRebuild: true,
						dayBounds: dayBounds,
						preservingCurrentSelection: isInitialPreparation,
					)
				}
			} else {
				syncResult = try await synchronizeIncrementally(
					accountID: accountID,
					apiClient: apiClient,
					preparationID: preparationID,
					fullRebuild: false,
					dayBounds: dayBounds,
					preservingCurrentSelection: isInitialPreparation,
				)
			}
			guard isCurrentOfflinePreparation(accountID: accountID, preparationID: preparationID) else {
				if let fullRebuildStartedAt {
					await abandonFullRebuildIfNeeded(
						accountID: accountID,
						preparationID: preparationID,
						startedAt: fullRebuildStartedAt,
					)
				}
				return
			}
			preparationGeneration = libraryGeneration
			guard isCurrentOfflinePreparation(
				accountID: accountID,
				preparationID: preparationID,
				generation: preparationGeneration,
			) else {
				if let fullRebuildStartedAt {
					await abandonFullRebuildIfNeeded(
						accountID: accountID,
						preparationID: preparationID,
						startedAt: fullRebuildStartedAt,
					)
				}
				return
			}
			if isInitialPreparation,
				syncResult.canUseIncrementalReload,
				selectedCollection.kind == .feed,
				cachedCollectionHasMissingBodies(selectedCollection.id) == false,
				hasCachedPaginationContinuation(selectedCollection.id) {
				deferredInitialFeedPaginationCollectionID = selectedCollection.id
			}
			if syncResult.canUseIncrementalReload == false {
				let navigationLoaded = await loadNavigation(
					force: true,
					now: synchronizationNow,
					dayBounds: dayBounds,
					reportError: false,
				)
				guard isCurrentOfflinePreparation(
					accountID: accountID,
					preparationID: preparationID,
					generation: preparationGeneration,
				) else {
					if let fullRebuildStartedAt {
						await abandonFullRebuildIfNeeded(
							accountID: accountID,
							preparationID: preparationID,
							startedAt: fullRebuildStartedAt,
						)
					}
					return
				}
				try Task.checkCancellation()
				let libraryLoaded = await loadLibrary(force: true, reportError: false)
				guard isCurrentOfflinePreparation(
					accountID: accountID,
					preparationID: preparationID,
					generation: preparationGeneration,
				) else {
					if let fullRebuildStartedAt {
						await abandonFullRebuildIfNeeded(
							accountID: accountID,
							preparationID: preparationID,
							startedAt: fullRebuildStartedAt,
						)
					}
					return
				}
				if navigationLoaded && libraryLoaded {
					let successAt = Date.now
					try await offlineStore.finishSynchronization(
						accountID: accountID,
						at: successAt,
						dayBounds: dayBounds,
					)
					fullRebuildStartedAt = nil
					guard isCurrentOfflinePreparation(accountID: accountID, preparationID: preparationID) else {
						return
					}
					if let hydratedGeneration = await hydrateCommittedOfflineSnapshot(
						accountID: accountID,
						preparationID: preparationID,
						preservingCurrentSelection: isInitialPreparation,
					) {
						guard isCurrentOfflinePreparation(accountID: accountID, preparationID: preparationID) else {
							return
						}
						preparationGeneration = hydratedGeneration
					}
					guard isCurrentOfflinePreparation(accountID: accountID, preparationID: preparationID) else {
						return
					}
					offlineCacheIntegrity = OfflineCacheIntegrity(
						formatVersion: OfflineCacheIntegrity.currentFormatVersion,
						state: .complete,
						navigation: .authoritative,
						lastAttemptAt: synchronizationNow,
						lastSuccessAt: successAt,
						lastError: nil,
						invalidChangeCount: offlineCacheIntegrity.invalidChangeCount,
						lastPageHasMore: false,
					)
				} else {
					// Data is complete, but without both successful navigation and
					// subscription loads it cannot authorize a warm sync yet.
					shouldReleaseInitialLibraryLoadingAtEnd = true
					hasLoadedNavigation = false
					if errorMessage == nil {
						errorMessage = "Sync failed"
					}
					if let fullRebuildStartedAt {
						await abandonFullRebuildIfNeeded(
							accountID: accountID,
							preparationID: preparationID,
							startedAt: fullRebuildStartedAt,
						)
					}
					await refreshOfflineStorageStats(
						accountID: accountID,
						preparationID: preparationID,
						generation: preparationGeneration,
					)
					return
				}
			}
			if syncResult.canUseIncrementalReload == false
				|| (isInitialPreparation == false && selectedCollectionRequiresLivePageAfterSync) {
				await load(collection: selectedCollection, force: true)
				guard isCurrentOfflinePreparation(
					accountID: accountID,
					preparationID: preparationID,
					generation: preparationGeneration,
				) else { return }
			}
			isOffline = false
		} catch let error where isCancellation(error) {
			shouldReleaseInitialLibraryLoadingAtEnd = true
			if let fullRebuildStartedAt {
				await abandonFullRebuildIfNeeded(
					accountID: accountID,
					preparationID: preparationID,
					startedAt: fullRebuildStartedAt,
				)
			}
			if isCurrentOfflinePreparation(accountID: accountID, preparationID: preparationID) {
				// A cancelled incremental sync keeps every page it applied, and the
				// cursor moved with each one, so the next preparation resumes there.
				// A cancelled rebuild stays a rebuild; its staged pages wait for the
				// next preparation to resume them.
				let resumesIncrementally = fullRebuildStartedAt == nil && offlineCacheIntegrity.state == .complete
				offlineCacheIntegrity = OfflineCacheIntegrity(
					formatVersion: OfflineCacheIntegrity.currentFormatVersion,
					state: resumesIncrementally ? .complete : .syncing,
					navigation: .unverified,
					lastAttemptAt: synchronizationNow,
					lastSuccessAt: offlineCacheIntegrity.lastSuccessAt,
					lastError: offlineCacheIntegrity.lastError,
					invalidChangeCount: offlineCacheIntegrity.invalidChangeCount,
					lastPageHasMore: offlineCacheIntegrity.lastPageHasMore,
				)
			}
			return
		} catch {
			shouldReleaseInitialLibraryLoadingAtEnd = true
			if let fullRebuildStartedAt {
				await abandonFullRebuildIfNeeded(
					accountID: accountID,
					preparationID: preparationID,
					startedAt: fullRebuildStartedAt,
				)
			}
			guard isCurrentOfflinePreparation(
				accountID: accountID,
				preparationID: preparationID,
				generation: preparationGeneration,
			) else { return }
			isOffline = isConnectivityFailure(error)
			let failureAt = Date.now
			lastOfflinePreparationFailureAccountID = accountID
			lastOfflinePreparationFailureAt = failureAt
			if isStructuralOfflineSyncFailure(error) {
				try? await offlineStore.markCacheRepairNeeded(
					accountID: accountID,
					message: error.localizedDescription,
					at: failureAt,
				)
			} else {
				try? await offlineStore.recordSynchronizationFailure(
					accountID: accountID,
					message: error.localizedDescription,
					at: failureAt,
				)
			}
			errorMessage = error.localizedDescription
		}
		if isOffline == false {
			lastOfflinePreparationFailureAccountID = nil
			lastOfflinePreparationFailureAt = nil
		}
		if let snapshotLoadFailureMessage, errorMessage == nil {
			errorMessage = snapshotLoadFailureMessage
		}
		guard isCurrentOfflinePreparation(
			accountID: accountID,
			preparationID: preparationID,
			generation: preparationGeneration,
		) else { return }
		await refreshOfflineStorageStats(
			accountID: accountID,
			preparationID: preparationID,
			generation: preparationGeneration,
		)
	}

	func refreshOfflineStorageStats() async {
		guard let accountID = session?.storageIdentity else {
			offlineStorageStats = .empty
			return
		}
		let context = OperationContext(
			accountID: accountID,
			generation: libraryGeneration,
			preparationID: activeOfflinePreparationID,
		)
		do {
			let stats = try await offlineStore.storageStats(accountID: accountID)
			guard isCurrentOperation(context) else { return }
			applyOfflineStorageStats(stats)
		} catch {
			guard isCurrentOperation(context) else { return }
			errorMessage = error.localizedDescription
		}
	}

	private func refreshOfflineStorageStats(accountID: String, preparationID: UUID, generation: UUID) async {
		do {
			let stats = try await offlineStore.storageStats(accountID: accountID)
			guard isCurrentOfflinePreparation(
				accountID: accountID,
				preparationID: preparationID,
				generation: generation,
			) else { return }
			applyOfflineStorageStats(stats)
		} catch {
			guard isCurrentOfflinePreparation(
				accountID: accountID,
				preparationID: preparationID,
				generation: generation,
			) else { return }
			errorMessage = error.localizedDescription
		}
	}

	@discardableResult
	func cleanupOfflineBodies() async -> Int {
		guard let context = accountContext() else { return 0 }
		do {
			let count = try await offlineStore.cleanupReadBodies(accountID: context.accountID, keepingNewest: 200)
			guard isCurrentAccountOperation(context) else { return count }
			let readAtRevision = await settledArticleStateRevision()
			let snapshot = try await offlineStore.loadSnapshot(accountID: context.accountID)
			guard isCurrentAccountOperation(context) else { return count }
			guard let dayWindowIDsToSave = await applyCachedSnapshot(snapshot, readAtRevision: readAtRevision) else { return count }
			if dayWindowIDsToSave.isEmpty == false {
				await persistCollections(dayWindowIDsToSave)
			}
			guard isCurrentAccountOperation(context) else { return count }
			await refreshOfflineStorageStats()
			return count
		} catch {
			guard isCurrentAccountOperation(context) else { return 0 }
			presentSettingsError(error)
			return 0
		}
	}

	func clearOfflineArticles() async {
		guard let context = accountContext() else { return }
		cancelPrewarmPersistence()
		do {
			try await offlineStore.clearCachedArticles(accountID: context.accountID)
			guard isCurrentAccountOperation(context) else { return }
			offlineSyncCursor = nil
			offlineCacheIntegrity = .needsBootstrap
			hasLoadedNavigation = false
			articleCache = [:]
			selectedArticleIDs = [:]
			clearDetachedSelectedArticle()
			selectedArticleID = nil
			preferredCompactColumn = .content
			await writeWidgetSnapshotOffMain()
			await refreshOfflineStorageStats()
			guard isCurrentAccountOperation(context) else { return }
			scheduleRestorationSave()
		} catch {
			guard isCurrentAccountOperation(context) else { return }
			presentSettingsError(error)
		}
	}

	private func applyOfflineStorageStats(_ stats: OfflineStorageStats) {
		offlineStorageStats = stats
		offlineCacheIntegrity = OfflineCacheIntegrity(
			formatVersion: OfflineCacheIntegrity.currentFormatVersion,
			state: stats.cacheState,
			navigation: stats.navigationFreshness,
			lastAttemptAt: stats.lastAttemptAt,
			lastSuccessAt: stats.lastSuccessAt,
			lastError: stats.lastError,
			invalidChangeCount: offlineCacheIntegrity.invalidChangeCount,
			lastPageHasMore: offlineCacheIntegrity.lastPageHasMore,
		)
	}

	func loadReaderView(from url: URL) async throws -> ReaderViewDocument {
		try await readerViewExtractor.extract(from: url)
	}

	func loadReaderView(for article: Recommendation) async throws -> ReaderViewDocument {
		if let cached = readerPreparation.cachedReaderDocument(for: article) { return cached }
		let generation = libraryGeneration
		let accountID = session?.storageIdentity
		var primaryError: Error?
		if let originalURL = article.safeOriginalURL {
			do {
				let document = try await readerViewExtractor.extract(from: originalURL)
				try Task.checkCancellation()
				guard generation == libraryGeneration, accountID == session?.storageIdentity else { throw CancellationError() }
				readerPreparation.cacheReaderDocument(document, for: article)
				reportExtractedWordCount(document.wordCount, for: article)
				return document
			} catch is CancellationError {
				throw CancellationError()
			} catch {
				primaryError = error
			}
		}

		let feedHTML = article.html.trimmingCharacters(in: .whitespacesAndNewlines)
		if feedHTML.isEmpty == false {
			do {
				let document = try await readerViewExtractor.extract(
					html: feedHTML,
					title: article.title,
					baseURL: article.safeOriginalURL,
				)
				try Task.checkCancellation()
				guard generation == libraryGeneration, accountID == session?.storageIdentity else { throw CancellationError() }
				readerPreparation.cacheReaderDocument(document, for: article)
				return document
			} catch is CancellationError {
				throw CancellationError()
			} catch {
				if primaryError == nil {
					primaryError = error
				}
			}
		}

		throw primaryError ?? ReaderViewError.extractionFailed
	}

	/// Snippet-only feeds give a short body; tell the server the real length of
	/// the original page once per article, so every client labels it correctly.
	/// Only extractions of the original page count: the feed-body fallback
	/// would just measure the snippet again.
	///
	/// The report is a best-effort hint, so it is sent on its own and never
	/// joins the durable mutation queue: a Worker that predates
	/// `set_word_count` rejects it, and that must not hold up read/star sync.
	private func reportExtractedWordCount(_ extracted: Int?, for article: Recommendation) {
		guard let apiClient, let session else { return }
		let reportKey = "\(session.storageIdentity)|\(ReaderArticleIdentity.normalized(article.readerId))"
		guard reportedWordCountIDs.contains(reportKey) == false,
			ReadingLength.shouldReport(
				stored: ReadingLength.knownWordCount(for: article),
				extracted: extracted,
				mediaKind: article.length?.mediaKind,
			),
			let extracted else { return }
		reportedWordCountIDs.insert(reportKey)
		applyReportedWordCount(extracted, to: article)
		let mutation = OfflineMutation(kind: .setWordCount, itemIds: [article.readerId], wordCount: extracted)
		Task { _ = try? await apiClient.sendMutations([mutation]) }
	}

	/// Shows the reported length right away; the next sync brings the server's copy.
	private func applyReportedWordCount(_ wordCount: Int, to article: Recommendation) {
		for (collectionID, articles) in articleCache where articles.contains(where: { articlesMatch($0, article) }) {
			articleCache[collectionID] = articles.map { cached in
				guard articlesMatch(cached, article) else { return cached }
				var updated = cached
				var length = cached.length ?? ArticleLength(wordCount: nil, mediaKind: "text", durationSeconds: nil)
				length?.wordCount = wordCount
				updated.length = length
				return updated
			}
		}
	}

	func select(section: ReaderSection) {
		select(collectionID: section.rawValue)
	}

	func select(item: ReaderNavigationItem) {
		if let parentID = item.parentID {
			navigation.expandFolder(parentID)
		}
		select(collectionID: item.id)
	}

	/// Opens a feed from its card in a folder, pushed above the folder.
	func openFeed(_ feed: ReaderNavigationItem, fromFolder folder: ReaderNavigationItem) {
		select(item: feed)
		cardStackRootID = folder.id
		storedCardFeedPath = [ReaderCardFeedDestination(feedID: feed.id)]
	}

	/// The feeds above the open folder. Only popping is driven from outside
	/// (the back button, the edge swipe): it selects the folder again, which
	/// is still on screen underneath.
	var cardFeedPath: [ReaderCardFeedDestination] {
		get { storedCardFeedPath }
		set {
			guard newValue != storedCardFeedPath else { return }
			guard newValue.isEmpty, let rootID = cardStackRootID else {
				storedCardFeedPath = newValue
				return
			}
			if readerTypography.look == .cards, navigation.item(withID: rootID) != nil {
				select(collectionID: rootID)
			} else {
				clearCardStack()
			}
		}
	}

	/// The Cards stack above Home: the list (`contentRootCollection`) while
	/// one is open, then a feed pushed above its folder. Read from the column
	/// state; the system back button and the edge swipe write it.
	var cardsPath: [ReaderCardsRoute] {
		get {
			guard preferredCompactColumn != .sidebar else { return [] }
			return [.list] + storedCardFeedPath.map { .feed($0.feedID) }
		}
		set {
			guard newValue != cardsPath else { return }
			guard newValue.isEmpty == false else {
				preferredCompactColumn = .sidebar
				return
			}
			cardFeedPath = newValue.dropFirst().compactMap { route in
				if case let .feed(id) = route { ReaderCardFeedDestination(feedID: id) } else { nil }
			}
			if preferredCompactColumn == .sidebar { preferredCompactColumn = .content }
		}
	}

	/// The open list under any pushed feed: the folder under a feed opened
	/// from its card, otherwise the selected list.
	var contentRootCollection: ReaderNavigationItem {
		guard readerTypography.look == .cards, let cardStackRootID,
			let root = navigation.item(withID: cardStackRootID) else { return selectedCollection }
		return root
	}

	/// Leaves the selected feed as the only open list, as when the look
	/// changes to one without the Cards stack.
	func clearCardStack() {
		guard cardStackRootID != nil || storedCardFeedPath.isEmpty == false else { return }
		cardStackRootID = nil
		storedCardFeedPath = []
	}

	/// Drops everything Cards keeps about the open page: the stack and the
	/// card order next and previous follow. For a change of look or account.
	func leaveCardsNavigation() {
		clearCardStack()
		presentedArticleOrder = nil
	}

	func toggleFolder(_ folder: ReaderNavigationItem) {
		invalidateSpeculativeFeedWork()
		navigation.toggleFolder(folder.id)
		scheduleRestorationSave()
	}

	func setNavigation(_ state: ReaderNavigationState, markAsLoaded: Bool = false) {
		invalidateSpeculativeFeedWork()
		let previousSelection = selectedNavigationID
		let previousCollection = navigation.item(withID: previousSelection)
			?? (temporarilyUnavailableSelectedCollection?.id == previousSelection
				? temporarilyUnavailableSelectedCollection
				: nil)
		var next = state
		next.preserveExpansion(from: navigation)
		navigation = next
		if markAsLoaded {
			hasLoadedNavigation = true
		}
		// A folder that went away (deleted, or moved by another device) takes
		// its stack with it; the pushed feed becomes the only open list.
		if let cardStackRootID, navigation.item(withID: cardStackRootID) == nil {
			clearCardStack()
		}
		if navigation.item(withID: previousSelection) == nil {
			if let previousCollection {
				temporarilyUnavailableSelectedCollection = previousCollection
				reconcileCurrentArticleSelection()
			} else {
				temporarilyUnavailableSelectedCollection = nil
				select(section: firstEnabledSmartSection)
			}
		} else {
			temporarilyUnavailableSelectedCollection = nil
			reconcileSelectedSmartViewIfNeeded()
			reconcileCurrentArticleSelection()
		}
		scheduleRestorationSave()
	}

	private func select(collectionID: String) {
		clearCardStack()
		let isReselectingOpenCollection = selectedNavigationID == collectionID && isReadingOpenArticle
		if selectedNavigationID != collectionID {
			invalidateSpeculativeFeedWork()
			presentedArticleOrder = nil
			automaticDisplaySuppressionCollectionID = nil
			clearDetachedSelectedArticle()
			resetKeptArticles(handingOffOpenStory: false)
			temporarilyUnavailableSelectedCollection = nil
			errorMessage = nil
		}
		selectedNavigationID = collectionID
		if isReselectingOpenCollection == false {
			preferredCompactColumn = .content
		}
		reconcileSelection(for: collectionID)
		selectionRequestCount += 1
		scheduleRestorationSave()
	}

	private func setSmartViewEnabled(_ enabled: Bool, for section: ReaderSection) {
		guard ReaderSmartViewStore.configurableSections.contains(section) else {
			return
		}
		let previousSections = enabledSmartViewSections
		smartViewStore.setEnabled(enabled, for: section)
		let updatedSections = smartViewStore.enabledSections
		guard previousSections != updatedSections else {
			return
		}
		enabledSmartViewSections = updatedSections

		if enabled == false, selectedNavigationID == section.rawValue {
			selectedArticleIDs[section.rawValue] = nil
			selectedArticleID = nil
			preferredCompactColumn = .content
			select(section: firstEnabledSmartSection)
		} else {
			scheduleRestorationSave()
		}
	}

	private var firstEnabledSmartSection: ReaderSection {
		ReaderSmartViewStore.configurableSections.first(where: enabledSmartViewSections.contains) ?? .forYou
	}

	private func reconcileSelectedSmartViewIfNeeded() {
		guard let selectedSection = ReaderSection(rawValue: selectedNavigationID),
			ReaderSmartViewStore.configurableSections.contains(selectedSection),
			enabledSmartViewSections.contains(selectedSection) == false else {
			return
		}

		selectedArticleIDs[selectedSection.rawValue] = nil
		selectedArticleID = nil
		preferredCompactColumn = .content
		select(section: firstEnabledSmartSection)
	}

	func select(article: Recommendation) {
		guard self.article(withId: article.id) != nil || searchResults.contains(where: { articlesMatch($0, article) }) else {
			return
		}
		invalidateSpeculativeFeedWork()
		clearDetachedSelectedArticle()
		selectedArticleID = article.id
		selectedArticleIDs[selectedNavigationID] = article.id
		preferredCompactColumn = .detail
		selectionRequestCount += 1
		scheduleRestorationSave()
	}

	/// Returns the compact column from the article to the feed list.
	///
	/// NavigationSplitView on iPhone restores `.detail` without a poppable
	/// stack, so the system back button and interactive pop gesture do nothing.
	/// Views must call this instead of relying on the hidden system back item.
	func showFeedColumn() {
		preferredCompactColumn = .content
	}

	@discardableResult
	func loadNavigation(
		force: Bool = false,
		now: Date = .now,
		dayBounds: ReaderLocalDayBounds? = nil,
		reportError: Bool = true,
	) async -> Bool {
		guard let apiClient, let context = operationContext(for: apiClient) else {
			return false
		}
		if force == false, hasLoadedNavigation {
			return true
		}

		let loadID = UUID()
		activeNavigationLoadID = loadID
		activeNavigationLoadIDs.insert(loadID)
		isLoadingNavigation = true
		defer {
			activeNavigationLoadIDs.remove(loadID)
			if activeNavigationLoadID == loadID {
				activeNavigationLoadID = nil
			}
			isLoadingNavigation = activeNavigationLoadIDs.isEmpty == false
		}

		do {
			let snapshot = try await apiClient.navigationSnapshot(
				now: now,
				dayBounds: dayBounds,
				countsLastSevenDays: enabledSmartViewSections.contains(.lastSevenDays),
			)
			try Task.checkCancellation()
			guard isCurrentOperation(context), activeNavigationLoadID == loadID else {
				return false
			}
			isOffline = false
			let previousTodayCount = navigation.item(withID: ReaderSection.today.rawValue)?.unreadCount ?? 0
			let previousLastSevenDaysCount = navigation.item(withID: ReaderSection.lastSevenDays.rawValue)?.unreadCount ?? 0
			let previousStarredCount = navigation.item(withID: ReaderSection.starred.rawValue)?.unreadCount ?? 0
			// For You is the complete bounded recommendation collection returned by the existing
			// endpoint. Its trailing count covers every currently displayed unread recommendation,
			// rather than a server-wide proxy or an arbitrary first-page count.
			let forYouCount = articleCache[ReaderSection.forYou.rawValue]?.count(where: { $0.isRead == false }) ?? 0
			let state = ReaderNavigationCatalog.make(
				subscriptions: snapshot.subscriptions,
				unreadCounts: snapshot.unreadCounts,
				smartCounts: ReaderNavigationSmartCounts(
					forYou: forYouCount,
					today: snapshot.todayUnreadCount ?? previousTodayCount,
					// Read It Later has its own section and count.
					unread: snapshot.readingListUnreadCount,
					starred: snapshot.starredUnreadCount ?? previousStarredCount,
					saved: snapshot.savedSubscription == nil
						? articleCache[ReaderSection.saved.rawValue]?.count(where: { $0.isRead == false }) ?? 0
						: snapshot.savedUnreadCount,
					lastSevenDays: snapshot.lastSevenDaysUnreadCount ?? previousLastSevenDaysCount,
				),
			)
			setNavigation(state, markAsLoaded: true)
			finishInitialLibraryLoadingAfterNavigationAttempt(context: context, loadID: loadID)
			try await offlineStore.saveNavigation(state, accountID: context.accountID)
			guard isCurrentOperation(context), activeNavigationLoadID == loadID else {
				return false
			}
			return true
		} catch let error where isCancellation(error) {
			finishInitialLibraryLoadingAfterNavigationAttempt(context: context, loadID: loadID)
			return false
		} catch {
			guard isCurrentOperation(context), activeNavigationLoadID == loadID else {
				return false
			}
			finishInitialLibraryLoadingAfterNavigationAttempt(context: context, loadID: loadID)
			if session != nil, reportError {
				errorMessage = error.localizedDescription
			}
			return false
		}
	}

	private func finishInitialLibraryLoadingAfterNavigationAttempt(
		context: OperationContext,
		loadID: UUID,
	) {
		guard isInitialLibraryLoading,
			preparedOfflineAccountID == context.accountID,
			isCurrentOperation(context),
			activeNavigationLoadID == loadID else {
			return
		}
		isInitialLibraryLoading = false
	}

	/// A user refresh (pull-to-refresh or the Refresh command) is a deliberate
	/// re-filter of the open list, so stories kept after being read leave it.
	func refresh(collection: ReaderNavigationItem) async {
		readerState?.refresh()
		defer { resetKeptArticles(for: collection.id) }
		await refreshCollection(collection)
	}

	private func refreshCollection(_ collection: ReaderNavigationItem) async {
		guard let context = accountContext(), Task.isCancelled == false else { return }
		if selectedNavigationID == collection.id {
			errorMessage = nil
		}
		let freshnessBeforePreparation = collectionFreshness[collection.id]?.updatedAt
		let syncsOffline = offlineSynchronizationEnabled && session != nil && apiClient != nil
		// A rebuild can take a while. Refresh must not wait for it: the rebuild
		// carries on in the background and the open list loads from the server.
		let rebuildPending = isOfflineRebuildPending
		if rebuildPending {
			startOfflinePreparationInBackground()
		} else if syncsOffline {
			await prepareOfflineLibrary(force: true)
			guard isCurrentAccountOperation(context), Task.isCancelled == false, isOffline == false else { return }
		}
		let loadedDuringPreparation = collectionFreshness[collection.id].map {
			$0.isCached == false && $0.updatedAt != freshnessBeforePreparation
		} ?? false
		let syncBackedCompleteFeed = syncsOffline
			&& rebuildPending == false
			&& collection.kind == .feed
			&& cachedCollectionHasMissingBodies(collection.id) == false
		if syncBackedCompleteFeed, loadedDuringPreparation == false {
			return
		}
		if loadedDuringPreparation == false, syncBackedCompleteFeed == false {
			await loadCollectionFromNetwork(collection: collection, force: true, now: .now)
		}
		guard isCurrentAccountOperation(context), Task.isCancelled == false else { return }
		if hasLoadedNavigation {
			await loadNavigation(force: true)
		}
	}

	func load(section: ReaderSection, force: Bool = false, now: Date = .now) async {
		await load(collection: .smart(section), force: force, now: now)
	}

	func load(collection: ReaderNavigationItem, force: Bool = false, now: Date = .now) async {
		await loadCollectionFromNetwork(collection: collection, force: force, now: now)
	}

	/// Starts the list's automatic load after the snapshot/restore phase of an
	/// initial preparation. If that preparation owns this collection's first page,
	/// wait for it and use its current result. A different collection selected while
	/// synchronization is still running loads independently, and later revisits
	/// continue to refresh normally.
	func loadForDisplay(collection: ReaderNavigationItem, now: Date = .now) async {
		guard let context = accountContext(), Task.isCancelled == false else { return }
		let accountNeedsPreparation = offlineSynchronizationEnabled
			&& (session.map { preparedOfflineAccountID != $0.storageIdentity } ?? false)
		let shouldWaitForPreparation = accountNeedsPreparation
			|| automaticDisplaySuppressionCollectionID == collection.id
			&& completedInitialLoadCollectionIDs.contains(collection.id) == false
			&& offlinePreparationTask != nil
		if shouldWaitForPreparation,
			isShowingBootstrapSnapshot == false,
			let preparationTask = offlinePreparationTask {
			await preparationTask.value
			guard isCurrentAccountOperation(context), Task.isCancelled == false else { return }
		}
		if automaticDisplaySuppressionCollectionID == collection.id,
			completedInitialLoadCollectionIDs.contains(collection.id),
			collection.kind != .feed || cachedCollectionHasMissingBodies(collection.id) == false {
			automaticDisplaySuppressionCollectionID = nil
			guard isCurrentAccountOperation(context), Task.isCancelled == false else { return }
			await persistPrewarmedCollectionIfNeeded(collection)
			return
		}
		guard isCurrentAccountOperation(context), Task.isCancelled == false else { return }
		if offlineSynchronizationEnabled,
			let session,
			preparedOfflineAccountID == session.storageIdentity,
			offlinePreparationTask == nil,
			collection.kind == .feed,
			articleCache[collection.id] != nil,
			cachedCollectionHasMissingBodies(collection.id) == false {
			// Re-entering a prepared feed needs an authoritative membership check,
			// but a complete cached page does not need its bodies downloaded again.
			await refreshCollection(collection)
		} else {
			await load(collection: collection, now: now)
		}
		guard isCurrentAccountOperation(context), Task.isCancelled == false else { return }
		await persistPrewarmedCollectionIfNeeded(collection)
	}

	@discardableResult
	private func loadCollectionFromNetwork(
		collection: ReaderNavigationItem,
		force: Bool,
		now: Date,
	) async -> Bool {
		guard let apiClient, let accountContext = accountContext(for: apiClient) else {
			return false
		}
		var freshnessBeforePreparation: Date?
		let collectionHasCachedState = articleCache[collection.id] != nil
			|| collectionFreshness[collection.id] != nil
		if force == false,
			offlineSynchronizationEnabled,
			let session,
			(preparedOfflineAccountID != session.storageIdentity
				|| offlinePreparationTask != nil && collectionHasCachedState && collection.kind != .smart
				|| lastOfflinePreparationFailureAccountID == session.storageIdentity
					&& lastOfflinePreparationFailureAt != nil
					&& collectionHasCachedState
					&& collection.kind != .smart) {
			freshnessBeforePreparation = collectionFreshness[collection.id]?.updatedAt
			await prepareOfflineLibrary()
			guard isCurrentAccountOperation(accountContext), Task.isCancelled == false else { return false }
			let loadedDuringPreparation = collectionFreshness[collection.id].map {
				$0.isCached == false && $0.updatedAt != freshnessBeforePreparation
			} ?? false
			if loadedDuringPreparation || isOffline {
				return loadedDuringPreparation && isOffline == false
			}
		}
		guard var context = operationContext(for: apiClient) else {
			return false
		}
		while Task.isCancelled == false, isCurrentAccountOperation(accountContext) {
			let key = ReaderCollectionLoadKey(
				accountID: context.accountID,
				collectionID: collection.id,
				libraryGeneration: context.generation,
				preparationID: context.preparationID,
			)
			let collectionRefreshed = await collectionLoadCoordinator.run(for: key) { @MainActor [weak self] in
				guard let self else { return false }
				// Capture the baseline inside the shared operation. A lifecycle
				// waiter may join after live rows have already been published.
				let freshnessBefore = self.collectionFreshness[collection.id]?.updatedAt
				await self.performCollectionLoad(
					collection: collection,
					force: force,
					now: now,
					retryAttempt: 0,
					apiClientOverride: apiClient,
					contextOverride: context,
				)
				guard self.isCurrentOperation(context) else { return false }
				return self.collectionFreshness[collection.id].map {
					$0.isCached == false && $0.updatedAt != freshnessBefore
				} ?? false
			}
			guard isCurrentAccountOperation(accountContext) else { return false }
			guard let currentContext = operationContext(for: apiClient), currentContext != context else {
				return collectionRefreshed
			}
			context = currentContext
		}
		return false
	}

	private func performCollectionLoad(
		collection: ReaderNavigationItem,
		force: Bool,
		now: Date,
		retryAttempt: Int,
		apiClientOverride: PigeonAPIClient? = nil,
		contextOverride: OperationContext? = nil,
	) async {
		guard let accountContext = accountContext(), Task.isCancelled == false else { return }
		if collection.smartSection == .saved {
			if force == false,
				offlineSynchronizationEnabled,
				let session,
				preparedOfflineAccountID != session.storageIdentity,
				isShowingBootstrapSnapshot == false {
				await prepareOfflineLibrary()
				guard isCurrentAccountOperation(accountContext), Task.isCancelled == false else { return }
			}
			await loadSavedCollection(context: accountContext)
			return
		}
		guard retryAttempt > 0 || force || activeLoadIDs[collection.id] == nil else {
			return
		}
		if force == false,
			offlineSynchronizationEnabled,
			let session,
			preparedOfflineAccountID != session.storageIdentity {
			guard contextOverride == nil else { return }
			if isShowingBootstrapSnapshot {
				// The shell already has trusted navigation metadata. Keep this feed
				// in its honest loading state while the canonical cache hydrates; the
				// library-generation change will rerun this display task afterward.
				return
			}
			await prepareOfflineLibrary()
			guard isCurrentAccountOperation(accountContext), Task.isCancelled == false else { return }
			let didPruneToday = pruneDayWindowIfNeeded(collection, now: now)
			if didPruneToday {
				await persistCollections([collection.id])
			}
			guard isCurrentAccountOperation(accountContext), Task.isCancelled == false else { return }
			let defersPaginationResolution = consumeDeferredInitialFeedPagination(for: collection)
			if defersPaginationResolution == false,
				articleCache[collection.id] == nil
					|| collection.smartSection?.usesRecommendationEndpoint == true
					|| collection.kind == .folder && isOffline == false
					|| collection.kind == .feed && cachedCollectionHasMissingBodies(collection.id)
				|| shouldResolveCachedPagination(for: collection)
				|| articleCache[collection.id]?.isEmpty == true
					&& completedInitialLoadCollectionIDs.contains(collection.id) == false
				|| didPruneToday {
				await performCollectionLoad(collection: collection, force: true, now: now, retryAttempt: 0)
			}
			return
		}
		guard let currentAPIClient = self.apiClient else {
			return
		}
		let apiClient = apiClientOverride ?? currentAPIClient
		guard let context = contextOverride ?? operationContext(for: apiClient) else {
			return
		}
		guard contextOverride == nil || isCurrentOperation(context) else {
			return
		}
		if force == false, articleCache[collection.id] != nil {
			if pruneDayWindowIfNeeded(collection, now: now) {
				await persistCollections([collection.id])
				guard isCurrentAccountOperation(accountContext), Task.isCancelled == false else { return }
				await performCollectionLoad(collection: collection, force: true, now: now, retryAttempt: 0)
				return
			}
			let defersPaginationResolution = consumeDeferredInitialFeedPagination(for: collection)
			if defersPaginationResolution == false,
				collection.smartSection?.usesRecommendationEndpoint == true
					|| collection.kind == .folder && isOffline == false
					|| collection.kind == .feed && cachedCollectionHasMissingBodies(collection.id)
				|| shouldResolveCachedPagination(for: collection)
				|| articleCache[collection.id]?.isEmpty == true
					&& completedInitialLoadCollectionIDs.contains(collection.id) == false {
				await performCollectionLoad(collection: collection, force: true, now: now, retryAttempt: 0)
			}
			return
		}
		invalidateSpeculativeFeedWork()
		invalidateLoadMore(for: collection.id)

		let loadID = UUID()
		activeLoadIDs[collection.id] = loadID
		loadingCollections.insert(collection.id)
		if selectedNavigationID == collection.id {
			errorMessage = nil
		}
		let articleStateRevisionsAtStart = localArticleStateRevisions
		let recommendationRejectionRevisionAtStart = nextPendingArticleStateRevision

		defer {
			if activeLoadIDs[collection.id] == loadID {
				activeLoadIDs[collection.id] = nil
				loadingCollections.remove(collection.id)
			}
		}

		do {
			let page: ReaderRecommendationsPage
			let dayBounds: ReaderLocalDayBounds?
			if let section = collection.smartSection, section.usesRecommendationEndpoint {
				page = ReaderRecommendationsPage(
					// Every cached list can supply a body, so a story already read
					// elsewhere at the same version is not downloaded again.
					items: try await apiClient.recommendations(
						for: section,
						cachedRecommendations: section == .forYou ? Array(articleCache.values) : [],
					),
					continuation: nil,
				)
				dayBounds = nil
			} else if let windowBounds = collection.smartSection?.dayWindow(at: now) {
				guard let windowPage = try await loadDayWindowPage(
					collectionID: collection.id,
					dayBounds: windowBounds,
					apiClient: apiClient,
					context: context,
					operationID: loadID,
				) else {
					return
				}
				page = windowPage
				dayBounds = windowBounds
			} else {
				page = try await apiClient.recommendationsPage(
					from: collection.streamID,
					excludeTag: collection.smartSection?.streamExcludeTag,
					cachedRecommendations: articleCache[collection.id] ?? [],
				)
				dayBounds = nil
			}
			try Task.checkCancellation()
			guard isCurrentOperation(context), activeLoadIDs[collection.id] == loadID else {
				return
			}
			let mutationIntentResult = try await applyingQueuedMutationIntentOrFallback(
				to: page.items,
				accountID: context.accountID,
				excludingNotInterested: collection.smartSection == .forYou,
			)
			if mutationIntentResult.errorMessage == nil {
				await refreshPendingArticleStates(accountID: context.accountID)
			}
			guard isCurrentOperation(context), activeLoadIDs[collection.id] == loadID else {
				return
			}
			if collection.smartSection == .forYou,
				let cacheErrorMessage = mutationIntentResult.errorMessage,
				articleCache[collection.id] != nil,
				localRecommendationRejectionRevisions.isEmpty == false {
				// Membership cannot be trusted while queued feedback is unavailable.
				// Keep the existing page instead of restoring a locally rejected story.
				errorMessage = cacheErrorMessage
				return
			}
			let incomingArticles = preserveArticleStatesChangedSince(
				applyPendingArticleStates(mutationIntentResult.articles),
				since: articleStateRevisionsAtStart,
			)
			let eligibleArticles = collection.smartSection == .forYou
				? excludingRecommendationsRejected(since: recommendationRejectionRevisionAtStart, from: incomingArticles)
				: incomingArticles
			try Task.checkCancellation()
			guard isCurrentOperation(context), activeLoadIDs[collection.id] == loadID else {
				return
			}
			isOffline = false
			let existingArticles = articleCache[collection.id] ?? []
			let loadedArticles = mergedHeadArticles(
				eligibleArticles,
				existing: existingArticles,
				for: collection,
			)
			let reusesUnchangedPersistedPage = collection.smartSection?.usesRecommendationEndpoint != true
				&& page.fetchedContentCount == 0
				&& existingArticles.count == loadedArticles.count
				&& zip(existingArticles, loadedArticles).allSatisfy { pair in
					articlesMatch(pair.0, pair.1)
				}
			let preserveLoadedTail = shouldPreserveLoadedTail(for: collection, existing: existingArticles)
			if preserveLoadedTail == false {
				resetStreamPagination(for: collection.id)
			}
			streamDayBounds[collection.id] = dayBounds
			let hasExistingPaginationState = resolvedPaginationCollections.contains(collection.id)
			if preserveLoadedTail == false || hasExistingPaginationState == false {
				seenStreamContinuations[collection.id] = page.continuation.map { [$0] } ?? []
				streamContinuations[collection.id] = page.continuation
			}
			setArticles(loadedArticles, for: collection.id)
			failedInitialLoadCollectionIDs.remove(collection.id)
			completedInitialLoadCollectionIDs.insert(collection.id)
			if isSynchronizingOfflineLibrary {
				livePagesDuringOfflineSynchronization[collection.id] = loadedArticles
			}
			collectionFreshness[collection.id] = CollectionFreshness(updatedAt: .now, isCached: false)
			if collection.smartSection == .forYou || collection.smartSection?.usesDayWindow == true {
				updateNavigationCount(
					for: collection.id,
					to: unreadCountAfterLoading(collection: collection, articles: loadedArticles, hasMore: page.continuation != nil),
				)
			}
			if isPaginatedCollection(collection) {
				resolvedPaginationCollections.insert(collection.id)
			}
			if reusesUnchangedPersistedPage == false {
				await writeWidgetSnapshotOffMain()
			}
			if let cacheErrorMessage = mutationIntentResult.errorMessage {
				// The live page is still authoritative for this display even when
				// reading the durable outbox failed. Keep that cache failure visible
				// without pretending the queued intent was applied or discarded.
				errorMessage = cacheErrorMessage
			}
			// Keep the fetched page visible even when a disk write is slow or fails.
			// The persistence task still owns all durable writes and rejects stale
			// account/generation/collection operations through its existing guards.
			guard await persistCollectionState(
				loadedArticles,
				collectionID: collection.id,
				navigation: navigationAfterLoading(collection: collection, articles: loadedArticles, hasMore: page.continuation != nil),
				continuation: preserveLoadedTail && hasExistingPaginationState
					? streamContinuations[collection.id]
					: page.continuation,
				context: context,
				operationID: loadID,
				isLoadMore: false,
				persistArticles: reusesUnchangedPersistedPage == false,
			) else {
				return
			}
		} catch let error where isCancellation(error) {
			return
		} catch {
			guard isCurrentOperation(context), activeLoadIDs[collection.id] == loadID else {
				return
			}
			if shouldRetryInitialCollectionLoad(
				error,
				collection: collection,
				retryAttempt: retryAttempt,
			) {
				do {
					try await offlineSyncDelay(250_000_000)
				} catch {
					if isCancellation(error) { return }
				}
				guard Task.isCancelled == false,
					isCurrentOperation(context),
					activeLoadIDs[collection.id] == loadID else {
					return
				}
				await performCollectionLoad(
					collection: collection,
					force: true,
					now: now,
					retryAttempt: retryAttempt + 1,
				)
				return
			}
			if allArticles(for: collection).isEmpty {
				failedInitialLoadCollectionIDs.insert(collection.id)
				completedInitialLoadCollectionIDs.remove(collection.id)
			}
			guard selectedNavigationID == collection.id else {
				return
			}
			errorMessage = error.localizedDescription
		}
	}

	/// Today and Last 7 Days are fetched from the full reading-list stream so
	/// All/Read filters keep their meaning. The default Unread filter can
	/// therefore receive a page made entirely of read stories. Resolve those
	/// pages until the active filter has a row to show or the server reaches the
	/// end of its bounded stream.
	private func loadDayWindowPage(
		collectionID: String,
		dayBounds: ReaderLocalDayBounds,
		apiClient: PigeonAPIClient,
		context: OperationContext,
		operationID: UUID,
	) async throws -> ReaderRecommendationsPage? {
		let streamID = "user/-/state/com.google/reading-list"
		let cachedRecommendations = articleCache[collectionID] ?? []
		let firstPage = try await apiClient.recommendationsPage(
			from: streamID,
			dayBounds: dayBounds,
			cachedRecommendations: cachedRecommendations,
		)
		try Task.checkCancellation()
		guard isCurrentCollectionOperation(
			context,
			collectionID: collectionID,
			operationID: operationID,
			isLoadMore: false,
		) else {
			return nil
		}

		var articles = firstPage.items
		var fetchedContentCount = firstPage.fetchedContentCount
		var continuation = firstPage.continuation
		var seenContinuations = Set<String>()

		while true {
			try Task.checkCancellation()
			guard isCurrentCollectionOperation(
				context,
				collectionID: collectionID,
				operationID: operationID,
				isLoadMore: false,
			) else {
				return nil
			}

			let filteredArticles: [Recommendation]
			do {
				filteredArticles = try await applyingQueuedMutationIntent(
					to: articles,
					accountID: context.accountID,
				)
			} catch {
				guard isCancellation(error) == false else { throw error }
				// The outer load applies the same fallback and surfaces this cache
				// error after the complete page has been fetched.
				filteredArticles = applyingKnownMutationState(to: articles)
			}
			try Task.checkCancellation()
			guard isCurrentCollectionOperation(
				context,
				collectionID: collectionID,
				operationID: operationID,
				isLoadMore: false,
			) else {
				return nil
			}

			if articleFilter(for: collectionID).filtering(filteredArticles).isEmpty == false {
				break
			}
			guard let nextContinuation = continuation,
				seenContinuations.insert(nextContinuation).inserted else {
				continuation = nil
				break
			}

			let nextPage = try await apiClient.recommendationsPage(
				from: streamID,
				dayBounds: dayBounds,
				continuation: nextContinuation,
				cachedRecommendations: articles,
			)
			try Task.checkCancellation()
			guard isCurrentCollectionOperation(
				context,
				collectionID: collectionID,
				operationID: operationID,
				isLoadMore: false,
			) else {
				return nil
			}
			for article in nextPage.items where articles.contains(where: { articlesMatch($0, article) }) == false {
				articles.append(article)
			}
			fetchedContentCount += nextPage.fetchedContentCount
			continuation = nextPage.continuation
		}

		return ReaderRecommendationsPage(
			items: articles,
			continuation: continuation,
			fetchedContentCount: fetchedContentCount,
		)
	}

	func loadMore(collection: ReaderNavigationItem) async {
		guard let apiClient,
			let context = operationContext(for: apiClient),
			let continuation = streamContinuations[collection.id],
			activeLoadIDs[collection.id] == nil,
			activeLoadMoreIDs[collection.id] == nil else {
			return
		}

		invalidateSpeculativeFeedWork()
		let loadID = UUID()
		activeLoadMoreIDs[collection.id] = loadID
		loadingMoreCollections.insert(collection.id)
		loadMoreErrors[collection.id] = nil
		let articleStateRevisionsAtStart = localArticleStateRevisions

		defer {
			if activeLoadMoreIDs[collection.id] == loadID {
				activeLoadMoreIDs[collection.id] = nil
				loadingMoreCollections.remove(collection.id)
			}
		}

		do {
			let page: ReaderRecommendationsPage
			if let windowBounds = collection.smartSection?.dayWindow(at: .now) {
				// Keep paging the window the first page was fetched with.
				let dayBounds = streamDayBounds[collection.id] ?? windowBounds
				page = try await apiClient.recommendationsPage(
					from: "user/-/state/com.google/reading-list",
					dayBounds: dayBounds,
					continuation: continuation,
					cachedRecommendations: articleCache[collection.id] ?? [],
				)
			} else if collection.smartSection?.usesRecommendationEndpoint == true {
				streamContinuations[collection.id] = nil
				return
			} else {
				page = try await apiClient.recommendationsPage(
					from: collection.streamID,
					excludeTag: collection.smartSection?.streamExcludeTag,
					continuation: continuation,
					cachedRecommendations: articleCache[collection.id] ?? [],
				)
			}
			try Task.checkCancellation()
			guard isCurrentOperation(context), activeLoadMoreIDs[collection.id] == loadID, activeLoadIDs[collection.id] == nil else {
				return
			}
			let mutationIntentResult = try await applyingQueuedMutationIntentOrFallback(
				to: page.items,
				accountID: context.accountID,
			)
			if mutationIntentResult.errorMessage == nil {
				await refreshPendingArticleStates(accountID: context.accountID)
			}
			guard isCurrentOperation(context), activeLoadMoreIDs[collection.id] == loadID, activeLoadIDs[collection.id] == nil else {
				return
			}
			let loadedArticles = preserveArticleStatesChangedSince(
				applyPendingArticleStates(mutationIntentResult.articles),
				since: articleStateRevisionsAtStart,
			)
			try Task.checkCancellation()
			guard isCurrentOperation(context), activeLoadMoreIDs[collection.id] == loadID, activeLoadIDs[collection.id] == nil else {
				return
			}
			isOffline = false

			var combinedArticles = articleCache[collection.id] ?? []
			for article in loadedArticles {
				if let index = combinedArticles.firstIndex(where: { articlesMatch($0, article) }) {
					combinedArticles[index] = mergedArticle(article, with: combinedArticles[index])
				} else {
					combinedArticles.append(article)
				}
			}
			combinedArticles = sortOrder(for: collection.id).sorted(combinedArticles, feeds: articleFeedDirectory)
			let nextSeenContinuations: Set<String>
			let nextStreamContinuation: String?
			if let nextContinuation = page.continuation,
				nextContinuation != continuation,
				seenStreamContinuations[collection.id, default: []].contains(nextContinuation) == false {
				var seen = seenStreamContinuations[collection.id, default: []]
				seen.insert(nextContinuation)
				nextSeenContinuations = seen
				nextStreamContinuation = nextContinuation
			} else {
				// A missing or repeated token is an end marker. Never retry the same page forever.
				nextSeenContinuations = seenStreamContinuations[collection.id, default: []]
				nextStreamContinuation = nil
			}
			setArticles(combinedArticles, for: collection.id)
			if isSynchronizingOfflineLibrary {
				livePagesDuringOfflineSynchronization[collection.id] = combinedArticles
			}
			seenStreamContinuations[collection.id] = nextSeenContinuations
			streamContinuations[collection.id] = nextStreamContinuation
			if collection.smartSection?.usesDayWindow == true {
				updateNavigationCount(
					for: collection.id,
					to: unreadCountAfterLoading(collection: collection, articles: combinedArticles, hasMore: page.continuation != nil),
				)
			}
			await writeWidgetSnapshotOffMain()
			if let cacheErrorMessage = mutationIntentResult.errorMessage,
				selectedNavigationID == collection.id {
				errorMessage = cacheErrorMessage
			}
			// Publish the newly fetched rows before waiting on the serialized disk
			// write, matching the initial-page path above.
			guard await persistCollectionState(
				combinedArticles,
				collectionID: collection.id,
				navigation: navigationAfterLoading(collection: collection, articles: combinedArticles, hasMore: page.continuation != nil),
				continuation: nextStreamContinuation,
				context: context,
				operationID: loadID,
				isLoadMore: true,
			) else {
				return
			}
		} catch let error where isCancellation(error) {
			return
		} catch {
			guard isCurrentOperation(context), activeLoadMoreIDs[collection.id] == loadID else {
				return
			}
			loadMoreErrors[collection.id] = error.localizedDescription
		}
	}

	@discardableResult
	func loadLibrary(force: Bool = false, reportError: Bool = true) async -> Bool {
		guard let apiClient, let context = operationContext(for: apiClient) else {
			return false
		}
		if force == false, subscriptions.isEmpty == false {
			return true
		}

		let loadID = UUID()
		activeLibraryLoadID = loadID
		isLoadingLibrary = true
		defer {
			if activeLibraryLoadID == loadID {
				activeLibraryLoadID = nil
				isLoadingLibrary = false
			}
		}

		do {
			let loaded = try await apiClient.subscriptions()
			try Task.checkCancellation()
			guard isCurrentOperation(context), activeLibraryLoadID == loadID else {
				return false
			}
			isOffline = false
			setSubscriptions(loaded)
			restoreNavigationFromSubscriptionsIfNeeded()
			try await offlineStore.saveSubscriptions(loaded, accountID: context.accountID)
			guard isCurrentOperation(context), activeLibraryLoadID == loadID else {
				return false
			}
			return true
		} catch let error where isCancellation(error) {
			return false
		} catch {
			guard isCurrentOperation(context), activeLibraryLoadID == loadID else {
				return false
			}
			if reportError {
				errorMessage = error.localizedDescription
			}
			return false
		}
	}

	private func restoreNavigationFromSubscriptionsIfNeeded() {
		guard subscriptions.isEmpty == false,
			navigation.folderItems.isEmpty,
			navigation.uncategorizedFeedItems.isEmpty else {
			return
		}

		let readerSubscriptions = subscriptions.map { subscription in
			ReaderSubscription(
				id: subscription.id,
				title: subscription.title,
				categories: subscription.categories.map { category in
					ReaderSubscriptionCategory(id: category.id, label: category.label)
				},
				url: subscription.url.absoluteString,
				iconURL: subscription.iconUrl,
			)
		}
		let smartCounts = ReaderNavigationSmartCounts(
			forYou: navigation.item(withID: ReaderSection.forYou.rawValue)?.unreadCount ?? 0,
			today: navigation.item(withID: ReaderSection.today.rawValue)?.unreadCount ?? 0,
			unread: navigation.item(withID: ReaderSection.unread.rawValue)?.unreadCount ?? 0,
			starred: navigation.item(withID: ReaderSection.starred.rawValue)?.unreadCount ?? 0,
			saved: navigation.item(withID: ReaderSection.saved.rawValue)?.unreadCount ?? 0,
			lastSevenDays: navigation.item(withID: ReaderSection.lastSevenDays.rawValue)?.unreadCount ?? 0,
		)
		setNavigation(
			ReaderNavigationCatalog.make(
				subscriptions: readerSubscriptions,
				unreadCounts: [],
				smartCounts: smartCounts,
				savedStreamID: navigation.item(withID: ReaderSection.saved.rawValue)?.streamID,
			),
			markAsLoaded: true,
		)
	}

	func setSubscriptions(_ newSubscriptions: [FeedSubscription]) {
		subscriptions = sortedSubscriptions(newSubscriptions)
	}

	func searchYouTubeChannels(query: String) async throws -> YouTubeChannelSearchResponse {
		guard let apiClient else { throw PigeonError.authenticationFailed }
		return try await apiClient.searchYouTubeChannels(query: query)
	}

	@discardableResult
	func addFeed(urlText: String, folderName: String?) async -> Bool {
		guard let apiClient, let context = accountContext(for: apiClient) else {
			return false
		}
		let trimmedURL = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
		guard let url = URL(string: trimmedURL), url.isSafeWebURL else {
			presentSettingsError("Enter a complete HTTP or HTTPS feed URL.")
			return false
		}

		do {
			try Task.checkCancellation()
			let result = try await apiClient.addSubscription(url: url)
			try Task.checkCancellation()
			guard isCurrentAccountOperation(context) else { return false }
			if let folder = normalizedFolderName(folderName) {
				try await apiClient.editSubscription(id: result.streamId, addingFolders: [folder])
				try Task.checkCancellation()
				guard isCurrentAccountOperation(context) else { return false }
			}
			settingsErrorMessage = nil
			await loadLibrary(force: true, reportError: false)
			try Task.checkCancellation()
			guard isCurrentAccountOperation(context) else { return false }
			if hasLoadedNavigation {
				await loadNavigation(force: true, reportError: false)
			}
			try Task.checkCancellation()
			guard isCurrentAccountOperation(context) else { return false }
			return true
		} catch let error where isCancellation(error) {
			return false
		} catch {
			guard isCurrentAccountOperation(context) else { return false }
			presentSettingsError(error)
			await loadLibrary(force: true, reportError: false)
			return false
		}
	}

	func importOPML(_ preview: OPMLImportPreview) async throws -> OPMLImportResult {
		guard let apiClient, let context = accountContext(for: apiClient) else { throw PigeonError.authenticationFailed }
		let validateContext = {
			guard self.isCurrentAccountOperation(context) else { throw CancellationError() }
		}
		let result = try await OPMLImportCoordinator.importPreview(preview, service: apiClient, validateContext: validateContext)
		try Task.checkCancellation()
		try validateContext()
		await loadLibrary(force: true)
		try Task.checkCancellation()
		try validateContext()
		await loadNavigation(force: true)
		try Task.checkCancellation()
		try validateContext()
		return result
	}

	func loadStaleFeeds(days: Int = 90) async {
		guard let apiClient, let context = accountContext(for: apiClient) else { return }
		isLoadingStaleFeeds = true
		defer {
			if isCurrentAccountOperation(context) {
				isLoadingStaleFeeds = false
			}
		}
		do {
			let snapshot = try await apiClient.staleFeeds(days: days)
			guard isCurrentAccountOperation(context) else { return }
			staleFeedSnapshot = snapshot
			settingsErrorMessage = nil
		} catch let error where isCancellation(error) {
			return
		} catch {
			guard isCurrentAccountOperation(context) else { return }
			presentSettingsError(error)
		}
	}

	func archiveStaleFeeds(_ feeds: [StaleFeed]) async -> Bool {
		guard let apiClient, let context = accountContext(for: apiClient), feeds.isEmpty == false else { return false }
		let keys = feeds.map(\.feedKey)
		do {
			try await apiClient.setStaleFeedsArchived(keys, action: .archive)
			guard isCurrentAccountOperation(context) else { return false }
			staleFeedUndo = .archive(keys)
			staleFeedUndoTitle = keys.count == 1 ? "Undo Archive" : "Undo Archive \(keys.count) Feeds"
			await loadStaleFeeds()
			return isCurrentAccountOperation(context)
		} catch {
			guard isCurrentAccountOperation(context) else { return false }
			presentSettingsError(error)
			return false
		}
	}

	func unarchiveStaleFeeds(_ feeds: [StaleFeed]) async -> Bool {
		guard let apiClient, let context = accountContext(for: apiClient), feeds.isEmpty == false else { return false }
		let keys = feeds.map(\.feedKey)
		do {
			try await apiClient.setStaleFeedsArchived(keys, action: .unarchive)
			guard isCurrentAccountOperation(context) else { return false }
			staleFeedUndo = .unarchive(keys)
			staleFeedUndoTitle = keys.count == 1 ? "Undo Restore" : "Undo Restore \(keys.count) Feeds"
			await loadStaleFeeds()
			return isCurrentAccountOperation(context)
		} catch {
			guard isCurrentAccountOperation(context) else { return false }
			presentSettingsError(error)
			return false
		}
	}

	func unsubscribeStaleFeeds(_ feeds: [StaleFeed]) async -> Bool {
		guard let context = accountContext() else { return false }
		let selectedIDs = Set(feeds.map(\.streamId))
		let selectedKeys = Set(feeds.map(\.feedKey))
		let removed = subscriptions.filter { selectedIDs.contains($0.id) || selectedKeys.contains($0.feedKey) }
		guard removed.isEmpty == false else { return false }
		for subscription in removed {
			guard await enqueueOfflineMutation(OfflineMutation(kind: .unsubscribeFeed, feedId: subscription.id)) else { return false }
		}
		var changedCollectionIDs = Set<String>()
		for subscription in removed {
			guard let removedCollectionIDs = await removeSubscriptionLocally(subscription) else { return false }
			changedCollectionIDs.formUnion(removedCollectionIDs)
		}
		staleFeedUndo = .unsubscribe(removed)
		staleFeedUndoTitle = removed.count == 1 ? "Undo Unsubscribe" : "Undo Unsubscribe \(removed.count) Feeds"
		await persistLibraryAfterSubscriptionChange()
		guard isCurrentAccountOperation(context) else { return false }
		await persistCollections(changedCollectionIDs)
		guard isCurrentAccountOperation(context) else { return false }
		await replayPendingMutations()
		guard isCurrentAccountOperation(context) else { return false }
		await loadNavigation(force: true)
		guard isCurrentAccountOperation(context) else { return false }
		await loadStaleFeeds()
		guard isCurrentAccountOperation(context) else { return false }
		return true
	}

	func undoStaleFeedAction() async {
		guard let undo = staleFeedUndo, let context = accountContext() else { return }
		switch undo {
		case .archive(let keys):
			guard let apiClient else { return }
			do {
				try await apiClient.setStaleFeedsArchived(keys, action: .unarchive)
				guard isCurrentAccountOperation(context) else { return }
			} catch {
				guard isCurrentAccountOperation(context) else { return }
				presentSettingsError(error)
				return
			}
		case .unarchive(let keys):
			guard let apiClient else { return }
			do {
				try await apiClient.setStaleFeedsArchived(keys, action: .archive)
				guard isCurrentAccountOperation(context) else { return }
			} catch {
				guard isCurrentAccountOperation(context) else { return }
				presentSettingsError(error)
				return
			}
		case .unsubscribe(let removed):
			for subscription in removed {
				guard await enqueueOfflineMutation(OfflineMutation(kind: .restoreFeed, feedId: subscription.id)) else { return }
			}
			setSubscriptions(subscriptions + removed)
			rebuildNavigationFromSubscriptions()
			let savedSubscriptions = subscriptions
			let savedNavigation = navigation
			do {
				try await offlineStore.saveSubscriptions(savedSubscriptions, accountID: context.accountID)
				try await offlineStore.saveNavigation(savedNavigation, accountID: context.accountID)
			} catch {
				guard isCurrentAccountOperation(context) else { return }
				errorMessage = "Your feed restore is queued, but Pigeon could not update its saved library. \(error.localizedDescription)"
			}
			guard isCurrentAccountOperation(context) else { return }
			await replayPendingMutations()
			guard isCurrentAccountOperation(context) else { return }
			if apiClient != nil {
				await loadNavigation(force: true)
				guard isCurrentAccountOperation(context) else { return }
			}
		}
		staleFeedUndo = nil
		staleFeedUndoTitle = nil
		await loadStaleFeeds()
	}

	@discardableResult
	func renameFeed(_ subscription: FeedSubscription, to newTitle: String) async -> Bool {
		guard let context = accountContext() else { return false }
		let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
		guard title.isEmpty == false, title.count <= 200 else {
			errorMessage = "Feed names must be between 1 and 200 characters."
			return false
		}
		errorMessage = nil
		let mutation = OfflineMutation(kind: .renameFeed, feedId: subscription.id, title: title)
		guard await enqueueOfflineMutation(mutation) else { return false }
		updateSubscription(id: subscription.id) { $0.title = title }
		rebuildNavigationFromSubscriptions()
		await persistLibraryAfterSubscriptionChange()
		guard isCurrentAccountOperation(context) else { return false }
		await replayPendingMutations()
		guard isCurrentAccountOperation(context) else { return false }
		return true
	}

	@discardableResult
	func moveFeed(_ subscription: FeedSubscription, toFolderNames folderNames: [String]) async -> Bool {
		guard let context = accountContext() else { return false }
		guard let normalizedFolders = normalizedFolderNames(folderNames) else {
			errorMessage = "Folder names must be between 1 and 80 characters."
			return false
		}
		errorMessage = nil
		let previousFeedItems = feedItems(for: subscription)
		let previousSelectedID = selectedNavigationID
		let previousSelectedItem = navigation.item(withID: previousSelectedID)
			?? (temporarilyUnavailableSelectedCollection?.id == previousSelectedID
				? temporarilyUnavailableSelectedCollection
				: nil)
		let nextFeedCollectionIDs = normalizedFolders.isEmpty
			? [subscription.id]
			: normalizedFolders.map { "\(subscription.id)::\(folderStreamID(forName: $0))" }
		var cacheIDsToHydrate = Set<String>()
		cacheIDsToHydrate.formUnion(previousFeedItems.map(\.id))
		cacheIDsToHydrate.formUnion(nextFeedCollectionIDs)
		cacheIDsToHydrate.formUnion(previousFeedItems.compactMap(\.parentID))
		let previousFolderIDs = Set(
			subscription.categories.map(\.id).filter { $0.isEmpty == false }
			+ subscription.folderNames.map { folderStreamID(forName: $0) },
		)
		cacheIDsToHydrate.formUnion(previousFolderIDs)
		cacheIDsToHydrate.formUnion(previousFolderIDs.map { "\(subscription.id)::\($0)" })
		cacheIDsToHydrate.formUnion(normalizedFolders.map { folderStreamID(forName: $0) })
		let mutation = OfflineMutation(
			kind: .moveFeed,
			feedId: subscription.id,
			folders: normalizedFolders,
		)
		guard await enqueueOfflineMutation(mutation) else { return false }
		guard await hydrateCachedCollections(cacheIDsToHydrate) else { return false }
		updateSubscription(id: subscription.id) { item in
			item.categories = normalizedFolders.map {
				FeedCategory(id: "user/-/label/\($0)", label: $0)
			}
		}
		rebuildNavigationFromSubscriptions()
		let remappedCollectionIDs = remapMovedFeedState(
			streamID: subscription.id,
			feedKey: subscription.feedKey,
			previousFeedItems: previousFeedItems,
			previousSelectedID: previousSelectedID,
			previousSelectedItem: previousSelectedItem,
		)
		await persistLibraryAfterFolderChange()
		guard isCurrentAccountOperation(context) else { return false }
		if remappedCollectionIDs.isEmpty == false {
			await persistCollections(remappedCollectionIDs)
			guard isCurrentAccountOperation(context) else { return false }
		}
		await replayPendingMutations()
		guard isCurrentAccountOperation(context) else { return false }
		return true
	}

	/// Whether dropping `item` on `folder` (`nil` for Feeds) would change
	/// anything, so a drop that changes nothing can be refused up front.
	func canDropFeed(_ item: ReaderFeedDragItem, onFolder folder: String?) -> Bool {
		plannedDrop(item, onFolder: folder) != nil
	}

	/// A feed dragged onto a folder (or onto Feeds, `folder == nil`) in the library.
	@discardableResult
	func dropFeed(_ item: ReaderFeedDragItem, onFolder folder: String?) async -> Bool {
		guard let (subscription, folders) = plannedDrop(item, onFolder: folder) else { return false }
		return await moveFeed(subscription, toFolderNames: folders)
	}

	/// The dropped feed and its folders afterwards, or `nil` for a no-op drop.
	/// Folders are compared by the titles the library shows them under, which
	/// is what the drag and the drop targets carry.
	private func plannedDrop(
		_ item: ReaderFeedDragItem,
		onFolder folder: String?,
	) -> (FeedSubscription, [String])? {
		guard let subscription = subscription(id: item.streamID) else { return nil }
		let current = subscription.categories.map {
			ReaderNavigationCatalog.categoryTitle(ReaderSubscriptionCategory(id: $0.id, label: $0.label))
		}
		guard let folders = ReaderFeedFolderDrop.folders(after: current, from: item.sourceFolder, to: folder) else {
			return nil
		}
		return (subscription, folders)
	}

	@discardableResult
	func unsubscribe(_ subscription: FeedSubscription) async -> Bool {
		guard let context = accountContext() else { return false }
		let mutation = OfflineMutation(kind: .unsubscribeFeed, feedId: subscription.id)
		guard await enqueueOfflineMutation(mutation) else { return false }
		guard let changedCollectionIDs = await removeSubscriptionLocally(subscription) else { return false }
		await persistLibraryAfterSubscriptionChange()
		guard isCurrentAccountOperation(context) else { return false }
		await persistCollections(changedCollectionIDs)
		guard isCurrentAccountOperation(context) else { return false }
		await replayPendingMutations()
		guard isCurrentAccountOperation(context) else { return false }
		return true
	}

	private func removeSubscriptionLocally(_ subscription: FeedSubscription) async -> Set<String>? {
		let removedFeedItems = navigation.items
			.filter { $0.kind == .feed && $0.streamID == subscription.id }
		let subscriptionFolderIDs = Set(subscription.categories.map(\.id).filter { $0.isEmpty == false })
		let removedFeedIDs = Set(
			[subscription.id]
			+ removedFeedItems.map(\.id)
			+ subscriptionFolderIDs.map { "\(subscription.id)::\($0)" }
		)
		let affectedFolderIDs = subscriptionFolderIDs.union(removedFeedItems.compactMap(\.parentID))
		guard await hydrateCachedCollections(removedFeedIDs.union(affectedFolderIDs)) else { return nil }
		let wasSelectedFeed = removedFeedIDs.contains(selectedNavigationID)
		subscriptions.removeAll { $0.id == subscription.id }
		keptArticles.removeAll { articleBelongsToFeed($0, streamID: subscription.id, feedKey: subscription.feedKey) }
		keptSearchArticles.removeAll { articleBelongsToFeed($0, streamID: subscription.id, feedKey: subscription.feedKey) }
		var changedCollectionIDs = Set(removedFeedIDs)
		for folderID in affectedFolderIDs {
			guard let cachedArticles = articleCache[folderID] else { continue }
			let remainingArticles = cachedArticles.filter {
				articleBelongsToFeed($0, streamID: subscription.id, feedKey: subscription.feedKey) == false
			}
			if remainingArticles.count != cachedArticles.count {
				articleCache[folderID] = remainingArticles
				changedCollectionIDs.insert(folderID)
			}
		}
		for collectionID in removedFeedIDs {
			clearCollectionState(collectionID)
		}
		rebuildNavigationFromSubscriptions()
		for folderID in affectedFolderIDs where navigation.item(withID: folderID) == nil {
			// If the removed feed was the last child, its aggregate folder is
			// removed too. Clear that orphan even when the aggregate had no loaded
			// article rows but still had a persisted continuation.
			clearCollectionState(folderID)
			changedCollectionIDs.insert(folderID)
		}
		if wasSelectedFeed
			|| removedFeedIDs.contains(temporarilyUnavailableSelectedCollection?.id ?? "")
			|| navigation.item(withID: selectedNavigationID) == nil {
			temporarilyUnavailableSelectedCollection = nil
			if navigation.item(withID: selectedNavigationID) == nil {
				select(section: firstEnabledSmartSection)
			}
		}
		return changedCollectionIDs
	}

	@discardableResult
	func renameFolder(_ oldName: String, to newName: String) async -> Bool {
		guard let context = accountContext() else { return false }
		guard let name = normalizedFolderName(newName) else {
			errorMessage = "Folder names must be between 1 and 80 characters."
			return false
		}
		errorMessage = nil
		guard name != oldName else {
			return true
		}
		guard folders.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) == false else {
			errorMessage = "A folder with that name already exists."
			return false
		}
		let affected = subscriptions.filter { $0.folderNames.contains(oldName) }
		let oldFolderID = folderStreamID(forName: oldName)
		let newFolderID = folderStreamID(forName: name)
		let cacheIDsToHydrate = Set(
			[oldFolderID, newFolderID]
				+ affected.flatMap { subscription in
					[
						"\(subscription.id)::\(oldFolderID)",
						"\(subscription.id)::\(newFolderID)",
					]
				}
		)
		guard await hydrateCachedCollections(cacheIDsToHydrate) else { return false }
		for subscription in affected {
			let folders = subscription.folderNames.map { $0 == oldName ? name : $0 }
			guard await enqueueOfflineMutation(
				OfflineMutation(kind: .moveFeed, feedId: subscription.id, folders: folders)
			) else { return false }
		}
		applyFolderRename(from: oldName, to: name)
		let remappedCollectionIDs = remapFolderCollectionState(from: oldName, to: name)
		rebuildNavigationFromSubscriptions()
		await persistLibraryAfterFolderChange()
		guard isCurrentAccountOperation(context) else { return false }
		await persistCollections(remappedCollectionIDs)
		guard isCurrentAccountOperation(context) else { return false }
		await replayPendingMutations()
		guard isCurrentAccountOperation(context) else { return false }
		return true
	}

	@discardableResult
	func deleteFolder(_ name: String) async -> Bool {
		guard let context = accountContext() else { return false }
		let folderID = folderStreamID(forName: name)
		let wasSelectedFolder = selectedNavigationID == folderID
		let affected = subscriptions.filter { $0.folderNames.contains(name) }
		let previousSelectedID = selectedNavigationID
		let previousSelectedItem = navigation.item(withID: previousSelectedID)
			?? (temporarilyUnavailableSelectedCollection?.id == previousSelectedID
				? temporarilyUnavailableSelectedCollection
				: nil)
		var previousFeedItemsBySubscription: [String: [ReaderNavigationItem]] = [:]
		var cacheIDsToHydrate = Set<String>([folderID])
		for subscription in affected {
			let previousItems = feedItems(for: subscription)
			previousFeedItemsBySubscription[subscription.id] = previousItems
			cacheIDsToHydrate.formUnion(previousItems.map(\.id))
			cacheIDsToHydrate.insert(subscription.id)
			let previousFolderIDs = Set(
				subscription.categories.map(\.id).filter { $0.isEmpty == false }
					+ subscription.folderNames.map { folderStreamID(forName: $0) },
			)
			cacheIDsToHydrate.formUnion(previousFolderIDs)
			cacheIDsToHydrate.formUnion(previousFolderIDs.map { "\(subscription.id)::\($0)" })
			let remainingFolders = subscription.folderNames.filter { $0 != name }
			cacheIDsToHydrate.formUnion(remainingFolders.map { folderStreamID(forName: $0) })
			cacheIDsToHydrate.formUnion(
				remainingFolders.map { "\(subscription.id)::\(folderStreamID(forName: $0))" }
			)
			cacheIDsToHydrate.formUnion(previousItems.compactMap(\.parentID))
		}
		for subscription in affected {
			guard await enqueueOfflineMutation(
				OfflineMutation(
					kind: .moveFeed,
					feedId: subscription.id,
					folders: subscription.folderNames.filter { $0 != name },
				)
			) else { return false }
		}
		guard await hydrateCachedCollections(cacheIDsToHydrate) else { return false }
		for subscription in affected {
			updateSubscription(id: subscription.id) { item in
				item.categories.removeAll { $0.label == name }
			}
		}

		rebuildNavigationFromSubscriptions()
		var remappedCollectionIDs = Set<String>([folderID])
		for subscription in affected {
			remappedCollectionIDs.formUnion(
				remapMovedFeedState(
					streamID: subscription.id,
					feedKey: subscription.feedKey,
					previousFeedItems: previousFeedItemsBySubscription[subscription.id] ?? [],
					previousSelectedID: previousSelectedID,
					previousSelectedItem: previousSelectedItem,
					preserveRemovedState: true,
				)
			)
		}
		// A deleted folder has no valid aggregate collection after the navigation
		// rebuild. Clear it even when it was not loaded in memory so a stale
		// offline membership row is removed as well.
		clearCollectionState(folderID)
		if wasSelectedFolder
			|| temporarilyUnavailableSelectedCollection?.id == folderID
			|| navigation.item(withID: selectedNavigationID) == nil {
			temporarilyUnavailableSelectedCollection = nil
			if navigation.item(withID: selectedNavigationID) == nil {
				select(section: firstEnabledSmartSection)
			}
		}
		await persistLibraryAfterFolderChange()
		guard isCurrentAccountOperation(context) else { return false }
		if remappedCollectionIDs.isEmpty == false {
			await persistCollections(remappedCollectionIDs)
			guard isCurrentAccountOperation(context) else { return false }
		}
		await replayPendingMutations()
		guard isCurrentAccountOperation(context) else { return false }
		return true
	}

	func articles(for section: ReaderSection) -> [Recommendation] {
		displayedArticles(for: section.rawValue)
	}

	func articles(for collection: ReaderNavigationItem) -> [Recommendation] {
		displayedArticles(for: collection.id)
	}

	func allArticles(for section: ReaderSection) -> [Recommendation] {
		allArticles(for: section.rawValue)
	}

	func allArticles(for collection: ReaderNavigationItem) -> [Recommendation] {
		allArticles(for: collection.id)
	}

	func hasCachedCollection(_ collection: ReaderNavigationItem) -> Bool {
		articleCache[collection.id] != nil
	}

	func isArticleFilterEmpty(for collection: ReaderNavigationItem) -> Bool {
		let hasFilter = articleFilter(for: collection.id) != .all
			|| (collection.id != ReaderSection.saved.rawValue && hasActiveTimeBoxFilter)
		return hasFilter
			&& allArticles(for: collection).isEmpty == false
			&& articles(for: collection).isEmpty
	}

	func articleFilter(for section: ReaderSection) -> ReaderArticleFilter {
		articleFilter(for: section.rawValue)
	}

	func articleFilter(for collection: ReaderNavigationItem) -> ReaderArticleFilter {
		articleFilter(for: collection.id)
	}

	func setArticleFilter(_ filter: ReaderArticleFilter, for section: ReaderSection) {
		setArticleFilter(filter, for: section.rawValue)
	}

	func setArticleFilter(_ filter: ReaderArticleFilter, for collection: ReaderNavigationItem) {
		setArticleFilter(filter, for: collection.id)
	}

	func sortOrder(for section: ReaderSection) -> ArticleSortOrder {
		sortOrder(for: section.rawValue)
	}

	func sortOrder(for collection: ReaderNavigationItem) -> ArticleSortOrder {
		sortOrder(for: collection.id)
	}

	func setSortOrder(_ newSortOrder: ArticleSortOrder, for section: ReaderSection) {
		setSortOrder(newSortOrder, for: section.rawValue)
	}

	func setSortOrder(_ newSortOrder: ArticleSortOrder, for collection: ReaderNavigationItem) {
		setSortOrder(newSortOrder, for: collection.id)
	}

	func availableSortOrders(for collection: ReaderNavigationItem) -> [ArticleSortOrder] {
		ArticleSortOrder.available(forCollectionID: collection.id)
	}

	/// The kicker colour of a collection's cards, the same one its Home tile
	/// has: a folder's own, a feed's folder's, or for a feed in no folder its
	/// own kicker colour. Nil for smart views.
	func cardColorIndex(for collection: ReaderNavigationItem) -> Int? {
		let item = navigation.item(withID: collection.id) ?? collection
		switch item.kind {
		case .smart:
			return nil
		case .folder:
			return ReaderHomeTiles.folderColorIndices(in: navigation)[item.id]
				?? FrontPageKickerPalette.colorIndex(for: item.id)
		case .feed:
			if let parentID = item.parentID, let index = ReaderHomeTiles.folderColorIndices(in: navigation)[parentID] {
				return index
			}
			return FrontPageKickerPalette.colorIndex(for: item.streamID)
		}
	}

	private func sortOrder(for collectionID: String) -> ArticleSortOrder {
		ArticleSortOrder.resolved(sortOrders[collectionID], forCollectionID: collectionID)
	}

	private func refreshArticleFeedDirectory() {
		let directory = ArticleFeedDirectory(navigationItems: navigation.items)
		guard directory != articleFeedDirectory else { return }
		articleFeedDirectory = directory
		// A renamed, added or removed feed moves its group: re-sort the folders
		// already shown By Feed so their order matches the new labels.
		for (collectionID, articles) in articleCache where sortOrder(for: collectionID) == .byFeed {
			let resorted = ArticleSortOrder.byFeed.sorted(articles, feeds: directory)
			if resorted.map(\.id) != articles.map(\.id) {
				articleCache[collectionID] = resorted
			}
		}
	}

	private func setSortOrder(_ newSortOrder: ArticleSortOrder, for collectionID: String) {
		guard ArticleSortOrder.available(forCollectionID: collectionID).contains(newSortOrder) else {
			return
		}
		guard sortOrder(for: collectionID) != newSortOrder else {
			return
		}
		articleStateGeneration = UUID()
		resetKeptArticles(for: collectionID)
		sortOrders[collectionID] = newSortOrder
		if let cachedArticles = articleCache[collectionID] {
			articleCache[collectionID] = newSortOrder.sorted(
				canonicalArticles(for: collectionID, fallback: cachedArticles),
				feeds: articleFeedDirectory,
			)
		}
		if activeSearchCollectionID == collectionID {
			searchResults = newSortOrder.sorted(searchResults, feeds: articleFeedDirectory)
		}
		if isApplyingRestoration == false,
			isShowingBootstrapSnapshot,
			hasAppliedRestorationSettings == false {
			bootstrapChangedSortOrderIDs.insert(collectionID)
		}
		scheduleRestorationSave()
	}

	func setArticles(_ newArticles: [Recommendation], for section: ReaderSection) {
		setArticles(newArticles, for: section.rawValue)
	}

	func setArticles(_ newArticles: [Recommendation], for collection: ReaderNavigationItem) {
		setArticles(newArticles, for: collection.id)
	}

	private func setArticles(
		_ newArticles: [Recommendation],
		for collectionID: String,
		preserveOpenSelection: Bool = true,
	) {
		articleStateGeneration = UUID()
		let incomingArticles = applyPendingArticleStates(newArticles)
		let canonicalized = canonicalizedArticles(incomingArticles, for: collectionID)
		keptArticles.update(from: canonicalized)
		keptSearchArticles.update(from: canonicalized)
		if ReaderSection(rawValue: collectionID) == .forYou {
			canonicalArticleOrder[collectionID] = canonicalized.map(ReaderArticleIdentity.key(for:))
		}
		let previouslySelectedArticle = selectedArticleIDs[collectionID].flatMap { rememberedID in
			articleCache[collectionID]?.first(where: { articleMatches($0, id: rememberedID) })
		}
		let articlesToSort = preserveOpenSelection
			? articlesPreservingOpenSelection(canonicalized, for: collectionID)
			: canonicalized
		let sortedArticles = sortOrder(for: collectionID).sorted(articlesToSort, feeds: articleFeedDirectory)
		articleCache[collectionID] = sortedArticles
		if let previouslySelectedArticle,
			let refreshedSelectedArticle = sortedArticles.first(where: { articlesMatch($0, previouslySelectedArticle) }) {
			selectedArticleIDs[collectionID] = refreshedSelectedArticle.id
		}
		reconcileSelection(for: collectionID)
		propagateSharedArticleUpdates(from: canonicalized, excluding: collectionID)
		if ReaderSection(rawValue: collectionID) == .forYou {
			scheduleRestorationSave()
		}
	}

	private func canonicalizedArticles(
		_ incomingArticles: [Recommendation],
		for collectionID: String,
	) -> [Recommendation] {
		let previousArticles = articleCache[collectionID] ?? []
		let previousLookup = ReaderArticleLookup(previousArticles)
		return incomingArticles.map { incoming in
			let aliases = ReaderArticleIdentity.aliases(id: incoming.id, readerID: incoming.readerId)
			let previousCanonical = aliases.lazy.compactMap { self.canonicalArticleRecords[$0] }.first
			let previousInCollection = previousLookup.firstIndex(matching: incoming).map { previousArticles[$0] }
			let isForYou = ReaderSection(rawValue: collectionID) == .forYou
			let merged = mergedArticle(
				incoming,
				with: previousCanonical ?? previousInCollection,
				preservingRanking: incoming.score == 0 && (
					(isForYou && previousInCollection != nil)
						|| (!isForYou && (previousCanonical?.score ?? 0) != 0)
				),
			)
			for alias in ReaderArticleIdentity.aliases(id: merged.id, readerID: merged.readerId) {
				canonicalArticleRecords[alias] = merged
			}
			return merged
		}
	}

	private func propagateSharedArticleUpdates(
		from incomingArticles: [Recommendation],
		excluding collectionID: String,
	) {
		guard incomingArticles.isEmpty == false else { return }
		let incomingLookup = ReaderArticleLookup(incomingArticles)
		for otherCollectionID in articleCache.keys where otherCollectionID != collectionID {
			guard let existingArticles = articleCache[otherCollectionID] else { continue }
			var changed = false
			let updatedArticles = existingArticles.map { existing in
				guard let index = incomingLookup.firstIndex(matching: existing) else {
					return existing
				}
				let updated = sharedFields(from: incomingArticles[index], preserving: existing)
				if updated != existing { changed = true }
				return updated
			}
			// Most collections do not hold the incoming stories. Writing an equal
			// array back still invalidates every view that reads the cache.
			if changed {
				articleCache[otherCollectionID] = updatedArticles
			}
			if otherCollectionID == ReaderSection.forYou.rawValue {
				let unreadDelta = (articleCache[otherCollectionID]?.count(where: { $0.isRead == false }) ?? 0)
					- existingArticles.count(where: { $0.isRead == false })
				if unreadDelta != 0 {
					applyNavigationCountDeltas([otherCollectionID: unreadDelta])
				}
			}
			reconcileSelection(for: otherCollectionID)
		}
	}

	private func mergedArticle(
		_ incoming: Recommendation,
		with existing: Recommendation?,
		preservingRanking: Bool = false,
	) -> Recommendation {
		guard let existing else { return incoming }
		let preserveBody = incoming.isBodyPruned == true && existing.isBodyPruned != true && existing.hasReadableHTML
		return Recommendation(
			id: incoming.id.isEmpty ? existing.id : incoming.id,
			readerId: incoming.readerId.isEmpty ? existing.readerId : incoming.readerId,
			feedKey: preferredFeedKey(incoming: incoming.feedKey, existing: existing.feedKey),
			source: incoming.source.isEmpty ? existing.source : incoming.source,
			author: incoming.author ?? existing.author,
			title: incoming.title.isEmpty ? existing.title : incoming.title,
			html: preserveBody || incoming.html.isEmpty ? existing.html : incoming.html,
			text: preserveBody ? existing.text : incoming.text ?? existing.text,
			originalURL: incoming.originalURL ?? existing.originalURL,
			receivedAt: incoming.receivedAt,
			isRead: incoming.isRead,
			isStarred: incoming.isStarred,
			score: preservingRanking ? existing.score : incoming.score,
			confidence: preservingRanking ? existing.confidence : incoming.confidence,
			sampleCount: preservingRanking ? existing.sampleCount : incoming.sampleCount,
			explanation: preservingRanking
				? existing.explanation
				: incoming.explanation.isEmpty ? existing.explanation : incoming.explanation,
			learningState: preservingRanking
				? existing.learningState
				: incoming.learningState.isEmpty ? existing.learningState : incoming.learningState,
			discovery: preservingRanking ? existing.discovery : incoming.discovery,
			isBodyPruned: preserveBody ? existing.isBodyPruned : incoming.isBodyPruned,
			// A preserved readable body is a deliberate superset of the server's pruned
			// placeholder, so adopt the server's version: the next ids page then matches
			// instead of refetching the placeholder on every visit.
			contentVersion: incoming.html.isEmpty ? existing.contentVersion : incoming.contentVersion,
			isPaywalled: preserveBody || incoming.html.isEmpty ? existing.isPaywalled : incoming.isPaywalled,
			// For You and other thin payloads omit length; keep what was known.
			length: incoming.length ?? existing.length,
			saved: incoming.saved ?? existing.saved,
			hasTranscript: incoming.hasTranscript ?? existing.hasTranscript,
			nativeId: incoming.nativeId ?? (incoming.id == existing.id ? existing.nativeId : nil),
		)
	}

	private func articleWithStatuses(
		from incoming: Recommendation,
		preserving existing: Recommendation,
		read: Bool? = nil,
		starred: Bool? = nil,
	) -> Recommendation {
		Recommendation(
			id: incoming.id.isEmpty ? existing.id : incoming.id,
			readerId: incoming.readerId.isEmpty ? existing.readerId : incoming.readerId,
			feedKey: preferredFeedKey(incoming: incoming.feedKey, existing: existing.feedKey),
			source: incoming.source.isEmpty ? existing.source : incoming.source,
			author: incoming.author ?? existing.author,
			title: incoming.title.isEmpty ? existing.title : incoming.title,
			html: incoming.html.isEmpty ? existing.html : incoming.html,
			text: incoming.text ?? existing.text,
			originalURL: incoming.originalURL ?? existing.originalURL,
			receivedAt: incoming.receivedAt,
			isRead: read ?? existing.isRead,
			isStarred: starred ?? existing.isStarred,
			score: incoming.score,
			confidence: incoming.confidence,
			sampleCount: incoming.sampleCount,
			explanation: incoming.explanation.isEmpty ? existing.explanation : incoming.explanation,
			learningState: incoming.learningState.isEmpty ? existing.learningState : incoming.learningState,
			discovery: incoming.learningState.isEmpty ? existing.discovery : incoming.discovery,
			isBodyPruned: incoming.isBodyPruned,
			contentVersion: incoming.html.isEmpty ? existing.contentVersion : incoming.contentVersion,
			isPaywalled: incoming.html.isEmpty ? existing.isPaywalled : incoming.isPaywalled,
			length: incoming.length ?? existing.length,
			saved: incoming.saved ?? existing.saved,
			hasTranscript: incoming.hasTranscript ?? existing.hasTranscript,
			nativeId: incoming.nativeId ?? (incoming.id == existing.id ? existing.nativeId : nil),
		)
	}

	private func sharedFields(from incoming: Recommendation, preserving existing: Recommendation) -> Recommendation {
		let merged = mergedArticle(incoming, with: existing, preservingRanking: true)
		return Recommendation(
			id: existing.id,
			readerId: existing.readerId,
			feedKey: merged.feedKey,
			source: merged.source,
			author: merged.author,
			title: merged.title,
			html: merged.html,
			text: merged.text,
			originalURL: merged.originalURL,
			receivedAt: merged.receivedAt,
			isRead: merged.isRead,
			isStarred: merged.isStarred,
			score: merged.score,
			confidence: merged.confidence,
			sampleCount: merged.sampleCount,
			explanation: merged.explanation,
			learningState: merged.learningState,
			discovery: merged.discovery,
			isBodyPruned: merged.isBodyPruned,
			contentVersion: merged.contentVersion,
			isPaywalled: merged.isPaywalled,
			length: merged.length,
			saved: merged.saved,
			hasTranscript: merged.hasTranscript,
			nativeId: existing.id == existing.readerId ? (merged.storedItemID ?? existing.nativeId) : existing.nativeId,
		)
	}

	private func preferredFeedKey(incoming: String, existing: String) -> String {
		guard incoming.isEmpty == false else { return existing }
		guard existing.isEmpty == false else { return incoming }
		if incoming.hasPrefix("feed/"), existing.hasPrefix("feed/") == false {
			return existing
		}
		return incoming
	}

	private func canonicalArticles(for collectionID: String, fallback: [Recommendation]) -> [Recommendation] {
		guard let canonicalIDs = canonicalArticleOrder[collectionID], canonicalIDs.isEmpty == false else {
			return fallback
		}
		var articlesByID: [String: Recommendation] = [:]
		for article in fallback {
			for alias in ReaderArticleIdentity.aliases(id: article.id, readerID: article.readerId) {
				articlesByID[alias] = article
			}
		}
		var ordered: [Recommendation] = []
		ordered.reserveCapacity(fallback.count)
		var orderedAliases = Set<String>()
		for id in canonicalIDs {
			if let article = articlesByID[ReaderArticleIdentity.normalized(id)],
				orderedAliases.isDisjoint(with: ReaderArticleIdentity.aliases(id: article.id, readerID: article.readerId)) {
				ordered.append(article)
				orderedAliases.formUnion(ReaderArticleIdentity.aliases(id: article.id, readerID: article.readerId))
			}
		}
		ordered.append(contentsOf: fallback.filter {
			orderedAliases.isDisjoint(with: ReaderArticleIdentity.aliases(id: $0.id, readerID: $0.readerId))
		})
		return ordered
	}

	private func articlesPreservingOpenSelection(
		_ incomingArticles: [Recommendation],
		for collectionID: String,
	) -> [Recommendation] {
		guard
			selectedNavigationID == collectionID,
			let selectedArticleID,
			let activeArticle = articleCache[collectionID]?.first(where: { articleMatches($0, id: selectedArticleID) }),
			incomingArticles.contains(where: { articlesMatch($0, activeArticle) }) == false
		else {
			return incomingArticles
		}

		return incomingArticles + [activeArticle]
	}

	private func articleFilter(for collectionID: String) -> ReaderArticleFilter {
		guard let session else {
			return ReaderArticleFilterStore.defaultFilter(for: collectionID)
		}
		let key = ArticleFilterKey(sessionIdentity: session.articleFilterStorageIdentity, collectionID: collectionID)
		return articleFilters[key] ?? articleFilterStore.filter(for: collectionID, session: session)
	}

	private func setArticleFilter(_ filter: ReaderArticleFilter, for collectionID: String) {
		guard let session else {
			return
		}
		let key = ArticleFilterKey(sessionIdentity: session.articleFilterStorageIdentity, collectionID: collectionID)
		guard articleFilter(for: collectionID) != filter else {
			return
		}
		resetKeptArticles(for: collectionID)
		articleFilters[key] = filter
		articleFilterStore.setFilter(filter, for: collectionID, session: session)
		reconcileSelection(for: collectionID)
		if isApplyingRestoration == false,
			isShowingBootstrapSnapshot,
			hasAppliedRestorationSettings == false {
			bootstrapChangedArticleFilterKeys.insert(key)
		}
		scheduleRestorationSave()
	}

	private func displayedArticles(for collectionID: String) -> [Recommendation] {
		if collectionID == ReaderSection.saved.rawValue {
			// Unread/Archive, then Text/Video and length. Archiving removes a row
			// at once (no kept rows): the list is a queue, not an inbox.
			return filteredSavedArticles(articleFilter(for: collectionID).filtering(allArticles(for: collectionID)))
		}
		let filter = articleFilter(for: collectionID)
		guard keptArticles.applies(to: collectionID, filter: filter) else {
			return filteredByTimeBox(filter.filtering(allArticles(for: collectionID)))
		}
		guard let bounds = Self.dayWindow(forCollectionID: collectionID, at: .now) else {
			return filteredByTimeBox(keptArticles.displayed(
				allArticles(for: collectionID),
				filter: filter,
				order: sortOrder(for: collectionID),
				feeds: articleFeedDirectory,
			))
		}
		return filteredByTimeBox(keptArticles.displayed(
			allArticles(for: collectionID),
			filter: filter,
			order: sortOrder(for: collectionID),
			feeds: articleFeedDirectory,
			isEligible: { bounds.contains($0.receivedAt) },
		))
	}

	/// Whether `article` is shown only because it was kept after leaving the
	/// open list's filter. Such rows must not be written back into the cache.
	func isKeptAfterLeavingFilter(_ article: Recommendation) -> Bool {
		keptArticles.contains(article)
	}

	/// Records a story whose read state is about to flip so it would leave the
	/// open list (the Unread filter or section, or the Read filter). It stays in
	/// place, with read styling, until the list is deliberately re-filtered.
	private func keepArticleLeavingDisplayedList(_ article: Recommendation, read: Bool) {
		let collectionID = selectedNavigationID
		guard collectionID != ReaderSection.saved.rawValue else { return }
		let filter = articleFilter(for: collectionID)
		let leavesUnreadSection = read && collectionID == ReaderSection.unread.rawValue
		let leavesFilter = (filter == .unread && read) || (filter == .read && read == false)
		guard leavesUnreadSection || leavesFilter else { return }
		var kept = article
		kept.isRead = read
		if activeSearchScope != nil,
			let position = displayedSearchResults.firstIndex(where: { articlesMatch($0, article) }) {
			keptSearchArticles.keep(kept, in: collectionID, filter: filter, at: position)
		}
		if let position = displayedArticles(for: collectionID).firstIndex(where: { articlesMatch($0, article) }) {
			keptArticles.keep(kept, in: collectionID, filter: filter, at: position)
		}
	}

	/// Re-filters the open list: kept rows that no longer match the filter leave.
	/// When the open story was one of them and no cache still holds it, the
	/// reader keeps it as the detached selection with the list order it had.
	private func resetKeptArticles(for collectionID: String? = nil, handingOffOpenStory: Bool = true) {
		if collectionID == nil || keptArticles.collectionID == collectionID {
			if handingOffOpenStory {
				detachOpenKeptArticle()
			}
			keptArticles.reset()
		}
		if collectionID == nil || keptSearchArticles.collectionID == collectionID {
			keptSearchArticles.reset()
		}
	}

	private func detachOpenKeptArticle() {
		let listID = selectedNavigationID
		guard keptArticles.applies(to: listID, filter: articleFilter(for: listID)),
			let selectedArticleID,
			let kept = keptArticles.article(withID: selectedArticleID),
			articleCache[listID]?.contains(where: { articlesMatch($0, kept) }) != true else {
			return
		}
		detachedSelectedArticleOrdering = displayedArticles(for: listID)
		detachedSelectedArticle = kept
	}

	private func updateKeptArticles(matching article: Recommendation, _ change: (inout Recommendation) -> Void) {
		keptArticles.update(article, change)
		keptSearchArticles.update(article, change)
	}

	private func allArticles(for collectionID: String) -> [Recommendation] {
		articlesInCurrentLocalDay(articleCache[collectionID] ?? [], for: collectionID)
	}

	private func reconcileSelection(for collectionID: String) {
		guard let rememberedID = selectedArticleIDs[collectionID] else {
			if selectedNavigationID == collectionID {
				selectedArticleID = nil
				if preferredCompactColumn == .detail {
					preferredCompactColumn = .content
				}
			}
			return
		}

		if let cached = articleCache[collectionID]?.first(where: { articleMatches($0, id: rememberedID) }) {
			guard selectedNavigationID == collectionID else {
				return
			}
			clearDetachedSelectedArticle()
			selectedArticleID = cached.id
			selectedArticleIDs[collectionID] = cached.id
			return
		}

		if selectedNavigationID == collectionID,
			keptArticles.applies(to: collectionID, filter: articleFilter(for: collectionID)),
			let kept = keptArticles.article(withID: rememberedID) {
			clearDetachedSelectedArticle()
			selectedArticleID = kept.id
			selectedArticleIDs[collectionID] = kept.id
			return
		}

		if selectedNavigationID == collectionID,
			let detachedSelectedArticle,
			articleMatches(detachedSelectedArticle, id: rememberedID) {
			selectedArticleID = detachedSelectedArticle.id
			selectedArticleIDs[collectionID] = detachedSelectedArticle.id
			return
		}

		// Unread/Today membership and first-page refreshes can drop the open row
		// from this collection while the story is still in memory. Keep reading.
		if isReadingOpenArticle,
			selectedNavigationID == collectionID,
			let found = article(withId: rememberedID) {
			if let window = Self.dayWindow(forCollectionID: collectionID, at: .now),
				window.contains(found.receivedAt) == false {
				selectedArticleID = found.id
				selectedArticleIDs[collectionID] = found.id
				return
			}
			let kept = preserveOpenArticle(found, in: collectionID)
			selectedArticleID = kept.id
			selectedArticleIDs[collectionID] = kept.id
			return
		}

		selectedArticleIDs[collectionID] = nil
		if selectedNavigationID == collectionID {
			selectedArticleID = nil
			preferredCompactColumn = .content
		}
	}

	private func reconcileCurrentArticleSelection() {
		reconcileSelection(for: selectedNavigationID)
	}

	private func clearDetachedSelectedArticle() {
		detachedSelectedArticle = nil
		detachedSelectedArticleOrdering = []
	}

	private func updateNavigationCount(for itemID: String, to count: Int) {
		navigation = navigation.replacingCount(for: itemID, with: count)
	}

	private func navigationCountDeltas(
		for article: Recommendation,
		fromRead: Bool,
		toRead: Bool,
		cachedLookups: [String: ReaderArticleLookup]? = nil,
		folderChildren: [String: [ReaderNavigationItem]]? = nil,
	) -> [String: Int] {
		guard fromRead != toRead else {
			return [:]
		}
		let delta = toRead ? -1 : 1
		let now = Date.now
		let todayBounds = ReaderLocalDayBounds.localDay(containing: now)
		let lastSevenDaysBounds = ReaderLocalDayBounds.lastSevenDays(endingWith: now)
		var deltas: [String: Int] = [:]
		func cachedContains(_ collectionID: String) -> Bool {
			if let cachedLookups {
				return cachedLookups[collectionID]?.firstIndex(matching: article) != nil
			}
			return articleCache[collectionID]?.contains(where: { articlesMatch($0, article) }) == true
		}
		func feedContains(_ item: ReaderNavigationItem) -> Bool {
			item.feedKey == article.feedKey || item.streamID == article.feedKey || cachedContains(item.id)
		}

		for item in navigation.items {
			let shouldAdjust: Bool
			switch item.kind {
			case .smart:
				switch item.smartSection {
				case .forYou:
					shouldAdjust = cachedContains(item.id)
				case .today:
					shouldAdjust = article.isSaved == false && todayBounds.contains(article.receivedAt)
				case .lastSevenDays:
					shouldAdjust = article.isSaved == false && lastSevenDaysBounds.contains(article.receivedAt)
				case .unread:
					shouldAdjust = article.isSaved == false
				case .starred:
					shouldAdjust = article.isStarred
				case .saved:
					shouldAdjust = article.isSaved
				case nil:
					shouldAdjust = false
				}
			case .feed:
				shouldAdjust = feedContains(item)
			case .folder:
				shouldAdjust = (folderChildren?[item.id] ?? navigation.children(of: item.id)).contains { feedContains($0) }
			}

			if shouldAdjust {
				deltas[item.id] = delta
			}
		}

		return deltas
	}

	private func applyNavigationCountDeltas(_ deltas: [String: Int]) {
		guard deltas.isEmpty == false else {
			return
		}
		var nextNavigation = navigation
		for item in navigation.items {
			guard let delta = deltas[item.id] else {
				continue
			}
			nextNavigation = nextNavigation.replacingCount(for: item.id, with: item.unreadCount + delta)
		}
		navigation = nextNavigation
	}

	private func adjustNavigationCounts(for article: Recommendation, fromRead: Bool, toRead: Bool) {
		applyNavigationCountDeltas(navigationCountDeltas(for: article, fromRead: fromRead, toRead: toRead))
	}

	private func adjustStarredNavigationCount(for article: Recommendation, fromStarred: Bool, toStarred: Bool) {
		guard article.isRead == false, fromStarred != toStarred else {
			return
		}
		let delta = toStarred ? 1 : -1
		guard let starredItem = navigation.smartItems.first(where: { $0.smartSection == .starred }) else {
			return
		}
		navigation = navigation.replacingCount(for: starredItem.id, with: starredItem.unreadCount + delta)
	}

	private func collectionItem(for article: Recommendation, preferredID: String?) -> ReaderNavigationItem? {
		if let preferredID, let item = navigationItem(matching: preferredID) {
			return item
		}

		if let feed = navigation.items.first(where: { $0.kind == .feed && feedItemContains($0, article: article) }) {
			return feed
		}

		let smartOrder: [ReaderSection] = [.today, .lastSevenDays, .forYou, .unread, .starred]
		for section in smartOrder {
			if articleCache[section.rawValue]?.contains(where: { articlesMatch($0, article) }) == true,
				let item = navigation.item(withID: section.rawValue) {
				return item
			}
		}

		if let folder = navigation.folderItems.first(where: { folder in
			navigation.children(of: folder.id).contains { feedItemContains($0, article: article) }
		}) {
			return folder
		}

		return articleCache.keys.sorted().compactMap { key -> ReaderNavigationItem? in
			guard articleCache[key]?.contains(where: { articlesMatch($0, article) }) == true else {
				return nil
			}
			return navigation.item(withID: key)
		}.first
	}

	private func navigationItem(matching identifier: String) -> ReaderNavigationItem? {
		if let item = navigation.item(withID: identifier) {
			return item
		}
		return navigation.items.first { item in
			item.streamID == identifier || item.feedKey == identifier || item.title == identifier
		}
	}

	private func feedItemContains(_ item: ReaderNavigationItem, article: Recommendation) -> Bool {
		item.feedKey == article.feedKey || item.streamID == article.feedKey || articleCache[item.id]?.contains(where: { articlesMatch($0, article) }) == true
	}

	private func articlesMatch(_ left: Recommendation, _ right: Recommendation) -> Bool {
		ReaderArticleIdentity.matches(left, right)
	}

	private func articleMatches(_ article: Recommendation, id: String) -> Bool {
		ReaderArticleIdentity.matches(article, id: id)
	}

	private func deduplicatedArticles(_ articles: [Recommendation]) -> [Recommendation] {
		var seenAliases = Set<String>()
		return articles.reduce(into: [Recommendation]()) { result, article in
			let aliases = ReaderArticleIdentity.aliases(id: article.id, readerID: article.readerId)
			guard seenAliases.isDisjoint(with: aliases) else {
				return
			}
			result.append(article)
			seenAliases.formUnion(aliases)
		}
	}

	func articleTarget(
		for direction: ReaderBoundaryNavigationDirection,
		from current: Recommendation?,
	) -> Recommendation? {
		guard let current else {
			return nil
		}
		let displayedArticles = navigationArticles(including: current)
		guard let currentIndex = displayedArticles.firstIndex(where: { articlesMatch($0, current) }),
			let targetIndex = ReaderBoundaryNavigation.targetIndex(
				currentIndex: currentIndex,
				count: displayedArticles.count,
				direction: direction,
			),
			displayedArticles.indices.contains(targetIndex) else {
			return nil
		}
		return displayedArticles[targetIndex]
	}

	private var articleNavigationArticles: [Recommendation] {
		activeSearchScope == nil ? inPresentedOrder(articles) : displayedSearchResults
	}

	/// The selected list's stories in the order its page draws them.
	private func inPresentedOrder(_ articles: [Recommendation]) -> [Recommendation] {
		guard let presentedArticleOrder, presentedArticleOrder.collectionID == selectedNavigationID else {
			return articles
		}
		return presentedArticleOrder.ordering(articles)
	}

	func setPresentedArticleOrder(_ order: ReaderPresentedArticleOrder?) {
		guard presentedArticleOrder != order else { return }
		presentedArticleOrder = order
	}

	/// Unread/Read filters drop the open story from the visible list as soon as
	/// it is marked read (the default When Opened behavior). Keep that story as
	/// the navigation origin so next/previous still reach the adjacent visible row.
	private func navigationArticles(including current: Recommendation) -> [Recommendation] {
		let visible = articleNavigationArticles
		if visible.contains(where: { articlesMatch($0, current) }) {
			return visible
		}

		let ordering: [Recommendation]
		if let detachedSelectedArticle,
			articlesMatch(detachedSelectedArticle, current),
			detachedSelectedArticleOrdering.isEmpty == false {
			ordering = detachedSelectedArticleOrdering
		} else if activeSearchScope != nil {
			// Search results span the library, while the open collection cache may
			// contain only the current story. Keep the unfiltered search ordering as
			// the source of truth before applying the active read/unread filter.
			ordering = searchResults
		} else {
			ordering = inPresentedOrder(articleCache[selectedNavigationID] ?? [])
		}
		guard let orderingIndex = ordering.firstIndex(where: { articlesMatch($0, current) }) else {
			return visible + [current]
		}

		let visibleLookup = ReaderArticleLookup(visible)
		let insertionIndex = ordering.prefix(orderingIndex).reduce(0) { count, candidate in
			count + (visibleLookup.firstIndex(matching: candidate) != nil ? 1 : 0)
		}
		var ordered = visible
		ordered.insert(current, at: min(insertionIndex, ordered.count))
		return ordered
	}

	func article(withId id: String) -> Recommendation? {
		if let article = editorialArticles[id] { return article }
		if let current = articles.first(where: { $0.id == id || $0.readerId == id }) {
			return current
		}
		for cachedArticles in articleCache.values {
			if let article = cachedArticles.first(where: { $0.id == id || $0.readerId == id }) {
				return article
			}
		}
		if let result = searchResults.first(where: { $0.id == id || $0.readerId == id }) {
			return result
		}
		return nil
	}

	@discardableResult
	func searchArticles(
		query: String,
		scope: ReaderSearchScope,
		in collection: ReaderNavigationItem,
	) async -> ReaderArticleSearchOutcome {
		let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
		guard trimmed.isEmpty == false, let accountID = session?.storageIdentity else {
			clearArticleSearch()
			return .cancelled
		}

		let searchID = UUID()
		keptSearchArticles.reset()
		activeSearchID = searchID
		activeSearchScope = scope
		activeSearchCollectionID = collection.id
		isSearchingArticles = true
		if selectedNavigationID == collection.id {
			errorMessage = nil
		}
		defer {
			if activeSearchID == searchID { isSearchingArticles = false }
		}
		do {
			if scope == .collection {
				await persistPrewarmedCollectionIfNeeded(collection)
				try Task.checkCancellation()
				guard activeSearchID == searchID, session?.storageIdentity == accountID else {
					return .cancelled
				}
			}
			let results = try await offlineStore.searchArticles(
				query: trimmed,
				collectionID: scope == .collection ? collection.id : nil,
				accountID: accountID,
				limit: 200,
			)
			try Task.checkCancellation()
			guard activeSearchID == searchID else { return .cancelled }
			searchResults = sortOrder.sorted(results, feeds: articleFeedDirectory)
			return .completed
		} catch let error where isCancellation(error) {
			return .cancelled
		} catch {
			guard activeSearchID == searchID else { return .cancelled }
			errorMessage = error.localizedDescription
			return .failed
		}
	}

	func clearArticleSearch() {
		let hadActiveSearch = activeSearchID != nil
		keptSearchArticles.reset()
		activeSearchID = nil
		activeSearchScope = nil
		activeSearchCollectionID = nil
		searchResults = []
		isSearchingArticles = false
		if hadActiveSearch {
			errorMessage = nil
		}
	}

	func collectionStatusText(for collection: ReaderNavigationItem) -> String {
		guard let freshness = collectionFreshness[collection.id] else {
			return isOffline ? "Cached · not yet updated" : "Not yet updated"
		}
		let age = freshness.updatedAt.formatted(.relative(presentation: .named, unitsStyle: .wide))
		guard freshness.isCached || isOffline else { return "Live · updated \(age)" }
		// Cached rows after a failed sync are not just old: say so, or a broken
		// sync reads like a quiet feed.
		let source = offlineLibraryStatus == .syncFailed || offlineLibraryStatus == .needsRepair
			? "Sync failed"
			: "Cached"
		return "\(source) · updated \(age)"
	}

	@discardableResult
	func selectNextUnread(after article: Recommendation) -> Recommendation? {
		var seen = Set<String>()
		let ordered = articleCache.values
			.flatMap { $0 }
			.filter { seen.insert($0.readerId).inserted }
			.sorted {
				if $0.receivedAt != $1.receivedAt { return $0.receivedAt > $1.receivedAt }
				return $0.readerId < $1.readerId
			}
		guard ordered.isEmpty == false else { return nil }
		let currentIndex = ordered.firstIndex(where: { articlesMatch($0, article) }) ?? -1
		let following = ordered.dropFirst(currentIndex + 1)
		let earlier = ordered.prefix(max(currentIndex + 1, 0))
		let next = following.first(where: { $0.isRead == false })
			?? earlier.first(where: { $0.isRead == false && articlesMatch($0, article) == false })
		guard let next else { return nil }
		selectedArticleID = next.id
		selectedArticleIDs[selectedNavigationID] = next.id
		preferredCompactColumn = .detail
		scheduleRestorationSave()
		return next
	}

	func recordExplicitOpen(for article: Recommendation) async {
		guard let context = accountContext(), Task.isCancelled == false else { return }
		sentScrollThresholds[article.id] = []
		await send(EngagementEvent(itemId: article.id, type: .explicitOpen))
		guard isCurrentAccountOperation(context), Task.isCancelled == false else { return }
		// Opening a saved item never archives it; reaching its end does.
		if readerTypography.markReadBehavior == .onOpen, !article.isRead, article.isSaved == false {
			await setRead(article, read: true)
		}
	}

	// A monitor may still be awaiting its analytics request when a citation
	// covers the reader. Stop now and prevent its defer from stopping a new session.
	func pauseActiveReading(for articleID: String, at date: Date = .now) {
		readingMonitorIDs[articleID] = nil
		reportRemainingReading(itemId: articleID, at: date)
	}

	func monitorActiveReading(
		for articleId: String,
		interval: Duration = .seconds(15),
		minimumActiveDuration: TimeInterval = 10,
		maximumIntervals: Int? = nil,
		now: () -> Date = { .now },
	) async {
		guard let apiClient, let context = accountContext(for: apiClient),
			Task.isCancelled == false,
			engagement.resume(itemId: articleId, at: now()) else {
			return
		}
		let monitorID = UUID()
		readingMonitorIDs[articleId] = monitorID
		defer {
			// Reading stopped: the reader closed, another article took over, or
			// the scene left `.active`. Send what the polling below has not
			// reported yet, however this task ended.
			if isCurrentAccountOperation(context), readingMonitorIDs[articleId] == monitorID {
				readingMonitorIDs[articleId] = nil
				reportRemainingReading(itemId: articleId, at: now())
			}
		}
		guard maximumIntervals != 0 else { return }

		do {
			var completedIntervals = 0
			while !Task.isCancelled {
				try await Task.sleep(for: interval)
				try Task.checkCancellation()
				guard isCurrentAccountOperation(context) else { return }
				if let event = engagement.activeReadingDeltaEvent(
					itemId: articleId,
					at: now(),
					minimumDuration: minimumActiveDuration,
				) {
					// On its own task, like the final report: the delta is already
					// taken, so a reader closing mid-request must not cancel it.
					await startSilentAnalyticsSend { apiClient in
						try await apiClient.sendEngagement([event])
					}?.value
					guard isCurrentAccountOperation(context) else { return }
				}
				completedIntervals += 1
				if let maximumIntervals, completedIntervals >= maximumIntervals {
					return
				}
			}
		} catch {
			return
		}
	}

	/// Stops the article's reading clock and sends the exact active time the
	/// polling loop has not reported yet, as one more `active_reading` event.
	/// The request runs on its own task, so a cancelled monitor cannot lose it.
	private func reportRemainingReading(itemId: String, at date: Date) {
		guard let event = engagement.stopReading(
			itemId: itemId,
			at: date,
			minimumDuration: Self.minimumFinalReadingDuration,
		) else { return }
		startSilentAnalyticsSend { apiClient in
			try await apiClient.sendEngagement([event])
		}
	}

	/// The scene left `.active`. Cheap enough for a scene-phase callback: it
	/// only stops clocks and starts requests.
	private func reportRemainingReadingForActiveArticles(at date: Date) {
		for itemId in engagement.activeItemIDs {
			reportRemainingReading(itemId: itemId, at: date)
		}
	}

	// MARK: - Reading log

	/// Buffers impressions for the reading log. They go out in batches: at
	/// `readingLogFlushThreshold`, about every `flushInterval` while any are
	/// waiting, when a list session ends, and when the scene is backgrounded.
	/// `rows` names the kind of row that showed each story, where the list has
	/// more than one (see `ReadingLogMetadata.row`).
	func recordImpressions(
		_ impressions: [ImpressionTracker.Impression],
		in list: ReadingLogList,
		rows: [String: String] = [:],
		sections: [String: String] = [:],
		flushInterval: Duration = ReaderAppModel.readingLogFlushInterval,
	) {
		guard impressions.isEmpty == false, apiClient != nil else { return }
		let forYouArticles = list.view == ReaderSection.forYou.apiValue
			? articleCache[ReaderSection.forYou.rawValue] ?? []
			: []
		for impression in impressions {
			let recommendation = forYouArticles.first { $0.id == impression.itemId }
			let metadata = ReadingLogMetadata(
				score: recommendation?.score,
				exploring: recommendation?.discovery?.exploring,
				stream: list.stream,
				row: rows[impression.itemId],
				section: sections[impression.itemId],
			)
			readingLogBuffer.append(ReadingLogEvent(
				itemId: impression.itemId,
				view: list.view,
				position: impression.position,
				sessionId: impression.sessionId,
				occurredAt: impression.occurredAt,
				metadata: metadata.isEmpty ? nil : metadata,
			))
		}
		if readingLogBuffer.count >= Self.readingLogFlushThreshold {
			flushReadingLog()
		} else if readingLogFlushTimer == nil {
			readingLogFlushTimer = Task { [weak self] in
				do { try await Task.sleep(for: flushInterval) } catch { return }
				// Cancelled after the sleep ended: a newer timer may be in place.
				guard Task.isCancelled == false else { return }
				self?.readingLogFlushTimer = nil
				self?.flushReadingLog()
			}
		}
	}

	/// Sends everything buffered in one request (several only past the
	/// server's 200-event limit). A failed request is dropped, not retried.
	func flushReadingLog() {
		readingLogFlushTimer?.cancel()
		readingLogFlushTimer = nil
		guard readingLogBuffer.isEmpty == false else { return }
		let events = readingLogBuffer
		readingLogBuffer.removeAll(keepingCapacity: true)
		startSilentAnalyticsSend { apiClient in
			var remaining = events[...]
			while remaining.isEmpty == false {
				let batch = remaining.prefix(Self.readingLogMaximumBatchSize)
				remaining = remaining.dropFirst(batch.count)
				try await apiClient.sendReadingLog(Array(batch))
			}
		}
	}

	/// Waits for the reading-log timer and every request it or a finished
	/// read started. Tests use this; the app never needs the result.
	func waitForReadingAnalytics() async {
		await readingLogFlushTimer?.value
		await waitForSilentAnalyticsSends()
	}

	private func waitForSilentAnalyticsSends() async {
		// Each send removes itself before it finishes.
		while let send = silentAnalyticsSends.values.first {
			await send.value
		}
	}

	/// The background flush's wait. Analytics are best effort: a request
	/// hanging on a bad network must not hold the flush open, because the
	/// next backgrounding skips its own flush while this one is running.
	private func waitForSilentAnalyticsSends(atMost limit: Duration) async {
		let clock = ContinuousClock()
		let deadline = clock.now.advanced(by: limit)
		while silentAnalyticsSends.isEmpty == false, clock.now < deadline, Task.isCancelled == false {
			try? await Task.sleep(for: .milliseconds(20))
		}
	}

	/// Runs an analytics request that must never surface: no `errorMessage`,
	/// no banner, no retry. It keeps the client of the account that produced
	/// the events, so it cannot post them to another account.
	@discardableResult
	private func startSilentAnalyticsSend(
		_ operation: @escaping @MainActor (PigeonAPIClient) async throws -> Void,
	) -> Task<Void, Never>? {
		guard let apiClient else { return nil }
		let id = UUID()
		let send = Task { [weak self] in
			try? await operation(apiClient)
			self?.silentAnalyticsSends[id] = nil
		}
		silentAnalyticsSends[id] = send
		return send
	}

	private func resetReadingLogForAccountChange() {
		readingMonitorIDs = [:]
		readingLogFlushTimer?.cancel()
		readingLogFlushTimer = nil
		readingLogBuffer = []
	}

	/// Feed stories follow the mark-read setting. A saved text item is archived
	/// when its end is reached, unless marking is manual; saved videos and
	/// items still being extracted are archived only by hand.
	nonisolated static func shouldMarkReadAfterScrolling(
		_ article: Recommendation,
		depth: Double,
		behavior: ReaderMarkReadBehavior,
	) -> Bool {
		guard article.isSaved else {
			return behavior == .onScroll && depth >= 0.6
		}
		return behavior != .manually
			&& depth >= 0.97
			&& article.isSavedVideo == false
			&& article.hasReadableHTML
	}

	@discardableResult
	/// `canScroll` is false when the whole article fits on screen: a saved item
	/// is archived only when its end is reached by scrolling, never on open.
	func recordScrollDepth(itemId: String, depth: Double, canScroll: Bool = true) -> Task<Void, Never>? {
		guard let context = accountContext(), Task.isCancelled == false else { return nil }
		let articleToMarkRead: Recommendation?
		if let article = article(withId: itemId),
			article.isRead == false,
			Self.shouldMarkReadAfterScrolling(article, depth: depth, behavior: readerTypography.markReadBehavior),
			article.isSaved == false || canScroll,
			scrollReadTriggered.insert(itemId).inserted
		{
			articleToMarkRead = article
		} else {
			articleToMarkRead = nil
		}

		let event: EngagementEvent?
		if let threshold = engagement.updateScrollDepth(itemId: itemId, depth: depth),
			threshold > 0,
			sentScrollThresholds[itemId, default: []].insert(threshold).inserted {
			event = EngagementEvent(itemId: itemId, type: .scrollDepth, value: depth, scrollDepth: depth)
		} else {
			event = nil
		}

		guard articleToMarkRead != nil || event != nil else { return nil }
		return Task { @MainActor [weak self] in
			guard let self, self.isCurrentAccountOperation(context), Task.isCancelled == false else { return }
			if let articleToMarkRead {
				await self.setRead(articleToMarkRead, read: true)
				guard self.isCurrentAccountOperation(context), Task.isCancelled == false else { return }
				if self.article(withId: itemId)?.isRead == false {
					self.forgetScrollRead(for: articleToMarkRead)
				}
			}
			if let event {
				await self.send(event, reportErrors: false)
			}
		}
	}

	func recordOutboundClick(itemId: String, destinationHost: String) async {
		guard let apiClient else {
			return
		}
		do {
			try await apiClient.sendEngagement([
				EngagementEvent(itemId: itemId, type: .outboundLink, destinationHost: destinationHost),
			])
		} catch {
			// Open Original and in-article links already left the reader.
			// A failed analytics POST must not become the session error banner.
			return
		}
	}

	func setRead(
		_ article: Recommendation,
		read: Bool,
		animation: Animation? = nil,
		offersUndo: Bool = false,
	) async {
		await optimisticallyUpdateState(
			article: article,
			value: read,
			mutationName: "read",
			keyPath: \.isRead,
			animation: animation,
			offersUndo: offersUndo,
		)
	}

	/// `order` is the order the reader sees when it is not the collection's
	/// own (the Cards look draws cards, whatever the sort). When it shows a
	/// story more than once, `position` is the copy the menu was opened on.
	func markStoriesAboveAsRead(
		_ article: Recommendation,
		in collection: ReaderNavigationItem,
		order: [Recommendation]? = nil,
		at position: Int? = nil,
	) async {
		await markStoriesAsRead(.above, around: article, in: collection, order: order, at: position)
	}

	func markStoriesBelowAsRead(
		_ article: Recommendation,
		in collection: ReaderNavigationItem,
		order: [Recommendation]? = nil,
		at position: Int? = nil,
	) async {
		await markStoriesAsRead(.below, around: article, in: collection, order: order, at: position)
	}

	func canMarkAllStoriesAsRead(in collection: ReaderNavigationItem) -> Bool {
		guard markingAllReadCollectionID == nil else { return false }
		let collection = navigation.item(withID: collection.id) ?? collection
		let isUnsearchedRealCollection =
			(collection.kind == .folder || collection.kind == .feed)
			&& (activeSearchScope == nil || activeSearchCollectionID != collection.id)
			&& articleFilter(for: collection.id) != .read
			&& hasActiveTimeBoxFilter == false
		if isUnsearchedRealCollection {
			if collection.unreadCount > 0 {
				return true
			}
			if collection.kind == .folder,
				navigation.children(of: collection.id).contains(where: { $0.unreadCount > 0 }) {
				return true
			}
		}
		return markReadOrderArticles(in: collection).contains { $0.isRead == false }
	}

	func markAllStoriesAsRead(in collection: ReaderNavigationItem) async {
		guard activeMarkAllReadID == nil, Task.isCancelled == false else { return }
		let operationID = UUID()
		activeMarkAllReadID = operationID
		markingAllReadCollectionID = collection.id
		defer {
			// An old account's completion must not clear a newer action's feedback.
			if activeMarkAllReadID == operationID {
				activeMarkAllReadID = nil
				markingAllReadCollectionID = nil
			}
		}
		if (collection.kind == .folder || collection.kind == .feed),
			activeSearchScope == nil || activeSearchCollectionID != collection.id,
			articleFilter(for: collection.id) != .read,
			hasActiveTimeBoxFilter == false,
			let context = currentOperationContext() {
			let actionTime = Date.now
			guard let plan = await completeMarkAllTargets(
				in: collection,
				actionTime: actionTime,
				context: context,
			), isCurrentOperation(context), Task.isCancelled == false else {
				return
			}
			reconcileMarkAllNavigationCounts(
				in: collection,
				feedItems: plan.feedItems,
				completeArticles: plan.completeArticles,
			)
			// Persist the corrected navigation even when the complete stream is empty
			// and there are no cached article rows to repair.
			await persistCollections(plan.reconciledCollections)
			guard Task.isCancelled == false, isCurrentOperation(context) else { return }
			await markArticlesAsRead(
				plan.targets,
				in: collection,
				scope: .all,
				undoTitle: "Mark All as Read",
			)
			return
		}

		await markArticlesAsRead(
			markReadOrderArticles(in: collection).filter { $0.isRead == false },
			in: collection,
			scope: .all,
			undoTitle: "Mark All as Read",
		)
	}

	private func currentOperationContext() -> OperationContext? {
		guard let session else { return nil }
		return OperationContext(
			accountID: session.storageIdentity,
			generation: libraryGeneration,
			preparationID: activeOfflinePreparationID,
		)
	}

	/// Return every unread story that belongs to a real feed/folder before the
	/// durable read mutation is committed. The visible collection is often only
	/// the first page, so the canonical cache is searched across every cached
	/// collection before a complete stream walk is used as a fallback.
	private func completeMarkAllTargets(
		in collection: ReaderNavigationItem,
		actionTime: Date,
		context: OperationContext,
	) async -> MarkAllTargetPlan? {
		// Callers can hold the item from before a navigation refresh. Resolve the
		// current item so coverage uses the latest authoritative unread totals.
		let effectiveCollection = navigation.item(withID: collection.id) ?? collection
		let feedItems = effectiveCollection.kind == .folder
			? navigation.children(of: effectiveCollection.id)
			: [effectiveCollection]
		let initialReadState = markAllInMemoryReadState()

		var snapshot: CachedLibrarySnapshot?
		var canTrustCachedCollections = true
		do {
			guard let accountID = session?.storageIdentity else { return nil }
			snapshot = try await offlineStore.loadSnapshot(accountID: accountID)
		} catch {
			// A disk read failure cannot authorize a cache-only bulk action. If the
			// network is available, the complete stream fallback below can still
			// establish a safe target set.
			canTrustCachedCollections = false
		}
		guard isCurrentOperation(context) else { return nil }

		let cachedCandidates = markAllCachedCandidates(
			in: effectiveCollection,
			feedItems: feedItems,
			snapshot: snapshot,
		)
		let initialCachedResolution: MarkAllReadIntentResolution
		do {
			initialCachedResolution = try await resolveMarkAllReadIntent(
				for: cachedCandidates,
				accountID: context.accountID,
				actionTime: actionTime,
				baselineReadState: initialReadState,
			)
		} catch let error where isCancellation(error) {
			return nil
		} catch {
			guard isCurrentOperation(context) else { return nil }
			errorMessage = error.localizedDescription
			return nil
		}
		guard isCurrentOperation(context) else { return nil }
		// A refresh can publish a new local article while the outbox lookup above
		// is suspended. Re-read the candidate set before deciding that cache
		// coverage is complete, so that arrival is preserved by this action.
		let latestCachedCandidates = markAllCachedCandidates(
			in: effectiveCollection,
			feedItems: feedItems,
			snapshot: snapshot,
		)
		let cachedResolution: MarkAllReadIntentResolution
		if markAllIdentitySet(for: latestCachedCandidates) == markAllIdentitySet(for: cachedCandidates),
			markAllInMemoryReadState() == initialReadState {
			cachedResolution = initialCachedResolution
		} else {
			do {
				cachedResolution = try await resolveMarkAllReadIntent(
					for: latestCachedCandidates,
					accountID: context.accountID,
					actionTime: actionTime,
					baselineReadState: initialReadState,
				)
			} catch let error where isCancellation(error) {
				return nil
			} catch {
				guard isCurrentOperation(context) else { return nil }
				errorMessage = error.localizedDescription
				return nil
			}
		}
		guard isCurrentOperation(context) else { return nil }
		if canTrustCachedCollections,
			markAllCountsAreCovered(by: cachedResolution.articles, in: effectiveCollection, feedItems: feedItems) {
			mergeMarkAllSnapshotArticlesIntoCache(
				snapshot,
				in: effectiveCollection,
				feedItems: feedItems,
			)
			return makeMarkAllTargetPlan(
				from: cachedResolution,
				actionTime: actionTime,
				feedItems: feedItems,
				reconciledCollections: [],
			)
		}

		guard let apiClient else {
			return nil
		}
		do {
			let serverUnread = try await fetchAllUnreadMarkAllTargets(
				in: effectiveCollection,
				feedItems: feedItems,
				cachedRecommendations: cachedCandidates,
				apiClient: apiClient,
				context: context,
			)
			guard isCurrentOperation(context) else { return nil }
			let serverResolution = try await resolveMarkAllReadIntent(
				for: serverUnread,
				accountID: context.accountID,
				actionTime: actionTime,
				baselineReadState: initialReadState,
				serverMembershipAuthoritative: true,
			)
			guard isCurrentOperation(context) else { return nil }
			let latestCandidates = markAllCachedCandidates(
				in: effectiveCollection,
				feedItems: feedItems,
				snapshot: snapshot,
			)
			// Resolve the final cache state after pagination unconditionally. The
			// identity set can be unchanged while a concurrent read toggle changes an
			// existing row that the server stream omitted.
			let latestResolution = try await resolveMarkAllReadIntent(
				for: latestCandidates,
				accountID: context.accountID,
				actionTime: actionTime,
				baselineReadState: initialReadState,
			)
			guard isCurrentOperation(context) else { return nil }
			let serverIdentities = Set(serverResolution.articles.flatMap { markAllIdentityKeys(for: $0) })
			let protectedReadIDs = serverResolution.pendingReadIDs
				.union(serverResolution.protectedReadIDs)
				.union(latestResolution.pendingReadIDs)
				.union(latestResolution.protectedReadIDs)
			let staleCachedArticles = latestResolution.articles.filter { article in
				article.isRead == false
					&& article.receivedAt <= actionTime
					&& markAllIdentityKeys(for: article).isDisjoint(with: serverIdentities)
					&& markAllIdentityKeys(for: article).isDisjoint(with: protectedReadIDs)
			}
			let preservedLocalArticles = latestResolution.articles.filter { article in
				let identities = markAllIdentityKeys(for: article)
				return identities.isDisjoint(with: serverIdentities)
					&& (article.receivedAt > actionTime || identities.isDisjoint(with: protectedReadIDs) == false)
			}
			let completeResolution = MarkAllReadIntentResolution(
				articles: deduplicatedMarkAllTargets(serverResolution.articles + preservedLocalArticles),
				pendingReadIDs: serverResolution.pendingReadIDs.union(latestResolution.pendingReadIDs),
				protectedReadIDs: protectedReadIDs,
			)
			let reconciledCollections = reconcileMarkAllCachedReadState(
				for: staleCachedArticles,
				snapshot: snapshot,
			)
			mergeMarkAllSnapshotArticlesIntoCache(
				snapshot,
				in: effectiveCollection,
				feedItems: feedItems,
			)
			return makeMarkAllTargetPlan(
				from: completeResolution,
				actionTime: actionTime,
				feedItems: feedItems,
				reconciledCollections: reconciledCollections,
			)
		} catch let error where isCancellation(error) {
			return nil
		} catch {
			guard isCurrentOperation(context) else { return nil }
			errorMessage = error.localizedDescription
			return nil
		}
	}

	private func makeMarkAllTargetPlan(
		from resolution: MarkAllReadIntentResolution,
		actionTime: Date,
		feedItems: [ReaderNavigationItem],
		reconciledCollections: Set<String>,
	) -> MarkAllTargetPlan {
		let protectedReadIDs = resolution.pendingReadIDs.union(resolution.protectedReadIDs)
		let targets = resolution.articles.filter { article in
			article.isRead == false
				&& article.receivedAt <= actionTime
				&& markAllIdentityKeys(for: article).isDisjoint(with: protectedReadIDs)
		}
		return MarkAllTargetPlan(
			targets: targets,
			completeArticles: resolution.articles,
			feedItems: feedItems,
			reconciledCollections: reconciledCollections,
		)
	}

	private func resolveMarkAllReadIntent(
		for articles: [Recommendation],
		accountID: String,
		actionTime: Date,
		baselineReadState: [String: Bool]? = nil,
		serverMembershipAuthoritative: Bool = false,
	) async throws -> MarkAllReadIntentResolution {
		let pending = try await offlineStore.pendingMutations(accountID: accountID, limit: Int.max)
		// Read the cache after the async outbox lookup. A read that completes while
		// discovery is in flight must be reflected even if replay removes its queue
		// row before this resolution resumes.
		let inMemoryReadState = markAllInMemoryReadState()
		var adjusted = articles
		var pendingReadIDs = Set<String>()
		var protectedReadIDs = Set<String>()
		for index in adjusted.indices {
			let identities = markAllIdentityKeys(for: adjusted[index]).sorted()
			guard let readState = identities.compactMap({ inMemoryReadState[$0] }).first else {
				continue
			}
			let currentStateChanged = markAllCurrentStateOverridesServer(
				identities: identities,
				currentReadState: readState,
				baselineReadState: baselineReadState,
			)
			if serverMembershipAuthoritative == false || currentStateChanged {
				adjusted[index].isRead = readState
			}
			if currentStateChanged {
				protectedReadIDs.formUnion(identities)
			}
		}
		for action in pending {
			let mutation = action.mutation
			guard mutation.kind == .setRead || mutation.kind == .setReadBatch,
				mutation.value != nil else {
				continue
			}
			let mutationIDs = Set(mutation.itemIds.map(Self.normalizedQueuedMutationItemID))
			let shouldPreserve = action.createdAt >= actionTime
			if shouldPreserve {
				pendingReadIDs.formUnion(mutationIDs)
			}
			for index in adjusted.indices {
				guard markAllIdentityKeys(for: adjusted[index]).contains(where: mutationIDs.contains) else {
					continue
				}
				adjusted[index].isRead = mutation.value ?? adjusted[index].isRead
			}
		}
		return MarkAllReadIntentResolution(
			articles: adjusted,
			pendingReadIDs: pendingReadIDs,
			protectedReadIDs: protectedReadIDs,
		)
	}

	private func markAllCurrentStateOverridesServer(
		identities: [String],
		currentReadState: Bool,
		baselineReadState: [String: Bool]?,
	) -> Bool {
		guard let baselineReadState else { return false }
		let baselineStates = identities.compactMap { baselineReadState[$0] }
		return baselineStates.contains { $0 != currentReadState }
	}

	private func markAllInMemoryReadState() -> [String: Bool] {
		var readState: [String: Bool] = [:]
		if let detachedSelectedArticle {
			for identity in markAllIdentityKeys(for: detachedSelectedArticle) {
				readState[identity] = detachedSelectedArticle.isRead
			}
		}
		for collectionID in articleCache.keys.sorted() {
			for article in articleCache[collectionID] ?? [] {
				for identity in markAllIdentityKeys(for: article) where readState[identity] == nil {
					readState[identity] = article.isRead
				}
			}
		}
		return readState
	}

	private func markAllCachedCandidates(
		in collection: ReaderNavigationItem,
		feedItems: [ReaderNavigationItem],
		snapshot: CachedLibrarySnapshot?,
	) -> [Recommendation] {
		let directCollectionIDs = Set([collection.id] + feedItems.map(\.id))
		let feedIdentifiers = markAllFeedIdentifiers(for: feedItems)
		var candidates: [Recommendation] = []

		for collectionID in articleCache.keys.sorted() {
			guard let cachedArticles = articleCache[collectionID] else { continue }
			for article in cachedArticles {
				if directCollectionIDs.contains(collectionID) || feedIdentifiers.contains(article.feedKey) {
					candidates.append(article)
				}
			}
		}
		if let snapshot {
			for collectionID in snapshot.articlesByCollection.keys.sorted() {
				guard let cachedArticles = snapshot.articlesByCollection[collectionID] else { continue }
				for article in cachedArticles {
					if directCollectionIDs.contains(collectionID) || feedIdentifiers.contains(article.feedKey) {
						candidates.append(article)
					}
				}
			}
		}
		return deduplicatedMarkAllTargets(candidates)
	}

	private func mergeMarkAllSnapshotArticlesIntoCache(
		_ snapshot: CachedLibrarySnapshot?,
		in collection: ReaderNavigationItem,
		feedItems: [ReaderNavigationItem],
	) {
		guard let snapshot else { return }
		let directCollectionIDs = Set([collection.id] + feedItems.map(\.id))
		let feedIdentifiers = markAllFeedIdentifiers(for: feedItems)
		for collectionID in snapshot.articlesByCollection.keys.sorted() {
			guard let snapshotArticles = snapshot.articlesByCollection[collectionID] else { continue }
			guard snapshotArticles.contains(where: {
				directCollectionIDs.contains(collectionID) || feedIdentifiers.contains($0.feedKey)
			}) else { continue }

			var mergedArticles = articleCache[collectionID] ?? []
			var indexByIdentity: [String: Int] = [:]
			for (index, article) in mergedArticles.enumerated() {
				for identity in markAllIdentityKeys(for: article) {
					indexByIdentity[identity] = index
				}
			}
			// Once this snapshot collection contributes a selected feed's story, merge
			// its complete membership. Saving a target later must not discard unrelated
			// rows that were already persisted in the same canonical collection.
			for article in snapshotArticles {
				let identities = markAllIdentityKeys(for: article)
				guard identities.compactMap({ indexByIdentity[$0] }).isEmpty else { continue }
				let index = mergedArticles.count
				mergedArticles.append(article)
				for identity in identities {
					indexByIdentity[identity] = index
				}
			}
			if articleCache[collectionID] != mergedArticles {
				setArticles(mergedArticles, for: collectionID)
			}
			if streamContinuations[collectionID] == nil,
				seenStreamContinuations[collectionID] == nil,
				let continuation = snapshot.continuationsByCollection[collectionID],
				continuation.isEmpty == false {
				streamContinuations[collectionID] = continuation
				seenStreamContinuations[collectionID] = [continuation]
				resolvedPaginationCollections.insert(collectionID)
			}
		}
	}

	private func markAllIdentitySet(for articles: [Recommendation]) -> Set<String> {
		Set(articles.flatMap { markAllIdentityKeys(for: $0) })
	}

	private func markAllFeedIdentifiers(for feedItems: [ReaderNavigationItem]) -> Set<String> {
		var identifiers = Set<String>()
		for item in feedItems {
			identifiers.insert(item.streamID)
			if let feedKey = item.feedKey, feedKey.isEmpty == false {
				identifiers.insert(feedKey)
			}
			if let subscription = subscriptions.first(where: { $0.id == item.streamID }) {
				identifiers.insert(subscription.feedKey)
			}
		}
		return identifiers
	}

	private func markAllArticleBelongs(
		_ article: Recommendation,
		in collection: ReaderNavigationItem,
		feedItems: [ReaderNavigationItem],
	) -> Bool {
		if feedItems.isEmpty {
			return collection.kind == .folder && article.feedKey == collection.streamID
		}
		let feedIdentifiers = markAllFeedIdentifiers(for: feedItems)
		return feedIdentifiers.contains(article.feedKey)
	}

	private func markAllCountsAreCovered(
		by articles: [Recommendation],
		in collection: ReaderNavigationItem,
		feedItems: [ReaderNavigationItem],
	) -> Bool {
		// Counts can refresh while the snapshot/outbox lookups are suspended.
		// Compare coverage with the current totals, not the caller's older item.
		let requiredCount = navigation.item(withID: collection.id)?.unreadCount ?? collection.unreadCount
		guard articles.count(where: { $0.isRead == false }) >= requiredCount else { return false }
		for feedItem in feedItems {
			let feedCount = articles.count(where: { article in
				article.isRead == false
					&& markAllArticleBelongs(article, in: collection, feedItems: [feedItem])
			})
			let requiredFeedCount = navigation.item(withID: feedItem.id)?.unreadCount ?? feedItem.unreadCount
			guard feedCount >= requiredFeedCount else { return false }
		}
		return true
	}

	private func deduplicatedMarkAllTargets(_ articles: [Recommendation]) -> [Recommendation] {
		var result: [Recommendation] = []
		var indexByIdentity: [String: Int] = [:]
		for article in articles {
			let identities = markAllIdentityKeys(for: article)
			if let index = identities.compactMap({ indexByIdentity[$0] }).first {
				if result[index].isRead, article.isRead == false {
					result[index] = article
				}
				for identity in identities {
					indexByIdentity[identity] = index
				}
				continue
			}
			let index = result.count
			result.append(article)
			for identity in identities {
				indexByIdentity[identity] = index
			}
		}
		return result
	}

	private func markAllIdentityKeys(for article: Recommendation) -> Set<String> {
		Set([
			Self.normalizedQueuedMutationItemID(article.id),
			Self.normalizedQueuedMutationItemID(article.readerId),
		])
	}

	private func reconcileMarkAllNavigationCounts(
		in collection: ReaderNavigationItem,
		feedItems: [ReaderNavigationItem],
		completeArticles: [Recommendation],
	) {
		let unreadArticles = completeArticles.filter { $0.isRead == false }
		var counts: [String: Int] = [:]
		if collection.kind == .folder {
			counts[collection.id] = unreadArticles.count
			for feedItem in feedItems {
				counts[feedItem.id] = unreadArticles.count(where: {
					markAllArticleBelongs($0, in: collection, feedItems: [feedItem])
				})
			}
		} else {
			counts[collection.id] = unreadArticles.count(where: {
				markAllArticleBelongs($0, in: collection, feedItems: [collection])
			})
		}
		navigation = navigation.replacingCounts(counts)
	}

	private func reconcileMarkAllCachedReadState(
		for articles: [Recommendation],
		snapshot: CachedLibrarySnapshot?,
	) -> Set<String> {
		guard articles.isEmpty == false else { return [] }
		let identities = Set(articles.flatMap { markAllIdentityKeys(for: $0) })
		var changedCollections = Set<String>()
		for collectionID in Array(articleCache.keys) {
			guard var cachedArticles = articleCache[collectionID] else { continue }
			var changed = false
			for index in cachedArticles.indices where markAllIdentityKeys(for: cachedArticles[index]).isDisjoint(with: identities) == false {
				guard cachedArticles[index].isRead == false else { continue }
				cachedArticles[index].isRead = true
				changed = true
			}
			if changed {
				articleCache[collectionID] = cachedArticles
				changedCollections.insert(collectionID)
			}
		}
		if let snapshot {
			for collectionID in snapshot.articlesByCollection.keys.sorted() {
				guard let snapshotArticles = snapshot.articlesByCollection[collectionID],
					snapshotArticles.contains(where: {
						markAllIdentityKeys(for: $0).isDisjoint(with: identities) == false
					}) else {
					continue
				}
				var mergedArticles = articleCache[collectionID] ?? []
				var indexByIdentity: [String: Int] = [:]
				for (index, article) in mergedArticles.enumerated() {
					for identity in markAllIdentityKeys(for: article) {
						indexByIdentity[identity] = index
					}
				}
				// Preserve any current page state, while adding snapshot-only rows so a
				// repaired unloaded article survives the next save and reload.
				for article in snapshotArticles {
					let articleIdentities = markAllIdentityKeys(for: article)
					guard articleIdentities.compactMap({ indexByIdentity[$0] }).isEmpty else {
						continue
					}
					let index = mergedArticles.count
					mergedArticles.append(article)
					for identity in articleIdentities {
						indexByIdentity[identity] = index
					}
				}
				var changed = false
				for index in mergedArticles.indices where markAllIdentityKeys(for: mergedArticles[index]).isDisjoint(with: identities) == false {
					guard mergedArticles[index].isRead == false else { continue }
					mergedArticles[index].isRead = true
					changed = true
				}
				if changed {
					articleCache[collectionID] = sortOrder(for: collectionID).sorted(mergedArticles, feeds: articleFeedDirectory)
					changedCollections.insert(collectionID)
				}
			}
		}
		for article in articles {
			updateSearchResults(matching: article) { result in
				result.isRead = true
			}
		}
		return changedCollections
	}

	private func fetchAllUnreadMarkAllTargets(
		in collection: ReaderNavigationItem,
		feedItems: [ReaderNavigationItem],
		cachedRecommendations: [Recommendation],
		apiClient: PigeonAPIClient,
		context: OperationContext,
	) async throws -> [Recommendation] {
		var continuation: String?
		var seenContinuations = Set<String>()
		var allServerUnread: [Recommendation] = []
		var indexByIdentity: [String: Int] = [:]

		while true {
			try Task.checkCancellation()
			guard isCurrentOperation(context) else { throw CancellationError() }
			let page = try await apiClient.recommendationsPage(
				from: collection.streamID,
				excludeTag: "user/-/state/com.google/read",
				continuation: continuation,
				cachedRecommendations: cachedRecommendations + allServerUnread,
			)
			try Task.checkCancellation()
			guard isCurrentOperation(context) else { throw CancellationError() }

			for pageArticle in page.items {
				guard markAllArticleBelongs(pageArticle, in: collection, feedItems: feedItems) else {
					continue
				}
				var unreadArticle = pageArticle
				// The IDs request excluded the read tag. A cached body may carry an
				// older read flag, so the server's membership is authoritative here.
				unreadArticle.isRead = false
				let identities = markAllIdentityKeys(for: unreadArticle)
				if let index = identities.compactMap({ indexByIdentity[$0] }).first {
					for identity in identities {
						indexByIdentity[identity] = index
					}
				} else {
					let index = allServerUnread.count
					allServerUnread.append(unreadArticle)
					for identity in identities {
						indexByIdentity[identity] = index
					}
				}
			}

			guard let nextContinuation = page.continuation else {
				return allServerUnread
			}
			guard seenContinuations.insert(nextContinuation).inserted else {
				throw PigeonError.invalidResponse
			}
			continuation = nextContinuation
		}
	}

	func canMarkStoriesOlderThan(_ date: Date, in collection: ReaderNavigationItem) -> Bool {
		markOlderThanCandidates(in: collection, olderThan: date).isEmpty == false
	}

	func markStoriesOlderThan(_ date: Date, in collection: ReaderNavigationItem) async {
		await markArticlesAsRead(
			markOlderThanCandidates(in: collection, olderThan: date),
			in: collection,
			scope: .older,
			undoTitle: "Mark Older Stories as Read",
		)
	}

	/// Drops rows that left Today or Last 7 Days at local midnight and
	/// refreshes the open one of them.
	@discardableResult
	func handleLocalDayChange(now: Date = .now) async -> Bool {
		let dayStart = ReaderLocalDayBounds.localDay(containing: now).start
		if localDayStart != dayStart { localDayStart = dayStart }
		guard let context = accountContext(), Task.isCancelled == false else { return false }
		let prunedDayWindowIDs = pruneStaleDayWindowStories(now: now)
		if prunedDayWindowIDs.isEmpty == false {
			if prunedDayWindowIDs.contains(selectedCollection.id), selectedCollection.smartSection?.usesDayWindow == true {
				await load(collection: selectedCollection, force: true, now: now)
			}
			guard isCurrentAccountOperation(context), Task.isCancelled == false else { return true }
			// Persist the pruned cache after the selected page has had a
			// chance to render and refresh.
			await persistCollections(prunedDayWindowIDs)
			return true
		}
		await retryFailedInitialCollectionIfNeeded(now: now)
		return false
	}

	private func retryFailedInitialCollectionIfNeeded(now: Date) async {
		guard offlineSynchronizationEnabled,
			let session,
			apiClient != nil,
			preparedOfflineAccountID == session.storageIdentity,
			let collection = navigation.item(withID: selectedNavigationID) ?? temporarilyUnavailableSelectedCollection,
			loadingCollections.contains(collection.id) == false,
			completedInitialLoadCollectionIDs.contains(collection.id) == false else {
			return
		}

		// Foreground reactivation is a bounded recovery trigger for a cold page
		// that failed before it could publish anything. A successful empty page
		// is represented by an empty cached array and therefore does not retry.
		// Recovery belongs to the visible page. It must use this activation's day
		// bounds and remain independent of unrelated replay or full-cache repair.
		await load(collection: collection, force: true, now: now)
	}

	func undoLastBulkRead() async {
		guard let undo = bulkReadUndo else { return }
		bulkReadUndo = nil
		bulkReadUndoTitle = nil
		await updateReadStateForArticles(undo.articles, read: false, scope: .single)
	}

	func setStarred(
		_ article: Recommendation,
		starred: Bool,
		animation: Animation? = nil,
		offersUndo: Bool = false,
	) async {
		await optimisticallyUpdateState(
			article: article,
			value: starred,
			mutationName: "starred",
			keyPath: \.isStarred,
			animation: animation,
			offersUndo: offersUndo,
		)
	}

	func dismissArticleUndo(id: UUID) {
		guard articleUndo?.id == id else { return }
		articleUndo = nil
	}

	func undoArticleAction(id: UUID, animation: Animation? = nil) async {
		guard let undo = articleUndo,
			undo.id == id,
			undo.accountID == session?.storageIdentity else { return }
		articleUndo = nil
		await optimisticallyUpdateState(
			article: undo.article,
			value: undo.previousValue,
			mutationName: undo.field == .read ? "read" : "starred",
			keyPath: undo.field == .read ? \.isRead : \.isStarred,
			animation: animation,
			offersUndo: false,
			expectedValue: undo.appliedValue,
		)
	}

	// Google Reader stream items carry feed/<rowid>. The native ranking and
	// sync endpoints carry the subscription key, including while offline.
	private func recommendationFeedKey(_ identifier: String) -> String {
		guard identifier.hasPrefix("feed/") else { return identifier }
		return feedItems(forStreamID: identifier).compactMap(\.feedKey).first ?? identifier
	}

	func recordPreference(_ type: EngagementEventType, for article: Recommendation) async {
		guard type.isPreference,
			let context = accountContext(), Task.isCancelled == false else { return }
		articleStateGeneration = UUID()
		let feedKey = recommendationFeedKey(article.feedKey)
		let mutation = OfflineMutation(
			kind: .feedback,
			itemIds: [article.readerId],
			feedback: type.rawValue,
			feedId: type == .muteSource ? feedKey : nil,
		)
		guard await enqueueOfflineMutation(mutation), isCurrentAccountOperation(context) else { return }
		if type.excludesRecommendation {
			nextPendingArticleStateRevision += 1
			for alias in ReaderArticleIdentity.aliases(id: article.id, readerID: article.readerId) {
				localRecommendationRejectionRevisions[alias] = nextPendingArticleStateRevision
			}
			if type == .muteSource {
				localRecommendationRejectionRevisions["feed:" + feedKey] = nextPendingArticleStateRevision
			}
		}
		guard type.excludesRecommendation, articleCache[ReaderSection.forYou.rawValue] != nil else {
			await replayPendingMutations()
			return
		}

		let forYouID = ReaderSection.forYou.rawValue
		let previousItems = articleCache[forYouID] ?? []
		let removed = previousItems.filter {
			articlesMatch($0, article) || (type == .muteSource && recommendationFeedKey($0.feedKey) == feedKey)
		}
		let removedIDs = Set(removed.map(\.id))
		articleCache[forYouID]?.removeAll { removedIDs.contains($0.id) }
		if keptArticles.collectionID == forYouID {
			for item in removed { keptArticles.remove(item) }
		}
		if !removed.isEmpty {
			let remainingUnread = articleCache[forYouID]?.count(where: { $0.isRead == false }) ?? 0
			updateNavigationCount(for: forYouID, to: remainingUnread)
		}
		if let selectedID = selectedArticleIDs[forYouID], removedIDs.contains(selectedID) {
			selectedArticleIDs[forYouID] = nil
			if selectedNavigationID == forYouID {
				selectedArticleID = nil
				preferredCompactColumn = .content
			}
		}
		await persistCollections([forYouID])
		guard isCurrentAccountOperation(context), Task.isCancelled == false else { return }
		await replayPendingMutations()
	}

	/// Stop routing writes into a rebuild that this preparation could not finish.
	/// The store keeps the durable marker and staged rows for the next attempt;
	/// this call only removes the in-process routing entry after ownership is
	/// checked, so a stale preparation cannot abandon a newer rebuild.
	private func abandonFullRebuildIfNeeded(
		accountID: String,
		preparationID: UUID,
		startedAt: Date,
	) async {
		// The store compares the exact stage token, so even an old preparation may
		// clean up its own abandoned stage without affecting a newer one.
		do {
			try await offlineStore.abandonFullRebuild(accountID: accountID, startedAt: startedAt)
		} catch {
			guard isCurrentOfflinePreparation(accountID: accountID, preparationID: preparationID) else {
				return
			}
			if errorMessage == nil {
				errorMessage = error.localizedDescription
			}
		}
	}

	private func hydrateCommittedOfflineSnapshot(
		accountID: String,
		preparationID: UUID,
		preservingCurrentSelection: Bool,
	) async -> UUID? {
		guard isCurrentOfflinePreparation(accountID: accountID, preparationID: preparationID) else {
			return nil
		}
		do {
			let readAtRevision = await settledArticleStateRevision()
			let snapshot = try await offlineStore.loadSnapshot(accountID: accountID)
			guard isCurrentOfflinePreparation(accountID: accountID, preparationID: preparationID) else {
				return nil
			}
			guard await applyCachedSnapshot(
				snapshot,
				readAtRevision: readAtRevision,
				preservingPagination: true,
				preservingCurrentSelection: preservingCurrentSelection,
			) != nil,
				isCurrentOfflinePreparation(accountID: accountID, preparationID: preparationID) else { return nil }
			return libraryGeneration
		} catch let error where isCancellation(error) {
			return nil
		} catch {
			guard isCurrentOfflinePreparation(accountID: accountID, preparationID: preparationID) else {
				return nil
			}
			if errorMessage == nil {
				errorMessage = error.localizedDescription
			}
			return nil
		}
	}

	private func synchronizeIncrementally(
		accountID: String,
		apiClient: PigeonAPIClient,
		preparationID: UUID,
		fullRebuild: Bool,
		catchingUpFrom catchUpCursor: String? = nil,
		dayBounds: ReaderLocalDayBounds,
		preservingCurrentSelection: Bool,
	) async throws -> OfflineSyncResult {
		// A rebuild replays the change log from the start, unless a listing
		// already staged the library and only the changes since its snapshot
		// cursor remain.
		var cursor = fullRebuild ? catchUpCursor : offlineSyncCursor
		let canUseIncrementalReload = fullRebuild == false
			&& cursor != nil
			&& offlineCacheIntegrity.usesWarmIncrementalPath
			&& hasLoadedNavigation
		let preferredLimit = fullRebuild && catchUpCursor == nil ? 50 : 200
		var requestLimit = preferredLimit
		var seenCursors = Set<String>()
		var receivedChanges = false
		var receivedChangesList: [IncrementalSyncChange] = []
		var canUseWarmNavigationAfterReload = false
		while true {
			try Task.checkCancellation()
			guard isCurrentOfflinePreparation(accountID: accountID, preparationID: preparationID) else {
				return OfflineSyncResult(canUseIncrementalReload: false, receivedChanges: receivedChanges)
			}
			let response = try await incrementalSyncWithRetry(
				apiClient: apiClient,
				cursor: cursor,
				initialLimit: requestLimit,
			)
			let page = response.page
			// A smaller page only gets past the heavy stretch that failed. Grow back
			// gradually so the rest of the sync does not crawl at the reduced size.
			requestLimit = min(response.limit * 2, preferredLimit)
			// The server reports a feed change for every RSS refresh, changed or
			// not. Those that repeat the cached feed must not cost a reload of the
			// whole library. Asked before the page is applied.
			let unchangedFeedSequences = (try? await offlineStore.unchangedFeedChangeSequences(
				in: page,
				accountID: accountID,
			)) ?? []
			guard isCurrentOfflinePreparation(accountID: accountID, preparationID: preparationID) else {
				return OfflineSyncResult(canUseIncrementalReload: false, receivedChanges: receivedChanges)
			}
			guard page.cursor.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
				seenCursors.insert(page.cursor).inserted || page.hasMore == false else {
				throw PigeonError.invalidResponse
			}
			try await offlineStore.apply(page, accountID: accountID, dayBounds: dayBounds)
			guard isCurrentOfflinePreparation(accountID: accountID, preparationID: preparationID) else {
				return OfflineSyncResult(canUseIncrementalReload: false, receivedChanges: receivedChanges)
			}
			receivedChanges = receivedChanges || page.changes.isEmpty == false
			receivedChangesList.append(
				contentsOf: page.changes.filter { unchangedFeedSequences.contains($0.sequence) == false },
			)
			cursor = page.cursor
			offlineSyncCursor = page.cursor
			if page.hasMore == false { break }
		}
		guard isCurrentOfflinePreparation(accountID: accountID, preparationID: preparationID) else {
			return OfflineSyncResult(canUseIncrementalReload: false, receivedChanges: receivedChanges)
		}
		let canKeepWarmNavigation = canUseIncrementalReload && receivedChanges == false
		if receivedChanges || fullRebuild || canKeepWarmNavigation == false {
			_ = try? await offlineStore.cleanupReadBodies(accountID: accountID, keepingNewest: 500)
			guard isCurrentOfflinePreparation(accountID: accountID, preparationID: preparationID) else {
				return OfflineSyncResult(canUseIncrementalReload: false, receivedChanges: receivedChanges)
			}
			if receivedChanges {
				await refreshPendingArticleStates(accountID: accountID)
				guard isCurrentOfflinePreparation(accountID: accountID, preparationID: preparationID) else {
					return OfflineSyncResult(canUseIncrementalReload: false, receivedChanges: receivedChanges)
				}
			}
			let reloadScope = fullRebuild
				? IncrementalReloadScope.full
				: incrementalReloadScope(for: receivedChangesList)
			let readAtRevision = await settledArticleStateRevision()
			let snapshot: CachedLibrarySnapshot
			switch reloadScope {
			case .full:
				snapshot = try await offlineStore.loadSnapshot(accountID: accountID)
			case .collections(let collectionIDs):
				snapshot = try await offlineStore.loadSnapshot(
					accountID: accountID,
					collectionIDs: collectionIDs,
				)
			}
			guard isCurrentOfflinePreparation(accountID: accountID, preparationID: preparationID) else {
				return OfflineSyncResult(canUseIncrementalReload: false, receivedChanges: receivedChanges)
			}
			switch reloadScope {
			case .full:
				guard let dayWindowIDsToSave = await applyCachedSnapshot(
					snapshot,
					readAtRevision: readAtRevision,
					preservingPagination: true,
					preservingCurrentSelection: preservingCurrentSelection,
				), isCurrentOfflinePreparation(accountID: accountID, preparationID: preparationID) else {
					return OfflineSyncResult(canUseIncrementalReload: false, receivedChanges: receivedChanges)
				}
				if dayWindowIDsToSave.isEmpty == false {
					await persistCollections(dayWindowIDsToSave)
				}
			case .collections(let collectionIDs):
				mergeCachedSnapshot(snapshot, collectionIDs: collectionIDs)
				canUseWarmNavigationAfterReload = canUseIncrementalReload && collectionIDs.isEmpty == false
			}
		}

		if canKeepWarmNavigation || canUseWarmNavigationAfterReload {
			try await offlineStore.finishWarmSynchronization(
				accountID: accountID,
				at: Date.now,
				dayBounds: dayBounds,
			)
			return OfflineSyncResult(canUseIncrementalReload: true, receivedChanges: receivedChanges)
		}

		try await offlineStore.markDataSynchronizedWithoutNavigation(
			accountID: accountID,
			at: Date.now,
			dayBounds: dayBounds,
		)
		return OfflineSyncResult(canUseIncrementalReload: false, receivedChanges: receivedChanges)
	}

	/// How long a part-listed rebuild may wait to be resumed before the next
	/// attempt starts it over.
	private static let listingRebuildMaxAge: TimeInterval = 24 * 60 * 60

	/// Rebuilds the staged library from the server's unread-first listing:
	/// metadata for unread, starred, saved and recently read articles in a few
	/// requests, each page committed with its continuation so an interrupted
	/// rebuild resumes. Bodies download afterwards. Returns false when the
	/// server has no listing (a Worker older than this app), and the caller
	/// replays the change log instead. A superseded preparation stops early and
	/// leaves the stage for the next one.
	private func rebuildFromLibraryListing(
		accountID: String,
		apiClient: PigeonAPIClient,
		preparationID: UUID,
		resumeContinuation: String?,
		dayBounds: ReaderLocalDayBounds,
	) async throws -> Bool {
		// "" means an earlier attempt finished listing; only promotion remains.
		guard resumeContinuation != "" else { return true }
		var continuation = resumeContinuation
		var requestLimit = Self.libraryListingPageLimit
		var seenContinuations = Set<String>()
		while true {
			try Task.checkCancellation()
			guard isCurrentOfflinePreparation(accountID: accountID, preparationID: preparationID) else { return true }
			let response: (page: LibraryListingPage, limit: Int)
			do {
				response = try await withTransientSyncRetry(initialLimit: requestLimit) { limit in
					try await apiClient.libraryPage(continuation: continuation, limit: limit)
				}
			} catch PigeonError.server(statusCode: 404, _) {
				return false
			}
			requestLimit = min(response.limit * 2, Self.libraryListingPageLimit)
			guard isCurrentOfflinePreparation(accountID: accountID, preparationID: preparationID) else { return true }
			try await offlineStore.applyLibraryListingPage(response.page, accountID: accountID, dayBounds: dayBounds)
			offlineSyncCursor = response.page.snapshotCursor
			guard let next = response.page.continuation else { return true }
			guard seenContinuations.insert(next).inserted else { throw PigeonError.invalidResponse }
			continuation = next
		}
	}

	private static let libraryListingPageLimit = 200

	private func incrementalSyncWithRetry(
		apiClient: PigeonAPIClient,
		cursor: String?,
		initialLimit: Int,
	) async throws -> (page: IncrementalSyncPage, limit: Int) {
		try await withTransientSyncRetry(initialLimit: initialLimit) { limit in
			try await apiClient.incrementalSync(cursor: cursor, limit: limit)
		}
	}

	/// Retries a sync or listing request that hit a transient server failure
	/// (502, 503, Cloudflare 1102) with half the page size each time.
	private func withTransientSyncRetry<Page>(
		initialLimit: Int,
		request: (Int) async throws -> Page,
	) async throws -> (page: Page, limit: Int) {
		var limit = max(1, min(initialLimit, 200))
		let backoffs: [UInt64] = [250_000_000, 500_000_000, 1_000_000_000]
		for attempt in 0...backoffs.count {
			do {
				return (try await request(limit), limit)
			} catch {
				guard attempt < backoffs.count, isTransientOfflineSyncFailure(error) else {
					throw error
				}
				limit = max(1, limit / 2)
				try await offlineSyncDelay(backoffs[attempt])
			}
		}
		throw PigeonError.invalidResponse
	}

	private func isTransientOfflineSyncFailure(_ error: Error) -> Bool {
		if case let PigeonError.server(statusCode, _) = error, [502, 503].contains(statusCode) {
			return true
		}
		return (error as NSError).localizedDescription.lowercased().contains("1102")
	}

	private func shouldRetryInitialCollectionLoad(
		_ error: Error,
		collection: ReaderNavigationItem,
		retryAttempt: Int,
	) -> Bool {
		guard retryAttempt == 0,
			isCancellation(error) == false,
			allArticles(for: collection).isEmpty else {
			return false
		}
		if isTransientInitialCollectionLoadFailure(error) {
			return true
		}
		return false
	}

	private func isTransientInitialCollectionLoadFailure(_ error: Error) -> Bool {
		if isConnectivityFailure(error) {
			return true
		}
		if case let PigeonError.server(statusCode, _) = error, [500, 502, 503, 504].contains(statusCode) {
			return true
		}
		// A transiently malformed or non-HTTP response can happen while the
		// service is restarting. Retry once for a cold page, then expose the
		// final error instead of looping indefinitely.
		if error is DecodingError {
			return true
		}
		if case PigeonError.invalidResponse = error {
			return true
		}
		return false
	}

	private func isStructuralOfflineSyncFailure(_ error: Error) -> Bool {
		if error is OfflineLibraryError || error is DecodingError {
			return true
		}
		if case PigeonError.invalidResponse = error {
			return true
		}
		return false
	}

	private var isReadingOpenArticle: Bool {
		preferredCompactColumn == .detail && selectedArticle != nil
	}

	@discardableResult
	private func preserveOpenArticle(_ article: Recommendation, in collectionID: String) -> Recommendation {
		let kept = articleWithPreservedBody(article)
		replaceCachedMatches(with: kept)
		if articleCache[collectionID]?.contains(where: { articlesMatch($0, kept) }) != true {
			var cached = articleCache[collectionID] ?? []
			cached.append(kept)
			articleCache[collectionID] = sortOrder(for: collectionID).sorted(cached, feeds: articleFeedDirectory)
		}
		return articleCache[collectionID]?.first(where: { articlesMatch($0, kept) }) ?? kept
	}

	/// Snapshot reloads can replace the open row with a body-pruned cache copy.
	/// Keep the complete body the user is currently reading, and take status flags from cache.
	private func articleWithPreservedBody(_ article: Recommendation) -> Recommendation {
		guard let existing = articleCache.values.lazy.flatMap({ $0 }).first(where: { articlesMatch($0, article) }) else {
			return article
		}
		if existing.hasReadableHTML == false, article.hasReadableHTML {
			return existing.replacingBody(html: article.html, text: article.text, isBodyPruned: article.isBodyPruned, isPaywalled: article.isPaywalled)
		}
		return existing
	}

	private func replaceCachedMatches(with article: Recommendation) {
		for (collectionID, articles) in articleCache {
			guard articles.contains(where: { articlesMatch($0, article) }) else { continue }
			articleCache[collectionID] = articles.map { articlesMatch($0, article) ? article : $0 }
		}
	}

	@discardableResult
	private func applyBootstrapSnapshot(_ snapshot: OfflineLibraryBootstrapSnapshot) -> Bool {
		guard let session,
			snapshot.accountID == session.storageIdentity,
			let snapshot = snapshot.normalizedForCurrentLocalDay(),
			snapshot.isStructurallyValid,
			let cachedNavigation = snapshot.navigation else {
			return false
		}
		cancelPrewarmPersistence()

		bootstrapChangedSortOrderIDs.removeAll()
		bootstrapChangedArticleFilterKeys.removeAll()
		bootstrapChangedSidebarFilter = false
		isApplyingRestoration = true
		defer { isApplyingRestoration = false }
		if let preferences = snapshot.preferences, hasAppliedRestorationSettings == false {
			sortOrders = preferences.sortOrders.reduce(into: [:]) { result, pair in
				if let order = ArticleSortOrder(rawValue: pair.value) { result[pair.key] = order }
			}
			articleFilters = preferences.articleFilters.reduce(into: [:]) { result, pair in
				if let filter = ReaderArticleFilter(rawValue: pair.value) {
					result[ArticleFilterKey(sessionIdentity: session.storageIdentity, collectionID: pair.key)] = filter
				}
			}
			sidebarFilter = ReaderSidebarFilter(rawValue: preferences.sidebarFilter) ?? .all
			hasAppliedRestorationSettings = true
		}

		var restoredNavigation = cachedNavigation.items.isEmpty ? .initial : cachedNavigation
		if let preferences = snapshot.preferences {
			restoredNavigation.expandedFolderIDs = preferences.expandedFolderIDs
				.intersection(Set(restoredNavigation.folderItems.map(\.id)))
		}
		navigation = restoredNavigation
		subscriptions = sortedSubscriptions(snapshot.subscriptions)
		articleCache = [:]
		// A bootstrap must never authorize incremental sync or make a partial row
		// count look like a complete collection. Full hydration will establish both.
		hasLoadedNavigation = false
		offlineSyncCursor = nil
		offlineCacheIntegrity = .needsBootstrap
		isShowingBootstrapSnapshot = true
		bootstrapAccountID = snapshot.accountID
		isInitialLibraryLoading = false
		return true
	}

	/// Waits until the store holds every read or star shown on screen, then
	/// returns the ledger revision a library read may start from. Pass it to
	/// `applyCachedSnapshot` with the snapshot read next.
	private func settledArticleStateRevision() async -> Int {
		await articleMutationTask?.value
		return nextPendingArticleStateRevision
	}

	@discardableResult
	/// Nil means ownership or a concurrent mutation invalidated the snapshot;
	/// callers must leave hydration retryable instead of treating it as applied.
	/// Otherwise the Today and Last 7 Days collections this pruned or reset,
	/// which the caller saves.
	private func applyCachedSnapshot(
		_ snapshot: CachedLibrarySnapshot,
		readAtRevision: Int,
		preservingPagination: Bool = false,
		preservingCurrentSelection: Bool = false,
	) async -> Set<String>? {
		guard let context = currentOperationContext(), let accountContext = accountContext() else { return nil }
		// A read or star shows on screen before the store has it. A snapshot read
		// while one is unsettled may predate it and would put the old state back.
		guard unsettledArticleStateKeys.isEmpty else { return nil }
		let initialSortOrders = sortOrders
		let initialCanonicalOrder = canonicalArticleOrder
		// Counted from before the store was read: a change made while the read
		// was under way may be missing from it.
		let mutationRevision = readAtRevision
		while Task.isCancelled == false {
			let capturedSortOrders = sortOrders
			let capturedCanonicalOrder = canonicalArticleOrder
			let ordering = cachedSnapshotOrdering(
				snapshot,
				initialSortOrders: initialSortOrders,
				initialCanonicalOrder: initialCanonicalOrder,
			)
			let prepared = await prepareCachedSnapshot(snapshot.articlesByCollection, ordering)
			guard Task.isCancelled == false,
				isCurrentAccountOperation(accountContext), isCurrentOperation(context),
				nextPendingArticleStateRevision == mutationRevision else { return nil }
			// A user can change sorting while preparation is suspended. Prepare again
			// rather than publishing rows that disagree with their current preference.
			guard capturedSortOrders == sortOrders, capturedCanonicalOrder == canonicalArticleOrder else { continue }
			return applyPreparedCachedSnapshot(
				snapshot,
				preparedArticlesByCollection: prepared,
				ordering: ordering,
				preservingPagination: preservingPagination,
				preservingCurrentSelection: preservingCurrentSelection,
			)
		}
		return nil
	}

	private func cachedSnapshotOrdering(
		_ snapshot: CachedLibrarySnapshot,
		initialSortOrders: [String: ArticleSortOrder],
		initialCanonicalOrder: [String: [String]],
	) -> CachedLibrarySnapshotPreparation.Ordering {
		var effectiveSortOrders = sortOrders
		if let restoration = snapshot.restoration, hasAppliedRestorationSettings == false {
			effectiveSortOrders = restoration.sortOrders.reduce(into: [:]) { result, pair in
				if let order = ArticleSortOrder(rawValue: pair.value) { result[pair.key] = order }
			}
			if isShowingBootstrapSnapshot, bootstrapAccountID == session?.storageIdentity {
				for collectionID in bootstrapChangedSortOrderIDs {
					effectiveSortOrders[collectionID] = sortOrders[collectionID]
				}
			}
		}
		for (collectionID, order) in sortOrders where initialSortOrders[collectionID] != order {
			effectiveSortOrders[collectionID] = order
		}
		var effectiveCanonicalOrder = snapshot.restoration?.canonicalArticleOrder ?? canonicalArticleOrder
		for (collectionID, order) in canonicalArticleOrder where initialCanonicalOrder[collectionID] != order {
			effectiveCanonicalOrder[collectionID] = order
		}
		return CachedLibrarySnapshotPreparation.Ordering(
			sortOrders: effectiveSortOrders,
			canonicalOrder: effectiveCanonicalOrder,
			// The snapshot's navigation becomes current when it is applied.
			feeds: ArticleFeedDirectory(navigationItems: (snapshot.navigation ?? navigation).items),
		)
	}

	@discardableResult
	private func applyPreparedCachedSnapshot(
		_ snapshot: CachedLibrarySnapshot,
		preparedArticlesByCollection: [String: [Recommendation]],
		ordering: CachedLibrarySnapshotPreparation.Ordering,
		preservingPagination: Bool,
		preservingCurrentSelection: Bool,
	) -> Set<String> {
		guard let session else { return [] }
		cancelPrewarmPersistence()
		offlineCacheIntegrity = snapshot.integrity
		offlineSyncCursor = snapshot.cursor
		let openArticle = selectedArticle
		let currentLiveArticles = isSynchronizingOfflineLibrary
			? livePagesDuringOfflineSynchronization.reduce(into: [String: [Recommendation]]()) { result, pair in
				result[pair.key] = articleCache[pair.key] ?? []
			}
			: [:]
		let preserveOpenReader = preferredCompactColumn == .detail
			&& openArticle != nil
		let preserveBootstrapHomeState = isShowingBootstrapSnapshot
			&& bootstrapAccountID == session.storageIdentity
		let preservedNavigationID = selectedNavigationID
		let preservedSelectedArticleIDs = selectedArticleIDs
		let preservedSelectedArticleID = selectedArticleID
		let preservedExpandedFolderIDs = navigation.expandedFolderIDs
		let preservedCollection = navigation.item(withID: preservedNavigationID)
			?? (temporarilyUnavailableSelectedCollection?.id == preservedNavigationID
				? temporarilyUnavailableSelectedCollection
				: nil)
		let dayWindowIDs = Set(ReaderSection.dayWindowSections.map(\.rawValue))
		let trustedDayWindowIDs = trustedDayWindowCollectionIDs(at: .now)

		invalidateCollectionLoads()
		libraryGeneration = UUID()
		if preservingPagination == false {
			resetStreamPagination()
			resolvedPaginationCollections.removeAll()
		}
		// A persisted Today or Last 7 Days continuation has no day-bound
		// metadata. Only reuse it while this live model has already established
		// that the token belongs to the current local day; otherwise a cold
		// restore could send an old-day token with today's request.
		let restorableDayWindowIDs = preservingPagination ? trustedDayWindowIDs : []
		for collectionID in dayWindowIDs.subtracting(restorableDayWindowIDs) {
			resetStreamPagination(for: collectionID)
			resolvedPaginationCollections.remove(collectionID)
		}
		var discardedUntrustedDayWindowIDs = Set<String>()
		isApplyingRestoration = true
		defer { isApplyingRestoration = false }
		if let restoration = snapshot.restoration {
			if hasAppliedRestorationSettings == false {
				let restoredArticleFilters: [ArticleFilterKey: ReaderArticleFilter] = restoration.articleFilters.reduce(into: [:]) { result, pair in
					if let filter = ReaderArticleFilter(rawValue: pair.value) {
						result[ArticleFilterKey(sessionIdentity: session.storageIdentity, collectionID: pair.key)] = filter
					}
				}
				var mergedArticleFilters = restoredArticleFilters
				if preserveBootstrapHomeState {
					for key in bootstrapChangedArticleFilterKeys {
						if let currentFilter = articleFilters[key] {
							mergedArticleFilters[key] = currentFilter
						}
					}
				}
				articleFilters = mergedArticleFilters
				if preserveBootstrapHomeState == false || bootstrapChangedSidebarFilter == false {
					sidebarFilter = ReaderSidebarFilter(rawValue: restoration.sidebarFilter) ?? .all
				}
				restoredReaderModes = restoration.readerModes
				articleScrollOffsets = restoration.articleScrollOffsets
				hasAppliedRestorationSettings = true
			} else if preserveBootstrapHomeState {
				// Bootstrap restores only Home presentation settings. Complete the
				// remaining reader-specific state when the canonical snapshot arrives.
				restoredReaderModes = restoration.readerModes
				articleScrollOffsets = restoration.articleScrollOffsets
			}
			if preserveOpenReader == false,
				preservingCurrentSelection == false,
				preserveBootstrapHomeState == false,
				hasAppliedLaunchSelectionReset == false {
				selectedArticleIDs = restoration.selectedArticleIDs
				selectedNavigationID = restoration.selectedNavigationID
				temporarilyUnavailableSelectedCollection = nil
			}
			if hasAppliedLaunchSelectionReset == false,
				preservingCurrentSelection == false,
				hasAppliedCompactColumnRestoration == false {
				preferredCompactColumn = compactColumn(from: restoration.compactColumn)
				hasAppliedCompactColumnRestoration = true
			}
		}
		sortOrders = ordering.sortOrders
		canonicalArticleOrder = ordering.canonicalOrder

		if let cachedNavigation = snapshot.navigation {
			var restoredNavigation = cachedNavigation
			if preserveBootstrapHomeState {
				restoredNavigation.expandedFolderIDs = preservedExpandedFolderIDs
					.intersection(Set(restoredNavigation.folderItems.map(\.id)))
			} else if let restoration = snapshot.restoration {
				restoredNavigation.expandedFolderIDs = restoration.expandedFolderIDs
					.intersection(Set(restoredNavigation.folderItems.map(\.id)))
			}
			navigation = restoredNavigation
			hasLoadedNavigation = true
		} else {
			navigation = .initial
		}
		subscriptions = sortedSubscriptions(snapshot.subscriptions)
		restoreNavigationFromSubscriptionsIfNeeded()
		// A cached navigation payload remains useful for rendering while it is
		// being repaired, but only an authoritative snapshot can authorize warm sync.
		if snapshot.integrity.usesWarmIncrementalPath == false {
			hasLoadedNavigation = false
		}
		articleCache = preparedArticlesByCollection
		// The canonical cache is now the source of article state. A bootstrap is
		// metadata only, so it is safe to clear the visible bootstrap marker here.
		isShowingBootstrapSnapshot = false
		bootstrapAccountID = nil
		bootstrapChangedSortOrderIDs.removeAll()
		bootstrapChangedArticleFilterKeys.removeAll()
		bootstrapChangedSidebarFilter = false
		if isSynchronizingOfflineLibrary {
			// A canonical snapshot can legitimately lag a page that was just
			// fetched while its disk write failed or while a staged rebuild is
			// still in flight. Keep that page visible until synchronization has
			// either committed it or returned an error.
			for (collectionID, liveArticles) in livePagesDuringOfflineSynchronization {
				let protectedArticles = liveArticles.map { liveArticle in
					guard let currentArticle = currentLiveArticles[collectionID]?.first(where: { articlesMatch($0, liveArticle) }) else {
						return liveArticle
					}
					var preserved = liveArticle
					preserved.isRead = currentArticle.isRead
					preserved.isStarred = currentArticle.isStarred
					return preserved
				}
				setArticles(protectedArticles, for: collectionID)
			}
		}
		for (collectionID, continuation) in snapshot.continuationsByCollection {
			if dayWindowIDs.contains(collectionID), restorableDayWindowIDs.contains(collectionID) == false {
				discardedUntrustedDayWindowIDs.insert(collectionID)
				continue
			}
			guard preservingPagination == false || streamContinuations[collectionID] == nil else { continue }
			streamContinuations[collectionID] = continuation
			seenStreamContinuations[collectionID] = [continuation]
			resolvedPaginationCollections.insert(collectionID)
		}
		for collectionID in discardedUntrustedDayWindowIDs {
			// Mark the view as intentionally reconciled so the caller persists the
			// cleared token even when the snapshot had no article rows for it.
			articleCache[collectionID] = snapshot.articlesByCollection[collectionID] ?? []
		}
		if let updatedAt = snapshot.lastSyncAt {
			collectionFreshness = snapshot.articlesByCollection.keys.reduce(into: [:]) { result, collectionID in
				result[collectionID] = CollectionFreshness(updatedAt: updatedAt, isCached: true)
			}
		}

		if preserveOpenReader, let openArticle {
			selectedNavigationID = preservedNavigationID
			selectedArticleIDs = preservedSelectedArticleIDs
			temporarilyUnavailableSelectedCollection = navigation.item(withID: preservedNavigationID) == nil
				? preservedCollection
				: nil
			let kept = preserveOpenArticle(openArticle, in: preservedNavigationID)
			selectedArticleIDs[preservedNavigationID] = kept.id
			selectedArticleID = kept.id
			preferredCompactColumn = .detail
			let prunedDayWindowIDs = pruneStaleDayWindowStoriesAfterRestore()
			reapplyLocallySavedArticles()
			return prunedDayWindowIDs.union(discardedUntrustedDayWindowIDs)
		}

		if preservingCurrentSelection || preserveBootstrapHomeState {
			selectedNavigationID = preservedNavigationID
			temporarilyUnavailableSelectedCollection = navigation.item(withID: preservedNavigationID) == nil
				? preservedCollection
				: nil
			selectedArticleIDs = preservedSelectedArticleIDs
			selectedArticleID = preservedSelectedArticleID
		} else if navigation.item(withID: selectedNavigationID) == nil {
			temporarilyUnavailableSelectedCollection = nil
			selectedNavigationID = firstEnabledSmartSection.rawValue
		} else {
			temporarilyUnavailableSelectedCollection = nil
		}
		reconcileSelectedSmartViewIfNeeded()
		if preservingCurrentSelection == false, preserveBootstrapHomeState == false {
			selectedArticleID = selectedArticleIDs[selectedNavigationID]
		}
		reconcileCurrentArticleSelection()
		let prunedDayWindowIDs = pruneStaleDayWindowStoriesAfterRestore()
		reapplyLocallySavedArticles()
		return prunedDayWindowIDs.union(discardedUntrustedDayWindowIDs)
	}

	/// Restored rows can predate the current local day. Prune them and leave
	/// those views unresolved so their next load establishes fresh bounds.
	private func pruneStaleDayWindowStoriesAfterRestore() -> Set<String> {
		let prunedDayWindowIDs = pruneStaleDayWindowStories()
		for collectionID in prunedDayWindowIDs {
			resetStreamPagination(for: collectionID)
			resolvedPaginationCollections.remove(collectionID)
		}
		return prunedDayWindowIDs
	}

	/// Today and Last 7 Days collections whose live pagination was established
	/// for the window they cover at `now`.
	private func trustedDayWindowCollectionIDs(at now: Date) -> Set<String> {
		Set(ReaderSection.dayWindowSections.compactMap { section in
			streamDayBounds[section.rawValue] == section.dayWindow(at: now) ? section.rawValue : nil
		})
	}

	private func mergeCachedSnapshot(
		_ snapshot: CachedLibrarySnapshot,
		collectionIDs: Set<String>,
	) {
		// A scoped storage merge changes the data generation just like a full
		// snapshot. Requests started against the previous projection must finish
		// without committing into the refreshed view.
		libraryGeneration = UUID()
		offlineCacheIntegrity = snapshot.integrity
		offlineSyncCursor = snapshot.cursor
		if let cachedNavigation = snapshot.navigation {
			var mergedNavigation = cachedNavigation
			mergedNavigation.preserveExpansion(from: navigation)
			navigation = mergedNavigation
			hasLoadedNavigation = snapshot.integrity.usesWarmIncrementalPath
			subscriptions = sortedSubscriptions(snapshot.subscriptions)
			restoreNavigationFromSubscriptionsIfNeeded()
		}

		var incomingByCollection: [String: [Recommendation]] = [:]
		for collectionID in collectionIDs {
			incomingByCollection[collectionID] = snapshot.articlesByCollection[collectionID] ?? []
		}
		let dayWindowIDs = Set(ReaderSection.dayWindowSections.map(\.rawValue))
		let trustedDayWindowIDs = trustedDayWindowCollectionIDs(at: .now)
		var canonicalizedByCollection: [String: [Recommendation]] = [:]
		for (collectionID, articles) in incomingByCollection {
			let canonicalized = canonicalizedArticles(
				applyPendingArticleStates(articles),
				for: collectionID,
			)
			canonicalizedByCollection[collectionID] = canonicalized
			articleCache[collectionID] = sortOrder(for: collectionID).sorted(
				articlesPreservingOpenSelection(canonicalized, for: collectionID),
				feeds: articleFeedDirectory,
			)
			if ReaderSection(rawValue: collectionID) == .forYou {
				canonicalArticleOrder[collectionID] = canonicalized.map(ReaderArticleIdentity.key(for:))
			}
			if dayWindowIDs.contains(collectionID), trustedDayWindowIDs.contains(collectionID) == false {
				// A scoped status merge can observe a persisted token from an older
				// local day. Leave the view unresolved so its next load establishes
				// fresh day bounds and a valid continuation before load-more runs.
				streamContinuations[collectionID] = nil
				seenStreamContinuations[collectionID] = []
				resolvedPaginationCollections.remove(collectionID)
			} else if let continuation = snapshot.continuationsByCollection[collectionID] {
				streamContinuations[collectionID] = continuation
				seenStreamContinuations[collectionID] = [continuation]
				resolvedPaginationCollections.insert(collectionID)
			} else if isPaginatedCollection(navigation.item(withID: collectionID) ?? .smart(.forYou)) {
				streamContinuations[collectionID] = nil
				seenStreamContinuations[collectionID] = []
				resolvedPaginationCollections.insert(collectionID)
			}
		}
		for (collectionID, incomingArticles) in canonicalizedByCollection {
			propagateSharedArticleUpdates(
				from: incomingArticles,
				excluding: collectionID,
			)
			if let updatedAt = snapshot.lastSyncAt {
				collectionFreshness[collectionID] = CollectionFreshness(updatedAt: updatedAt, isCached: true)
			}
		}
		reconcileSelectedSmartViewIfNeeded()
		reconcileCurrentArticleSelection()
		reapplyLocallySavedArticles()
	}

	private func incrementalReloadScope(for changes: [IncrementalSyncChange]) -> IncrementalReloadScope {
		guard changes.isEmpty == false else { return .collections([]) }
		var collectionIDs = Set<String>()
		// Built on the first article or status change, then shared by the rest of
		// the page. Scanning every cached row for every change made a 200-change
		// page cost millions of comparisons on the main actor.
		var cachedCollectionIDsByAlias: [String: [String]]?
		for change in changes {
			switch change.entityType {
			case .feed:
				// Feed changes can alter memberships and navigation folders. A full
				// snapshot is the only safe projection for those changes.
				return .full
			case .article, .status:
				let payload = change.payload
				let aliases = Set([
					change.entityId,
					payload?.id,
					payload?.readerId,
					payload?.itemId,
				].compactMap { $0 }.map(ReaderArticleIdentity.normalized).filter { $0.isEmpty == false })
				let collectionIDsByAlias = cachedCollectionIDsByAlias ?? makeCachedCollectionIDsByAlias()
				cachedCollectionIDsByAlias = collectionIDsByAlias
				let matchingCollections = Set(aliases.flatMap { collectionIDsByAlias[$0] ?? [] })
				collectionIDs.formUnion(matchingCollections)

				let destinationKeys = [payload?.feedKey, payload?.streamId]
					.compactMap { $0 }
					.filter { $0.isEmpty == false }
				var matchedDestination = false
				for destinationKey in destinationKeys {
					let destinationCollections = collectionIDsForFeedKey(destinationKey)
					matchedDestination = matchedDestination || destinationCollections.isEmpty == false
					collectionIDs.formUnion(destinationCollections)
				}
				if matchingCollections.isEmpty, matchedDestination == false {
					return .full
				}
				// Body/status changes can affect unread, starred, Today, or For You
				// membership even when the article was not already cached there.
				collectionIDs.formUnion(navigation.smartItems.map(\.id))
			}
		}
		return collectionIDs.isEmpty ? .full : .collections(collectionIDs)
	}

	/// Every cached collection that holds an article, by each of the article's
	/// normalized ids.
	private func makeCachedCollectionIDsByAlias() -> [String: [String]] {
		var collectionIDsByAlias: [String: [String]] = [:]
		for (collectionID, articles) in articleCache {
			for article in articles {
				let id = ReaderArticleIdentity.normalized(article.id)
				if id.isEmpty == false {
					collectionIDsByAlias[id, default: []].append(collectionID)
				}
				let readerID = ReaderArticleIdentity.normalized(article.readerId)
				if readerID.isEmpty == false, readerID != id {
					collectionIDsByAlias[readerID, default: []].append(collectionID)
				}
			}
		}
		return collectionIDsByAlias
	}

	private func collectionIDsForFeedKey(_ feedKey: String) -> Set<String> {
		var result = Set<String>()
		for item in navigation.items where item.kind == .feed || item.kind == .folder {
			guard item.feedKey == feedKey || item.streamID == feedKey || item.id == feedKey else { continue }
			result.insert(item.id)
			if let parentID = item.parentID {
				result.insert(parentID)
			}
		}
		return result
	}

	private func resetInMemoryLibraryForAccountChange() {
		transcripts.reset()
		cancelPrewarmPersistence()
		invalidateSpeculativeFeedWork()
		collectionLoadCoordinator.removeAll()
		lifecycleRefreshTask?.cancel()
		lifecycleRefreshTask = nil
		lifecycleRefreshTaskID = nil
		foregroundAppearanceTask?.cancel()
		foregroundAppearanceTask = nil
		cancelSceneBackgroundFlush()
		articleStateGeneration = UUID()
		articleMutationTask?.cancel()
		articleMutationTask = nil
		invalidateCollectionLoads()
		libraryGeneration = UUID()
		isInitialLibraryLoading = offlineSynchronizationEnabled && session != nil
		isShowingBootstrapSnapshot = false
		bootstrapAccountID = nil
		preparedOfflineAccountID = nil
		offlineSyncCursor = nil
		offlineCacheIntegrity = .needsBootstrap
		offlineRepairInProgress = false
		activeOfflinePreparationID = nil
		deferredInitialFeedPaginationCollectionID = nil
		articleCache = [:]
		canonicalArticleRecords = [:]
		pendingArticleStates = [:]
		pendingArticleStateRevisions = [:]
		unsettledArticleStateKeys = [:]
		refusedArticleStateBaselines = [:]
		articleStateEpoch += 1
		localArticleStates = [:]
		localRecommendationRejectionRevisions = [:]
		localArticleStateRevisions = [:]
		nextPendingArticleStateRevision = 0
		failedInitialLoadCollectionIDs.removeAll()
		completedInitialLoadCollectionIDs.removeAll()
		automaticDisplaySuppressionCollectionID = nil
		livePagesDuringOfflineSynchronization.removeAll()
		activeNavigationLoadID = nil
		activeNavigationLoadIDs.removeAll()
		activeLibraryLoadID = nil
		isLoadingNavigation = false
		isLoadingLibrary = false
		sortOrders = [:]
		canonicalArticleOrder = [:]
		articleFilters.removeAll()
		timeBoxFilter = ReaderTimeBoxFilter()
		selectedArticleIDs = [:]
		resetKeptArticles(handingOffOpenStory: false)
		resetStreamPagination()
		resolvedPaginationCollections.removeAll()
		restoredReaderModes = [:]
		articleScrollOffsets = [:]
		collectionFreshness = [:]
		activeSearchID = nil
		activeSearchScope = nil
		activeSearchCollectionID = nil
		searchResults = []
		isSearchingArticles = false
		bulkReadUndo = nil
		bulkReadUndoTitle = nil
		activeMarkAllReadID = nil
		markingAllReadCollectionID = nil
		articleUndo = nil
		readerPreparation.reset()
		listPositions.reset()
		fullRowMemory.removeAll()
		scrollReadTriggered = []
		engagement = EngagementAggregator()
		sentScrollThresholds = [:]
		resetReadingLogForAccountChange()
		settingsErrorMessage = nil
		subscriptions = []
		selectedArticleID = nil
		leaveCardsNavigation()
		selectedNavigationID = firstEnabledSmartSection.rawValue
		navigation = .initial
		temporarilyUnavailableSelectedCollection = nil
		sidebarFilter = .all
		preferredCompactColumn = .sidebar
		// A process launch always starts at the library root. Reader sort/filter/
		// mode settings are restored from the snapshot, while its navigation,
		// article, and compact-column destination are intentionally ignored.
		hasAppliedLaunchSelectionReset = true
		hasAppliedRestorationSettings = false
		bootstrapChangedSortOrderIDs.removeAll()
		bootstrapChangedArticleFilterKeys.removeAll()
		bootstrapChangedSidebarFilter = false
		hasAppliedCompactColumnRestoration = true
		hasLoadedNavigation = false
		offlineStorageStats = .empty
		isOffline = false
		personalization = nil
		isLoadingPersonalization = false
		isUpdatingPersonalization = false
		personalizationErrorMessage = nil
		activePersonalizationLoadID = nil
		activePersonalizationMutationID = nil
		writeWidgetSnapshot()
	}

	private func resetStreamPagination(for collectionID: String) {
		streamContinuations[collectionID] = nil
		seenStreamContinuations[collectionID] = nil
		streamDayBounds[collectionID] = nil
		invalidateLoadMore(for: collectionID)
	}

	/// The local-day window of the Today or Last 7 Days collection at `now`;
	/// nil for every other collection.
	private static func dayWindow(forCollectionID collectionID: String, at now: Date) -> ReaderLocalDayBounds? {
		ReaderSection(rawValue: collectionID)?.dayWindow(at: now)
	}

	private func articlesInCurrentLocalDay(
		_ articles: [Recommendation],
		for collectionID: String,
		now: Date = .now,
	) -> [Recommendation] {
		guard let bounds = Self.dayWindow(forCollectionID: collectionID, at: now) else {
			return articles
		}
		return articles.filter { bounds.contains($0.receivedAt) }
	}

	@discardableResult
	private func pruneDayWindowIfNeeded(_ collection: ReaderNavigationItem, now: Date) -> Bool {
		guard let section = collection.smartSection, section.usesDayWindow else {
			return false
		}
		return pruneStaleStories(in: section, now: now)
	}

	/// The Today and Last 7 Days collections that dropped rows or moved to a
	/// new local day.
	@discardableResult
	private func pruneStaleDayWindowStories(now: Date = .now) -> Set<String> {
		Set(ReaderSection.dayWindowSections.compactMap { section in
			pruneStaleStories(in: section, now: now) ? section.rawValue : nil
		})
	}

	@discardableResult
	private func pruneStaleStories(in section: ReaderSection, now: Date) -> Bool {
		guard let bounds = section.dayWindow(at: now) else { return false }
		let collectionID = section.rawValue
		let previousBounds = streamDayBounds[collectionID]
		let boundsChanged = previousBounds.map { $0 != bounds } ?? false
		let cached = articleCache[collectionID]
		let kept = cached?.filter { bounds.contains($0.receivedAt) }
		let droppedStale = cached.map { $0.count != (kept?.count ?? 0) } ?? false
		guard droppedStale || boundsChanged else {
			return false
		}

		// A local-day transition starts a new page generation. The previous
		// completion marker must not suppress the foreground retry if this refresh
		// is canceled or fails before it publishes a page.
		failedInitialLoadCollectionIDs.remove(collectionID)
		completedInitialLoadCollectionIDs.remove(collectionID)
		if boundsChanged {
			resetStreamPagination(for: collectionID)
		}
		streamDayBounds[collectionID] = bounds
		if keptArticles.collectionID == collectionID {
			keptArticles.removeAll { bounds.contains($0.receivedAt) == false }
		}
		if droppedStale, let cached, let kept {
			setArticles(kept, for: collectionID, preserveOpenSelection: false)
			let keptUnreadCount = kept.count(where: { $0.isRead == false })
			let count: Int
			if section == .today {
				count = keptUnreadCount
			} else {
				// The week loses only its oldest day. Its total can cover stories
				// beyond the loaded pages, so subtract the dropped unread rows
				// rather than recounting what is loaded.
				let droppedUnreadCount = cached.count(where: { $0.isRead == false }) - keptUnreadCount
				let currentCount = navigation.item(withID: collectionID)?.unreadCount ?? 0
				count = max(currentCount - droppedUnreadCount, keptUnreadCount)
			}
			updateNavigationCount(for: collectionID, to: count)
		}
		return true
	}

	private func invalidateLoadMore(for collectionID: String) {
		activeLoadMoreIDs[collectionID] = nil
		loadingMoreCollections.remove(collectionID)
		loadMoreErrors[collectionID] = nil
	}

	private func invalidateSpeculativeFeedWork() {
		collectionActivityGeneration = UUID()
		activePrewarmFeedIDs.removeAll()
	}

	private func persistPrewarmedCollectionIfNeeded(_ collection: ReaderNavigationItem) async {
		guard collection.kind == .feed,
			unpersistedPrewarmCollectionIDs.contains(collection.id) else {
			return
		}
		if let pending = pendingPrewarmPersistence[collection.id] {
			_ = await pending.task.value
			return
		}
		guard let session,
			let articles = articleCache[collection.id],
			navigation.item(withID: collection.id)?.kind == .feed else {
			unpersistedPrewarmCollectionIDs.remove(collection.id)
			return
		}

		let accountID = session.storageIdentity
		let libraryGeneration = self.libraryGeneration
		let collectionActivityGeneration = self.collectionActivityGeneration
		let articleStateGeneration = self.articleStateGeneration
		let continuation = streamContinuations[collection.id]
		let persistenceID = UUID()
		let task = Task { @MainActor [weak self] () -> Bool in
			guard let self,
				self.isCurrentPrewarmPersistence(
					accountID: accountID,
					collectionID: collection.id,
					libraryGeneration: libraryGeneration,
					collectionActivityGeneration: collectionActivityGeneration,
					articleStateGeneration: articleStateGeneration,
				) else {
				return false
			}
			do {
				try Task.checkCancellation()
				try await self.offlineStore.saveArticles(
					articles,
					collectionID: collection.id,
					accountID: accountID,
				)
				try Task.checkCancellation()
				guard self.isCurrentPrewarmPersistence(
					accountID: accountID,
					collectionID: collection.id,
					libraryGeneration: libraryGeneration,
					collectionActivityGeneration: collectionActivityGeneration,
					articleStateGeneration: articleStateGeneration,
				) else {
					return false
				}
				// Shared prewarm updates may have changed the For You count. Save
				// that navigation alongside the page before considering it persisted.
				try await self.offlineStore.saveNavigation(self.navigation, accountID: accountID)
				try Task.checkCancellation()
				guard self.isCurrentPrewarmPersistence(
					accountID: accountID,
					collectionID: collection.id,
					libraryGeneration: libraryGeneration,
					collectionActivityGeneration: collectionActivityGeneration,
					articleStateGeneration: articleStateGeneration,
				) else {
					return false
				}
				try await self.offlineStore.saveCollectionContinuation(
					continuation,
					collectionID: collection.id,
					accountID: accountID,
				)
				try Task.checkCancellation()
				return self.isCurrentPrewarmPersistence(
					accountID: accountID,
					collectionID: collection.id,
					libraryGeneration: libraryGeneration,
					collectionActivityGeneration: collectionActivityGeneration,
					articleStateGeneration: articleStateGeneration,
				)
			} catch is CancellationError {
				return false
			} catch {
				// Speculative persistence stays silent; the next display/search can retry.
				return false
			}
		}
		pendingPrewarmPersistence[collection.id] = PendingPrewarmPersistence(id: persistenceID, task: task)
		let didPersist = await task.value
		guard pendingPrewarmPersistence[collection.id]?.id == persistenceID else { return }
		pendingPrewarmPersistence[collection.id] = nil
		if didPersist {
			unpersistedPrewarmCollectionIDs.remove(collection.id)
		}
	}

	private func isCurrentPrewarmPersistence(
		accountID: String,
		collectionID: String,
		libraryGeneration: UUID,
		collectionActivityGeneration: UUID,
		articleStateGeneration: UUID,
	) -> Bool {
		session?.storageIdentity == accountID
			&& self.libraryGeneration == libraryGeneration
			&& self.collectionActivityGeneration == collectionActivityGeneration
			&& self.articleStateGeneration == articleStateGeneration
			&& navigation.item(withID: collectionID)?.kind == .feed
			&& articleCache[collectionID] != nil
	}

	private func cancelPrewarmPersistence() {
		for pending in pendingPrewarmPersistence.values {
			pending.task.cancel()
		}
		pendingPrewarmPersistence.removeAll()
		unpersistedPrewarmCollectionIDs.removeAll()
	}

	private func prewarm(
		feed: ReaderNavigationItem,
		apiClient: PigeonAPIClient,
		context: FeedPrewarmOperationContext,
		requestID: UUID,
	) async throws {
		guard isCurrentPrewarmOperation(context, feed: feed, requestID: requestID) else {
			throw CancellationError()
		}
		let page = try await apiClient.recommendationsPage(
			from: feed.streamID,
			cachedRecommendations: [],
			limit: ReaderFeedPrewarmPolicy.firstScreenPageLimit,
		)
		try Task.checkCancellation()
		guard isCurrentPrewarmOperation(context, feed: feed, requestID: requestID) else {
			throw CancellationError()
		}
		let mutationIntentResult = try await applyingQueuedMutationIntentOrFallback(
			to: page.items,
			accountID: context.accountID,
		)
		try Task.checkCancellation()
		guard isCurrentPrewarmOperation(context, feed: feed, requestID: requestID) else {
			throw CancellationError()
		}
		guard articleCache[feed.id] == nil else { return }
		// Prewarming can encounter a server-pruned notice for a story whose
		// complete body is already cached in another collection. Use the same
		// shared-body merge as foreground loads, retaining fresh server status.
		let canonicalized = canonicalizedArticles(mutationIntentResult.articles, for: feed.id)
		let loadedArticles = sortOrder(for: feed.id).sorted(canonicalized, feeds: articleFeedDirectory)
		articleCache[feed.id] = loadedArticles
		propagateSharedArticleUpdates(from: canonicalized, excluding: feed.id)
		unpersistedPrewarmCollectionIDs.insert(feed.id)
		collectionFreshness[feed.id] = CollectionFreshness(updatedAt: .now, isCached: false)
		resetStreamPagination(for: feed.id)
		streamContinuations[feed.id] = page.continuation
		seenStreamContinuations[feed.id] = page.continuation.map { [$0] } ?? []
		resolvedPaginationCollections.insert(feed.id)
	}

	private func isCurrentPrewarmContext(
		_ context: FeedPrewarmOperationContext,
		feed: ReaderNavigationItem,
	) -> Bool {
		session?.storageIdentity == context.accountID
			&& libraryGeneration == context.libraryGeneration
			&& collectionActivityGeneration == context.collectionActivityGeneration
			&& articleStateGeneration == context.articleStateGeneration
			&& activeOfflinePreparationID == context.preparationID
			&& selectedNavigationID == context.selectedNavigationID
			&& sidebarFilter == context.sidebarFilter
			&& navigation.item(withID: context.folderID)?.kind == .folder
			&& activeLoadIDs[feed.id] == nil
			&& activeLoadMoreIDs[feed.id] == nil
	}

	private func isCurrentPrewarmOperation(
		_ context: FeedPrewarmOperationContext,
		feed: ReaderNavigationItem,
		requestID: UUID,
	) -> Bool {
		isCurrentPrewarmContext(context, feed: feed)
			&& activePrewarmFeedIDs[feed.id] == requestID
	}

	private func invalidateForYouRecommendationLoad() {
		let collectionID = ReaderSection.forYou.rawValue
		activeLoadIDs[collectionID] = nil
		loadingCollections.remove(collectionID)
		collectionLoadCoordinator.remove(collectionID: collectionID)
	}

	private func invalidateCollectionLoads() {
		activeLoadIDs.removeAll()
		loadingCollections.removeAll()
		activeLoadMoreIDs.removeAll()
		loadingMoreCollections.removeAll()
		loadMoreErrors.removeAll()
	}

	private func operationContext(for apiClient: PigeonAPIClient) -> OperationContext? {
		guard let session, session.storageIdentity == apiClient.session.storageIdentity else {
			return nil
		}
		return OperationContext(
			accountID: session.storageIdentity,
			generation: libraryGeneration,
			preparationID: activeOfflinePreparationID,
		)
	}

	private func personalizationContext(for apiClient: PigeonAPIClient) -> AccountOperationContext? {
		accountContext(for: apiClient)
	}

	private func accountContext(for apiClient: PigeonAPIClient) -> AccountOperationContext? {
		guard let context = accountContext(), context.accountID == apiClient.session.storageIdentity else { return nil }
		return context
	}

	private func accountContext() -> AccountOperationContext? {
		guard let session else { return nil }
		return AccountOperationContext(accountID: session.storageIdentity, generation: sessionGeneration)
	}

	private func isCurrentAccountOperation(_ context: AccountOperationContext) -> Bool {
		session?.storageIdentity == context.accountID
			&& sessionGeneration == context.generation
	}

	private func isCurrentPersonalizationOperation(_ context: AccountOperationContext) -> Bool {
		isCurrentAccountOperation(context)
	}

	private func isCurrentOperation(_ context: OperationContext) -> Bool {
		session?.storageIdentity == context.accountID
			&& libraryGeneration == context.generation
			&& activeOfflinePreparationID == context.preparationID
	}

	private func isCurrentOfflinePreparation(
		accountID: String,
		preparationID: UUID,
		generation: UUID? = nil,
	) -> Bool {
		guard session?.storageIdentity == accountID, activeOfflinePreparationID == preparationID else {
			return false
		}
		return generation == nil || libraryGeneration == generation
	}

	private func isCurrentCollectionOperation(
		_ context: OperationContext,
		collectionID: String,
		operationID: UUID,
		isLoadMore: Bool,
	) -> Bool {
		guard isCurrentOperation(context) else { return false }
		if isLoadMore {
			return activeLoadMoreIDs[collectionID] == operationID && activeLoadIDs[collectionID] == nil
		}
		return activeLoadIDs[collectionID] == operationID
	}

	private func isPaginatedCollection(_ collection: ReaderNavigationItem) -> Bool {
		collection.smartSection?.usesRecommendationEndpoint != true
	}

	private func shouldResolveCachedPagination(for collection: ReaderNavigationItem) -> Bool {
		guard isOffline == false,
			isPaginatedCollection(collection),
			resolvedPaginationCollections.contains(collection.id) == false else {
			return false
		}
		return true
	}

	private var selectedCollectionRequiresLivePageAfterSync: Bool {
		let collection = selectedCollection
		guard collection.kind == .feed else { return true }
		return cachedCollectionHasMissingBodies(collection.id)
	}

	private func shouldPrioritizeInitialCollectionLoad(_ collection: ReaderNavigationItem) -> Bool {
		guard articles(for: collection).isEmpty == false else {
			return true
		}
		return collection.kind == .feed && cachedCollectionHasMissingBodies(collection.id)
	}

	private func shouldRefreshInitialCollectionAfterReplay(
		_ collection: ReaderNavigationItem,
		replayedMutationCount: Int,
	) -> Bool {
		replayedMutationCount > 0
			&& collection.smartSection?.usesRecommendationEndpoint == true
			&& allArticles(for: collection).isEmpty == false
			&& articles(for: collection).isEmpty
	}

	private func cachedCollectionHasMissingBodies(_ collectionID: String) -> Bool {
		guard let cachedArticles = articleCache[collectionID], cachedArticles.isEmpty == false else {
			return true
		}
		return cachedArticles.contains(where: { $0.html.isEmpty })
	}

	private func shouldPreserveLoadedTail(
		for collection: ReaderNavigationItem,
		existing: [Recommendation],
	) -> Bool {
		guard existing.isEmpty == false else { return false }
		return collection.kind == .feed || collection.kind == .folder
	}

	private func mergedHeadArticles(
		_ incoming: [Recommendation],
		existing: [Recommendation],
		for collection: ReaderNavigationItem,
	) -> [Recommendation] {
		guard shouldPreserveLoadedTail(for: collection, existing: existing) else {
			return incoming
		}
		var merged = incoming
		var seenAliases = Set(incoming.flatMap { ReaderArticleIdentity.aliases(id: $0.id, readerID: $0.readerId) })
		for oldArticle in existing {
			let aliases = ReaderArticleIdentity.aliases(id: oldArticle.id, readerID: oldArticle.readerId)
			guard seenAliases.isDisjoint(with: aliases) else { continue }
			merged.append(oldArticle)
			seenAliases.formUnion(aliases)
		}
		return sortOrder(for: collection.id).sorted(merged, feeds: articleFeedDirectory)
	}

	private func hasCachedPaginationContinuation(_ collectionID: String) -> Bool {
		guard let continuation = streamContinuations[collectionID] else { return false }
		return continuation.isEmpty == false
	}

	private func consumeDeferredInitialFeedPagination(for collection: ReaderNavigationItem) -> Bool {
		guard collection.kind == .feed,
			deferredInitialFeedPaginationCollectionID == collection.id else {
			return false
		}
		deferredInitialFeedPaginationCollectionID = nil
		return true
	}

	private func navigationAfterLoading(
		collection: ReaderNavigationItem,
		articles: [Recommendation],
		hasMore: Bool,
	) -> ReaderNavigationState {
		guard collection.smartSection == .forYou || collection.smartSection?.usesDayWindow == true else {
			return navigation
		}
		return navigation.replacingCount(
			for: collection.id,
			with: unreadCountAfterLoading(collection: collection, articles: articles, hasMore: hasMore),
		)
	}

	private func unreadCountAfterLoading(
		collection: ReaderNavigationItem,
		articles: [Recommendation],
		hasMore: Bool,
	) -> Int {
		let loadedUnreadCount = articles.count(where: { $0.isRead == false })
		guard collection.smartSection?.usesDayWindow == true, hasMore else { return loadedUnreadCount }
		// A partial page cannot replace a known total for the whole window.
		return max(navigation.item(withID: collection.id)?.unreadCount ?? 0, loadedUnreadCount)
	}

	private func persistCollectionState(
		_ articles: [Recommendation],
		collectionID: String,
		navigation: ReaderNavigationState,
		continuation: String?,
		context: OperationContext,
		operationID: UUID,
		isLoadMore: Bool,
		persistArticles: Bool = true,
	) async -> Bool {
		let predecessor = offlinePersistenceTask
		let task = Task { [weak self] in
			if let predecessor {
				_ = await predecessor.value
			}
			guard let self else { return false }
			return await self.writePersistedCollectionState(
				articles,
				collectionID: collectionID,
				navigation: navigation,
				continuation: continuation,
				context: context,
				operationID: operationID,
				isLoadMore: isLoadMore,
				persistArticles: persistArticles,
			)
		}
		offlinePersistenceTask = task
		return await task.value
	}

	private func writePersistedCollectionState(
		_ articles: [Recommendation],
		collectionID: String,
		navigation: ReaderNavigationState,
		continuation: String?,
		context: OperationContext,
		operationID: UUID,
		isLoadMore: Bool,
		persistArticles: Bool,
	) async -> Bool {
		guard isCurrentCollectionOperation(
			context,
			collectionID: collectionID,
			operationID: operationID,
			isLoadMore: isLoadMore,
		) else {
			return false
		}

		do {
			if persistArticles {
				try await offlineStore.saveArticles(
					articles,
					collectionID: collectionID,
					accountID: context.accountID,
				)
				guard isCurrentCollectionOperation(
					context,
					collectionID: collectionID,
					operationID: operationID,
					isLoadMore: isLoadMore,
				) else {
					return false
				}
				try await offlineStore.saveNavigation(navigation, accountID: context.accountID)
				guard isCurrentCollectionOperation(
					context,
					collectionID: collectionID,
					operationID: operationID,
					isLoadMore: isLoadMore,
				) else {
					return false
				}
			}
			try await offlineStore.saveCollectionContinuation(
				continuation,
				collectionID: collectionID,
				accountID: context.accountID,
			)
			guard isCurrentCollectionOperation(
				context,
				collectionID: collectionID,
				operationID: operationID,
				isLoadMore: isLoadMore,
			) else {
				return false
			}
			return true
		} catch is CancellationError {
			return false
		} catch {
			if isCurrentCollectionOperation(
				context,
				collectionID: collectionID,
				operationID: operationID,
				isLoadMore: isLoadMore,
			) {
				errorMessage = error.localizedDescription
			}
			return false
		}
	}

	private func resetStreamPagination() {
			streamContinuations.removeAll()
		seenStreamContinuations.removeAll()
		streamDayBounds.removeAll()
		activeLoadMoreIDs.removeAll()
		loadingMoreCollections.removeAll()
		loadMoreErrors.removeAll()
	}

	private func scheduleRestorationSave() {
		guard isApplyingRestoration == false,
			let session,
			preparedOfflineAccountID == session.storageIdentity else { return }
		let accountID = session.storageIdentity
		let restoration = makeRestorationState()
		let previousSave = restorationSaveTask
		restorationSaveTask = Task { [offlineStore] in
			// Serialize captured snapshots so an earlier write can never land after
			// a newer scroll/selection state during rapid UI changes.
			await previousSave?.value
			try? await offlineStore.saveRestoration(restoration, accountID: accountID)
		}
	}

	private func makeRestorationState() -> ReaderRestorationState {
		let identity = session?.storageIdentity
		let filters = articleFilters.reduce(into: [String: String]()) { result, pair in
			guard pair.key.sessionIdentity == identity else { return }
			result[pair.key.collectionID] = pair.value.rawValue
		}
		return ReaderRestorationState(
			selectedNavigationID: selectedNavigationID,
			selectedArticleIDs: selectedArticleIDs,
			sortOrders: sortOrders.mapValues(\.rawValue),
			articleFilters: filters,
			sidebarFilter: sidebarFilter.rawValue,
			expandedFolderIDs: navigation.expandedFolderIDs,
			compactColumn: restoredCompactColumn(from: preferredCompactColumn),
			readerModes: restoredReaderModes,
			articleScrollOffsets: articleScrollOffsets,
			canonicalArticleOrder: canonicalArticleOrder,
		)
	}

	private func restoredCompactColumn(from column: NavigationSplitViewColumn) -> ReaderRestoredCompactColumn {
		switch column {
		case .sidebar: .sidebar
		case .content: .content
		case .detail: .detail
		default: .sidebar
		}
	}

	private func compactColumn(from column: ReaderRestoredCompactColumn) -> NavigationSplitViewColumn {
		switch column {
		case .sidebar: .sidebar
		case .content: .content
		case .detail: .detail
		}
	}

	private enum OfflineEnqueueOutcome {
		case enqueued
		/// The store refused the change; the library it was made in is still current.
		case failed
		/// The account or library changed while the store was working.
		case superseded
	}

	@discardableResult
	private func enqueueOfflineMutation(_ mutation: OfflineMutation) async -> Bool {
		await enqueueOfflineMutationOutcome(mutation) == .enqueued
	}

	private func enqueueOfflineMutationOutcome(_ mutation: OfflineMutation) async -> OfflineEnqueueOutcome {
		guard let session else { return .superseded }
		let context = OperationContext(
			accountID: session.storageIdentity,
			generation: libraryGeneration,
			preparationID: activeOfflinePreparationID,
		)
		do {
			try await offlineStore.enqueue(mutation, accountID: context.accountID)
			guard isCurrentOperation(context) else { return .superseded }
			await refreshOfflineStorageStats()
			guard isCurrentOperation(context) else { return .superseded }
			return .enqueued
		} catch {
			// The store took nothing, whether or not the library moved on meanwhile.
			if isCurrentOperation(context) {
				errorMessage = error.localizedDescription
			}
			return .failed
		}
	}

	private func replayPendingMutations() async {
		guard let apiClient, let context = operationContext(for: apiClient) else { return }
		let accountID = context.accountID
		do {
			_ = try await mutationReplayer.replay(accountID: accountID, apiClient: apiClient)
			guard isCurrentOperation(context) else { return }
			isOffline = false
		} catch let error where isCancellation(error) {
			// The action is durable already. Cancellation must never roll it back.
		} catch {
			guard isCurrentOperation(context) else { return }
			isOffline = isConnectivityFailure(error)
		}
		guard isCurrentOperation(context) else { return }
		await refreshOfflineStorageStats()
	}

	/// Acknowledged feedback may already be absent from the outbox while an
	/// older page is buffered. Preserve only rejections made during this load;
	/// future loads can legitimately include the story after a history reset.
	private func excludingRecommendationsRejected(since revision: Int, from articles: [Recommendation]) -> [Recommendation] {
		articles.filter { article in
			(localRecommendationRejectionRevisions["feed:" + recommendationFeedKey(article.feedKey)] ?? 0) <= revision &&
			ReaderArticleIdentity.aliases(id: article.id, readerID: article.readerId).allSatisfy { alias in
				(localRecommendationRejectionRevisions[alias] ?? 0) <= revision
			}
		}
	}

	private func applyingQueuedMutationIntent(
		to articles: [Recommendation],
		accountID: String,
		excludingNotInterested: Bool = false,
	) async throws -> [Recommendation] {
		let pending = try await offlineStore.pendingMutations(accountID: accountID, limit: Int.max)
		guard pending.isEmpty == false else {
			return articles
		}

		var adjusted = articles
		for action in pending {
			let mutation = action.mutation
			if excludingNotInterested, mutation.kind == .feedback, let preference = mutation.feedback.flatMap(EngagementEventType.init(rawValue:)),
				preference.excludesRecommendation {
				if preference == .muteSource, let key = mutation.feedId {
					let mutedKey = recommendationFeedKey(key)
					adjusted.removeAll { recommendationFeedKey($0.feedKey) == mutedKey }
				}
				let rejectedIDs = Set(mutation.itemIds.map(Self.normalizedQueuedMutationItemID))
				adjusted.removeAll { article in
					rejectedIDs.contains(Self.normalizedQueuedMutationItemID(article.id))
						|| rejectedIDs.contains(Self.normalizedQueuedMutationItemID(article.readerId))
				}
				continue
			}
			guard let value = mutation.value else { continue }
			switch mutation.kind {
			case .setRead, .setReadBatch:
				for index in adjusted.indices where mutation.itemIds.contains(where: {
					Self.normalizedQueuedMutationItemID($0) == Self.normalizedQueuedMutationItemID(adjusted[index].id)
						|| Self.normalizedQueuedMutationItemID($0) == Self.normalizedQueuedMutationItemID(adjusted[index].readerId)
				}) {
					adjusted[index].isRead = value
				}
			case .setStarred:
				for index in adjusted.indices where mutation.itemIds.contains(where: {
					Self.normalizedQueuedMutationItemID($0) == Self.normalizedQueuedMutationItemID(adjusted[index].id)
						|| Self.normalizedQueuedMutationItemID($0) == Self.normalizedQueuedMutationItemID(adjusted[index].readerId)
				}) {
					adjusted[index].isStarred = value
				}
			default:
				continue
			}
		}
		return adjusted
	}

	private func applyingQueuedMutationIntentOrFallback(
		to articles: [Recommendation],
		accountID: String,
		excludingNotInterested: Bool = false,
	) async throws -> (articles: [Recommendation], errorMessage: String?) {
		do {
			return (
				articles: try await applyingQueuedMutationIntent(to: articles, accountID: accountID, excludingNotInterested: excludingNotInterested),
				errorMessage: nil,
			)
		} catch {
			// Cancellation is part of SwiftUI task ownership. Let it abort the
			// load instead of converting it into a successful-looking page.
			guard isCancellation(error) == false else { throw error }
			// The page itself came from the live API. Display it with any state
			// already held in memory, retain the durable outbox untouched, and
			// surface the cache read failure to the user.
			return (
				articles: applyingKnownMutationState(to: articles),
				errorMessage: error.localizedDescription,
			)
		}
	}

	private func applyingKnownMutationState(to articles: [Recommendation]) -> [Recommendation] {
		articles.map { article in
			guard let known = knownInMemoryArticle(matching: article) else { return article }
			var adjusted = article
			adjusted.isRead = known.isRead
			adjusted.isStarred = known.isStarred
			return adjusted
		}
	}

	private func knownInMemoryArticle(matching article: Recommendation) -> Recommendation? {
		if let detachedSelectedArticle,
			articlesMatch(detachedSelectedArticle, article)
			|| Self.normalizedQueuedMutationItemID(detachedSelectedArticle.id)
			== Self.normalizedQueuedMutationItemID(article.id)
			|| Self.normalizedQueuedMutationItemID(detachedSelectedArticle.readerId)
			== Self.normalizedQueuedMutationItemID(article.readerId) {
			return detachedSelectedArticle
		}

		for collectionID in articleCache.keys.sorted() {
			if let known = articleCache[collectionID]?.first(where: {
				articlesMatch($0, article)
					|| Self.normalizedQueuedMutationItemID($0.id)
					== Self.normalizedQueuedMutationItemID(article.id)
					|| Self.normalizedQueuedMutationItemID($0.readerId)
					== Self.normalizedQueuedMutationItemID(article.readerId)
			}) {
				return known
			}
		}
		return nil
	}

	private func applyPendingArticleStates(_ articles: [Recommendation]) -> [Recommendation] {
		articles.filter { isPendingSavedRemoval($0) == false }.map { article in
			let aliases = ReaderArticleIdentity.aliases(id: article.id, readerID: article.readerId)
			let pending = aliases.compactMap { pendingArticleStates[$0] }.reduce(
				into: PendingArticleState(),
			) { result, state in
				result.isRead = state.isRead ?? result.isRead
				result.isStarred = state.isStarred ?? result.isStarred
			}
			let read = pending.isRead ?? article.isRead
			let starred = pending.isStarred ?? article.isStarred
			guard read != article.isRead || starred != article.isStarred else { return article }
			return articleWithStatuses(from: article, preserving: article, read: read, starred: starred)
		}
	}

	private func preserveArticleStatesChangedSince(
		_ articles: [Recommendation],
		since revisionsAtStart: [String: PendingArticleStateRevision],
	) -> [Recommendation] {
		articles.map { article in
			let aliases = ReaderArticleIdentity.aliases(id: article.id, readerID: article.readerId)
			var preserveRead = false
			var preserveStarred = false
			for alias in aliases {
				let currentRevision = localArticleStateRevisions[alias]
				let initialRevision = revisionsAtStart[alias]
				if (currentRevision?.read ?? 0) > (initialRevision?.read ?? 0) { preserveRead = true }
				if (currentRevision?.starred ?? 0) > (initialRevision?.starred ?? 0) { preserveStarred = true }
			}
			guard preserveRead || preserveStarred else { return article }
			let current = articleCache.values.lazy.flatMap { $0 }.first(where: { articlesMatch($0, article) })
			let ledgerState = aliases.compactMap { localArticleStates[$0] }.reduce(
				into: PendingArticleState(),
			) { result, state in
				result.isRead = state.isRead ?? result.isRead
				result.isStarred = state.isStarred ?? result.isStarred
			}
			guard current != nil || ledgerState.isRead != nil || ledgerState.isStarred != nil else { return article }
			let read = preserveRead ? current?.isRead ?? ledgerState.isRead : nil
			let starred = preserveStarred ? current?.isStarred ?? ledgerState.isStarred : nil
			return articleWithStatuses(from: article, preserving: current ?? article, read: read, starred: starred)
		}
	}

	private enum PendingArticleField {
		case read
		case starred
	}

	private func rememberPendingArticleStates(_ mutation: OfflineMutation) {
		guard let value = mutation.value else { return }
		let field: PendingArticleField
		switch mutation.kind {
		case .setRead, .setReadBatch: field = .read
		case .setStarred: field = .starred
		default: return
		}
		nextPendingArticleStateRevision += 1
		let revision = nextPendingArticleStateRevision
		for itemID in mutation.itemIds {
			let key = ReaderArticleIdentity.normalized(itemID)
			guard key.isEmpty == false else { continue }
			var state = pendingArticleStates[key, default: PendingArticleState()]
			var revisions = pendingArticleStateRevisions[key, default: PendingArticleStateRevision()]
			var localState = localArticleStates[key, default: PendingArticleState()]
			var localRevisions = localArticleStateRevisions[key, default: PendingArticleStateRevision()]
			switch field {
			case .read:
				state.isRead = value
				revisions.read = revision
				localState.isRead = value
				localRevisions.read = revision
			case .starred:
				state.isStarred = value
				revisions.starred = revision
				localState.isStarred = value
				localRevisions.starred = revision
			}
			pendingArticleStates[key] = state
			pendingArticleStateRevisions[key] = revisions
			localArticleStates[key] = localState
			localArticleStateRevisions[key] = localRevisions
		}
	}

	private func pendingArticleStates(
		from pendingMutations: [PendingOfflineMutation],
	) -> [String: PendingArticleState] {
		var states: [String: PendingArticleState] = [:]
		for pending in pendingMutations {
			guard let value = pending.mutation.value else { continue }
			let field: PendingArticleField
			switch pending.mutation.kind {
			case .setRead, .setReadBatch: field = .read
			case .setStarred: field = .starred
			default: continue
			}
			for itemID in pending.mutation.itemIds {
				let key = ReaderArticleIdentity.normalized(itemID)
				guard key.isEmpty == false else { continue }
				var state = states[key, default: PendingArticleState()]
				switch field {
				case .read: state.isRead = value
				case .starred: state.isStarred = value
				}
				states[key] = state
			}
		}
		return states
	}

	private func refreshPendingArticleStates(accountID: String) async {
		guard session?.storageIdentity == accountID, Task.isCancelled == false else { return }
		let context = OperationContext(
			accountID: accountID,
			generation: libraryGeneration,
			preparationID: activeOfflinePreparationID,
		)
		let revisionsAtStart = pendingArticleStateRevisions
		// A newer choice can follow any FIFO prefix, so match the complete page overlay.
		guard let pendingMutations = try? await offlineStore.pendingMutations(accountID: accountID, limit: Int.max) else {
			return
		}
		guard isCurrentOperation(context), Task.isCancelled == false else { return }
		pendingSavedRemovalIDs = Set(pendingMutations
			.filter { $0.mutation.kind == .removeSaved }
			.flatMap(\.mutation.itemIds)
			.map(ReaderArticleIdentity.normalized))
		let durableStates = pendingArticleStates(from: pendingMutations)
		let keys = Set(pendingArticleStates.keys).union(durableStates.keys)
		// The outbox read above may predate a change still on its way to the store.
		for key in keys where unsettledArticleStateKeys[key] == nil {
			let durable = durableStates[key]
			var current = pendingArticleStates[key, default: PendingArticleState()]
			let currentRevisions = pendingArticleStateRevisions[key] ?? PendingArticleStateRevision()
			let initialRevisions = revisionsAtStart[key] ?? PendingArticleStateRevision()
			if currentRevisions.read == initialRevisions.read { current.isRead = durable?.isRead }
			if currentRevisions.starred == initialRevisions.starred { current.isStarred = durable?.isStarred }
			if current.isRead == nil, current.isStarred == nil {
				pendingArticleStates[key] = nil
				pendingArticleStateRevisions[key] = nil
			} else {
				pendingArticleStates[key] = current
			}
		}
	}

	private static func normalizedQueuedMutationItemID(_ itemID: String) -> String {
		let prefix = "tag:google.com,2005:reader/item/"
		guard itemID.hasPrefix(prefix),
			let rowID = UInt64(String(itemID.dropFirst(prefix.count)), radix: 16) else {
			return itemID
		}
		return String(rowID)
	}

	private func hydrateCachedCollections(_ collectionIDs: Set<String>) async -> Bool {
		guard let context = accountContext() else { return false }
		guard collectionIDs.isEmpty == false else { return true }
		let unloadedIDs = collectionIDs.filter { articleCache[$0] == nil }
		let unloadedPaginationIDs = collectionIDs.filter {
			streamContinuations[$0] == nil && seenStreamContinuations[$0] == nil
		}
		guard unloadedIDs.isEmpty == false || unloadedPaginationIDs.isEmpty == false else {
			return true
		}
		guard let snapshot = try? await offlineStore.loadSnapshot(accountID: context.accountID) else {
			return isCurrentAccountOperation(context)
		}
		guard isCurrentAccountOperation(context) else { return false }
		for collectionID in unloadedIDs {
			if let articles = snapshot.articlesByCollection[collectionID] {
				// The snapshot may predate a read or star still on its way to the store.
				articleCache[collectionID] = applyPendingArticleStates(articles)
			}
		}
		for collectionID in unloadedPaginationIDs {
			if let continuation = snapshot.continuationsByCollection[collectionID] {
				streamContinuations[collectionID] = continuation
				seenStreamContinuations[collectionID] = [continuation]
				resolvedPaginationCollections.insert(collectionID)
			}
		}
		if let restoration = snapshot.restoration {
			for collectionID in collectionIDs where selectedArticleIDs[collectionID] == nil {
				selectedArticleIDs[collectionID] = restoration.selectedArticleIDs[collectionID]
			}
		}
		return true
	}

	private func persistCollections(_ collectionIDs: Set<String>) async {
		guard let context = accountContext() else { return }
		let savedNavigation = navigation
		let collections = collectionIDs.map { collectionID in
			(
				id: collectionID,
				articles: articleCache[collectionID],
				continuation: streamContinuations[collectionID],
				isRemoved: navigation.item(withID: collectionID) == nil,
			)
		}
		do {
			for collection in collections {
				// An unloaded collection still in navigation belongs to SQLite.
				// Removed IDs are explicit clears, even without loaded articles.
				if collection.articles != nil || collection.isRemoved {
					try await offlineStore.saveArticles(
						collection.articles ?? [],
						collectionID: collection.id,
						accountID: context.accountID,
					)
				}
				if collection.articles != nil || collection.isRemoved || collection.continuation != nil {
					try await offlineStore.saveCollectionContinuation(
						collection.continuation,
						collectionID: collection.id,
						accountID: context.accountID,
					)
				}
			}
			try await offlineStore.saveNavigation(savedNavigation, accountID: context.accountID)
			guard isCurrentAccountOperation(context) else { return }
			scheduleRestorationSave()
			await writeWidgetSnapshotOffMain()
		} catch {
			guard isCurrentAccountOperation(context) else { return }
			errorMessage = error.localizedDescription
		}
	}

	func clearError() {
		errorMessage = nil
	}

	func clearSettingsError() {
		settingsErrorMessage = nil
	}

	func clearPersonalizationError() {
		personalizationErrorMessage = nil
	}

	private func presentSettingsError(_ error: Error) {
		presentSettingsError(error.localizedDescription)
	}

	private func presentSettingsError(_ message: String) {
		settingsErrorMessage = message
	}

	func subscription(id: String) -> FeedSubscription? {
		subscriptions.first { $0.id == id }
	}

	private func sortedSubscriptions(_ values: [FeedSubscription]) -> [FeedSubscription] {
		values.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
	}

	private func normalizedFolderName(_ name: String?) -> String? {
		guard let name else {
			return nil
		}
		let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
		guard trimmed.isEmpty == false, trimmed.count <= 80 else {
			return nil
		}
		return trimmed
	}

	private func normalizedFolderNames(_ names: [String]) -> [String]? {
		var normalized: [String] = []
		for rawName in names {
			guard let name = normalizedFolderName(rawName) else {
				return nil
			}
			if normalized.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) == false {
				normalized.append(name)
			}
		}
		return normalized.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
	}

	private func persistLibraryAfterSubscriptionChange() async {
		guard let context = accountContext() else { return }
		let savedSubscriptions = subscriptions
		let savedNavigation = navigation
		do {
			try await offlineStore.saveSubscriptions(savedSubscriptions, accountID: context.accountID)
			try await offlineStore.saveNavigation(savedNavigation, accountID: context.accountID)
			guard isCurrentAccountOperation(context) else { return }
			scheduleRestorationSave()
		} catch {
			guard isCurrentAccountOperation(context) else { return }
			errorMessage = "Your library change is queued, but Pigeon could not update its saved library. \(error.localizedDescription)"
		}
	}

	private func feedItems(forStreamID streamID: String) -> [ReaderNavigationItem] {
		navigation.items.filter { $0.kind == .feed && $0.streamID == streamID }
	}

	private func feedItems(for subscription: FeedSubscription) -> [ReaderNavigationItem] {
		var items = feedItems(forStreamID: subscription.id)
		var knownIDs = Set(items.map(\.id))
		var folderIDs = subscription.categories.map(\.id).filter { $0.isEmpty == false }
		for folderName in subscription.folderNames {
			let folderID = folderStreamID(forName: folderName)
			if folderIDs.contains(folderID) == false {
				folderIDs.append(folderID)
			}
		}
		for folderID in folderIDs {
			let childID = "\(subscription.id)::\(folderID)"
			guard knownIDs.insert(childID).inserted else { continue }
			items.append(
				ReaderNavigationItem(
					id: childID,
					title: subscription.title,
					streamID: subscription.id,
					kind: .feed,
					unreadCount: 0,
					parentID: folderID,
					feedKey: subscription.feedKey,
					iconURL: subscription.iconUrl.flatMap(URL.init(string:)),
					smartSection: nil,
				),
			)
		}
		return items
	}

	@discardableResult
	private func remapMovedFeedState(
		streamID: String,
		feedKey: String,
		previousFeedItems: [ReaderNavigationItem],
		previousSelectedID: String,
		previousSelectedItem: ReaderNavigationItem?,
		preserveRemovedState: Bool = false,
	) -> Set<String> {
		let nextFeedItems = feedItems(forStreamID: streamID)
		var changedCollectionIDs = Set<String>()
		var reservedDestinationIDs = Set<String>()
		var mappings: [(from: String, to: String)] = []

		var unmatchedPreviousItems: [ReaderNavigationItem] = []
		for previousItem in previousFeedItems {
			if let matching = nextFeedItems.first(where: {
				$0.id == previousItem.id && reservedDestinationIDs.contains($0.id) == false
			}) {
				mappings.append((previousItem.id, matching.id))
				reservedDestinationIDs.insert(matching.id)
			} else {
				unmatchedPreviousItems.append(previousItem)
			}
		}

		for previousItem in unmatchedPreviousItems {
			if let matching = nextFeedItems.first(where: {
				$0.parentID == previousItem.parentID && reservedDestinationIDs.contains($0.id) == false
			}) {
				mappings.append((previousItem.id, matching.id))
				reservedDestinationIDs.insert(matching.id)
			} else if let fallback = nextFeedItems.first(where: { reservedDestinationIDs.contains($0.id) == false }) {
				mappings.append((previousItem.id, fallback.id))
				reservedDestinationIDs.insert(fallback.id)
			} else if preserveRemovedState, let fallback = nextFeedItems.first {
				// When deleting one folder from a multi-folder feed, every remaining
				// child already matched its previous row. Merge the removed row into a
				// surviving child instead of dropping its cached stories.
				mappings.append((previousItem.id, fallback.id))
			}
		}

		if let sourceID = mappings.first?.from ?? previousFeedItems.first?.id {
			for nextItem in nextFeedItems where reservedDestinationIDs.contains(nextItem.id) == false {
				mappings.append((sourceID, nextItem.id))
			}
		}

		for mapping in mappings {
			moveCollectionState(from: mapping.from, to: mapping.to)
			changedCollectionIDs.insert(mapping.from)
			changedCollectionIDs.insert(mapping.to)
		}

		let nextFeedIDs = Set(nextFeedItems.map(\.id))
		for previousItem in previousFeedItems where nextFeedIDs.contains(previousItem.id) == false {
			clearCollectionState(previousItem.id)
			changedCollectionIDs.insert(previousItem.id)
		}

		let feedStories = nextFeedItems
			.flatMap { articleCache[$0.id] ?? [] }
			.reduce(into: [Recommendation]()) { result, article in
				if result.contains(where: { articlesMatch($0, article) }) == false {
					result.append(article)
				}
			}
		let previousFolderIDs = Set(previousFeedItems.compactMap(\.parentID))
		let nextFolderIDs = Set(nextFeedItems.compactMap(\.parentID))
		for folderID in previousFolderIDs.subtracting(nextFolderIDs) {
			guard articleCache[folderID] != nil else { continue }
			articleCache[folderID]?.removeAll { articleBelongsToFeed($0, streamID: streamID, feedKey: feedKey) }
			changedCollectionIDs.insert(folderID)
		}
		for folderID in nextFolderIDs {
			guard feedStories.isEmpty == false else { continue }
			// A surviving folder can have no row in SQLite because it was empty or
			// had never been loaded. Hydration above has already restored any stored
			// stories, so an absent entry is safe to initialize before merging the
			// affected feed's stories into the aggregate.
			if articleCache[folderID] == nil {
				articleCache[folderID] = []
			}
			mergeArticles(feedStories, into: folderID)
			changedCollectionIDs.insert(folderID)
		}

		if previousFeedItems.contains(where: { $0.id == previousSelectedID }) {
			let destinationID = mappings.first(where: { $0.from == previousSelectedID })?.to
				?? nextFeedItems.first?.id
			if let destinationID, let destination = navigation.item(withID: destinationID) {
				select(item: destination)
			} else {
				select(section: firstEnabledSmartSection)
			}
		} else if previousSelectedItem?.kind == .folder, navigation.item(withID: previousSelectedID) == nil {
			select(section: firstEnabledSmartSection)
		}

		return changedCollectionIDs
	}

	private func articleBelongsToFeed(_ article: Recommendation, streamID: String, feedKey: String) -> Bool {
		article.feedKey == streamID || article.feedKey == feedKey
	}

	private func moveCollectionState(from sourceID: String, to destinationID: String) {
		guard sourceID != destinationID else { return }
		if let incoming = articleCache[sourceID] {
			if articleCache[destinationID] == nil {
				articleCache[destinationID] = incoming
			} else {
				mergeArticles(incoming, into: destinationID)
			}
		}
		if sortOrders[destinationID] == nil, let sortOrder = sortOrders[sourceID] {
			sortOrders[destinationID] = sortOrder
		}
		if selectedArticleIDs[destinationID] == nil {
			selectedArticleIDs[destinationID] = selectedArticleIDs[sourceID]
		}
		if streamContinuations[destinationID] == nil {
			streamContinuations[destinationID] = streamContinuations[sourceID]
		}
		if seenStreamContinuations[destinationID] == nil {
			seenStreamContinuations[destinationID] = seenStreamContinuations[sourceID]
		}
		if collectionFreshness[destinationID] == nil {
			collectionFreshness[destinationID] = collectionFreshness[sourceID]
		}
		if resolvedPaginationCollections.contains(sourceID) {
			resolvedPaginationCollections.insert(destinationID)
		}
		if deferredInitialFeedPaginationCollectionID == sourceID {
			deferredInitialFeedPaginationCollectionID = destinationID
		}
		if let session {
			let sourceKey = ArticleFilterKey(sessionIdentity: session.articleFilterStorageIdentity, collectionID: sourceID)
			let destinationKey = ArticleFilterKey(
				sessionIdentity: session.articleFilterStorageIdentity,
				collectionID: destinationID,
			)
			if articleFilters[destinationKey] == nil, let filter = articleFilters[sourceKey] {
				articleFilters[destinationKey] = filter
				articleFilterStore.setFilter(filter, for: destinationID, session: session)
			}
		}
	}

	private func clearCollectionState(_ collectionID: String) {
		articleCache[collectionID] = nil
		sortOrders[collectionID] = nil
		selectedArticleIDs[collectionID] = nil
		resetStreamPagination(for: collectionID)
		resolvedPaginationCollections.remove(collectionID)
		collectionFreshness[collectionID] = nil
		if deferredInitialFeedPaginationCollectionID == collectionID {
			deferredInitialFeedPaginationCollectionID = nil
		}
		if let session {
			articleFilters[ArticleFilterKey(sessionIdentity: session.articleFilterStorageIdentity, collectionID: collectionID)] = nil
		}
	}

	private func mergeArticles(_ articles: [Recommendation], into collectionID: String) {
		var combined = articleCache[collectionID] ?? []
		for article in articles where combined.contains(where: { articlesMatch($0, article) }) == false {
			combined.append(article)
		}
		articleCache[collectionID] = sortOrder(for: collectionID).sorted(combined, feeds: articleFeedDirectory)
	}

	private func rebuildNavigationFromSubscriptions() {
		var feedCounts: [String: Int] = [:]
		for item in navigation.items where item.kind == .feed {
			feedCounts[item.streamID] = max(feedCounts[item.streamID, default: 0], item.unreadCount)
		}
		let readerSubscriptions = subscriptions.map { subscription in
			ReaderSubscription(
				id: subscription.id,
				title: subscription.title,
				categories: subscription.categories.map {
					ReaderSubscriptionCategory(id: $0.id, label: $0.label)
				},
				url: subscription.url.absoluteString,
				iconURL: subscription.iconUrl,
			)
		}
		let smartCounts = ReaderNavigationSmartCounts(
			forYou: navigation.item(withID: ReaderSection.forYou.rawValue)?.unreadCount ?? 0,
			today: navigation.item(withID: ReaderSection.today.rawValue)?.unreadCount ?? 0,
			unread: navigation.item(withID: ReaderSection.unread.rawValue)?.unreadCount ?? 0,
			starred: navigation.item(withID: ReaderSection.starred.rawValue)?.unreadCount ?? 0,
			saved: navigation.item(withID: ReaderSection.saved.rawValue)?.unreadCount ?? 0,
			lastSevenDays: navigation.item(withID: ReaderSection.lastSevenDays.rawValue)?.unreadCount ?? 0,
		)
		setNavigation(
			ReaderNavigationCatalog.make(
				subscriptions: readerSubscriptions,
				unreadCounts: feedCounts.map { ReaderUnreadCount(id: $0.key, count: $0.value) },
				smartCounts: smartCounts,
				savedStreamID: navigation.item(withID: ReaderSection.saved.rawValue)?.streamID,
			),
			markAsLoaded: true,
		)
	}

	private func updateSubscription(id: String, update: (inout FeedSubscription) -> Void) {
		guard let index = subscriptions.firstIndex(where: { $0.id == id }) else {
			return
		}
		update(&subscriptions[index])
		subscriptions = sortedSubscriptions(subscriptions)
	}

	private func applyFolderRename(from oldName: String, to newName: String) {
		for index in subscriptions.indices {
			for categoryIndex in subscriptions[index].categories.indices where subscriptions[index].categories[categoryIndex].label == oldName {
				subscriptions[index].categories[categoryIndex] = FeedCategory(
					id: folderStreamID(forName: newName),
					label: newName,
				)
			}
		}
		subscriptions = sortedSubscriptions(subscriptions)
	}

	private func folderStreamID(forName name: String) -> String {
		"user/-/label/\(name)"
	}

	@discardableResult
	private func remapFolderCollectionState(from oldName: String, to newName: String) -> Set<String> {
		let oldFolderID = folderStreamID(forName: oldName)
		let newFolderID = folderStreamID(forName: newName)
		remapCollectionState(from: oldFolderID, to: newFolderID)
		var changedCollectionIDs: Set<String> = [oldFolderID, newFolderID]
		for subscription in subscriptions where subscription.folderNames.contains(newName) {
			let oldChildID = "\(subscription.id)::\(oldFolderID)"
			let newChildID = "\(subscription.id)::\(newFolderID)"
			remapCollectionState(
				from: oldChildID,
				to: newChildID,
			)
			changedCollectionIDs.formUnion([oldChildID, newChildID])
		}
		return changedCollectionIDs
	}

	private func remapCollectionState(from oldID: String, to newID: String) {
		guard oldID != newID else {
			return
		}
		if selectedNavigationID == oldID {
			selectedNavigationID = newID
		}
		if cardStackRootID == oldID {
			cardStackRootID = newID
		}
		if storedCardFeedPath.contains(where: { $0.feedID == oldID }) {
			storedCardFeedPath = storedCardFeedPath.map { $0.feedID == oldID ? ReaderCardFeedDestination(feedID: newID) : $0 }
		}
		if activeSearchCollectionID == oldID {
			activeSearchCollectionID = newID
		}
		if deferredInitialFeedPaginationCollectionID == oldID {
			deferredInitialFeedPaginationCollectionID = newID
		}
		if let incomingArticles = articleCache.removeValue(forKey: oldID) {
			if articleCache[newID] == nil {
				articleCache[newID] = incomingArticles
			} else {
				mergeArticles(incomingArticles, into: newID)
			}
		}
		moveDictionaryValue(&sortOrders, from: oldID, to: newID)
		moveDictionaryValue(&selectedArticleIDs, from: oldID, to: newID)
		moveDictionaryValue(&streamContinuations, from: oldID, to: newID)
		moveDictionaryValue(&seenStreamContinuations, from: oldID, to: newID)
		moveDictionaryValue(&streamDayBounds, from: oldID, to: newID)
		// Requests capture the collection ID they started with. Do not transplant
		// their tokens to the renamed ID: their completion guards and defers still
		// use the old key, so doing so would leave the new collection permanently
		// marked as loading after the stale request is discarded.
		activeLoadIDs[oldID] = nil
		loadingCollections.remove(oldID)
		activeLoadMoreIDs[oldID] = nil
		loadingMoreCollections.remove(oldID)
		moveDictionaryValue(&loadMoreErrors, from: oldID, to: newID)
		moveDictionaryValue(&collectionFreshness, from: oldID, to: newID)
		moveDictionaryValue(&articleScrollOffsets, from: oldID, to: newID)
		if resolvedPaginationCollections.remove(oldID) != nil {
			resolvedPaginationCollections.insert(newID)
		}
		if navigation.expandedFolderIDs.remove(oldID) != nil {
			navigation.expandedFolderIDs.insert(newID)
		}

		let matchingFilterKeys = articleFilters.keys.filter { $0.collectionID == oldID }
		for key in matchingFilterKeys {
			guard let value = articleFilters.removeValue(forKey: key) else {
				continue
			}
			articleFilters[ArticleFilterKey(sessionIdentity: key.sessionIdentity, collectionID: newID)] = value
			if let session, key.sessionIdentity == session.articleFilterStorageIdentity {
				articleFilterStore.setFilter(value, for: newID, session: session)
			}
		}
	}

	private func moveDictionaryValue<Value>(_ dictionary: inout [String: Value], from oldID: String, to newID: String) {
		guard let value = dictionary.removeValue(forKey: oldID) else {
			return
		}
		dictionary[newID] = value
	}

	private func persistLibraryAfterFolderChange() async {
		guard let context = accountContext() else { return }
		let savedSubscriptions = subscriptions
		let savedNavigation = navigation
		do {
			try await offlineStore.saveSubscriptions(savedSubscriptions, accountID: context.accountID)
			try await offlineStore.saveNavigation(savedNavigation, accountID: context.accountID)
		} catch {
			guard isCurrentAccountOperation(context) else { return }
			errorMessage = "Your folder change is queued, but Pigeon could not update its saved library. \(error.localizedDescription)"
		}
	}

	private func markOlderThanCandidates(
		in collection: ReaderNavigationItem,
		olderThan date: Date,
	) -> [Recommendation] {
		let displayedArticles: [Recommendation]
		if activeSearchScope != nil, activeSearchCollectionID == collection.id {
			displayedArticles = displayedSearchResults
		} else {
			displayedArticles = articles(for: collection)
		}
		return displayedArticles.filter { $0.isRead == false && $0.receivedAt < date }
	}

	private func markStoriesAsRead(
		_ boundary: ReadBoundary,
		around article: Recommendation,
		in collection: ReaderNavigationItem,
		order: [Recommendation]? = nil,
		at position: Int? = nil,
	) async {
		let displayedArticles = order ?? markReadOrderArticles(in: collection)
		let copyIndex = position.flatMap { position in
			displayedArticles.indices.contains(position) && articlesMatch(displayedArticles[position], article)
				? position : nil
		}
		guard let boundaryIndex = copyIndex
			?? displayedArticles.firstIndex(where: { $0.id == article.id })
			?? displayedArticles.firstIndex(where: { articlesMatch($0, article) }) else {
			return
		}

		let candidates: ArraySlice<Recommendation>
		switch boundary {
		case .above:
			candidates = displayedArticles[..<boundaryIndex]
		case .below:
			candidates = displayedArticles.dropFirst(boundaryIndex + 1)[...]
		}

		var seenIdentifiers = Set<String>()
		let targets = candidates.filter { candidate in
			// The story's other copies are neither above nor below it.
			guard candidate.isRead == false, articlesMatch(candidate, article) == false else {
				return false
			}
			let identifiers = Set([candidate.id, candidate.readerId])
			guard identifiers.isDisjoint(with: seenIdentifiers) else {
				return false
			}
			seenIdentifiers.formUnion(identifiers)
			return true
		}
		await markArticlesAsRead(
			Array(targets),
			in: collection,
			scope: boundary == .above ? .above : .below,
			undoTitle: boundary == .above ? "Mark Above as Read" : "Mark Below as Read",
		)
	}

	private func markReadOrderArticles(in collection: ReaderNavigationItem) -> [Recommendation] {
		if activeSearchScope != nil, activeSearchCollectionID == collection.id {
			return displayedSearchResults
		}
		return articles(for: collection)
	}

	private func markArticlesAsRead(
		_ targets: [Recommendation],
		in collection: ReaderNavigationItem,
		scope: OfflineMutationScope,
		undoTitle: String,
	) async {
		guard targets.isEmpty == false else { return }
		// A bulk mark-read clears the list as before, kept rows included.
		resetKeptArticles()
		bulkReadUndo = BulkReadUndo(articles: targets, title: undoTitle, collectionID: collection.id)
		bulkReadUndoTitle = undoTitle
		await updateReadStateForArticles(targets, read: true, scope: scope)
	}

	private func updateReadStateForArticles(
		_ targets: [Recommendation],
		read: Bool,
		scope: OfflineMutationScope,
	) async {
		guard targets.isEmpty == false, let context = accountContext(), Task.isCancelled == false else { return }
		articleStateGeneration = UUID()
		let targetIDs = targets.map(\.readerId)
		for start in stride(from: 0, to: targetIDs.count, by: 200) {
			let end = min(start + 200, targetIDs.count)
			let mutation = OfflineMutation(
				kind: .setReadBatch,
				itemIds: Array(targetIDs[start..<end]),
				value: read,
					scope: scope,
				)
				guard await enqueueOfflineMutation(mutation) else { return }
				rememberPendingArticleStates(mutation)
			}

		let unreadID = ReaderSection.unread.rawValue
		let targetLookup = ReaderArticleLookup(targets)
		let cachedLookups = articleCache.mapValues(ReaderArticleLookup.init)
		let folderChildren = Dictionary(grouping: navigation.items.filter { $0.kind == .feed }, by: { $0.parentID ?? "" })
		var changedCollections = Set<String>()
		for collectionID in Array(articleCache.keys) where collectionID != unreadID {
			guard var cachedArticles = articleCache[collectionID] else { continue }
			var changed = false
			for index in cachedArticles.indices where targetLookup.firstIndex(matching: cachedArticles[index]) != nil {
				cachedArticles[index].isRead = read
				changed = true
			}
			if changed {
				articleCache[collectionID] = cachedArticles
				changedCollections.insert(collectionID)
			}
		}
		var updatedSearchResults = searchResults
		var searchChanged = false
		for index in updatedSearchResults.indices where targetLookup.firstIndex(matching: updatedSearchResults[index]) != nil {
			updatedSearchResults[index].isRead = read
			searchChanged = true
		}
		if searchChanged {
			searchResults = updatedSearchResults
		}

		if keptArticles.isEmpty == false || keptSearchArticles.isEmpty == false {
			for target in targets {
				updateKeptArticles(matching: target) { $0.isRead = read }
			}
		}
		if read == false {
			restoreUnreadMembership(for: targets, cachedLookups: cachedLookups)
		}
		var countDeltas: [String: Int] = [:]
		for target in targets {
			if read == false {
				forgetScrollRead(for: target)
			}
			// Keep Unread updates in target order so an open removed story retains
			// the same neighboring stories for reader navigation and Undo.
			if read {
				if var unreadArticles = articleCache[unreadID] {
					for index in unreadArticles.indices where articlesMatch(unreadArticles[index], target) {
						unreadArticles[index].isRead = true
					}
					articleCache[unreadID] = unreadArticles
				}
				syncUnreadMembership(for: target, read: true)
			}
			if articleCache[unreadID] != nil {
				changedCollections.insert(unreadID)
			}
			for (collectionID, delta) in navigationCountDeltas(
				for: target,
				fromRead: !read,
				toRead: read,
				cachedLookups: cachedLookups,
				folderChildren: folderChildren,
			) {
				countDeltas[collectionID, default: 0] += delta
			}
		}
		applyNavigationCountDeltas(countDeltas)
		reconcileCurrentArticleSelection()
		await persistCollections(changedCollections)
		guard isCurrentAccountOperation(context), Task.isCancelled == false else { return }
		await replayPendingMutations()
	}

	@discardableResult
	private func send(_ event: EngagementEvent, reportErrors: Bool = true) async -> Bool {
		guard let apiClient, let context = accountContext(for: apiClient) else {
			return false
		}
		do {
			try Task.checkCancellation()
			try await apiClient.sendEngagement([event])
			try Task.checkCancellation()
			return isCurrentAccountOperation(context)
		} catch let error where isCancellation(error) {
			return false
		} catch let error as PigeonError where error.isNonFatalEngagementFailure {
			return false
		} catch {
			guard isCurrentAccountOperation(context) else { return false }
			if reportErrors {
				errorMessage = error.localizedDescription
			}
			return false
		}
	}

	private func forgetScrollRead(for article: Recommendation) {
		scrollReadTriggered.remove(article.id)
		scrollReadTriggered.remove(article.readerId)
	}

	private func optimisticallyUpdateState(
		article: Recommendation,
		value: Bool,
		mutationName: String,
		keyPath: WritableKeyPath<Recommendation, Bool>,
		animation: Animation? = nil,
		offersUndo: Bool = false,
		expectedValue: Bool? = nil,
	) async {
		guard let accountID = session?.storageIdentity else { return }
		articleStateGeneration = UUID()
		let generation = libraryGeneration
		// The screen changes now. Only the store writes wait their turn, so a
		// second tap is as immediate as the first while the store is busy.
		let change = beginArticleStateChange(
			article: article,
			value: value,
			mutationName: mutationName,
			keyPath: keyPath,
			animation: animation,
			offersUndo: offersUndo,
			expectedValue: expectedValue,
			accountID: accountID,
		)
		let previousTask = articleMutationTask
		let task = Task { @MainActor [weak self] in
			await previousTask?.value
			guard let self, let change else { return }
			await self.settleArticleStateChange(change)
		}
		articleMutationTask = task
		await task.value
		guard session?.storageIdentity == accountID, libraryGeneration == generation else { return }
		await replayPendingMutations()
	}

	/// A story's flag and its pending-ledger entries as they were before a change.
	private struct ArticleStateBaseline {
		let value: Bool
		let pending: [(key: String, state: PendingArticleState?, revisions: PendingArticleStateRevision?)]
	}

	/// A read or star change that is on screen and not yet in the store.
	private struct ArticleStateChange {
		let articleID: String
		let mutation: OfflineMutation
		let field: ReaderArticleUndo.Field
		let keyPath: WritableKeyPath<Recommendation, Bool>
		let value: Bool
		let previousValue: Bool
		let ledgerKeys: [String]
		let baseline: ArticleStateBaseline
		let writtenRevision: Int
		let epoch: Int
		let changedCollections: Set<String>
		let accountID: String
	}

	/// Changes the screen and the pending ledger, and lists the story as
	/// unsettled. A tap during a sync used to wait until the store had finished
	/// the page it was writing. The ledger keeps a server page that lands in
	/// the meantime from putting the old state back; the unsettled list does
	/// the same for anything read from the store, which does not hold the
	/// change until `settleArticleStateChange` has run.
	private func beginArticleStateChange(
		article: Recommendation,
		value: Bool,
		mutationName: String,
		keyPath: WritableKeyPath<Recommendation, Bool>,
		animation: Animation?,
		offersUndo: Bool,
		expectedValue: Bool?,
		accountID: String,
	) -> ArticleStateChange? {
		let current = self.article(withId: article.id) ?? article
		let previousValue = current[keyPath: keyPath]
		guard expectedValue == nil || previousValue == expectedValue else { return nil }
		guard previousValue != value else { return nil }
		let field: ReaderArticleUndo.Field = mutationName == "read" ? .read : .starred
		let mutation = OfflineMutation(
			kind: mutationName == "read" ? .setRead : .setStarred,
			itemIds: [current.readerId],
			value: value,
			scope: .single,
		)
		let ledgerKeys = mutation.itemIds.map(ReaderArticleIdentity.normalized).filter { $0.isEmpty == false }
		let pendingBefore = ledgerKeys.map { (key: $0, state: pendingArticleStates[$0], revisions: pendingArticleStateRevisions[$0]) }
		rememberPendingArticleStates(mutation)
		let writtenRevision = nextPendingArticleStateRevision
		let changedCollections = applyArticleStateInMemory(
			current: current, value: value, previousValue: previousValue, field: field, keyPath: keyPath,
			animation: animation, offersUndo: offersUndo, expectedValue: expectedValue, accountID: accountID,
		)
		for key in ledgerKeys { unsettledArticleStateKeys[key, default: 0] += 1 }
		return ArticleStateChange(
			articleID: current.id, mutation: mutation, field: field, keyPath: keyPath, value: value,
			previousValue: previousValue, ledgerKeys: ledgerKeys,
			baseline: ArticleStateBaseline(value: previousValue, pending: pendingBefore),
			writtenRevision: writtenRevision, epoch: articleStateEpoch,
			changedCollections: changedCollections, accountID: accountID,
		)
	}

	/// Hands the change to the store, and puts the story back if it refuses.
	private func settleArticleStateChange(_ change: ArticleStateChange) async {
		// A sign-out or account change has already emptied the ledgers and the unsettled list.
		guard session?.storageIdentity == change.accountID, articleStateEpoch == change.epoch else { return }
		let outcome = await enqueueOfflineMutationOutcome(change.mutation)
		guard session?.storageIdentity == change.accountID, articleStateEpoch == change.epoch else { return }
		for key in change.ledgerKeys {
			let remaining = (unsettledArticleStateKeys[key] ?? 1) - 1
			unsettledArticleStateKeys[key] = remaining > 0 ? remaining : nil
		}
		let isRead = change.mutation.kind == .setRead
		let baselineKey = "\(isRead ? "read" : "starred")|\(change.articleID)"
		switch outcome {
		case .enqueued:
			refusedArticleStateBaselines[baselineKey] = nil
			await persistCollections(change.changedCollections)
		case .superseded:
			// Stored, and the library was reloaded meanwhile from a store that holds it.
			refusedArticleStateBaselines[baselineKey] = nil
		case .failed:
			// Nothing was stored, so nothing will be sent. The state to return to
			// is the one before the oldest refused change, not before this one.
			let baseline = refusedArticleStateBaselines.removeValue(forKey: baselineKey) ?? change.baseline
			func revision(_ revisions: PendingArticleStateRevision?) -> Int? {
				isRead ? revisions?.read : revisions?.starred
			}
			guard change.ledgerKeys.allSatisfy({ revision(pendingArticleStateRevisions[$0]) == change.writtenRevision }) else {
				// A newer choice for this story is on screen; leave it, and keep
				// the baseline in case the store refuses that one as well.
				refusedArticleStateBaselines[baselineKey] = baseline
				return
			}
			// The local ledger takes the restored value at a newer revision, so a
			// load in flight keeps it. The pending ledger returns, for this field
			// only, to what it held before: that is what the store still holds.
			rememberPendingArticleStates(OfflineMutation(
				kind: change.mutation.kind, itemIds: change.mutation.itemIds, value: baseline.value, scope: .single,
			))
			for entry in baseline.pending {
				var state = pendingArticleStates[entry.key, default: PendingArticleState()]
				var revisions = pendingArticleStateRevisions[entry.key, default: PendingArticleStateRevision()]
				if isRead {
					state.isRead = entry.state?.isRead
					revisions.read = entry.revisions?.read
				} else {
					state.isStarred = entry.state?.isStarred
					revisions.starred = entry.revisions?.starred
				}
				let isEmpty = state.isRead == nil && state.isStarred == nil
				pendingArticleStates[entry.key] = isEmpty ? nil : state
				pendingArticleStateRevisions[entry.key] = isEmpty ? nil : revisions
			}
			guard let shown = self.article(withId: change.articleID),
				shown[keyPath: change.keyPath] == change.value, baseline.value != change.value else { return }
			_ = applyArticleStateInMemory(
				current: shown, value: baseline.value, previousValue: change.value, field: change.field,
				keyPath: change.keyPath, animation: nil, offersUndo: false, expectedValue: nil, accountID: change.accountID,
			)
		}
	}

	/// The in-memory half of a read or star change: every cached copy of the
	/// story, the membership of Unread or Starred, the counts and the undo
	/// banner. Returns the collections whose rows changed.
	private func applyArticleStateInMemory(
		current: Recommendation,
		value: Bool,
		previousValue: Bool,
		field: ReaderArticleUndo.Field,
		keyPath: WritableKeyPath<Recommendation, Bool>,
		animation: Animation?,
		offersUndo: Bool,
		expectedValue: Bool?,
		accountID: String,
	) -> Set<String> {
		if field == .read {
			keepArticleLeavingDisplayedList(current, read: value)
		}
		var changedCollections = Set<String>()
		withAnimation(animation) {
			editorialArticles[current.id]?[keyPath: keyPath] = value
			updateKeptArticles(matching: current) { $0[keyPath: keyPath] = value }
			for collectionID in articleCache.keys {
				guard let index = articleCache[collectionID]?.firstIndex(where: { articlesMatch($0, current) }) else { continue }
				articleCache[collectionID]?[index][keyPath: keyPath] = value
				changedCollections.insert(collectionID)
			}
			updateSearchResults(matching: current) { result in
				result[keyPath: keyPath] = value
			}
			if field == .read {
				if value == false { forgetScrollRead(for: current) }
				syncUnreadMembership(for: current, read: value)
				if articleCache[ReaderSection.unread.rawValue] != nil {
					changedCollections.insert(ReaderSection.unread.rawValue)
				}
				adjustNavigationCounts(for: current, fromRead: previousValue, toRead: value)
				reconcileCurrentArticleSelection()
			} else {
				syncStarredMembership(for: current, starred: value)
				if articleCache[ReaderSection.starred.rawValue] != nil {
					changedCollections.insert(ReaderSection.starred.rawValue)
				}
				adjustStarredNavigationCount(for: current, fromStarred: previousValue, toStarred: value)
			}
			if offersUndo {
				articleUndo = ReaderArticleUndo(
					article: current,
					field: field,
					previousValue: previousValue,
					appliedValue: value,
					accountID: accountID,
				)
			} else if let undo = articleUndo,
				undo.field == field,
				articlesMatch(undo.article, current) {
				articleUndo = nil
			}
			if offersUndo || expectedValue != nil {
				articleListMutationArticleID = current.id
				articleListMutationRevision &+= 1
			}
		}
		return changedCollections
	}

	private func syncStarredMembership(for article: Recommendation, starred: Bool) {
		let starredID = ReaderSection.starred.rawValue
		guard var starredArticles = articleCache[starredID] else {
			return
		}

		if starred {
			if let index = starredArticles.firstIndex(where: { articlesMatch($0, article) }) {
				starredArticles[index].isStarred = true
			} else {
				var copy = cachedArticle(matching: article) ?? article
				copy.isStarred = true
				starredArticles.append(copy)
			}
			articleCache[starredID] = sortOrder(for: starredID).sorted(starredArticles, feeds: articleFeedDirectory)
			return
		}

		let removedWasSelected = selectedArticleIDs[starredID].map { remembered in
			remembered == article.id
				|| remembered == article.readerId
				|| starredArticles.contains(where: { $0.id == remembered && articlesMatch($0, article) })
		} ?? false
		articleCache[starredID] = starredArticles.filter { articlesMatch($0, article) == false }
		if keptArticles.collectionID == starredID {
			keptArticles.remove(article)
		}
		if removedWasSelected {
			selectedArticleIDs[starredID] = nil
			if selectedNavigationID == starredID {
				selectedArticleID = nil
				preferredCompactColumn = .content
			}
		}
	}
	private func restoreUnreadMembership(
		for targets: [Recommendation],
		cachedLookups: [String: ReaderArticleLookup],
	) {
		let unreadID = ReaderSection.unread.rawValue
		guard let first = targets.first, articleCache[unreadID] != nil else { return }
		// Normalize the existing rows with the original first-target behavior before
		// indexing accepted aliases. Skipped duplicate rows must not become bridges.
		syncUnreadMembership(for: first, read: false)
		guard var unreadArticles = articleCache[unreadID] else { return }
		var indicesByAlias: [String: Int] = [:]
		for (index, article) in unreadArticles.enumerated() {
			for alias in ReaderArticleIdentity.aliases(id: article.id, readerID: article.readerId) {
				indicesByAlias[alias] = index
			}
		}
		let otherCollectionIDs = articleCache.keys.filter { $0 != unreadID }
		for target in targets.dropFirst() {
			let aliases = ReaderArticleIdentity.aliases(id: target.id, readerID: target.readerId)
			let matchingIndices = Set(aliases.compactMap { indicesByAlias[$0] })
			if matchingIndices.isEmpty == false {
				for index in matchingIndices {
					unreadArticles[index].isRead = false
				}
			} else {
				let cached = otherCollectionIDs.lazy.compactMap { collectionID -> Recommendation? in
					guard let index = cachedLookups[collectionID]?.firstIndex(matching: target) else { return nil }
					return self.articleCache[collectionID]?[index]
				}.first
				var copy = cached ?? target
				copy.isRead = false
				let copyAliases = ReaderArticleIdentity.aliases(id: copy.id, readerID: copy.readerId)
				if copyAliases.allSatisfy({ indicesByAlias[$0] == nil }) {
					for alias in copyAliases {
						indicesByAlias[alias] = unreadArticles.count
					}
					unreadArticles.append(copy)
				}
			}
			if let detachedSelectedArticle, articlesMatch(detachedSelectedArticle, target) {
				clearDetachedSelectedArticle()
			}
		}
		articleCache[unreadID] = sortOrder(for: unreadID).sorted(unreadArticles, feeds: articleFeedDirectory)
	}

	private func syncUnreadMembership(for article: Recommendation, read: Bool) {
		let unreadID = ReaderSection.unread.rawValue
		guard var unreadArticles = articleCache[unreadID] else {
			return
		}

		if read {
			let removedWasSelected = selectedArticleIDs[unreadID].map { remembered in
				remembered == article.id
					|| remembered == article.readerId
					|| unreadArticles.contains {
						($0.id == remembered || $0.readerId == remembered) && articlesMatch($0, article)
					}
			} ?? false
			let isKeptInList = keptArticles.collectionID == unreadID && keptArticles.contains(article)
			let keepsOpenSelection = removedWasSelected
				&& selectedNavigationID == unreadID
				&& preferredCompactColumn == .detail
				&& isKeptInList == false
			if keepsOpenSelection {
				var detached = unreadArticles.first(where: { articlesMatch($0, article) }) ?? article
				detached.isRead = true
				detachedSelectedArticle = detached
				detachedSelectedArticleOrdering = unreadArticles
				selectedArticleID = detached.id
				selectedArticleIDs[unreadID] = detached.id
			}
			articleCache[unreadID] = unreadArticles.filter { articlesMatch($0, article) == false }
			if removedWasSelected && keepsOpenSelection == false && isKeptInList == false {
				selectedArticleIDs[unreadID] = nil
			}
			return
		}

		if unreadArticles.contains(where: { articlesMatch($0, article) }) {
			for index in unreadArticles.indices where articlesMatch(unreadArticles[index], article) {
				unreadArticles[index].isRead = false
			}
		} else {
			var copy = cachedArticle(matching: article) ?? article
			copy.isRead = false
			unreadArticles.append(copy)
		}
		articleCache[unreadID] = sortOrder(for: unreadID).sorted(deduplicatedArticles(unreadArticles), feeds: articleFeedDirectory)
		if let detachedSelectedArticle, articlesMatch(detachedSelectedArticle, article) {
			clearDetachedSelectedArticle()
		}
	}

	private func cachedArticle(matching article: Recommendation) -> Recommendation? {
		for cachedArticles in articleCache.values {
			if let match = cachedArticles.first(where: { articlesMatch($0, article) }) {
				return match
			}
		}
		return nil
	}

	private func updateSearchResults(
		matching article: Recommendation,
		update: (inout Recommendation) -> Void,
	) {
		guard searchResults.isEmpty == false else {
			return
		}
		var updated = searchResults
		var changed = false
		for index in updated.indices where articlesMatch(updated[index], article) {
			update(&updated[index])
			changed = true
		}
		if changed {
			searchResults = updated
		}
	}

	}
