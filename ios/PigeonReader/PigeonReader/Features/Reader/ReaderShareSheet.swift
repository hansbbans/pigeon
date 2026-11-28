import SwiftUI
import UIKit

struct ReaderShareSheet: UIViewControllerRepresentable {
	let items: [Any]

	init(items: [URL]) {
		self.items = items
	}

	init(text: String) {
		self.items = [text]
	}

	func makeUIViewController(context: Context) -> UIActivityViewController {
		UIActivityViewController(activityItems: items, applicationActivities: nil)
	}

	func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct ReaderTextShareSheet: View {
	let text: String

	var body: some View {
		ReaderShareSheet(text: text)
	}
}
