import Foundation

nonisolated enum StructuredHTMLSanitizer {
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

	/// The position of a name in `imageSourceAttributePrecedence`, as a switch
	/// because debug builds search arrays slowly.
	private static func imageSourcePrecedence(_ name: String) -> Int? {
		switch name {
		case "src": 0
		case "data-src": 1
		case "data-original": 2
		case "data-lazy-src": 3
		default: nil
		}
	}

	/// The position of a name in `imageSrcsetAttributePrecedence`.
	private static func imageSrcsetPrecedence(_ name: String) -> Int? {
		switch name {
		case "srcset": 0
		case "data-srcset": 1
		case "data-lazy-srcset": 2
		default: nil
		}
	}

	/// Compiled once. Building these per tag made the sanitizer's cost scale
	/// with the number of tags times a regex compilation; an article has
	/// hundreds of tags and is sanitized on every save, sync and open.
	/// `NSRegularExpression` is immutable and safe to share between threads.
	/// Attributes are matched by `AttributeMatcher`, which follows
	/// `([A-Za-z_:][A-Za-z0-9:._-]*)` + `valuePattern` byte by byte.
	nonisolated private struct Expressions: @unchecked Sendable {
		private static let valuePattern = #"\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))"#
		let src = try? NSRegularExpression(pattern: #"\bsrc"# + Expressions.valuePattern, options: .caseInsensitive)
		let srcset = try? NSRegularExpression(pattern: #"\bsrcset"# + Expressions.valuePattern, options: .caseInsensitive)
	}

	private static let expressions = Expressions()

	static func sanitize(html: String, baseURL: URL?) -> String {
		// The scan works on UTF-8 bytes rather than on `Character`s, which are
		// grapheme clusters and slow to step through. It still reads the
		// document as a sequence of characters: a "<", ">" or quote byte only
		// counts when it stands alone as a character (not, say, "<" followed by
		// a combining accent), exactly as the character-based scan read it.
		var source = html
		source.makeContiguousUTF8()
		let output = source.utf8.withContiguousStorageIfAvailable { bytes in
			HTMLByteScanner(source: source, bytes: bytes).sanitized(baseURL: baseURL)
		} ?? Array(source.utf8).withUnsafeBufferPointer { bytes in
			HTMLByteScanner(source: source, bytes: bytes).sanitized(baseURL: baseURL)
		}
		return output.makeString().trimmingCharacters(in: .whitespacesAndNewlines)
	}

	nonisolated private struct HTMLByteScanner {
		private static let lessThan = UInt8(ascii: "<")
		private static let greaterThan = UInt8(ascii: ">")
		private static let doubleQuote = UInt8(ascii: "\"")
		private static let singleQuote = UInt8(ascii: "'")
		private static let slash = UInt8(ascii: "/")
		private static let hyphen = UInt8(ascii: "-")
		private static let bang = UInt8(ascii: "!")
		private static let question = UInt8(ascii: "?")
		private static let equals = UInt8(ascii: "=")
		private static let carriageReturn = UInt8(ascii: "\r")
		private static let lineFeed = UInt8(ascii: "\n")

		let source: String
		let base: UnsafePointer<UInt8>?
		let count: Int

		init(source: String, bytes: UnsafeBufferPointer<UInt8>) {
			self.source = source
			self.base = bytes.baseAddress
			self.count = bytes.count
		}

		func sanitized(baseURL: URL?) -> UTF8Buffer {
			let output = UTF8Buffer(capacity: count)
			guard base != nil, count > 0 else { return output }
			var cursor = 0
			var blockedTag: String?
			var blockedDepth = 0
			var unclosedScans = 0
			var noTagEndRemains = false

			while cursor < count {
				guard let tagStart = firstCharacter(Self.lessThan, from: cursor) else {
					if blockedTag == nil {
						appendText(from: cursor, to: count, to: output)
					}
					break
				}

				if blockedTag == nil, cursor < tagStart {
					appendText(from: cursor, to: tagStart, to: output)
				}

				if startsComment(at: tagStart) {
					// A comment that never ends hides the rest, as it does in a browser.
					guard let commentEnd = commentEnd(from: tagStart) else { break }
					cursor = commentEnd
					continue
				}

				let tagEnd: Int?
				if noTagEndRemains {
					tagEnd = nil
				} else if unclosedScans < maxUnclosedScans {
					tagEnd = findTagEnd(from: tagStart)
					if tagEnd == nil { unclosedScans += 1 }
				} else {
					tagEnd = firstCharacter(Self.greaterThan, from: tagStart)
					noTagEndRemains = tagEnd == nil
				}

				guard let tagEnd else {
					// Nothing closes this "<", or only an unmatched quote hides its
					// ">". Never copy what follows as it stands: it has not been
					// sanitized, and whatever markup comes after the body would
					// complete the tag. Do what a browser does instead, and keep
					// sanitizing afterwards.
					let next = tagStart + 1
					guard next < count, startsTag(at: next) else {
						// No tag name follows, so the "<" is text.
						if blockedTag == nil {
							output.append("&lt;" as StaticString)
						}
						cursor = next
						continue
					}
					// A tag: it ends at the next ">" whatever the quotes say (an
					// apostrophe in "x<y, don't" is not an attribute value), and is
					// dropped. With no ">" left, the end of the document cut it off.
					guard noTagEndRemains == false, let close = firstCharacter(Self.greaterThan, from: next) else { break }
					cursor = close + 1
					continue
				}
				cursor = tagEnd + 1

				guard let parsed = parseTag(from: tagStart, through: tagEnd) else {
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
					output.append("</" as StaticString)
					output.append(parsed.name)
					output.append(Self.greaterThan)
					continue
				}

				let attributes = sanitizedAttributes(parsed.attributes, baseURL: baseURL, tagName: parsed.name)
				if parsed.name == "img", attributes.contains(where: { $0.name == "src" || $0.name == "srcset" }) == false {
					continue
				}
				output.append(Self.lessThan)
				output.append(parsed.name)
				for attribute in attributes {
					output.append(UInt8(ascii: " "))
					output.append(attribute.name)
					output.append(Self.equals)
					output.append(Self.doubleQuote)
					appendEscapedAttribute(attribute.value, to: output)
					output.append(Self.doubleQuote)
				}
				if voidTags.contains(parsed.name) {
					output.append(" />" as StaticString)
				} else {
					output.append(Self.greaterThan)
				}
			}
			return output
		}

		// MARK: Characters

		/// Whether a character starts at this byte offset. Between two ASCII
		/// bytes there always is one, except inside "\r\n"; elsewhere the
		/// string's own grapheme rules decide.
		private func isCharacterBoundary(_ offset: Int) -> Bool {
			guard let base, offset > 0, offset < count else { return true }
			let after = base[offset]
			if after & 0xC0 == 0x80 { return false }
			let before = base[offset - 1]
			if before < 0x80 {
				if after < 0x80 { return before != Self.carriageReturn || after != Self.lineFeed }
				// A scalar below U+0300 never joins the character before it.
				if after < 0xCC { return true }
			} else if after < 0x80 {
				// Nothing joins a control character to the character before it,
				// and only a prepended mark (Grapheme_Cluster_Break=Prepend, as
				// in Arabic number signs and some Brahmic scripts) joins an
				// ASCII character to what comes before it.
				if after < 0x20 || after == 0x7F || cannotPrepend(scalarEndingAt: offset) { return true }
			}
			let index = source.utf8.index(source.utf8.startIndex, offsetBy: offset)
			return String.Index(index, within: source) != nil
		}

		/// Whether the scalar that ends just before this offset lies in a block
		/// without prepended marks: Latin to Hebrew, punctuation and symbols,
		/// CJK, Hangul, full-width forms and emoji. Such text often runs right
		/// up to a tag, and this spares it the general grapheme check.
		private func cannotPrepend(scalarEndingAt offset: Int) -> Bool {
			guard let base else { return false }
			var lead = offset - 1
			while lead > 0, base[lead] & 0xC0 == 0x80, offset - lead < 4 { lead -= 1 }
			let value = UTF8Text.scalar(at: base + lead).0.value
			return value < 0x600 || (0x2000..<0xA000).contains(value) || (0xAC00..<0xD800).contains(value)
				|| (0xFF00..<0x10000).contains(value) || (0x1F000..<0x1FB00).contains(value)
		}

		/// Whether the ASCII byte at this offset is a character of its own.
		private func isWholeCharacter(_ offset: Int) -> Bool {
			isCharacterBoundary(offset) && isCharacterBoundary(offset + 1)
		}

		/// The first character equal to an ASCII byte, at or after `offset`.
		private func firstCharacter(_ byte: UInt8, from offset: Int) -> Int? {
			guard let base else { return nil }
			var searchStart = offset
			while searchStart < count {
				guard let found = memchr(base + searchStart, Int32(byte), count - searchStart) else { return nil }
				let index = UnsafeRawPointer(base).distance(to: UnsafeRawPointer(found))
				if isWholeCharacter(index) { return index }
				searchStart = index + 1
			}
			return nil
		}

		private func startsComment(at offset: Int) -> Bool {
			guard let base, offset + 4 <= count else { return false }
			return base[offset + 1] == Self.bang && base[offset + 2] == Self.hyphen && base[offset + 3] == Self.hyphen
				&& isCharacterBoundary(offset + 4)
		}

		/// The end of a comment, which browsers close at "-->" and at "--!>".
		/// Searching from the comment's "<" means "<!-->" closes itself.
		private func commentEnd(from start: Int) -> Int? {
			guard let base else { return nil }
			var searchStart = start + 4
			while let close = firstByte(Self.greaterThan, from: searchStart) {
				searchStart = close + 1
				let terminatorStart: Int
				if close - 2 >= start, base[close - 1] == Self.hyphen, base[close - 2] == Self.hyphen {
					terminatorStart = close - 2
				} else if close - 3 >= start, base[close - 1] == Self.bang, base[close - 2] == Self.hyphen,
					base[close - 3] == Self.hyphen {
					terminatorStart = close - 3
				} else {
					continue
				}
				if isCharacterBoundary(terminatorStart), isCharacterBoundary(close + 1) {
					return close + 1
				}
			}
			return nil
		}

		private func firstByte(_ byte: UInt8, from offset: Int) -> Int? {
			guard let base, offset < count,
				let found = memchr(base + offset, Int32(byte), count - offset) else { return nil }
			return UnsafeRawPointer(base).distance(to: UnsafeRawPointer(found))
		}

		/// Whether a browser would start a tag, a closing tag, a comment or a
		/// declaration at a "<" followed by the character at this offset.
		private func startsTag(at offset: Int) -> Bool {
			guard let base else { return false }
			let byte = base[offset]
			let isTagStart = byte == Self.slash || byte == Self.bang || byte == Self.question
				|| (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z"))
				|| (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z"))
			return isTagStart && isCharacterBoundary(offset + 1)
		}

		/// The ">" that ends the tag opening at `start`, skipping any inside
		/// quoted attribute values.
		private func findTagEnd(from start: Int) -> Int? {
			guard let base else { return nil }
			var index = start + 1
			while index < count {
				let byte = base[index]
				if byte == Self.doubleQuote || byte == Self.singleQuote, isWholeCharacter(index) {
					guard let closingQuote = firstCharacter(byte, from: index + 1) else { return nil }
					index = closingQuote + 1
					continue
				}
				if byte == Self.greaterThan, isWholeCharacter(index) {
					return index
				}
				index += 1
			}
			return nil
		}

		// MARK: Tags

		private func parseTag(from start: Int, through end: Int) -> ParsedTag? {
			guard let base else { return nil }
			guard UTF8Text.isASCII(base + start, count: end + 1 - start) else {
				// Non-ASCII may hold Unicode whitespace or marks that join the
				// tag's punctuation, so the character-based parser reads it.
				return StructuredHTMLSanitizer.parseTag(UTF8Text.makeString(base + start, count: end + 1 - start))
			}
			return parseASCIITag(from: start, through: end)
		}

		/// `parseTag` for a tag made only of ASCII, where every byte is a
		/// character and the only whitespace is ASCII whitespace.
		private func parseASCIITag(from start: Int, through end: Int) -> ParsedTag? {
			guard let base else { return nil }
			var lower = start + 1
			var upper = end
			trimWhitespace(&lower, &upper)
			if lower < upper, base[lower] == Self.bang || base[lower] == Self.question { return nil }
			let isClosing = lower < upper && base[lower] == Self.slash
			if isClosing { lower += 1 }
			let isSelfClosing = lower < upper && base[upper - 1] == Self.slash
			if isSelfClosing { upper -= 1 }
			trimWhitespace(&lower, &upper)
			var nameEnd = lower
			while nameEnd < upper, UTF8Text.isWhitespace(base[nameEnd]) == false, base[nameEnd] != Self.slash {
				nameEnd += 1
			}
			let name = UTF8Text.lowercasedASCII(base + lower, count: nameEnd - lower)
			guard nameEnd < upper else {
				return ParsedTag(name: name, attributes: "", isOpening: !isClosing, isClosing: isClosing, isSelfClosing: isSelfClosing)
			}
			guard nameEnd > lower else { return nil }
			// Every attribute the sanitizer keeps has a value, so attributes
			// without "=" need no string.
			let attributes = memchr(base + nameEnd, Int32(Self.equals), upper - nameEnd) == nil
				? "" : UTF8Text.makeString(base + nameEnd, count: upper - nameEnd)
			return ParsedTag(
				name: name,
				attributes: attributes,
				isOpening: !isClosing,
				isClosing: isClosing,
				isSelfClosing: isSelfClosing,
			)
		}

		private func trimWhitespace(_ lower: inout Int, _ upper: inout Int) {
			guard let base else { return }
			while lower < upper, UTF8Text.isWhitespace(base[lower]) { lower += 1 }
			while upper > lower, UTF8Text.isWhitespace(base[upper - 1]) { upper -= 1 }
		}

		/// Copies text that lies between tags. A "<" byte left in it is part of
		/// a larger character: a prepended mark such as U+0600 joins the "<"
		/// after it, and a combining accent the "<" before it. This scan reads
		/// characters, so it took that "<" for text, but a browser reads markup
		/// one Unicode scalar at a time and would start a tag there. Escaping
		/// the "<" keeps it the text this scan took it for.
		private func appendText(from lower: Int, to upper: Int, to output: UTF8Buffer) {
			guard let base else { return }
			var runStart = lower
			while let lessThan = UTF8Text.firstIndex(of: Self.lessThan, in: base, from: runStart, to: upper) {
				output.append(base + runStart, count: lessThan - runStart)
				output.append("&lt;")
				runStart = lessThan + 1
			}
			output.append(base + runStart, count: upper - runStart)
		}

		/// Appends `escapeAttribute(value)`. ASCII values, where each byte is a
		/// character, are escaped byte by byte without building strings.
		private func appendEscapedAttribute(_ value: String, to output: UTF8Buffer) {
			var value = value
			let escapedASCII = value.withUTF8 { bytes in
				guard let start = bytes.baseAddress else { return true }
				let count = bytes.count
				guard UTF8Text.isASCII(start, count: count) else { return false }
				var runStart = 0
				var index = 0
				while index < count {
					let replacement: StaticString
					switch start[index] {
					case UInt8(ascii: "&"): replacement = "&amp;"
					case Self.doubleQuote: replacement = "&quot;"
					case Self.lessThan: replacement = "&lt;"
					case Self.greaterThan: replacement = "&gt;"
					default:
						index += 1
						continue
					}
					output.append(start + runStart, count: index - runStart)
					output.append(replacement)
					index += 1
					runStart = index
				}
				output.append(start + runStart, count: count - runStart)
				return true
			}
			if escapedASCII == false {
				output.append(escapeAttribute(value))
			}
		}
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
		let trimmed = UTF8Text.trimmingWhitespace(decodeHTMLAttributeReferences(rawValue))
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
		var rawAttributes = rawAttributes
		rawAttributes.makeContiguousUTF8()
		return rawAttributes.utf8.withContiguousStorageIfAvailable { bytes in
			sanitizedAttributes(bytes, baseURL: baseURL, tagName: tagName)
		} ?? Array(rawAttributes.utf8).withUnsafeBufferPointer { bytes in
			sanitizedAttributes(bytes, baseURL: baseURL, tagName: tagName)
		}
	}

	/// The longest attribute name kept, "data-lazy-srcset". Longer names are
	/// skipped without building a string for them.
	private static let longestKeptAttributeName = 16

	private static func sanitizedAttributes(_ bytes: UnsafeBufferPointer<UInt8>, baseURL: URL?, tagName: String) -> [SanitizedAttribute] {
		// Every attribute this keeps has a value, so a tag without "=" keeps none.
		guard let base = bytes.baseAddress, memchr(base, Int32(UInt8(ascii: "=")), bytes.count) != nil else {
			return []
		}
		let isImage = tagName == "img"
		var attributes: [SanitizedAttribute] = []
		var imageSourceValues: [String?] = isImage ? Array(repeating: nil, count: imageSourceAttributePrecedence.count) : []
		var imageSrcsetValues: [String?] = isImage ? Array(repeating: nil, count: imageSrcsetAttributePrecedence.count) : []

		var matcher = AttributeMatcher(base: base, count: bytes.count)
		while let match = matcher.next() {
			// An attribute that is neither kept nor an image source is skipped
			// before its value is decoded, which is all that would happen to it.
			guard match.nameEnd - match.nameStart <= longestKeptAttributeName else { continue }
			let name = UTF8Text.lowercasedASCII(base + match.nameStart, count: match.nameEnd - match.nameStart)
			let imageSourceIndex = isImage ? imageSourcePrecedence(name) : nil
			let imageSrcsetIndex = isImage ? imageSrcsetPrecedence(name) : nil
			guard imageSourceIndex != nil || imageSrcsetIndex != nil
				|| (allowedAttributes.contains(name) && name.hasPrefix("on") == false) else { continue }

			let value = decodedAttributeValue(base, from: match.valueStart, to: match.valueEnd)
			guard value.isEmpty == false else { continue }

			if let imageSourceIndex {
				if let safeURL = safeWebURL(value, relativeTo: baseURL) {
					imageSourceValues[imageSourceIndex] = safeURL.absoluteString
				}
				continue
			}
			if let imageSrcsetIndex {
				let safeSrcset = sanitizedSrcset(value, baseURL: baseURL)
				if safeSrcset.isEmpty == false {
					imageSrcsetValues[imageSrcsetIndex] = safeSrcset
				}
				continue
			}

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

		guard isImage else { return attributes }
		if let source = imageSourceValues.lazy.compactMap({ $0 }).first {
			attributes.append(SanitizedAttribute(name: "src", value: source))
		}
		if let srcset = imageSrcsetValues.lazy.compactMap({ $0 }).first {
			attributes.append(SanitizedAttribute(name: "srcset", value: srcset))
		}
		return attributes
	}

	/// The attribute value in these bytes with its character references
	/// decoded and surrounding whitespace trimmed.
	private static func decodedAttributeValue(_ base: UnsafePointer<UInt8>, from lower: Int, to upper: Int) -> String {
		if UTF8Text.firstIndex(of: UInt8(ascii: "&"), in: base, from: lower, to: upper) == nil {
			// Nothing to decode: trim ASCII whitespace from the bytes, unless
			// an end is a non-ASCII scalar, which may be Unicode whitespace.
			var start = lower
			var end = upper
			while start < end, UTF8Text.isWhitespace(base[start]) { start += 1 }
			while end > start, UTF8Text.isWhitespace(base[end - 1]) { end -= 1 }
			if start == end || (base[start] < 0x80 && base[end - 1] < 0x80) {
				return UTF8Text.makeString(base + start, count: end - start)
			}
		}
		let rawValue = UTF8Text.makeString(base + lower, count: upper - lower)
		return UTF8Text.trimmingWhitespace(decodeHTMLAttributeReferences(rawValue))
	}

	/// One match of `([A-Za-z_:][A-Za-z0-9:._-]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))`
	/// as `NSRegularExpression.matches` would find it, in UTF-8 offsets. The
	/// value excludes its quotes.
	private struct AttributeMatch {
		let nameStart: Int
		let nameEnd: Int
		let valueStart: Int
		let valueEnd: Int
		let end: Int
	}

	/// Finds the attribute expression's successive matches in UTF-8. None of
	/// the expression's choices can be undone to make a failed match succeed:
	/// a shorter name or less whitespace leaves a name or space character where
	/// "=" or the value must start. So each attempt is a single forward pass.
	/// `\s` is Unicode White_Space in ICU, as is `isWhitespace` in Swift.
	nonisolated private struct AttributeMatcher {
		let base: UnsafePointer<UInt8>
		let count: Int
		private var position = 0

		init(base: UnsafePointer<UInt8>, count: Int) {
			self.base = base
			self.count = count
		}

		mutating func next() -> AttributeMatch? {
			var start = position
			while start < count {
				guard Self.isNameStart(base[start]) else {
					start += 1
					continue
				}
				var nameEnd = start + 1
				while nameEnd < count, Self.isNameCharacter(base[nameEnd]) { nameEnd += 1 }
				if let match = matchValue(nameStart: start, nameEnd: nameEnd) {
					position = match.end
					return match
				}
				// A match starting inside this name would end its name at the
				// same place, and fail the same way.
				start = nameEnd
			}
			position = count
			return nil
		}

		private func matchValue(nameStart: Int, nameEnd: Int) -> AttributeMatch? {
			var index = skipWhitespace(from: nameEnd)
			guard index < count, base[index] == UInt8(ascii: "=") else { return nil }
			index = skipWhitespace(from: index + 1)
			guard index < count else { return nil }
			let first = base[index]
			if first == UInt8(ascii: "\"") || first == UInt8(ascii: "'") {
				let valueStart = index + 1
				guard valueStart < count,
					let found = memchr(base + valueStart, Int32(first), count - valueStart) else { return nil }
				let valueEnd = UnsafeRawPointer(base).distance(to: UnsafeRawPointer(found))
				return AttributeMatch(nameStart: nameStart, nameEnd: nameEnd, valueStart: valueStart, valueEnd: valueEnd, end: valueEnd + 1)
			}
			var valueEnd = index
			while valueEnd < count {
				let byte = base[valueEnd]
				if byte < 0x80 {
					if UTF8Text.isWhitespace(byte) || byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'")
						|| byte == UInt8(ascii: "=") || byte == UInt8(ascii: "<") || byte == UInt8(ascii: ">")
						|| byte == UInt8(ascii: "`") {
						break
					}
					valueEnd += 1
				} else {
					let (scalar, length) = UTF8Text.scalar(at: base + valueEnd)
					if scalar.properties.isWhitespace { break }
					valueEnd += length
				}
			}
			guard valueEnd > index else { return nil }
			return AttributeMatch(nameStart: nameStart, nameEnd: nameEnd, valueStart: index, valueEnd: valueEnd, end: valueEnd)
		}

		private func skipWhitespace(from offset: Int) -> Int {
			var index = offset
			while index < count {
				let byte = base[index]
				if byte < 0x80 {
					guard UTF8Text.isWhitespace(byte) else { break }
					index += 1
				} else {
					let (scalar, length) = UTF8Text.scalar(at: base + index)
					guard scalar.properties.isWhitespace else { break }
					index += length
				}
			}
			return index
		}

		private static func isNameStart(_ byte: UInt8) -> Bool {
			(byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z")) || (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z"))
				|| byte == UInt8(ascii: "_") || byte == UInt8(ascii: ":")
		}

		private static func isNameCharacter(_ byte: UInt8) -> Bool {
			isNameStart(byte) || (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
				|| byte == UInt8(ascii: ".") || byte == UInt8(ascii: "-")
		}
	}

	private static func sanitizedSrcset(_ srcset: String, baseURL: URL?) -> String {
		var decoded = decodeHTMLAttributeReferences(srcset)
		if let sanitized = sanitizedASCIISrcset(&decoded, baseURL: baseURL) { return sanitized }
		return decoded.split(separator: ",").compactMap { candidate in
			let parts = candidate.split(whereSeparator: \.isWhitespace)
			guard let rawURL = parts.first, let url = safeWebURL(String(rawURL), relativeTo: baseURL) else { return nil }
			let descriptor = parts.dropFirst().joined(separator: " ")
			return descriptor.isEmpty ? url.absoluteString : "\(url.absoluteString) \(descriptor)"
		}.joined(separator: ", ")
	}

	/// `sanitizedSrcset` for decoded ASCII text, where each byte is a
	/// character. Nil when the text is not ASCII.
	private static func sanitizedASCIISrcset(_ decoded: inout String, baseURL: URL?) -> String? {
		decoded.withUTF8 { bytes -> String? in
			guard let base = bytes.baseAddress else { return "" }
			let count = bytes.count
			guard UTF8Text.isASCII(base, count: count) else { return nil }
			let output = UTF8Buffer(capacity: count + 64)
			var wroteCandidate = false
			var candidateStart = 0
			while candidateStart < count {
				let candidateEnd = UTF8Text.firstIndex(of: UInt8(ascii: ","), in: base, from: candidateStart, to: count) ?? count
				defer { candidateStart = candidateEnd + 1 }
				var urlStart = candidateStart
				while urlStart < candidateEnd, UTF8Text.isWhitespace(base[urlStart]) { urlStart += 1 }
				guard urlStart < candidateEnd else { continue }
				var urlEnd = urlStart
				while urlEnd < candidateEnd, UTF8Text.isWhitespace(base[urlEnd]) == false { urlEnd += 1 }
				guard let url = safeWebURL(UTF8Text.makeString(base + urlStart, count: urlEnd - urlStart), relativeTo: baseURL) else {
					continue
				}
				if wroteCandidate { output.append(", " as StaticString) }
				wroteCandidate = true
				output.append(url.absoluteString)
				// The descriptors, each separated by one space.
				var partStart = urlEnd
				while true {
					while partStart < candidateEnd, UTF8Text.isWhitespace(base[partStart]) { partStart += 1 }
					guard partStart < candidateEnd else { break }
					var partEnd = partStart
					while partEnd < candidateEnd, UTF8Text.isWhitespace(base[partEnd]) == false { partEnd += 1 }
					output.append(UInt8(ascii: " "))
					output.append(base + partStart, count: partEnd - partStart)
					partStart = partEnd
				}
			}
			return output.makeString()
		}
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
		guard UTF8Text.contains(UInt8(ascii: "&"), in: value) else { return value }
		var decoded = value
		for _ in 0..<4 {
			let next = decodeHTMLAttributeReferencePass(decoded)
			guard next != decoded else { break }
			decoded = next
		}
		return decoded
	}

	private static func decodeHTMLAttributeReferencePass(_ value: String) -> String {
		if let decoded = decodeASCIIAttributeReferencePass(value) { return decoded }
		// Steps through Unicode scalars, as a browser decodes references: a
		// combining accent joined to the ";" must not hide the reference.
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

	/// `decodeHTMLAttributeReferencePass` for ASCII text, where each byte is a
	/// character. Nil when the value is not ASCII.
	private static func decodeASCIIAttributeReferencePass(_ value: String) -> String? {
		var value = value
		return value.withUTF8 { bytes -> String? in
			guard let base = bytes.baseAddress else { return "" }
			let count = bytes.count
			guard UTF8Text.isASCII(base, count: count) else { return nil }
			let output = UTF8Buffer(capacity: count)
			var cursor = 0
			while cursor < count {
				guard let ampersand = UTF8Text.firstIndex(of: UInt8(ascii: "&"), in: base, from: cursor, to: count) else {
					output.append(base + cursor, count: count - cursor)
					break
				}
				output.append(base + cursor, count: ampersand - cursor)
				guard let semicolon = UTF8Text.firstIndex(of: UInt8(ascii: ";"), in: base, from: ampersand, to: count) else {
					// No reference can end, so the rest stays as it is.
					output.append(base + ampersand, count: count - ampersand)
					break
				}
				guard let replacement = htmlEntityReplacement(UTF8Text.makeString(base + ampersand + 1, count: semicolon - ampersand - 1)) else {
					output.append(UInt8(ascii: "&"))
					cursor = ampersand + 1
					continue
				}
				output.append(replacement)
				cursor = semicolon + 1
			}
			return output.makeString()
		}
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

	/// Escapes one Unicode scalar at a time, as a browser reads the value.
	/// Replacing `Character`s would miss a quote that a combining accent
	/// joins ("\"\u{301}" is one character): that quote would end the
	/// attribute early and turn the rest of the value into attributes.
	///
	/// A first mark that joins the opening quote ("\"\u{301}") or a last one
	/// that joins the closing quote ("\u{600}\"") is written as a character
	/// reference. Browsers read it the same either way, but a later pass over
	/// this output scans `Character`s and would not see that quote.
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

	/// Whether `scalar` forms one `Character` with a quote right before it
	/// (`after` is true) or right after it.
	private static func joinsQuote(_ scalar: Unicode.Scalar, after: Bool) -> Bool {
		guard scalar.isASCII == false else { return false }
		var pair = after ? "\"" : ""
		pair.unicodeScalars.append(scalar)
		if after == false { pair += "\"" }
		return pair.count == 1
	}

	/// Byte-level helpers for UTF-8 text.
	nonisolated private enum UTF8Text {
		/// ASCII whitespace: what `CharacterSet.whitespacesAndNewlines`,
		/// `Character.isWhitespace` and ICU's `\s` agree on below U+0080.
		static func isWhitespace(_ byte: UInt8) -> Bool {
			byte == 0x20 || (byte >= 0x09 && byte <= 0x0D)
		}

		static func isASCII(_ start: UnsafePointer<UInt8>, count: Int) -> Bool {
			let raw = UnsafeRawPointer(start)
			var offset = 0
			while offset + 8 <= count {
				if raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self) & 0x8080_8080_8080_8080 != 0 { return false }
				offset += 8
			}
			while offset < count {
				if start[offset] >= 0x80 { return false }
				offset += 1
			}
			return true
		}

		static func firstIndex(of byte: UInt8, in base: UnsafePointer<UInt8>, from lower: Int, to upper: Int) -> Int? {
			guard lower < upper, let found = memchr(base + lower, Int32(byte), upper - lower) else { return nil }
			return UnsafeRawPointer(base).distance(to: UnsafeRawPointer(found))
		}

		static func contains(_ byte: UInt8, in text: String) -> Bool {
			var text = text
			return text.withUTF8 { bytes in
				guard let base = bytes.baseAddress else { return false }
				return memchr(base, Int32(byte), bytes.count) != nil
			}
		}

		/// A string of valid UTF-8 bytes.
		static func makeString(_ start: UnsafePointer<UInt8>, count: Int) -> String {
			guard count > 0 else { return "" }
			return String(unsafeUninitializedCapacity: count) { buffer in
				memcpy(buffer.baseAddress!, start, count)
				return count
			}
		}

		/// The scalar starting at this byte of valid UTF-8, and its length.
		static func scalar(at start: UnsafePointer<UInt8>) -> (Unicode.Scalar, Int) {
			let lead = UInt32(start[0])
			let value: UInt32
			let length: Int
			if lead < 0x80 {
				value = lead
				length = 1
			} else if lead < 0xE0 {
				value = (lead & 0x1F) << 6 | UInt32(start[1] & 0x3F)
				length = 2
			} else if lead < 0xF0 {
				value = (lead & 0x0F) << 12 | UInt32(start[1] & 0x3F) << 6 | UInt32(start[2] & 0x3F)
				length = 3
			} else {
				value = (lead & 0x07) << 18 | UInt32(start[1] & 0x3F) << 12 | UInt32(start[2] & 0x3F) << 6 | UInt32(start[3] & 0x3F)
				length = 4
			}
			return (Unicode.Scalar(value) ?? "\u{FFFD}", length)
		}

		static func lowercasedASCII(_ start: UnsafePointer<UInt8>, count: Int) -> String {
			guard count > 0 else { return "" }
			return String(unsafeUninitializedCapacity: count) { buffer in
				var offset = 0
				while offset < count {
					let byte = start[offset]
					buffer[offset] = byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z") ? byte + 32 : byte
					offset += 1
				}
				return count
			}
		}

		/// `trimmingCharacters(in: .whitespacesAndNewlines)`, skipped when
		/// the text starts and ends with ASCII that is not whitespace.
		static func trimmingWhitespace(_ text: String) -> String {
			if let first = text.utf8.first, let last = text.utf8.last, first < 0x80, last < 0x80,
				isWhitespace(first) == false, isWhitespace(last) == false {
				return text
			}
			return text.trimmingCharacters(in: .whitespacesAndNewlines)
		}
	}

	/// A growable byte buffer for the sanitized output. Appending to
	/// `[UInt8]` runs through generic code in debug builds, where it was the
	/// largest remaining cost.
	nonisolated private final class UTF8Buffer {
		private var start: UnsafeMutablePointer<UInt8>
		private var capacity: Int
		private var count = 0

		init(capacity: Int) {
			self.capacity = Swift.max(capacity, 32)
			start = UnsafeMutablePointer<UInt8>.allocate(capacity: self.capacity)
		}

		deinit {
			start.deallocate()
		}

		func append(_ bytes: UnsafePointer<UInt8>, count length: Int) {
			guard length > 0 else { return }
			reserve(length)
			memcpy(start + count, bytes, length)
			count += length
		}

		func append(_ byte: UInt8) {
			reserve(1)
			start[count] = byte
			count += 1
		}

		func append(_ text: StaticString) {
			append(text.utf8Start, count: text.utf8CodeUnitCount)
		}

		func append(_ text: String) {
			var text = text
			text.withUTF8 { bytes in
				if let base = bytes.baseAddress { append(base, count: bytes.count) }
			}
		}

		func makeString() -> String {
			UTF8Text.makeString(start, count: count)
		}

		private func reserve(_ length: Int) {
			guard count + length > capacity else { return }
			var newCapacity = capacity * 2
			while newCapacity < count + length { newCapacity *= 2 }
			let newStart = UnsafeMutablePointer<UInt8>.allocate(capacity: newCapacity)
			memcpy(newStart, start, count)
			start.deallocate()
			start = newStart
			capacity = newCapacity
		}
	}
}
