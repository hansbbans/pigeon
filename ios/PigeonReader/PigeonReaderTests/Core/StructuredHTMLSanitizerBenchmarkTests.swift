import Foundation
import Testing
@testable import PigeonReader

struct StructuredHTMLSanitizerBenchmarkTests {
	/// Prints the median time to sanitize a newsletter body of about 40 KB with
	/// the current sanitizer and with the previous, character-based one. The
	/// sanitizer runs on every article save, sync page and story open. Timings
	/// are reported, not asserted: the shared Mac's load varies.
	@Test func newsletterBodyBenchmark() {
		let body = StructuredHTMLSanitizerCorpus.newsletterBody()
		let baseURL = StructuredHTMLSanitizerCorpus.baseURL

		let current = Self.medianMilliseconds(iterations: 31) {
			StructuredHTMLSanitizer.sanitize(html: body, baseURL: baseURL)
		}
		let previous = Self.medianMilliseconds(iterations: 7) {
			LegacyStructuredHTMLSanitizer.sanitize(html: body, baseURL: baseURL)
		}

		#expect(current.output == previous.output)
		#expect(current.output.isEmpty == false)
		print(String(
			format: "SANITIZER_BENCH bodyBytes=%d previousMedianMs=%.3f currentMedianMs=%.3f speedup=%.1fx",
			body.utf8.count, previous.milliseconds, current.milliseconds, previous.milliseconds / current.milliseconds,
		))
	}

	private static func medianMilliseconds(iterations: Int, _ sanitize: () -> String) -> (milliseconds: Double, output: String) {
		var output = sanitize()
		var timings: [Double] = []
		for _ in 0..<iterations {
			let start = DispatchTime.now().uptimeNanoseconds
			output = sanitize()
			timings.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
		}
		return (timings.sorted()[iterations / 2], output)
	}
}
