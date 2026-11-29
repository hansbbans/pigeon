import Foundation
import Testing
import UniformTypeIdentifiers
@testable import PigeonReader

/// Dragging a feed onto a folder moves it there; dropping it on Feeds takes it
/// out of every folder; a drop that changes nothing writes nothing.
struct ReaderFeedFolderDropTests {
	@Test func droppingAnUnfiledFeedOnAFolderFilesIt() {
		#expect(ReaderFeedFolderDrop.folders(after: [], from: nil, to: "Design") == ["Design"])
	}

	@Test func droppingOnAnotherFolderMovesTheFeedAndKeepsItsOtherFolders() {
		#expect(ReaderFeedFolderDrop.folders(after: ["Design"], from: "Design", to: "Studio") == ["Studio"])
		#expect(
			ReaderFeedFolderDrop.folders(after: ["Design", "News"], from: "Design", to: "Studio")
				== ["News", "Studio"]
		)
	}

	@Test func droppingOnFeedsTakesTheFeedOutOfEveryFolder() {
		#expect(ReaderFeedFolderDrop.folders(after: ["Design", "News"], from: "Design", to: nil) == [])
	}

	@Test func droppingOnAFolderTheFeedIsAlreadyInOnlyLeavesTheSourceFolder() {
		#expect(ReaderFeedFolderDrop.folders(after: ["Design", "News"], from: "Design", to: "News") == ["News"])
	}

	@Test func dropsThatChangeNothingReturnNil() {
		#expect(ReaderFeedFolderDrop.folders(after: ["Design"], from: "Design", to: "Design") == nil)
		#expect(ReaderFeedFolderDrop.folders(after: [], from: nil, to: nil) == nil)
		// From Feeds onto a folder it is already in (a stale drag).
		#expect(ReaderFeedFolderDrop.folders(after: ["Design"], from: nil, to: "Design") == nil)
	}

	@Test func theDragPayloadRoundTrips() throws {
		let item = ReaderFeedDragItem(streamID: "feed/1", sourceFolder: "Design")
		let data = try JSONEncoder().encode(item)
		#expect(try JSONDecoder().decode(ReaderFeedDragItem.self, from: data) == item)
		// Declared in Info.plist, so drags carry it as data rather than a dynamic type.
		#expect(UTType.pigeonFeed.identifier == "com.hans.pigeon.reader.feed")
		#expect(UTType.pigeonFeed.isDeclared)
		#expect(UTType.pigeonFeed.conforms(to: .data))
	}
}
