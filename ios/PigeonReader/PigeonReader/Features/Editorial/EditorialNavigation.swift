import SwiftUI

enum EditorialDestination: String, CaseIterable, Identifiable {
	case edition, links, stories

	var id: String { "editorial-" + rawValue }
	var title: String {
		switch self {
		case .edition: "Daily Edition"
		case .links: "Best Links"
		case .stories: "Stories"
		}
	}
	var symbol: String {
		switch self {
		case .edition: "newspaper"
		case .links: "link"
		case .stories: "bookmark.circle"
		}
	}
}

struct EditorialSheet: View {
	@Environment(ReaderAppModel.self) private var model
	@Environment(\.dismiss) private var dismiss
	let destination: EditorialDestination

	var body: some View {
		NavigationStack {
			Group {
				switch destination {
				case .edition: DailyEditionView()
				case .links: BestLinksView()
				case .stories: FollowedStoriesView().id(ObjectIdentifier(model.storyMutations))
				}
			}
			.navigationTitle(destination.title)
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button("Close", systemImage: "xmark") { dismiss() }
				}
			}
			.navigationDestination(for: EditorialArticle.self) { route in
				EditorialReader(id: route.id)
			}
		}
	}
}

struct EditorialArticle: Hashable, Identifiable {
	let id: String
}

struct EditorialReader: View {
	@Environment(ReaderAppModel.self) private var model
	@State private var article: Recommendation?
	@State private var failure: String?
	let id: String

	var body: some View {
		Group {
			if let article {
				ArticleReaderView(article: article, isEditorial: true)
			} else if let failure {
				EditorialFailure(message: failure, retry: load)
			} else {
				ProgressView("Loading article")
			}
		}
		.task(id: id) { await load() }
		.onDisappear { model.closeEditorialArticle(id: id) }
	}

	private func load() async {
		failure = nil
		do {
			article = try await model.openEditorialArticle(id: id)
		} catch {
			if !Task.isCancelled { failure = editorialMessage(error) }
		}
	}
}

func editorialMessage(_ error: Error) -> String {
	switch (error as? PigeonError)?.statusCode {
	case 404: "This isn’t available on your server."
	case 503: "The server is temporarily unavailable. Try again later."
	default: error.localizedDescription
	}
}

// A refresh and a picker change can overlap. Only the latest operation owns
// the displayed result, including the error and loading state.
@Observable
final class EditorialLoad<Value: Sendable> {
	private(set) var value: Value?
	private(set) var failure: String?
	private(set) var busy = false
	private var request = 0

	func run(_ client: PigeonAPIClient?, isCurrent: () -> Bool = { true },
		operation: (PigeonAPIClient) async throws -> Value) async {
		request += 1
		let current = request
		busy = true
		failure = nil
		defer { if current == request { busy = false } }
		do {
			guard let client else { throw PigeonError.authenticationFailed }
			let result = try await operation(client)
			guard current == request, !Task.isCancelled, isCurrent() else { return }
			value = result
		} catch {
			guard current == request, !Task.isCancelled, isCurrent() else { return }
			failure = editorialMessage(error)
		}
	}
}

struct EditorialFailure: View {
	let message: String
	let retry: () async -> Void

	var body: some View {
		VStack(spacing: 8) {
			Text(message).foregroundStyle(.pigeonDanger)
			Button("Try Again") { Task { await retry() } }.frame(minHeight: 44)
		}
		.frame(maxWidth: .infinity)
	}
}

struct EditorialHeadline: View {
	@Environment(\.readerTypeface) private var typeface
	@Environment(ReaderAppModel.self) private var model
	let title: String
	var lead = false

	var body: some View {
		Text(title)
			.font(ReaderTypography.title(typeface, size: ReaderTypography.scaledPointSize(
				lead ? 27 : 22, textScale: model.readerTypography.textScale
			), relativeTo: lead ? .title : .title2))
			.foregroundStyle(.primary)
			.multilineTextAlignment(.leading)
			.fixedSize(horizontal: false, vertical: true)
	}
}

enum EditorialActionLabel: View {
	case finishEdition, caughtUp

	var body: some View {
		Label(self == .finishEdition ? "Finish Edition" : "Mark Caught Up", systemImage: "checkmark.circle")
			.frame(minWidth: 44, maxWidth: self == .finishEdition ? .infinity : nil, minHeight: 44)
			.contentShape(Rectangle())
	}
}

struct EditorialSaveButton: View {
	@Environment(ReaderAppModel.self) private var model
	let url: URL
	let title: String
	var alreadySaved = false
	@State private var saving = false
	@State private var outcome: SaveForLaterOutcome?
	@State private var failure: String?

	var body: some View {
		let saved = alreadySaved || outcome?.isSuccess == true
		VStack(alignment: .leading, spacing: 4) {
			Button {
				saving = true
				failure = nil
				Task {
					defer { saving = false }
					do { outcome = try await model.saveForLater(url, title: title) }
					catch { failure = editorialMessage(error) }
				}
			} label: {
				Label(saved ? "Saved" : "Save", systemImage: saved ? "bookmark.fill" : "bookmark")
					.frame(minHeight: 44)
			}
			.disabled(saving || saved)
			.foregroundStyle(saved ? Color.pigeonKeep : Color.accentColor)
			if let outcome, outcome != .saved {
				Text(outcome.confirmationMessage).font(.footnote).foregroundStyle(.pigeonSecondary)
			}
			if let failure { Text(failure).font(.footnote).foregroundStyle(.pigeonDanger) }
		}
	}
}
