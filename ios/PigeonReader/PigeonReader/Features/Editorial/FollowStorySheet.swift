import SwiftUI

nonisolated struct StoryDraft: Equatable, Sendable {
	var title: String
	var terms = ""
	var cadence = StoryCadence.materialChanges

	init(title: String = "") {
		self.title = String(decoding: title.utf16.prefix(120), as: UTF16.self)
			.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FFFD}")))
	}

	var cleanTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

	var keywords: [String] {
		terms.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
	}

	var isValid: Bool {
		(3...120).contains(cleanTitle.utf16.count) && keywords.count <= 10
			&& keywords.allSatisfy { (2...60).contains($0.utf16.count) }
	}
}

struct StoryCadencePicker: View {
	@Binding var cadence: StoryCadence

	var body: some View {
		Picker("Cadence", selection: $cadence) {
			ForEach(StoryCadence.allCases, id: \.self) { value in
				Text(value.label).tag(value)
			}
		}
		.frame(minHeight: 44)
	}
}

struct FollowStorySheet: View {
	@Environment(ReaderAppModel.self) private var model
	@Environment(\.dismiss) private var dismiss
	@State private var draft: StoryDraft
	@State private var saving = false
	@State private var failure: String?
	let article: Recommendation?

	init(article: Recommendation? = nil) {
		self.article = article
		_draft = State(initialValue: StoryDraft(title: article?.title ?? ""))
	}

	var body: some View {
		NavigationStack {
			Form {
				Section {
					TextField("Story Title", text: $draft.title, axis: .vertical)
					TextField("Keywords", text: $draft.terms, axis: .vertical)
					StoryCadencePicker(cadence: $draft.cadence)
				} footer: {
					Text("Use a title of 3–120 characters. Separate up to 10 keywords with commas, or leave them blank for Pigeon to suggest them.")
				}
				if let failure { Text(failure).foregroundStyle(.pigeonDanger) }
			}
			.disabled(saving)
			.navigationTitle("Follow Story")
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button("Cancel", systemImage: "xmark") { dismiss() }.disabled(saving)
				}
				ToolbarItem(placement: .confirmationAction) {
					Button("Follow Story", systemImage: "checkmark") {
						saving = true
						Task { await follow() }
					}
					.accessibilityIdentifier("confirm-follow-story")
					.disabled(!draft.isValid || saving)
				}
			}
		}
		.interactiveDismissDisabled(saving)
	}

	private func follow() async {
		defer { saving = false }
		do {
			guard let client = model.apiClient else { throw PigeonError.authenticationFailed }
			var seed: String?
			if let article { seed = await model.editorialItemID(for: article) }
			_ = try await client.createFollowedStory(
				title: draft.cleanTitle, keywords: draft.keywords.isEmpty ? nil : draft.keywords,
				fromItemID: seed, cadence: draft.cadence,
			)
			dismiss()
		} catch { failure = editorialMessage(error) }
	}
}
