import SwiftUI

struct BestLinksView: View {
	@Environment(ReaderAppModel.self) private var model
	@State private var days = 14
	@State private var load = EditorialLoad<BestLinksResponse>()

	var body: some View {
		ScrollView {
			LazyVStack(alignment: .leading, spacing: 20) {
				Picker("Time Period", selection: $days) {
					ForEach([7, 14, 30], id: \.self) { Text("\($0) Days").tag($0) }
				}
				.pickerStyle(.segmented)
				.frame(minHeight: 44)
				if let failure = load.failure { EditorialFailure(message: failure, retry: fetch) }
				if let page = load.value, page.windowDays == days {
					if page.links.isEmpty {
						ContentUnavailableView("No Shared Links", systemImage: "link",
							description: Text("Try a longer time period to find links recommended by multiple publications."))
					}
					ForEach(page.links) { link in
						BestLinkCard(link: link)
						FrontPageRule(thickness: 0.5)
					}
				} else if load.busy {
					ProgressView().frame(maxWidth: .infinity)
				}
			}
			.frame(maxWidth: 640)
			.padding(20)
		}
		.task(id: days) { await fetch() }
		.refreshable { await fetch() }
	}

	private func fetch() async {
		let window = days
		await load.run(model.apiClient) { try await $0.fetchBestLinks(days: window) }
	}
}

private struct BestLinkCard: View {
	@Environment(\.readerTypeface) private var typeface
	@Environment(ReaderAppModel.self) private var model
	let link: BestLinkItem

	var body: some View {
		VStack(alignment: .leading, spacing: 8) {
			Text("Recommended by \(link.recommendationCount) publications · First linked by \(link.firstLinkedBy.source)")
				.font(.caption.weight(.semibold)).foregroundStyle(.pigeonSecondary)
			EditorialHeadline(title: link.title)
			Text(link.domain).font(.footnote).foregroundStyle(.pigeonSecondary)
			if let url = URL(string: link.url)?.safeWebURL {
				HStack {
					EditorialSaveButton(url: url, title: link.title, alreadySaved: link.isSaved)
					Spacer()
					Link(destination: url) {
						Label("Open Link", systemImage: "arrow.up.right.square").frame(minHeight: 44)
					}
				}
			}
			if !link.citations.isEmpty {
				DisclosureGroup {
					ForEach(Array(link.citations.enumerated()), id: \.offset) { _, citation in
						NavigationLink(value: EditorialArticle(id: citation.itemId)) {
							VStack(alignment: .leading, spacing: 8) {
								if let snippet = citation.contextSnippet {
									Text(snippet).font(ReaderTypography.articleBody(
										textScale: model.readerTypography.textScale, typeface: typeface
									))
								}
								Label("\(citation.source) · \(citation.itemTitle)", systemImage: "newspaper")
									.font(.subheadline).foregroundStyle(.tint)
							}
							.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
							.padding(.vertical, 8)
							.contentShape(Rectangle())
						}
						.buttonStyle(.plain)
					}
				} label: {
					Text("What Writers Said").frame(minHeight: 44)
				}
			}
		}
	}
}
