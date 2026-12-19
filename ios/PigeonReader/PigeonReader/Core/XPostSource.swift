import Foundation

/// X serves a JavaScript-only page to anything but a full browser, so the
/// text of a post comes from FxTwitter's public JSON API instead
/// (https://github.com/FixTweet/FxTwitter). Defuddle renders that JSON; when
/// the post is an X Article it renders the whole article, not the post.
nonisolated enum XPostSource {
	private static let hosts: Set<String> = [
		"x.com", "www.x.com", "mobile.x.com",
		"twitter.com", "www.twitter.com", "mobile.twitter.com",
	]

	struct Post: Equatable, Sendable {
		/// `https://x.com/<handle>/status/<id>`: the form Defuddle's X extractor
		/// recognizes, whatever form the shared link took.
		let url: URL
		let apiURL: URL
	}

	/// The post a link points to (`/<handle>/status/<id>`, also `/statuses/`
	/// and `/i/web/status/<id>`), or nil for any other link.
	static func post(for url: URL) -> Post? {
		guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
			var host = url.host?.lowercased() else {
			return nil
		}
		if host.hasSuffix(".") { host.removeLast() }
		guard hosts.contains(host) else { return nil }

		var parts = url.pathComponents.filter { $0 != "/" }
		if parts.count >= 2, parts[0] == "i", parts[1] == "web" {
			parts.remove(at: 1)
		}
		guard parts.count >= 3,
			isHandle(parts[0]),
			parts[1] == "status" || parts[1] == "statuses",
			isPostID(parts[2]) else {
			return nil
		}
		guard let postURL = URL(string: "https://x.com/\(parts[0])/status/\(parts[2])"),
			let apiURL = URL(string: "https://api.fxtwitter.com/\(parts[0])/status/\(parts[2])") else {
			return nil
		}
		return Post(url: postURL, apiURL: apiURL)
	}

	/// True when an API response describes a post. FxTwitter answers some
	/// unknown addresses with an HTML page, and a missing post with
	/// `{"code":404}`, both with HTTP 200.
	static func isPost(_ data: Data) -> Bool {
		guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
			object["tweet"] is [String: Any] else {
			return false
		}
		return (object["code"] as? Int).map { 200..<300 ~= $0 } ?? true
	}

	private static func isHandle(_ value: String) -> Bool {
		(1...15).contains(value.count) && value.unicodeScalars.allSatisfy { scalar in
			scalar == "_" || (scalar.isASCII && CharacterSet.alphanumerics.contains(scalar))
		}
	}

	private static func isPostID(_ value: String) -> Bool {
		(1...25).contains(value.count) && value.unicodeScalars.allSatisfy { ("0"..."9").contains($0) }
	}
}
