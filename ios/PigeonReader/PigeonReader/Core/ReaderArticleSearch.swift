import Foundation

nonisolated enum ReaderSearchScope: String, CaseIterable, Identifiable, Sendable {
	case collection
	case library

	var id: Self { self }
	var title: String {
		switch self {
		case .collection: "This View"
		case .library: "Full Library"
		}
	}
}

nonisolated struct ReaderArticleSearchRequest: Equatable, Sendable {
	let accountID: String?
	let collectionID: String
	let scope: ReaderSearchScope
	let query: String
	var attempt = 0

	var isActive: Bool { query.isEmpty == false }

	func sharesResultContext(with other: Self) -> Bool {
		accountID == other.accountID && collectionID == other.collectionID && scope == other.scope
	}
}

nonisolated enum ReaderArticleSearchOutcome: Equatable, Sendable {
	case completed, failed, cancelled
}

/// Pending is derived from the visible query, so it includes the typing debounce.
nonisolated struct ReaderArticleSearchPresentation {
	enum Phase: Equatable {
		case idle, searching, results, failed
	}

	private var settledRequest: ReaderArticleSearchRequest?
	private var resultRequest: ReaderArticleSearchRequest?
	private var didFail = false

	func phase(for request: ReaderArticleSearchRequest) -> Phase {
		guard request.isActive else { return .idle }
		guard settledRequest == request else { return .searching }
		return didFail ? .failed : .results
	}

	func canDisplayResults(for request: ReaderArticleSearchRequest) -> Bool {
		request.isActive && resultRequest?.sharesResultContext(with: request) == true
	}

	mutating func finish(
		_ request: ReaderArticleSearchRequest,
		outcome: ReaderArticleSearchOutcome,
		current: ReaderArticleSearchRequest,
	) {
		guard request == current, outcome != .cancelled else { return }
		settledRequest = request
		didFail = outcome == .failed
		if outcome == .completed { resultRequest = request }
	}
}
