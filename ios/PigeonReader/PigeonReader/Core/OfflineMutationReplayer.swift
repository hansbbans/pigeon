import Foundation

actor OfflineMutationReplayer {
	// The server accepts 100 actions but reserves its 40-query D1 budget per
	// action. Seven fits its successful worst-cost prefix; larger requests can
	// return budget failures that intentionally stop replay until the next sync.
	private static let maxActionsPerRequest = 7
	private static let maxItemIDsPerRequest = 200
	private let store: any OfflineLibraryStoring
	private var operationTails: [String: (id: UUID, task: Task<Void, Never>)] = [:]
	private var pendingResetCounts: [String: Int] = [:]

	init(store: any OfflineLibraryStoring) {
		self.store = store
	}

	/// Reset takes precedence over earlier local feedback. Capture its cutoff
	/// before waiting for an already-sent batch; later feedback remains durable.
	func resetPersonalization(accountID: String, apiClient: PigeonAPIClient) async throws {
		let startedAt = Date.now
		let previous = operationTails[accountID]?.task
		pendingResetCounts[accountID, default: 0] += 1
		let task = Task {
			defer {
				let remaining = (pendingResetCounts[accountID] ?? 1) - 1
				if remaining == 0 { pendingResetCounts.removeValue(forKey: accountID) }
				else { pendingResetCounts[accountID] = remaining }
			}
			let captured: Result<[String], any Error>
			do {
				captured = .success(try await store.pendingMutations(accountID: accountID, limit: Int.max)
					.filter { $0.mutation.kind == .feedback && $0.createdAt <= startedAt }
					.map(\.mutation.id))
			} catch { captured = .failure(error) }
			// Even a cancelled/failed waiter must not let later operations bypass
			// a predecessor whose HTTP request may still be applying on the server.
			await previous?.value
			try Task.checkCancellation()
			let feedbackIDs = try captured.get()
			try await apiClient.resetPersonalization()
			// Once DELETE succeeds, finish local cleanup even if the caller was
			// cancelled while the response arrived. Do not restore old feedback.
			for id in feedbackIDs { try await store.markMutationApplied(id: id, accountID: accountID) }
		}
		let operationID = track(task, accountID: accountID)
		try await waitForOperation(task, accountID: accountID, operationID: operationID)
	}

	private func track<T: Sendable>(_ task: Task<T, any Error>, accountID: String) -> UUID {
		let id = UUID()
		let completion = Task { _ = try? await task.value }
		operationTails[accountID] = (id, completion)
		return id
	}

	private func waitForOperation<T: Sendable>(
		_ task: Task<T, any Error>, accountID: String, operationID: UUID,
	) async throws -> T {
		defer {
			if operationTails[accountID]?.id == operationID { operationTails.removeValue(forKey: accountID) }
		}
		return try await withTaskCancellationHandler {
			try await task.value
		} onCancel: {
			// Cancellation belongs only to this operation, never its predecessor.
			task.cancel()
		}
	}

	/// Replays in FIFO pages. Applied and already-applied receipts are both terminal,
	/// which makes a lost HTTP response safe to retry without repeating the mutation.
	@discardableResult
	func replay(accountID: String, apiClient: PigeonAPIClient) async throws -> Int {
		let previous = operationTails[accountID]?.task
		let task = Task {
			await previous?.value
			return try await replayInTurn(accountID: accountID, apiClient: apiClient)
		}
		let operationID = track(task, accountID: accountID)
		return try await waitForOperation(task, accountID: accountID, operationID: operationID)
	}

	private func replayInTurn(accountID: String, apiClient: PigeonAPIClient) async throws -> Int {
		var appliedCount = 0
		while true {
			try Task.checkCancellation()
			if pendingResetCounts[accountID, default: 0] > 0 { return appliedCount }
			let pending = try await store.pendingMutations(accountID: accountID, limit: 100)
			if pendingResetCounts[accountID, default: 0] > 0 { return appliedCount }
			guard pending.isEmpty == false else { return appliedCount }
			var droppedInvalidMutation = false
			for action in pending {
				guard let validationError = Self.permanentValidationError(for: action.mutation) else {
					continue
				}
				try await store.recordMutationFailure(
					id: action.mutation.id,
					message: validationError,
					accountID: accountID,
				)
				try await store.markMutationApplied(id: action.mutation.id, accountID: accountID)
				droppedInvalidMutation = true
			}
			if droppedInvalidMutation {
				continue
			}
			var page: [PendingOfflineMutation] = []
			var itemIDCount = 0
			for action in pending {
				let nextCount = itemIDCount + action.mutation.itemIds.count
				if page.count >= Self.maxActionsPerRequest { break }
				if page.isEmpty == false, nextCount > Self.maxItemIDsPerRequest { break }
				page.append(action)
				itemIDCount = nextCount
			}

			// A reset may enter while validation awaited the store. Let an existing
			// sent batch settle, but never begin another page ahead of that reset.
			if pendingResetCounts[accountID, default: 0] > 0 { return appliedCount }
			try Task.checkCancellation()
			let response: OfflineMutationBatchResponse
			do {
				response = try await apiClient.sendMutations(page.map(\.mutation))
			} catch {
				for action in page {
					try? await store.recordMutationFailure(
						id: action.mutation.id,
						message: error.localizedDescription,
						accountID: accountID,
					)
				}
				throw error
			}
			let results = Dictionary(uniqueKeysWithValues: response.results.map { ($0.mutationId, $0) })
			var pageMadeProgress = false
			var pageHasFailure = false
			for action in page {
				guard let result = results[action.mutation.id] else {
					try await store.recordMutationFailure(
						id: action.mutation.id,
						message: "The server omitted this mutation result.",
						accountID: accountID,
					)
					pageHasFailure = true
					continue
				}
				switch result.status {
				case .applied, .alreadyApplied:
					try await store.markMutationApplied(id: action.mutation.id, accountID: accountID)
					appliedCount += 1
					pageMadeProgress = true
				case .failed:
					try await store.recordMutationFailure(
						id: action.mutation.id,
						message: result.error ?? "The server rejected this mutation.",
						accountID: accountID,
					)
					// The server uses `failed` for retryable resolution and D1 errors.
					// Keep the action queued, but still apply later successful receipts
					// from this page before stopping the replay.
					pageHasFailure = true
				}
			}

			// Omitted receipts stay queued. Stop this replay instead of immediately
			// resending them in a hot loop. Later launches/refreshes retry them.
			if pageHasFailure || pageMadeProgress == false { return appliedCount }
		}
	}

	private static func permanentValidationError(for mutation: OfflineMutation) -> String? {
		guard mutation.id.isEmpty == false, mutation.id.count <= 200 else {
			return "The mutation id is invalid."
		}
		guard mutation.itemIds.count <= 200,
			mutation.itemIds.allSatisfy({ $0.isEmpty == false && $0.count <= 200 }) else {
			return "The mutation references too many or invalid items."
		}

		switch mutation.kind {
		case .setRead, .setStarred:
			guard mutation.itemIds.count == 1, mutation.value != nil else {
				return "The item-state mutation is incomplete."
			}
		case .setReadBatch:
			guard mutation.itemIds.isEmpty == false, mutation.value != nil else {
				return "The bulk-read mutation is incomplete."
			}
		case .feedback:
			guard mutation.itemIds.count == 1,
				mutation.feedback.flatMap(EngagementEventType.init(rawValue:))?.isPreference == true else {
				return "The feedback mutation is invalid."
			}
		case .renameFeed:
			guard let feedID = mutation.feedId, feedID.isEmpty == false, feedID.count <= 300,
				let title = mutation.title?.trimmingCharacters(in: .whitespacesAndNewlines),
				title.isEmpty == false, title.count <= 200 else {
				return "The feed rename is invalid."
			}
		case .moveFeed:
			guard let feedID = mutation.feedId, feedID.isEmpty == false, feedID.count <= 300,
				(mutation.folders ?? []).allSatisfy({ $0.count <= 80 }) else {
				return "The feed move is invalid."
			}
		case .unsubscribeFeed, .restoreFeed:
			guard let feedID = mutation.feedId, feedID.isEmpty == false, feedID.count <= 300 else {
				return "The feed mutation is invalid."
			}
		case .setWordCount:
			guard mutation.itemIds.count == 1, let wordCount = mutation.wordCount, (1...2_000_000).contains(wordCount) else {
				return "The word-count report is invalid."
			}
		case .removeSaved:
			guard mutation.itemIds.isEmpty == false,
				mutation.itemIds.count <= 200,
				mutation.itemIds.allSatisfy(SavedItems.isRemovableItemID) else {
				return "The saved-item removal must name item IDs."
			}
		}
		return nil
	}
}
