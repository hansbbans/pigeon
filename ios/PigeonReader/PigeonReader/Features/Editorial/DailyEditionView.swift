import SwiftUI

struct DailyEditionView: View {
	@Environment(ReaderAppModel.self) private var model
	@Environment(\.readerTypeface) private var typeface
	@AppStorage("pigeon.edition.budget") private var budget = DailyEditionBudget.fifteen
	@State private var load = EditorialLoad<(requested: DailyEditionBudget, edition: DailyEditionResponse)>()

	var body: some View {
		ScrollView {
			VStack(alignment: .leading, spacing: 20) {
				Picker("Reading Time", selection: $budget) {
					ForEach(DailyEditionBudget.allCases, id: \.self) { value in
						Text(value.title).tag(value)
					}
				}
				.pickerStyle(.segmented)
				.frame(minHeight: 44)
				if let failure = load.failure {
					EditorialFailure(message: failure) { await fetch() }
				}
				if let result = load.value, result.requested == budget {
					let edition = result.edition
					if edition.budgetMinutes != budget {
						Text("\(edition.budgetMinutes.title) edition").font(.subheadline)
					}
					masthead(edition)
					if edition.isCaughtUp {
						Label("You’re caught up", systemImage: "checkmark.circle")
							.font(.headline)
							.padding(20)
							.frame(maxWidth: .infinity)
							.background(.regularMaterial, in: .rect(cornerRadius: 16))
					}
					let sections = edition.sections
					if let lead = sections.lead { section("The Big Story", [lead], lead: true) }
					section("Worth Knowing", sections.worthKnowing)
					if let unexpected = sections.unexpected { section("Something Unexpected", [unexpected]) }
					if !edition.isCaughtUp {
						Button {
							Task {
								await load.run(model.apiClient) {
									let completed = try await $0.completeDailyEdition(
										date: edition.date, budget: edition.budgetMinutes
									)
									return (result.requested, completed)
								}
							}
						} label: {
							EditorialActionLabel.finishEdition
						}
						.disabled(load.busy)
					}
					section("For Later", sections.forLater, save: true)
				} else if load.busy {
					ProgressView().frame(maxWidth: .infinity)
				}
			}
			.frame(maxWidth: 640)
			.padding(.horizontal, 20)
			.padding(.bottom, 24)
		}
		.toolbar {
			ToolbarItem(placement: .primaryAction) {
				Button("Refresh", systemImage: "arrow.clockwise") { Task { await fetch(refresh: true) } }
					.disabled(load.busy)
			}
		}
		.task(id: budget) { await fetch() }
	}

	private func fetch(refresh: Bool = false) async {
		let selected = budget
		await load.run(model.apiClient) {
			(selected, try await $0.fetchDailyEdition(budget: selected, refresh: refresh))
		}
	}

	private func masthead(_ edition: DailyEditionResponse) -> some View {
		VStack(spacing: 8) {
			FrontPageRule(thickness: 2)
			Text("Daily Edition")
				.font(ReaderTypography.italic(typeface, size: ReaderTypography.scaledPointSize(
					38, textScale: model.readerTypography.textScale
				), relativeTo: .largeTitle))
				.accessibilityAddTraits(.isHeader)
			Text(edition.dateline.uppercased()).font(.caption2.bold()).tracking(0.8)
			FrontPageRule(thickness: 0.5)
			Text("\(edition.totalNewArticles) new articles from \(edition.totalSources) publications")
				.foregroundStyle(.pigeonSecondary)
			Text("\(edition.totalCount) worth your time · \(edition.estimatedMinutes) min")
			if edition.totalCount > 0 {
				ProgressView(value: Double(edition.completedCount), total: Double(edition.totalCount))
					.accessibilityLabel("Edition progress")
				Text("\(edition.completedCount) of \(edition.totalCount) read").font(.caption).foregroundStyle(.pigeonSecondary)
			}
		}
		.font(.subheadline)
		.multilineTextAlignment(.center)
	}

	@ViewBuilder
	private func section(_ title: String, _ stories: [DailyEditionStory], lead: Bool = false, save: Bool = false) -> some View {
		if !stories.isEmpty {
			VStack(alignment: .leading, spacing: 12) {
				Text(title).font(.headline).accessibilityAddTraits(.isHeader)
				ForEach(stories) { story in
					NavigationLink(value: EditorialArticle(id: story.id)) {
						VStack(alignment: .leading, spacing: 8) {
							Text(story.source.uppercased()).font(.caption2.bold()).tracking(0.8)
								.foregroundStyle(FrontPageKickerPalette.color(for: story.feedKey))
							EditorialHeadline(title: story.title, lead: lead)
							Text(story.explanation).font(.subheadline)
							Text("\(story.estimatedMinutes) min" + (story.isRead ? " · Read" : ""))
								.font(.footnote).foregroundStyle(.pigeonSecondary)
						}
						.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
						.contentShape(Rectangle())
					}
					.buttonStyle(.plain)
					.accessibilityIdentifier("edition-article-" + story.id)
					if let coverage = story.discovery.coverage, !coverage.isEmpty {
						ScrollView(.horizontal) {
							HStack {
								ForEach(coverage) { other in
									NavigationLink(value: EditorialArticle(id: other.id)) {
										Text(other.source).font(.subheadline).padding(.horizontal, 12)
											.frame(minHeight: 44).background(.regularMaterial, in: Capsule())
									}
								}
							}
						}
					}
					if save {
						if let raw = story.originalURL, let url = URL(string: raw)?.safeWebURL {
							EditorialSaveButton(url: url, title: story.title)
						} else {
							Text("No original link to save.").font(.footnote).foregroundStyle(.pigeonSecondary)
						}
					}
					FrontPageRule(thickness: 0.5)
				}
			}
		}
	}
}
