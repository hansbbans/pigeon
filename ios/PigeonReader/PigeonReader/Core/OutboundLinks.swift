import Foundation

struct OutboundDestination: Equatable, Identifiable, Sendable {
	let url: URL
	let host: String

	var id: String {
		url.absoluteString
	}

	init?(url: URL) {
		guard url.isSafeWebURL, let rawHost = url.host?.lowercased() else {
			return nil
		}
		let host = rawHost.hasSuffix(".") ? String(rawHost.dropLast()) : rawHost
		guard !host.isEmpty, host.utf8.count <= 253 else {
			return nil
		}
		let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.-")
		guard host.unicodeScalars.allSatisfy(allowed.contains) else {
			return nil
		}
		guard host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ label in
			!label.isEmpty && label.utf8.count <= 63 && !label.hasPrefix("-") && !label.hasSuffix("-")
		}) else {
			return nil
		}

		self.url = url
		self.host = host
	}
}

enum OutboundLinkChoice: Equatable, Sendable {
	case openInBrowser
	case readItLater
}

enum OutboundLinkRoute: Equatable, Sendable {
	case openInBrowser(OutboundDestination)
	case readItLater(OutboundDestination)
}

struct OutboundLinkChoiceState: Equatable, Sendable {
	private(set) var pendingDestination: OutboundDestination?

	var isDialogPresented: Bool {
		get { pendingDestination != nil }
		set {
			if newValue == false {
				pendingDestination = nil
			}
		}
	}

	mutating func accept(_ url: URL) -> OutboundDestination? {
		guard pendingDestination == nil, let destination = OutboundDestination(url: url) else {
			return nil
		}
		pendingDestination = destination
		return destination
	}

	mutating func choose(_ choice: OutboundLinkChoice) -> OutboundLinkRoute? {
		guard let destination = pendingDestination else {
			return nil
		}
		pendingDestination = nil

		switch choice {
		case .openInBrowser:
			return .openInBrowser(destination)
		case .readItLater:
			return .readItLater(destination)
		}
	}
}
