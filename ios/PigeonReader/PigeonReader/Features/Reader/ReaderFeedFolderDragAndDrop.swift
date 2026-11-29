import SwiftUI

extension EdgeInsets {
	/// The library list's selection fill: 8pt past the row on each side.
	static let readerLibraryRow = EdgeInsets(top: 1, leading: -8, bottom: 1, trailing: -8)
}

extension View {
	/// Lets a library feed be dragged onto a folder, or onto Feeds.
	/// - Parameter folder: The folder the feed is shown in; `nil` under Feeds.
	func readerFeedDraggable(_ feed: ReaderNavigationItem, from folder: String?) -> some View {
		draggable(ReaderFeedDragItem(streamID: feed.streamID, sourceFolder: folder))
	}

	/// The outline a drop target shows while a feed hovers over it.
	/// - Parameter outlineInsets: Where the outline sits relative to the view;
	///   negative values draw it outside, as the library list's selection does.
	func readerFeedDropHighlight(
		_ isTargeted: Bool,
		cornerRadius: CGFloat = 8,
		outlineInsets: EdgeInsets = EdgeInsets(),
	) -> some View {
		overlay {
			if isTargeted {
				RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
					.strokeBorder(Color.accentColor, lineWidth: 2)
					.padding(outlineInsets)
					.allowsHitTesting(false)
			}
		}
	}

	/// Accepts library feeds dropped on a folder (or on Feeds when `folder` is
	/// `nil`), outlined while one hovers over it. Not inside a `List`: its
	/// collection view takes every drop itself (see `ReaderSidebarFeedDrop`).
	func readerFeedDropTarget(
		folder: String?,
		cornerRadius: CGFloat = 8,
		outlineInsets: EdgeInsets = EdgeInsets(),
	) -> some View {
		modifier(ReaderFeedDropTarget(folder: folder, cornerRadius: cornerRadius, outlineInsets: outlineInsets))
	}

	/// Reports whether drop targets that only matter mid-drag (Feeds, when
	/// every feed is filed) should be on screen: while a feed is dragged
	/// anywhere inside this view. iOS 26 cannot observe drag sessions, so
	/// there they are always on screen.
	@ViewBuilder
	func onReaderFeedDragChange(_ action: @escaping (Bool) -> Void) -> some View {
		if #available(iOS 27, *) {
			onDragSessionUpdated { session in
				switch session.phase {
				case .ended, .dataTransferCompleted:
					action(false)
				case .initial, .active, .ending:
					action(true)
				@unknown default:
					action(true)
				}
			}
		} else {
			onAppear { action(true) }
		}
	}
}

private struct ReaderFeedDropTarget: ViewModifier {
	@Environment(ReaderAppModel.self) private var model
	let folder: String?
	let cornerRadius: CGFloat
	let outlineInsets: EdgeInsets
	@State private var isTargeted = false

	func body(content: Content) -> some View {
		content
			.readerFeedDropHighlight(isTargeted, cornerRadius: cornerRadius, outlineInsets: outlineInsets)
			.dropDestination(for: ReaderFeedDragItem.self) { items, _ in
				// A drop that changes nothing is refused, so it springs back.
				let moving = items.filter { model.canDropFeed($0, onFolder: folder) }
				guard moving.isEmpty == false else { return false }
				Task {
					for item in moving {
						await model.dropFeed(item, onFolder: folder)
					}
				}
				return true
			} isTargeted: { targeted in
				isTargeted = targeted
			}
			.accessibilityDropPoint(.center, description: ReaderFeedFolderDrop.accessibilityDescription(folder: folder))
	}
}
