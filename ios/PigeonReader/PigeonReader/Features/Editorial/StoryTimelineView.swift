import SwiftUI

struct StoryTimelineView: View {
	@Environment(ReaderAppModel.self) private var model
	@Environment(\.readerTypeface) private var typeface
	@State private var load = EditorialLoad<StoryTimelineResponse>()
	@State private var showRecaps = false
	let id: String
	let mutations: StoryMutationQueue

	var body: some View {
		ScrollView {
			LazyVStack(alignment: .leading, spacing: 16) {
				StoryMutationFailures(mutations: mutations)
				if let failure = load.failure {
					EditorialFailure(message: failure, retry: fetch)
				}
				if let timeline = load.value {
					controls(timeline)
					if !timeline.openQuestions.isEmpty {
						questions(timeline.openQuestions)
					}
					Toggle("Show Recaps (\(timeline.recapCount))", isOn: $showRecaps).frame(minHeight: 44)
					FrontPageRule(thickness: 2)
					if timeline.events.isEmpty {
						Text("New coverage will appear here.").foregroundStyle(.pigeonSecondary)
					}
					ForEach(timeline.visibleEvents(showRecaps: showRecaps)) { event in
						NavigationLink(value: EditorialArticle(id: event.itemId)) {
							eventLabel(event)
						}
						.buttonStyle(.plain)
						FrontPageRule(thickness: 0.5)
					}
				} else if load.busy {
					ProgressView().frame(maxWidth: .infinity)
				}
			}
			.frame(maxWidth: 640)
			.padding(20)
		}
		.navigationTitle("Timeline")
		.navigationBarTitleDisplayMode(.inline)
		.task(id: "\(id)-\(mutations.revision)") { await fetch() }
	}

	private func controls(_ timeline: StoryTimelineResponse) -> some View {
		let story = timeline.story
		return VStack(alignment: .leading, spacing: 8) {
			EditorialHeadline(title: story.title, lead: true).accessibilityAddTraits(.isHeader)
			Text(story.keywords.joined(separator: " · ")).font(.subheadline).foregroundStyle(.pigeonSecondary)
			StoryCadencePicker(cadence: Binding(get: { story.cadence }, set: { update(cadence: $0) }))
				.pickerStyle(.menu)
			Button { update(markViewed: true) } label: {
				EditorialActionLabel.caughtUp
			}
			.disabled(!timeline.events.contains(where: \.isNew))
		}
		.disabled(load.busy)
	}

	private func questions(_ questions: [StoryOpenQuestion]) -> some View {
		VStack(alignment: .leading, spacing: 8) {
			Text("Open Questions").font(.headline).accessibilityAddTraits(.isHeader)
			ForEach(questions, id: \.text) { question in
				NavigationLink(value: EditorialArticle(id: question.itemId)) {
					VStack(alignment: .leading, spacing: 4) {
						Text(question.text)
						Text(question.source).font(.footnote).foregroundStyle(.tint)
					}
					.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
					.contentShape(Rectangle())
				}
				.buttonStyle(.plain)
			}
		}
		.padding(16)
		.background(.regularMaterial, in: .rect(cornerRadius: 16))
	}

	private func eventLabel(_ event: StoryTimelineEvent) -> some View {
		VStack(alignment: .leading, spacing: 8) {
			Text(event.milestoneKind.rawValue.capitalized + (event.isNew ? " · New" : ""))
				.font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 4)
				.background(.regularMaterial, in: Capsule())
			let date = SavedArticleMetadata.parseDate(event.receivedAt)?.formatted(date: .abbreviated, time: .omitted)
			Text("\(date ?? event.receivedAt) · \(event.source)").font(.footnote).foregroundStyle(.pigeonSecondary)
			EditorialHeadline(title: event.title)
			if let excerpt = event.keyExcerpt {
				Text(excerpt).font(ReaderTypography.articleBody(textScale: model.readerTypography.textScale, typeface: typeface))
			}
		}
		.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
		.contentShape(Rectangle())
	}

	private func fetch() async {
		guard !mutations.busy else { return }
		await load.run(model.apiClient) { try await $0.fetchStoryTimeline(id: id) }
	}

	private func update(cadence: StoryCadence? = nil, markViewed: Bool? = nil) {
		let client = model.apiClient
		mutations.enqueue(markViewed == true ? "Mark Caught Up" : "Change Cadence") { [id] in
			guard let client else { throw PigeonError.authenticationFailed }
			_ = try await client.updateFollowedStory(id: id, cadence: cadence, markViewed: markViewed)
		}
	}
}
