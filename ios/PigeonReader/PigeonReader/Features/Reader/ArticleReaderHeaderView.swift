import SwiftUI

struct ArticleReaderHeaderView: View {
	@Environment(\.showsReadingTime) private var showsReadingTime
	@Environment(\.readerTypeface) private var readerTypeface
	let article: Recommendation
	let selectedMode: ReaderMode
	let hasOriginalURL: Bool
	let textScale: Double
	let canUseReaderView: Bool
	let onSelectMode: (ReaderMode) -> Void
	let onOpenOriginal: () -> Void

	init(
		article: Recommendation,
		selectedMode: ReaderMode,
		hasOriginalURL: Bool,
		textScale: Double,
		canUseReaderView: Bool = true,
		onSelectMode: @escaping (ReaderMode) -> Void,
		onOpenOriginal: @escaping () -> Void,
	) {
		self.article = article
		self.selectedMode = selectedMode
		self.hasOriginalURL = hasOriginalURL
		self.textScale = textScale
		self.canUseReaderView = canUseReaderView
		self.onSelectMode = onSelectMode
		self.onOpenOriginal = onOpenOriginal
	}

	@ViewBuilder
	private var title: some View {
		let text = PaywallLabel.title(article.title, isPaywalled: article.isPaywalled)
			.font(ReaderTypography.articleTitle(textScale: textScale, typeface: readerTypeface))
			.bold()
			.fixedSize(horizontal: false, vertical: true)
			.frame(maxWidth: .infinity, alignment: .leading)
			.textSelection(.enabled)
		if article.isPaywalled == true {
			// Selectable text ignores label overrides and would read the paywall
			// flag as part of the title, so expose the title as its own element.
			// Other articles keep the selectable element for VoiceOver.
			text
				.accessibilityElement(children: .ignore)
				.accessibilityLabel(article.title)
				.accessibilityValue(PaywallLabel.accessibilityValue)
				.accessibilityAddTraits(.isStaticText)
		} else {
			text
		}
	}

	private var source: some View {
		Text(article.source)
			.font(.subheadline.weight(.semibold))
			.foregroundStyle(.tint)
	}

	private var dateline: some View {
		HStack(alignment: .firstTextBaseline) {
			Text(article.receivedAt, format: .dateTime.month(.wide).day().year())
				.font(.subheadline)
				.foregroundStyle(.pigeonSecondary)
			if let readingLength = article.readingLengthLabel(showsReadingTime: showsReadingTime) {
				Text("· \(readingLength)")
					.font(.subheadline)
					.foregroundStyle(.pigeonSecondary)
					.accessibilityIdentifier("article-reading-length")
			}
		}
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 12) {
			// A long feed name beside a long date does not fit a narrow column (an
			// iPad mini split view, large text). Stack them instead of wrapping both.
			ViewThatFits(in: .horizontal) {
				HStack(alignment: .firstTextBaseline) {
					source
					Spacer(minLength: 12)
					dateline
				}
				VStack(alignment: .leading, spacing: 4) {
					source
					dateline
				}
			}

			if let author = article.displayAuthor {
				Text(author)
					.font(.subheadline)
					.foregroundStyle(.pigeonSecondary)
					.textSelection(.enabled)
			}

			title

			if article.discovery?.exploring == true {
				Label("Exploring", systemImage: "safari")
					.font(.subheadline)
			}
			if let section = article.discovery?.section {
				Text("In this issue · \(section)").font(.subheadline)
			}
			if let coverage = article.discovery?.coverage, !coverage.isEmpty {
				DisclosureGroup("Other versions (\(coverage.count))") {
					ForEach(coverage) { story in
						if let raw = story.url, let url = URL(string: raw)?.safeWebURL {
							Link(story.source, destination: url)
						} else {
							Text(story.source)
						}
					}
				}
				.font(.subheadline)
			}

			HStack(spacing: 10) {
				Menu {
					ForEach(ReaderMode.allCases) { mode in
						Button {
							onSelectMode(mode)
						} label: {
							Label(mode.title, systemImage: mode.systemImage)
						}
						.disabled(
							mode != .feedContent
								&& (hasOriginalURL == false || (mode == .readerView && canUseReaderView == false)),
						)
					}
				} label: {
					Label(selectedMode.title, systemImage: selectedMode.systemImage)
				}
				.buttonStyle(.bordered)

				if hasOriginalURL {
					Button("Open original", systemImage: "safari", action: onOpenOriginal)
						.buttonStyle(.borderless)
				} else {
					Label("Original unavailable", systemImage: "link.badge.xmark")
						.foregroundStyle(.pigeonSecondary)
				}
			}
			.font(.subheadline)

			DisclosureGroup("Why this is here") {
				VStack(alignment: .leading, spacing: 8) {
					HStack(spacing: 10) {
						ScoreBadge(score: article.score)
						Text(article.learningState)
							.foregroundStyle(.pigeonSecondary)
						Text("\(article.sampleCount) signals")
							.foregroundStyle(.pigeonSecondary)
					}
					Text(article.explanation)
						.foregroundStyle(.pigeonSecondary)
						.textSelection(.enabled)
				}
				.font(.subheadline)
				.padding(.top, 4)
			}
			.tint(PigeonPalette.labelSecondary)
		}
	}
}
