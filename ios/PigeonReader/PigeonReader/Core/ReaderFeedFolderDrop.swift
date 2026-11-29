import CoreTransferable
import Foundation
import UniformTypeIdentifiers

nonisolated extension UTType {
	/// A feed dragged within the library. Declared in Info.plist
	/// (`UTExportedTypeDeclarations`), so only Pigeon's own drags carry it.
	static let pigeonFeed = UTType(exportedAs: "com.hans.pigeon.reader.feed")
}

/// A feed picked up in the library, with the folder it was lifted from.
nonisolated struct ReaderFeedDragItem: Codable, Hashable, Sendable, Transferable {
	/// The subscription's stream ID, `feed/<id>`.
	let streamID: String
	/// The folder whose row or tile the feed was dragged out of; `nil` when it
	/// was dragged from Feeds.
	let sourceFolder: String?

	static var transferRepresentation: some TransferRepresentation {
		CodableRepresentation(contentType: .pigeonFeed)
	}
}

/// Where a dropped feed ends up. A drop moves rather than copies: the feed
/// leaves the folder it was dragged from and joins the one it lands on,
/// keeping any other folders it is in. A drop on Feeds takes it out of every
/// folder, so it shows where it was dropped.
nonisolated enum ReaderFeedFolderDrop {
	/// The feed's folders after the drop, or `nil` when the drop changes
	/// nothing (writers to the library must avoid no-op updates).
	/// - Parameter target: The folder dropped on; `nil` for Feeds.
	static func folders(after current: [String], from source: String?, to target: String?) -> [String]? {
		let next: [String]
		if let target {
			var remaining = current.filter { $0 != source }
			if remaining.contains(target) == false {
				remaining.append(target)
			}
			next = remaining
		} else {
			next = []
		}
		return Set(next) == Set(current) ? nil : next
	}

	/// What VoiceOver offers for dropping a feed on `folder` (`nil` for Feeds).
	static func accessibilityDescription(folder: String?) -> String {
		folder.map { "Move to \($0)" } ?? "Move to Feeds"
	}
}
