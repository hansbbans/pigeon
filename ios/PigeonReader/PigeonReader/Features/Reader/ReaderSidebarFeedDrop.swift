import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Feed drops in the library list. SwiftUI's `List` makes its collection
/// view's drop delegate its own, so `dropDestination` on a row never hears of
/// a drop. This stands in as that delegate: drops carrying a Pigeon feed land
/// on the folder, feed or Feeds row under the finger, found from the frames
/// the rows report; every other drop goes on to SwiftUI's delegate.
@MainActor
@Observable
final class ReaderSidebarFeedDrop: NSObject, UICollectionViewDropDelegate {
	/// The row a dragged feed would land on.
	private(set) var targetRowID: String?
	/// Whether a feed is being dragged over the list.
	private(set) var isDragging = false

	/// Applies a drop: the feed, and the folder it lands in (`nil` for Feeds).
	@ObservationIgnored var onDrop: ((ReaderFeedDragItem, String?) -> Void)?
	@ObservationIgnored private var targets: [String: Target] = [:]
	@ObservationIgnored private weak var listDelegate: (any UICollectionViewDropDelegate)?

	private struct Target {
		/// In the list's coordinate space (`ReaderSidebarCoordinateSpace`).
		var frame: CGRect
		var folder: String?
	}

	/// Takes over the list's drop delegate, keeping SwiftUI's to pass other
	/// drops on to. Rows call this through their scroll-view anchors on every
	/// update, so it takes the delegate back if SwiftUI ever sets its own again.
	func install(on scrollView: UIScrollView) {
		guard let collectionView = scrollView as? UICollectionView,
			collectionView.dropDelegate !== self else { return }
		listDelegate = collectionView.dropDelegate
		collectionView.dropDelegate = self
	}

	func setTarget(rowID: String, frame: CGRect, folder: String?) {
		targets[rowID] = Target(frame: frame, folder: folder)
	}

	func removeTarget(rowID: String) {
		targets[rowID] = nil
		if targetRowID == rowID {
			targetRowID = nil
		}
	}

	// MARK: UICollectionViewDropDelegate

	func collectionView(_ collectionView: UICollectionView, canHandle session: any UIDropSession) -> Bool {
		if carriesFeed(session) { return true }
		return listDelegate?.collectionView?(collectionView, canHandle: session) ?? false
	}

	func collectionView(_ collectionView: UICollectionView, dropSessionDidEnter session: any UIDropSession) {
		guard carriesFeed(session) else {
			listDelegate?.collectionView?(collectionView, dropSessionDidEnter: session)
			return
		}
		isDragging = true
	}

	func collectionView(
		_ collectionView: UICollectionView,
		dropSessionDidUpdate session: any UIDropSession,
		withDestinationIndexPath destinationIndexPath: IndexPath?,
	) -> UICollectionViewDropProposal {
		guard carriesFeed(session) else {
			return listDelegate?.collectionView?(
				collectionView,
				dropSessionDidUpdate: session,
				withDestinationIndexPath: destinationIndexPath,
			) ?? UICollectionViewDropProposal(operation: .cancel)
		}
		isDragging = true
		let rowID = targetRowID(at: session.location(in: collectionView), in: collectionView)
		if targetRowID != rowID {
			targetRowID = rowID
		}
		return UICollectionViewDropProposal(operation: rowID == nil ? .cancel : .move)
	}

	func collectionView(_ collectionView: UICollectionView, dropSessionDidExit session: any UIDropSession) {
		guard carriesFeed(session) else {
			listDelegate?.collectionView?(collectionView, dropSessionDidExit: session)
			return
		}
		targetRowID = nil
	}

	func collectionView(_ collectionView: UICollectionView, dropSessionDidEnd session: any UIDropSession) {
		guard carriesFeed(session) else {
			listDelegate?.collectionView?(collectionView, dropSessionDidEnd: session)
			return
		}
		targetRowID = nil
		isDragging = false
	}

	func collectionView(
		_ collectionView: UICollectionView,
		performDropWith coordinator: any UICollectionViewDropCoordinator,
	) {
		guard carriesFeed(coordinator.session) else {
			listDelegate?.collectionView(collectionView, performDropWith: coordinator)
			return
		}
		let location = coordinator.session.location(in: collectionView)
		let rowID = targetRowID(at: location, in: collectionView)
		targetRowID = nil
		guard let rowID, let target = targets[rowID] else { return }
		let folder = target.folder
		// Every feed in the session lands (on iPad a drag can carry several).
		for dropItem in coordinator.items {
			// Settle the lifted row onto the target, so the session ends cleanly.
			coordinator.drop(dropItem.dragItem, to: UIDragPreviewTarget(container: collectionView, center: location))
			_ = dropItem.dragItem.itemProvider.loadTransferable(type: ReaderFeedDragItem.self) { [weak self] result in
				guard case .success(let item) = result else { return }
				Task { @MainActor in
					self?.onDrop?(item, folder)
				}
			}
		}
	}

	func collectionView(
		_ collectionView: UICollectionView,
		dropPreviewParametersForItemAt indexPath: IndexPath,
	) -> UIDragPreviewParameters? {
		listDelegate?.collectionView?(collectionView, dropPreviewParametersForItemAt: indexPath)
	}

	// MARK: Private

	private func carriesFeed(_ session: any UIDropSession) -> Bool {
		session.hasItemsConforming(toTypeIdentifiers: [UTType.pigeonFeed.identifier])
	}

	/// Row frames are in the list's own space: the visible area, not the
	/// scrolled content.
	private func targetRowID(at location: CGPoint, in collectionView: UICollectionView) -> String? {
		let point = CGPoint(
			x: location.x - collectionView.contentOffset.x,
			y: location.y - collectionView.contentOffset.y,
		)
		return targets.first { $0.value.frame.contains(point) }?.key
	}
}

extension View {
	/// A library-list row that takes dropped feeds: into `folder`, or out of
	/// every folder when `folder` is `nil`.
	func readerSidebarFeedDropTarget(
		rowID: String,
		folder: String?,
		drop: ReaderSidebarFeedDrop,
	) -> some View {
		modifier(ReaderSidebarFeedDropTarget(rowID: rowID, folder: folder, drop: drop))
	}
}

/// Reads the hovered row here rather than in the list's body, so a drag
/// crossing rows redraws only the two rows it leaves and enters.
private struct ReaderSidebarFeedDropTarget: ViewModifier {
	let rowID: String
	let folder: String?
	let drop: ReaderSidebarFeedDrop

	func body(content: Content) -> some View {
		content
			.readerFeedDropHighlight(drop.targetRowID == rowID, outlineInsets: .readerLibraryRow)
			.onGeometryChange(for: CGRect.self) { geometry in
				geometry.frame(in: .named(ReaderSidebarCoordinateSpace.name))
			} action: { _, frame in
				drop.setTarget(rowID: rowID, frame: frame, folder: folder)
			}
			.onDisappear {
				drop.removeTarget(rowID: rowID)
			}
			.accessibilityDropPoint(.center, description: ReaderFeedFolderDrop.accessibilityDescription(folder: folder))
	}
}
