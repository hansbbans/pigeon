import SwiftUI

struct WhatsNewCardView: View {
	@Environment(ReaderAppModel.self) private var model
	@Environment(\.readerTypeface) private var typeface
	@State private var visibleID: String?
	@State private var response: WhatsNewResponse?
	@State private var expanded = false
	@State private var sourceArticle: EditorialArticle?
	let article: Recommendation

	private var caption: Color {
		model.readerTypography.theme == .sepia ? PigeonPalette.sepiaCaption : .pigeonSecondary
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 0) {
			if let response, visibleID == article.id {
				DisclosureGroup(isExpanded: $expanded) {
					VStack(alignment: .leading, spacing: 12) {
						if let baseline = response.baseline {
							let date = SavedArticleMetadata.parseDate(baseline.readAt)?.formatted(date: .abbreviated, time: .omitted)
							Text("\(baseline.title) · \(baseline.source) · \(date ?? baseline.readAt)")
								.font(.subheadline).foregroundStyle(caption)
						}
						ForEach(Array(response.newDevelopments.enumerated()), id: \.offset) { _, change in
							VStack(alignment: .leading, spacing: 4) {
								Text("•  " + change.kind.capitalized).font(.caption.bold()).foregroundStyle(caption)
								Text(verbatim: change.text)
									.font(ReaderTypography.articleBody(textScale: model.readerTypography.textScale, typeface: typeface))
								source(change.source, id: change.itemId, url: change.originalURL)
							}
						}
						if response.repeatedCount > 0 {
							DisclosureGroup {
								ForEach(response.repeatedItems, id: \.itemId) { item in
									source("\(item.source) · \(item.title)", id: item.itemId, url: item.originalURL)
								}
							} label: {
								Text(response.repeatedCount == 1
									? "1 other article covered information you’ve already seen"
									: "\(response.repeatedCount) other articles covered information you’ve already seen")
									.font(.subheadline).foregroundStyle(caption).frame(minHeight: 44)
							}
						}
					}
					.frame(maxWidth: .infinity, alignment: .leading)
				} label: {
					Text("Since you last read about this").font(.headline).frame(minHeight: 44)
				}
				.accessibilityIdentifier("article-whats-new")
				.padding(.horizontal, 16)
				.padding(.vertical, 4)
				.overlay { RoundedRectangle(cornerRadius: 12).stroke(caption.opacity(0.4)).allowsHitTesting(false) }
				.tint(model.readerTypography.theme == .sepia ? PigeonPalette.sepiaLink : Color.accentColor)
				.sheet(item: $sourceArticle) { route in
					NavigationStack {
						EditorialReader(id: route.id)
							.toolbar {
								ToolbarItem(placement: .cancellationAction) {
									Button("Close", systemImage: "xmark") { sourceArticle = nil }
								}
							}
					}
				}
			}
		}
		.task(id: article.id) {
			response = nil
			expanded = false
			// An optional enrichment must never block reading on an older server.
			guard let id = await model.editorialItemID(for: article), !Task.isCancelled,
				let result = try? await model.apiClient?.fetchWhatsNew(itemID: id),
				!Task.isCancelled, result.shouldShow(for: id) else { return }
			visibleID = article.id
			response = result
		}
	}

	@ViewBuilder
	private func source(_ name: String, id: String, url: String?) -> some View {
		if let url, let destination = URL(string: url)?.safeWebURL {
			Link(destination: destination) {
				Label(name, systemImage: "arrow.up.right").frame(minHeight: 44)
			}
		} else if id != response?.itemId {
			Button { sourceArticle = EditorialArticle(id: id) } label: {
				Label(name, systemImage: "newspaper").frame(minHeight: 44)
			}
		} else {
			Text(name + " · This article").font(.footnote).foregroundStyle(caption)
		}
	}
}
