import Foundation

/// Builds the same authenticated image-proxy request used by in-article
/// `pigeon-image://` loads so zooming, lead images, and thumbnails cannot bypass Privacy Proxy.
nonisolated enum PrivacyProxiedImageRequest {
	static let maximumResponseBytes = 8 * 1_024 * 1_024

	static func authorizedRequest(for remoteURL: URL, session: PigeonSession) -> URLRequest? {
		guard remoteURL.isSafeWebURL else {
			return nil
		}

		var endpoint = URLComponents(
			url: session.baseURL.appending(path: "api/v1/image-proxy"),
			resolvingAgainstBaseURL: false,
		)
		endpoint?.queryItems = [URLQueryItem(name: "url", value: remoteURL.absoluteString)]
		guard let endpointURL = endpoint?.url else {
			return nil
		}

		var request = URLRequest(url: endpointURL)
		request.timeoutInterval = 20
		request.cachePolicy = .returnCacheDataElseLoad
		request.setValue("GoogleLogin auth=pigeon/\(session.token)", forHTTPHeaderField: "Authorization")
		return request
	}

	static func loadRequest(
		for remoteURL: URL,
		policy: ReaderRemoteImagePolicy,
		session: PigeonSession?,
	) -> URLRequest? {
		switch policy {
		case .privacyProxied:
			guard let session else {
				return nil
			}
			return authorizedRequest(for: remoteURL, session: session)
		case .normal, .blocked:
			guard remoteURL.isSafeWebURL else {
				return nil
			}
			return URLRequest(url: remoteURL)
		}
	}

	static func isAllowedRemoteURL(_ url: URL) -> Bool {
		url.isSafeWebURL
	}
}

/// Decides whether a Reader View lead image that is not in the body HTML
/// should appear, and how it is fetched.
nonisolated enum ArticleLeadImageRequest {
	static let maximumResponseBytes = PrivacyProxiedImageRequest.maximumResponseBytes

	@MainActor
	static func loaderIdentity(
		for remoteURL: URL,
		policy: ReaderRemoteImagePolicy,
		session: PigeonSession?,
	) -> String {
		[
			remoteURL.absoluteString,
			policy.rawValue,
			session?.storageIdentity ?? "no-session",
		].joined(separator: "\u{0}")
	}

	static func shouldShowFallback(policy: ReaderRemoteImagePolicy, session: PigeonSession?) -> Bool {
		switch policy {
		case .normal: true
		case .privacyProxied: session != nil
		case .blocked: false
		}
	}

	static func loadRequest(
		for remoteURL: URL,
		policy: ReaderRemoteImagePolicy,
		session: PigeonSession?,
	) -> URLRequest? {
		guard policy != .blocked else { return nil }
		return PrivacyProxiedImageRequest.loadRequest(for: remoteURL, policy: policy, session: session)
	}

	static func isAllowedRemoteURL(_ url: URL) -> Bool {
		url.isSafeWebURL
	}
}

/// Image-rich timeline thumbnails honor the same Remote Images policy as
/// in-article content. Ask Before Loading stays blocked until the reader
/// requests a specific image; Privacy Proxy never falls back to the publisher.
nonisolated enum ArticleListThumbnailRequest {
	static func loadRequest(
		for remoteURL: URL,
		policy: ReaderRemoteImagePolicy,
		session: PigeonSession?,
	) -> URLRequest? {
		ArticleLeadImageRequest.loadRequest(for: remoteURL, policy: policy, session: session)
	}

	static func thumbnailURL(in html: String, baseURL: URL?) -> URL? {
		StructuredHTMLSanitizer.imageURLs(in: html, baseURL: baseURL).first
	}
}
