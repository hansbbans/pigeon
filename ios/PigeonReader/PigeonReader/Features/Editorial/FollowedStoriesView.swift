import SwiftUI

struct FollowedStoriesView: View {
	@Environment(ReaderAppModel.self) private var model
	@State private var load = EditorialLoad<FollowedStoriesResponse>()
	@State private var adding = false
	@State private var pendingDeletion: FollowedStory?

	var body: some View {
		List {
			if let failure = load.failure {
				EditorialFailure(message: failure, retry: fetch)
			}
			if let page = load.value {
				if page.stories.isEmpty {
					ContentUnavailableView("No Stories Yet", systemImage: "bookmark.circle",
						description: Text("Follow a story here or from the More menu in an article."))
				}
				ForEach(StoryStatus.allCases, id: \.self) { status in
					let group = page.stories.filter { $0.status == status }
					if !group.isEmpty {
						Section(status.rawValue.capitalized) {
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
			} else if load.busy { ProgressView().frame(maxWidth: .infinity) }
		}
		.listStyle(.plain)
		.navigationDestination(for: FollowedStory.self) { StoryTimelineView(id: $0.id) }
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
		.task { await fetch() }
		.refreshable { await fetch() }
	}

	@ViewBuilder
	private func actions(for story: FollowedStory) -> some View {
		Button("Delete", systemImage: "trash", role: .destructive) { pendingDeletion = story }
		if story.status != .resolved {
			Button("Mark Resolved", systemImage: "checkmark.circle") { change(story, status: .resolved) }
		}
		let active = story.status == .active
		Button(active ? "Pause" : "Resume", systemImage: active ? "pause" : "play") {
			change(story, status: active ? .paused : .active)
		}
	}

	private func fetch() async {
		await load.run(model.apiClient) { try await $0.fetchFollowedStories() }
	}

	private func change(_ story: FollowedStory, status: StoryStatus?) {
		Task {
			await load.run(model.apiClient) { client in
				if let status {
					_ = try await client.updateFollowedStory(id: story.id, status: status)
				} else {
					try await client.deleteFollowedStory(id: story.id)
				}
				return try await client.fetchFollowedStories()
			}
		}
	}
}
