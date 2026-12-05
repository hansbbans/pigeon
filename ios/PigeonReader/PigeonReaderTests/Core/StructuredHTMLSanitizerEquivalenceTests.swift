import Foundation
import Testing
@testable import PigeonReader

/// The sanitizer scans UTF-8 bytes where it used to step through characters.
/// These tests hold it to the previous implementation's exact output.
struct StructuredHTMLSanitizerEquivalenceTests {
	@Test(arguments: StructuredHTMLSanitizerCorpus.trickyInputs)
	func matchesThePreviousSanitizer(html: String) {
		expectSameOutput(html, baseURL: nil)
		expectSameOutput(html, baseURL: StructuredHTMLSanitizerCorpus.baseURL)
	}

	@Test
	func matchesThePreviousSanitizerOnANewsletter() {
		let body = StructuredHTMLSanitizerCorpus.newsletterBody()
		expectSameOutput(body, baseURL: nil)
		expectSameOutput(body, baseURL: StructuredHTMLSanitizerCorpus.baseURL)
	}

	@Test
	func matchesThePreviousSanitizerOnABridgedString() {
		let body = NSString(string: StructuredHTMLSanitizerCorpus.newsletterBody(targetBytes: 6_000)) as String
		expectSameOutput(body, baseURL: StructuredHTMLSanitizerCorpus.baseURL)
	}

	/// Markup assembled from fragments that sit on the scanner's edge cases:
	/// unbalanced quotes and brackets, comment ends, entities, combining marks,
	/// prepended marks, joiners and non-ASCII whitespace. Seeded, so a failure
	/// reproduces.
	@Test
	func matchesThePreviousSanitizerOnGeneratedMarkup() {
		let fragments = [
			"<", ">", "\"", "'", "/", "!", "?", "-", "--", "-->", "--!>", "<!--", " ", "\t", "\r\n", "\n", "=", "`", ",", ":", "_", ".",
			"0", "&", "&amp;", "&#x22;", "&#65;", "&#x;", "&nbsp;", ";", "\u{37E}", "p", "a", "img", "IMG", "script", "style", "svg", "br",
			"hr", "col", "em", "x", "<p ", "<img ", " src=", " href=\"", "href", "src", "srcset", "data-src", "title", "width", "onclick",
			"https://e.com/a.png", "javascript:x", "/r.png 2x", "1x", "600", "lazy", "\u{301}", "\u{600}", "\u{200D}", "😀", "é", "e\u{301}",
			"\u{A0}", "\u{85}", "\u{3000}", "\u{2028}", "中", "\u{212A}", "\u{0}",
		]
		var generator = SeededGenerator(seed: 0x5A71_7E5E)
		for index in 0..<3_000 {
			let length = Int.random(in: 0..<40, using: &generator)
			var html = ""
			for _ in 0..<length { html += fragments.randomElement(using: &generator)! }
			expectSameOutput(html, baseURL: index.isMultiple(of: 2) ? nil : StructuredHTMLSanitizerCorpus.baseURL)
		}
	}

	private func expectSameOutput(_ html: String, baseURL: URL?, sourceLocation: SourceLocation = #_sourceLocation) {
		let current = StructuredHTMLSanitizer.sanitize(html: html, baseURL: baseURL)
		let previous = LegacyStructuredHTMLSanitizer.sanitize(html: html, baseURL: baseURL)
		#expect(Array(current.utf8) == Array(previous.utf8), "input: \(html.debugDescription)", sourceLocation: sourceLocation)
		#expect(
			StructuredHTMLSanitizer.imageURLs(in: html, baseURL: baseURL) == LegacyStructuredHTMLSanitizer.imageURLs(in: html, baseURL: baseURL),
			"input: \(html.debugDescription)",
			sourceLocation: sourceLocation,
		)
	}
}

/// SplitMix64, for reproducible generated inputs.
private struct SeededGenerator: RandomNumberGenerator {
	private var state: UInt64

	init(seed: UInt64) {
		state = seed
	}

	mutating func next() -> UInt64 {
		state &+= 0x9E37_79B9_7F4A_7C15
		var value = state
		value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
		value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
		return value ^ (value >> 31)
	}
}
