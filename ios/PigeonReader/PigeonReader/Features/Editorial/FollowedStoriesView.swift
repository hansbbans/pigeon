import SwiftUI

// Writes must survive navigation. The list and its timeline observe one
// revision per drained batch, independently of any intervening GET failures.
@MainActor @Observable
final class StoryMutationQueue {
	struct Failure: Identifiable {
		let id = UUID()
		let message: String
	}

	private var tasks: [Task<Void, Never>] = []
	private(set) var revision = 0
	private(set) var failures: [Failure] = []
	var busy: Bool { !tasks.isEmpty }

	func cancelAll() {
		for task in tasks { task.cancel() }
	}

	func refresh<Value: Sendable>(_ load: EditorialLoad<Value>, client: PigeonAPIClient?,
		operation: (PigeonAPIClient) async throws -> Value) async {
		guard !busy else { return }
		let current = revision
		await load.run(client, isCurrent: { !self.busy && self.revision == current }, operation: operation)
	}

	@discardableResult
	func enqueue(_ action: String, operation: @escaping @MainActor () async throws -> Void) -> Task<Void, Never> {
		let previous = tasks.last
		let task = Task {
			await previous?.value
			defer {
				tasks.removeFirst()
				if tasks.isEmpty { revision += 1 }
			}
			guard !Task.isCancelled else { return }
			do { try await operation() }
			catch {
				guard !Task.isCancelled else { return }
				failures.append(Failure(message: "\(action) — \(editorialMessage(error))"))
			}
		}
		tasks.append(task)
		return task
	}

	func dismiss(_ failure: Failure) {
		failures.removeAll { $0.id == failure.id }
	}
}

struct StoryMutationFailures: View {
	let mutations: StoryMutationQueue

	var body: some View {
		ForEach(mutations.failures) { failure in
			HStack {
				Text(failure.message).foregroundStyle(.pigeonDanger)
				Spacer()
				Button { mutations.dismiss(failure) } label: {
					Image(systemName: "xmark").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
				}
				.accessibilityLabel("Dismiss")
				.buttonStyle(.plain)
			}
		}
	}
}

struct FollowedStoriesView: View {
	@Environment(ReaderAppModel.self) private var model
	@State private var load = EditorialLoad<FollowedStoriesResponse>()
	private var mutations: StoryMutationQueue { model.storyMutations }
	@State private var adding = false
	@State private var pendingDeletion: FollowedStory?

	var body: some View {
		List {
			StoryMutationFailures(mutations: mutations)
			if let failure = load.failure {
				EditorialFailure(message: failure, retry: fetch)
			}
			if let page = load.value {
				if page.stories.isEmpty {
					ContentUnavailableView("No Stories Yet", systemImage: "bookmark.circle",
						description: Text("Follow a story here or from the More menu in an article."))
				}
				ForEach(StoryStatus.Group.allCases, id: \.self) { status in
					let group = page.stories.filter { $0.status.group == status }
					if !group.isEmpty {
						Section(status.rawValue) {
							ForEach(group) { story in
								NavigationLink(value: story) {
									VStack(alignment: .leading, spacing: 8) {
										EditorialHeadline(title: story.title)
										Text("\(story.cadence.label) · \(story.newUpdatesCount ?? 0) new updates")
											.font(.footnote).foregroundStyle(.pigeonSecondary)
										if story.weeklyDigestReady == true { Text("Weekly edition ready").font(.footnote.bold()) }
									}
									.padding(.vertical, 8)
								}
								.contextMenu { actions(for: story) }
								.swipeActions(allowsFullSwipe: false) { actions(for: story) }
							}
						}
					}
				}
			} else if load.busy || mutations.busy { ProgressView().frame(maxWidth: .infinity) }
		}
		.listStyle(.plain)
		.navigationDestination(for: FollowedStory.self) { StoryTimelineView(id: $0.id, mutations: mutations) }
		.toolbar {
			ToolbarItem(placement: .primaryAction) {
				Button("Follow Story", systemImage: "plus") { adding = true }
			}
		}
		.sheet(isPresented: $adding, onDismiss: { Task { await fetch() } }) { FollowStorySheet() }
		.confirmationDialog("Delete Story?", isPresented: Binding(
			get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }
		), presenting: pendingDeletion) { story in
			Button("Delete", role: .destructive) { change(story, status: nil) }
		} message: { story in
			Text("Stop following “\(story.title)” and delete its timeline? Your articles will stay in your library.")
		}
		.task(id: mutations.revision) { await fetch() }
		.refreshable { await fetch() }
	}

	@ViewBuilder
	private func actions(for story: FollowedStory) -> some View {
		Button("Delete", systemImage: "trash", role: .destructive) { pendingDeletion = story }
		if story.status.group != .other {
			statusActions(for: story)
		}
	}

	@ViewBuilder
	private func statusActions(for story: FollowedStory) -> some View {
		if story.status != .resolved {
			Button("Mark Resolved", systemImage: "checkmark.circle") { change(story, status: .resolved) }
		}
		let active = story.status == .active
		Button(active ? "Pause" : "Resume", systemImage: active ? "pause" : "play") {
			change(story, status: active ? .paused : .active)
		}
	}

	private func fetch() async {
		await mutations.refresh(load, client: model.apiClient) { try await $0.fetchFollowedStories() }
	}

	private func change(_ story: FollowedStory, status: StoryStatus?) {
		let client = model.apiClient
		mutations.enqueue(story.title) {
			guard let client else { throw PigeonError.authenticationFailed }
			if let status {
				_ = try await client.updateFollowedStory(id: story.id, status: status)
			} else {
				try await client.deleteFollowedStory(id: story.id)
			}
		}
	}
}
