import Foundation
@testable import PigeonReader

// The sanitizer as it was before it scanned bytes, copied verbatim (only the
// type is renamed), including its fixes for markup joined to another character
// (#253) and for a mark joined to an attribute's quote.
// StructuredHTMLSanitizerEquivalenceTests checks that the current sanitizer
// produces exactly what this one did, and the benchmark compares their speed.
// Do not change it to match new behavior.

nonisolated enum LegacyStructuredHTMLSanitizer {
	private static let allowedTags: Set<String> = [
		"a", "article", "aside", "blockquote", "br", "caption", "code", "col", "colgroup", "dd", "del",
		"div", "dl", "dt", "em", "figcaption", "figure", "h1", "h2", "h3", "h4", "h5", "h6", "hr",
		"i", "img", "li", "main", "ol", "p", "pre", "q", "section", "small", "span", "strong", "sub", "sup",
		"table", "tbody", "td", "tfoot", "th", "thead", "tr", "u", "ul",
	]
	private static let blockedTags: Set<String> = [
		"audio", "base", "button", "canvas", "embed", "form", "frame", "frameset", "head", "iframe", "input",
		"link", "math", "meta", "noscript", "object", "option", "script", "select", "source", "style", "svg",
		"template", "textarea", "title", "track", "video",
	]
	private static let voidTags: Set<String> = ["br", "col", "hr"]
	private static let allowedAttributes: Set<String> = [
		"alt", "aria-label", "cite", "colspan", "datetime", "decoding", "height", "href", "loading", "rowspan",
		"scope", "src", "srcset", "title", "width",
	]
	private static let imageSourceAttributePrecedence = ["src", "data-src", "data-original", "data-lazy-src"]
	private static let imageSrcsetAttributePrecedence = ["srcset", "data-srcset", "data-lazy-srcset"]

	/// Compiled once. Building these per tag made the sanitizer's cost scale
	/// with the number of tags times a regex compilation; an article has
	/// hundreds of tags and is sanitized on every save, sync and open.
	/// `NSRegularExpression` is immutable and safe to share between threads.
	nonisolated private struct Expressions: @unchecked Sendable {
		private static let valuePattern = #"\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))"#
		let attribute = try? NSRegularExpression(pattern: #"([A-Za-z_:][A-Za-z0-9:._-]*)"# + Expressions.valuePattern)
		let src = try? NSRegularExpression(pattern: #"\bsrc"# + Expressions.valuePattern, options: .caseInsensitive)
		let srcset = try? NSRegularExpression(pattern: #"\bsrcset"# + Expressions.valuePattern, options: .caseInsensitive)
	}

	private static let expressions = Expressions()

	static func sanitize(html: String, baseURL: URL?) -> String {
		var output = ""
		var cursor = html.startIndex
		var blockedTag: String?
		var blockedDepth = 0
		var unclosedScans = 0
		var noTagEndRemains = false

		while cursor < html.endIndex {
			guard let tagStart = html[cursor...].firstIndex(of: "<") else {
				if blockedTag == nil {
					appendText(html[cursor...], to: &output)
				}
				break
			}

			if blockedTag == nil, cursor < tagStart {
				appendText(html[cursor..<tagStart], to: &output)
			}

			if html[tagStart...].hasPrefix("<!--") {
				// A comment that never ends hides the rest, as it does in a browser.
				guard let commentEnd = commentEnd(in: html[tagStart...]) else { break }
				cursor = commentEnd
				continue
			}

			let tagEnd: String.Index?
			if noTagEndRemains {
				tagEnd = nil
			} else if unclosedScans < maxUnclosedScans {
				tagEnd = findTagEnd(in: html, startingAt: tagStart)
				if tagEnd == nil { unclosedScans += 1 }
			} else {
				tagEnd = html[tagStart...].firstIndex(of: ">")
				noTagEndRemains = tagEnd == nil
			}

			guard let tagEnd else {
				// Nothing closes this "<", or only an unmatched quote hides its
				// ">". Never copy what follows as it stands: it has not been
				// sanitized, and whatever markup comes after the body would
				// complete the tag. Do what a browser does instead, and keep
				// sanitizing afterwards.
				let next = html.index(after: tagStart)
				guard next < html.endIndex, startsTag(html[next]) else {
					// No tag name follows, so the "<" is text.
					if blockedTag == nil {
						output += "&lt;"
					}
					cursor = next
					continue
				}
				// A tag: it ends at the next ">" whatever the quotes say (an
				// apostrophe in "x<y, don't" is not an attribute value), and is
				// dropped. With no ">" left, the end of the document cut it off.
				guard noTagEndRemains == false, let close = html[next...].firstIndex(of: ">") else { break }
				cursor = html.index(after: close)
				continue
			}
			let rawTag = String(html[tagStart...tagEnd])
			cursor = html.index(after: tagEnd)

			guard let parsed = parseTag(rawTag) else {
				continue
			}

			if let activeBlockedTag = blockedTag {
				if parsed.name == activeBlockedTag {
					if parsed.isClosing {
						blockedDepth -= 1
						if blockedDepth == 0 {
							blockedTag = nil
						}
					} else if parsed.isOpening, parsed.isSelfClosing == false {
						blockedDepth += 1
					}
				}
				continue
			}

			if blockedTags.contains(parsed.name) {
				if parsed.isOpening, parsed.isSelfClosing == false {
					blockedTag = parsed.name
					blockedDepth = 1
				}
				continue
			}

			guard allowedTags.contains(parsed.name) else {
				continue
			}

			if parsed.isClosing {
				guard voidTags.contains(parsed.name) == false else { continue }
				output += "</\(parsed.name)>"
				continue
			}

			let attributes = sanitizedAttributes(parsed.attributes, baseURL: baseURL, tagName: parsed.name)
			if parsed.name == "img", attributes.contains(where: { $0.name == "src" || $0.name == "srcset" }) == false {
				continue
			}
			let serializedAttributes = attributes.map { "\($0.name)=\"\(escapeAttribute($0.value))\"" }.joined(separator: " ")
			output += "<\(parsed.name)\(serializedAttributes.isEmpty ? "" : " \(serializedAttributes)")\(voidTags.contains(parsed.name) ? " />" : ">")"
		}

		return output.trimmingCharacters(in: .whitespacesAndNewlines)
	}

	static func imageURLs(in html: String, baseURL: URL?) -> [URL] {
		// No image tag in, no image tag out: skip the sanitizing pass. The tag
		// name is matched loosely because the sanitizer accepts "< img".
		guard html.range(of: "img", options: [.caseInsensitive]) != nil else { return [] }
		return imageURLs(inSanitized: sanitize(html: html, baseURL: baseURL), baseURL: baseURL)
	}

	/// The image URLs of HTML that `sanitize` has already produced. Callers
	/// that hold the sanitized body use this to avoid sanitizing it again.
	static func imageURLs(inSanitized sanitized: String, baseURL: URL?) -> [URL] {
		var urls: [URL] = []
		var remaining = sanitized[...]
		while let imageRange = remaining.range(of: "<img", options: [.caseInsensitive]) {
			guard let tagEnd = remaining[imageRange.lowerBound...].firstIndex(of: ">") else { break }
			let tag = String(remaining[imageRange.lowerBound...tagEnd])
			if let source = attribute(expressions.src, in: tag), let url = safeWebURL(source, relativeTo: baseURL) {
				if urls.contains(url) == false { urls.append(url) }
			}
			if let srcset = attribute(expressions.srcset, in: tag) {
				for url in srcsetURLs(srcset, relativeTo: baseURL) where urls.contains(url) == false {
					urls.append(url)
				}
			}
			let nextIndex = remaining.index(after: tagEnd)
			guard nextIndex < remaining.endIndex else { break }
			remaining = remaining[nextIndex...]
		}
		return urls
	}

	static func safeWebURL(_ rawValue: String, relativeTo baseURL: URL?) -> URL? {
		let trimmed = decodeHTMLAttributeReferences(rawValue)
			.trimmingCharacters(in: .whitespacesAndNewlines)
		guard trimmed.isEmpty == false else { return nil }
		return URL(string: trimmed, relativeTo: baseURL)?.absoluteURL.safeWebURL
	}

	private struct ParsedTag {
		let name: String
		let attributes: String
		let isOpening: Bool
		let isClosing: Bool
		let isSelfClosing: Bool
	}

	private struct SanitizedAttribute {
		let name: String
		let value: String
	}

	private static func parseTag(_ rawTag: String) -> ParsedTag? {
		guard rawTag.first == "<", rawTag.last == ">" else { return nil }
		var inner = String(rawTag.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
		if inner.hasPrefix("!") || inner.hasPrefix("?") { return nil }
		let isClosing = inner.hasPrefix("/")
		if isClosing { inner.removeFirst() }
		let isSelfClosing = inner.hasSuffix("/")
		if isSelfClosing { inner.removeLast() }
		inner = inner.trimmingCharacters(in: .whitespacesAndNewlines)
		guard let nameEnd = inner.firstIndex(where: { $0.isWhitespace || $0 == "/" }) else {
			return ParsedTag(name: inner.lowercased(), attributes: "", isOpening: !isClosing, isClosing: isClosing, isSelfClosing: isSelfClosing)
		}
		let name = String(inner[..<nameEnd]).lowercased()
		guard name.isEmpty == false else { return nil }
		return ParsedTag(
			name: name,
			attributes: String(inner[nameEnd...]),
			isOpening: !isClosing,
			isClosing: isClosing,
			isSelfClosing: isSelfClosing,
		)
	}

	private static func sanitizedAttributes(_ rawAttributes: String, baseURL: URL?, tagName: String) -> [SanitizedAttribute] {
		// Every attribute this keeps has a value, so a tag without "=" keeps none.
		guard rawAttributes.utf8.contains(UInt8(ascii: "=")), let expression = expressions.attribute else {
			return []
		}
		let range = NSRange(rawAttributes.startIndex..<rawAttributes.endIndex, in: rawAttributes)
		var attributes: [SanitizedAttribute] = []
		var imageSourceValues: [String: String] = [:]
		var imageSrcsetValues: [String: String] = [:]

		for match in expression.matches(in: rawAttributes, range: range) {
			guard let nameRange = Range(match.range(at: 1), in: rawAttributes),
				let valueRange = Range(match.range(at: 2), in: rawAttributes) ?? Range(match.range(at: 3), in: rawAttributes) ?? Range(match.range(at: 4), in: rawAttributes) else {
				continue
			}
			let name = String(rawAttributes[nameRange]).lowercased()
			let value = decodeHTMLAttributeReferences(String(rawAttributes[valueRange]))
				.trimmingCharacters(in: .whitespacesAndNewlines)
			guard value.isEmpty == false else { continue }

			if tagName == "img", imageSourceAttributePrecedence.contains(name) {
				if let safeURL = safeWebURL(value, relativeTo: baseURL) {
					imageSourceValues[name] = safeURL.absoluteString
				}
				continue
			}
			if tagName == "img", imageSrcsetAttributePrecedence.contains(name) {
				let safeSrcset = sanitizedSrcset(value, baseURL: baseURL)
				if safeSrcset.isEmpty == false {
					imageSrcsetValues[name] = safeSrcset
				}
				continue
			}

			guard allowedAttributes.contains(name), name.hasPrefix("on") == false else { continue }

			switch name {
			case "href", "src", "cite":
				guard let safeURL = safeWebURL(value, relativeTo: baseURL) else { continue }
				attributes.append(SanitizedAttribute(name: name, value: safeURL.absoluteString))
			case "srcset":
				let safeSrcset = sanitizedSrcset(value, baseURL: baseURL)
				if safeSrcset.isEmpty == false {
					attributes.append(SanitizedAttribute(name: name, value: safeSrcset))
				}
			case "width", "height", "colspan", "rowspan":
				guard (1...5).contains(value.utf8.count),
					value.utf8.allSatisfy({ $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }) else { continue }
				attributes.append(SanitizedAttribute(name: name, value: value))
			case "loading":
				guard value == "lazy" || value == "eager" else { continue }
				attributes.append(SanitizedAttribute(name: name, value: value))
			case "decoding":
				guard ["async", "sync", "auto"].contains(value) else { continue }
				attributes.append(SanitizedAttribute(name: name, value: value))
			default:
				attributes.append(SanitizedAttribute(name: name, value: value))
			}
		}

		guard tagName == "img" else { return attributes }
		if let source = imageSourceAttributePrecedence.lazy.compactMap({ imageSourceValues[$0] }).first {
			attributes.append(SanitizedAttribute(name: "src", value: source))
		}
		if let srcset = imageSrcsetAttributePrecedence.lazy.compactMap({ imageSrcsetValues[$0] }).first {
			attributes.append(SanitizedAttribute(name: "srcset", value: srcset))
		}
		return attributes
	}

	private static func sanitizedSrcset(_ srcset: String, baseURL: URL?) -> String {
		decodeHTMLAttributeReferences(srcset).split(separator: ",").compactMap { candidate in
			let parts = candidate.split(whereSeparator: \.isWhitespace)
			guard let rawURL = parts.first, let url = safeWebURL(String(rawURL), relativeTo: baseURL) else { return nil }
			let descriptor = parts.dropFirst().joined(separator: " ")
			return descriptor.isEmpty ? url.absoluteString : "\(url.absoluteString) \(descriptor)"
		}.joined(separator: ", ")
	}

	private static func srcsetURLs(_ srcset: String, relativeTo baseURL: URL?) -> [URL] {
		srcset.split(separator: ",").compactMap { candidate in
			guard let rawURL = candidate.split(whereSeparator: \.isWhitespace).first else { return nil }
			return safeWebURL(String(rawURL), relativeTo: baseURL)
		}
	}

	private static func attribute(_ expression: NSRegularExpression?, in tag: String) -> String? {
		guard let expression else { return nil }
		let range = NSRange(tag.startIndex..<tag.endIndex, in: tag)
		guard let match = expression.firstMatch(in: tag, range: range) else { return nil }
		for index in 1...3 {
			if let valueRange = Range(match.range(at: index), in: tag) {
				return decodeHTMLAttributeReferences(String(tag[valueRange]))
			}
		}
		return nil
	}

	private static func decodeHTMLAttributeReferences(_ value: String) -> String {
		// Most attribute values hold no character reference at all.
		guard value.utf8.contains(UInt8(ascii: "&")) else { return value }
		var decoded = value
		for _ in 0..<4 {
			let next = decodeHTMLAttributeReferencePass(decoded)
			guard next != decoded else { break }
			decoded = next
		}
		return decoded
	}

	private static func decodeHTMLAttributeReferencePass(_ value: String) -> String {
		let scalars = value.unicodeScalars
		var output = String.UnicodeScalarView()
		var cursor = scalars.startIndex
		while cursor < scalars.endIndex {
			guard scalars[cursor] == "&", let semicolon = scalars[cursor...].firstIndex(of: ";") else {
				output.append(scalars[cursor])
				cursor = scalars.index(after: cursor)
				continue
			}

			let entityStart = scalars.index(after: cursor)
			let entity = String(scalars[entityStart..<semicolon])
			guard let replacement = htmlEntityReplacement(entity) else {
				output.append(scalars[cursor])
				cursor = scalars.index(after: cursor)
				continue
			}

			output.append(contentsOf: replacement.unicodeScalars)
			cursor = scalars.index(after: semicolon)
		}
		return String(output)
	}

	private static func htmlEntityReplacement(_ entity: String) -> String? {
		switch entity.lowercased() {
		case "amp": return "&"
		case "quot": return "\""
		case "apos": return "'"
		case "lt": return "<"
		case "gt": return ">"
		case "nbsp": return "\u{00A0}"
		default:
			if entity.hasPrefix("#x") || entity.hasPrefix("#X"),
				let scalar = UInt32(entity.dropFirst(2), radix: 16),
				let unicodeScalar = UnicodeScalar(scalar) {
				return String(unicodeScalar)
			}
			if entity.hasPrefix("#"),
				let scalar = UInt32(entity.dropFirst(), radix: 10),
				let unicodeScalar = UnicodeScalar(scalar) {
				return String(unicodeScalar)
			}
			return nil
		}
	}

	/// Each "<" whose ">" an unmatched quote hides costs a scan to the end of
	/// the document, so a document made of them would take quadratic time.
	/// Past this many, tags end at the next ">" whatever the quotes say, which
	/// is linear and can only turn part of a tag into text.
	private static let maxUnclosedScans = 16

	/// The end of a comment, which browsers close at "-->" and at "--!>".
	private static func commentEnd(in html: Substring) -> String.Index? {
		let ends = ["-->", "--!>"].compactMap { html.range(of: $0)?.upperBound }
		return ends.min()
	}

	/// Whether a browser would start a tag, a closing tag, a comment or a
	/// declaration at a "<" followed by this character.
	private static func startsTag(_ character: Character) -> Bool {
		character == "/" || character == "!" || character == "?" || (character.isASCII && character.isLetter)
	}

	private static func findTagEnd(in html: String, startingAt start: String.Index) -> String.Index? {
		var quote: Character?
		var index = html.index(after: start)
		while index < html.endIndex {
			let character = html[index]
			if let currentQuote = quote {
				if character == currentQuote { quote = nil }
			} else if character == "\"" || character == "'" {
				quote = character
			} else if character == ">" {
				return index
			}
			index = html.index(after: index)
		}
		return nil
	}

	private static func appendText(_ text: Substring, to output: inout String) {
		guard text.utf8.contains(UInt8(ascii: "<")) else {
			output += text
			return
		}
		for scalar in text.unicodeScalars {
			if scalar == "<" {
				output += "&lt;"
			} else {
				output.unicodeScalars.append(scalar)
			}
		}
	}

	private static func escapeAttribute(_ value: String) -> String {
		let scalars = value.unicodeScalars
		var escaped = ""
		for index in scalars.indices {
			let scalar = scalars[index]
			switch scalar {
			case "&": escaped += "&amp;"
			case "\"": escaped += "&quot;"
			case "<": escaped += "&lt;"
			case ">": escaped += "&gt;"
			default:
				let joinsQuote = (index == scalars.startIndex && joinsQuote(scalar, after: true))
					|| (scalars.index(after: index) == scalars.endIndex && joinsQuote(scalar, after: false))
				if joinsQuote {
					escaped += "&#x" + String(scalar.value, radix: 16) + ";"
				} else {
					escaped.unicodeScalars.append(scalar)
				}
			}
		}
		return escaped
	}

	private static func joinsQuote(_ scalar: Unicode.Scalar, after: Bool) -> Bool {
		guard scalar.isASCII == false else { return false }
		var pair = after ? "\"" : ""
		pair.unicodeScalars.append(scalar)
		if after == false { pair += "\"" }
		return pair.count == 1
	}
}
