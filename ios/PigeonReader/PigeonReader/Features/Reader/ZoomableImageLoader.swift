import Combine
import CoreGraphics
import Foundation
import UIKit

nonisolated enum ZoomableImageGeometry {
	static func visibleCenterRatio(offset: CGPoint, viewport: CGSize, content: CGSize) -> CGPoint {
		CGPoint(
			x: content.width > 0 ? (offset.x + viewport.width / 2) / content.width : 0.5,
			y: content.height > 0 ? (offset.y + viewport.height / 2) / content.height : 0.5
		)
	}

	static func fittedSize(imageSize: CGSize, in viewportSize: CGSize) -> CGSize {
		guard imageSize.width.isFinite, imageSize.height.isFinite,
			viewportSize.width.isFinite, viewportSize.height.isFinite,
			imageSize.width > 0, imageSize.height > 0,
			viewportSize.width > 0, viewportSize.height > 0 else {
			return .zero
		}

		let scale = min(
			viewportSize.width / imageSize.width,
			viewportSize.height / imageSize.height,
		)
		guard scale.isFinite, scale > 0 else { return .zero }
		return CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
	}

	static func centeringInset(viewportSize: CGSize, contentSize: CGSize) -> CGSize {
		guard viewportSize.width.isFinite, viewportSize.height.isFinite,
			contentSize.width.isFinite, contentSize.height.isFinite else {
			return .zero
		}

		return CGSize(
			width: max((viewportSize.width - contentSize.width) / 2, 0),
			height: max((viewportSize.height - contentSize.height) / 2, 0),
		)
	}
}

nonisolated enum ZoomableImageInteraction {
	static let minimumZoomScale: CGFloat = 1
	static let maximumZoomScale: CGFloat = 5
	static let doubleTapZoomScale: CGFloat = 2.5
	static let accessibilityZoomStep: CGFloat = 1.5
	static let zoomedThreshold: CGFloat = 1.01

	static func clampedZoomScale(_ value: CGFloat) -> CGFloat {
		guard value.isFinite else { return minimumZoomScale }
		return min(max(value, minimumZoomScale), maximumZoomScale)
	}

	static func isZoomed(_ value: CGFloat) -> Bool {
		clampedZoomScale(value) > zoomedThreshold
	}

	static func canPanImage(at value: CGFloat) -> Bool {
		isZoomed(value)
	}

	static func canDismissSheet(at value: CGFloat) -> Bool {
		canPanImage(at: value) == false
	}

	static func shouldDismissAfterDrag(translation: CGPoint, velocity: CGPoint, zoomScale: CGFloat) -> Bool {
		guard canDismissSheet(at: zoomScale), translation.y > abs(translation.x), velocity.y >= 0 else {
			return false
		}
		return translation.y >= 100 || (translation.y >= 30 && velocity.y >= 800)
	}

	static func accessibilityIncrement(from value: CGFloat) -> CGFloat {
		clampedZoomScale(max(value, minimumZoomScale) * accessibilityZoomStep)
	}

	static func accessibilityDecrement(from value: CGFloat) -> CGFloat {
		clampedZoomScale(max(value, minimumZoomScale) / accessibilityZoomStep)
	}
}

nonisolated struct ZoomableImageCacheKey: Hashable, Sendable {
	let url: URL
	let policy: ReaderRemoteImagePolicy
	let sessionScope: String

	@MainActor
	init(url: URL, policy: ReaderRemoteImagePolicy, session: PigeonSession?) {
		self.url = url
		self.policy = policy
		self.sessionScope = session?.storageIdentity ?? "no-session"
	}

	var cacheIdentifier: String {
		[
			url.absoluteString,
			policy.rawValue,
			sessionScope,
		].joined(separator: "\u{0}")
	}
}

@MainActor
final class ZoomableImageMemoryCache {
	static let shared = ZoomableImageMemoryCache()

	private let cache: NSCache<NSString, UIImage>

	init(countLimit: Int = 12, totalCostLimit: Int = 64 * 1_024 * 1_024) {
		cache = NSCache<NSString, UIImage>()
		cache.countLimit = max(countLimit, 1)
		cache.totalCostLimit = max(totalCostLimit, 1)
	}

	func image(for key: ZoomableImageCacheKey) -> UIImage? {
		cache.object(forKey: key.cacheIdentifier as NSString)
	}

	func insert(_ image: UIImage, for key: ZoomableImageCacheKey) {
		cache.setObject(image, forKey: key.cacheIdentifier as NSString, cost: Self.cost(of: image))
	}

	private static func cost(of image: UIImage) -> Int {
		guard let cgImage = image.cgImage else { return 1 }
		let (rowCost, overflowed) = cgImage.bytesPerRow.multipliedReportingOverflow(by: cgImage.height)
		return overflowed ? Int.max : max(rowCost, 1)
	}
}

@MainActor
final class ZoomableImageLoader: ObservableObject {
	enum State {
		case loading
		case loaded(UIImage)
		case failed
	}

	static let maximumResponseBytes = 16 * 1_024 * 1_024
	static let maximumPixelDimension = 4_096

	let url: URL
	private let policy: ReaderRemoteImagePolicy
	private let session: PigeonSession?
	private let cacheKey: ZoomableImageCacheKey
	@Published private(set) var state: State = .loading
	private var activeRequestID: UUID?

	init(
		url: URL,
		policy: ReaderRemoteImagePolicy = .normal,
		session: PigeonSession? = nil,
	) {
		self.url = url
		self.policy = policy
		self.session = session
		self.cacheKey = ZoomableImageCacheKey(url: url, policy: policy, session: session)
	}

	func loadIfNeeded() async {
		if case .loaded = state { return }
		guard activeRequestID == nil else { return }

		let requestID = UUID()
		activeRequestID = requestID
		defer {
			if activeRequestID == requestID {
				activeRequestID = nil
			}
		}

		#if DEBUG
		if ProcessInfo.processInfo.arguments.contains("-reader-image-fixture") {
			guard activeRequestID == requestID, Task.isCancelled == false else { return }
			state = .loaded(Self.debugFixtureImage())
			return
		}
		#endif

		if let cachedImage = ZoomableImageMemoryCache.shared.image(for: cacheKey) {
			guard activeRequestID == requestID, Task.isCancelled == false else { return }
			state = .loaded(cachedImage)
			return
		}

		do {
			let image = try await fetchImage(from: url)
			try Task.checkCancellation()
			guard activeRequestID == requestID else { return }
			ZoomableImageMemoryCache.shared.insert(image, for: cacheKey)
			state = .loaded(image)
		} catch is CancellationError {
			// Leaving the sheet cancels its task; keep the loader ready to retry.
		} catch {
			guard activeRequestID == requestID, Task.isCancelled == false,
				Self.isCancellationError(error) == false else {
				return
			}
			state = .failed
		}
	}

	private func fetchImage(from url: URL) async throws -> UIImage {
		guard var request = PrivacyProxiedImageRequest.loadRequest(
			for: url,
			policy: policy,
			session: session,
		) else {
			throw URLError(.badURL)
		}
		// The proxy URL is shared across accounts. Keep its URLSession cache out of
		// the account boundary; the in-memory cache above is already scoped by the
		// authenticated session and remote-image policy.
		request.cachePolicy = policy == .privacyProxied
			? .reloadIgnoringLocalCacheData
			: .returnCacheDataElseLoad
		request.timeoutInterval = 30
		request.setValue("image/*", forHTTPHeaderField: "Accept")
		if policy == .privacyProxied {
			request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
		}

		let (data, response) = try await URLSession.shared.data(for: request)
		try Task.checkCancellation()
		guard data.count <= Self.maximumResponseBytes,
			let httpResponse = response as? HTTPURLResponse,
			(200..<300).contains(httpResponse.statusCode) else {
			throw URLError(.cannotDecodeContentData)
		}

		// UIImageReader performs ImageIO thumbnail decoding asynchronously. The
		// preferred size keeps a large publisher image from becoming a full
		// resolution allocation on the main actor.
		var configuration = UIImageReader.Configuration()
		configuration.preferredThumbnailSize = CGSize(
			width: Self.maximumPixelDimension,
			height: Self.maximumPixelDimension,
		)
		configuration.preparesImagesForDisplay = true
		guard let image = await UIImageReader(configuration: configuration).image(data: data),
			let cgImage = image.cgImage,
			max(cgImage.width, cgImage.height) <= Self.maximumPixelDimension else {
			throw URLError(.cannotDecodeContentData)
		}
		return image
	}

	private static func isCancellationError(_ error: Error) -> Bool {
		if let urlError = error as? URLError {
			return urlError.code == .cancelled
		}
		let nsError = error as NSError
		return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
	}

	#if DEBUG
	private static func debugFixtureImage() -> UIImage {
		let size = CGSize(width: 1_200, height: 800)
		let format = UIGraphicsImageRendererFormat()
		format.scale = 1
		format.opaque = true
		return UIGraphicsImageRenderer(size: size, format: format).image { rendererContext in
			UIColor(red: 0.08, green: 0.11, blue: 0.18, alpha: 1).setFill()
			rendererContext.cgContext.fill(CGRect(origin: .zero, size: size))

			UIColor(red: 0.18, green: 0.56, blue: 0.78, alpha: 1).setFill()
			rendererContext.cgContext.fill(CGRect(x: 80, y: 80, width: 1_040, height: 640))

			UIColor.white.setStroke()
			rendererContext.cgContext.setLineWidth(16)
			rendererContext.cgContext.stroke(
				CGRect(x: 160, y: 160, width: 880, height: 480),
			)
		}
	}
	#endif
}
