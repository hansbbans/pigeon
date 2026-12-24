import Foundation

nonisolated enum ReaderStateValue: Codable, Equatable, Sendable {
	case text(String)
	case number(Double)
	case flag(Bool)

	init(from decoder: Decoder) throws {
		let value = try decoder.singleValueContainer()
		if let flag = try? value.decode(Bool.self) { self = .flag(flag) }
		else if let number = try? value.decode(Double.self) { self = .number(number) }
		else { self = .text(try value.decode(String.self)) }
	}

	func encode(to encoder: Encoder) throws {
		var container = encoder.singleValueContainer()
		switch self {
		case let .text(value): try container.encode(value)
		case let .number(value): try container.encode(value)
		case let .flag(value): try container.encode(value)
		}
	}
}

nonisolated struct ReaderStateEdit: Codable, Equatable, Sendable {
	let key: String
	let value: ReaderStateValue
	let baseRevision: Int
}

nonisolated struct ReaderStateRequest: Encodable, Sendable {
	let cursor: Int
	let edits: [ReaderStateEdit]
}

nonisolated struct ReaderStateRow: Codable, Sendable {
	let key: String
	let value: ReaderStateValue
	let revision: Int
}

nonisolated struct ReaderStatePage: Decodable, Sendable {
	let changes: [ReaderStateRow]
	let current: [ReaderStateRow]
	let missing: [String]
	let cursor: Int
	let hasMore: Bool
}

/// Per-login overlay. Keep the outbox small enough to persist on every edit.
/// Rows are separate so a page turn never re-encodes the position history.
@MainActor
final class ReaderStateSync {
	private struct Pending: Codable {
		var edit: ReaderStateEdit
		// Retry a possibly committed request before sending a newer value.
		var submitted: ReaderStateEdit?
	}

	private struct Checkpoint: Codable {
		var cursor = 0
		var pending: [String: Pending] = [:]
	}

	private let key: String
	private let defaults: UserDefaults
	private let settings: ReaderTypographySettings
	private let exchange: (ReaderStateRequest) async throws -> ReaderStatePage
	private var checkpoint: Checkpoint
	private var delayed: Task<Void, Never>?
	private var inFlight: Task<Void, Never>?
	private var active = true

	init(
		accountID: String,
		defaults: UserDefaults,
		settings: ReaderTypographySettings,
		exchange: @escaping (ReaderStateRequest) async throws -> ReaderStatePage,
	) {
		self.defaults = defaults
		self.settings = settings
		self.exchange = exchange
		key = "pigeon.reader-state.v1." + accountID
		checkpoint = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Checkpoint.self, from: $0) } ?? Checkpoint()
		applySettings()
		settings.onSharedChange = { [weak self] key, value in self?.edit(key, value) }
	}

	func stop() {
		active = false
		delayed?.cancel()
		inFlight?.cancel()
		settings.onSharedChange = nil
		settings.restoreDeviceSettings()
	}

	func position(for article: Recommendation) -> Double? {
		guard let key = article.positionKey, case let .number(depth) = value(for: key) else { return nil }
		return min(max(depth, 0), 1)
	}

	func moved(to depth: Double, in article: Recommendation) {
		guard let key = article.positionKey, depth.isFinite else { return }
		let clamped = min(max(depth, 0), 1)
		if let prior = position(for: article), clamped != 0, clamped != 1, abs(prior - clamped) < 0.01 { return }
		edit(key, .number(clamped))
	}

	private func edit(_ field: String, _ value: ReaderStateValue) {
		guard active, self.value(for: field) != value else { return }
		let prior = checkpoint.pending[field]
		let edit = ReaderStateEdit(
			key: field, value: value, baseRevision: prior?.edit.baseRevision ?? row(for: field)?.revision ?? 0,
		)
		checkpoint.pending[field] = Pending(edit: edit, submitted: prior?.submitted)
		persist()
		delayed?.cancel()
		delayed = Task { [weak self] in
			do { try await Task.sleep(for: .milliseconds(800)) } catch { return }
			self?.refresh()
		}
	}

	@discardableResult
	func refresh() -> Task<Void, Never>? {
		guard active else { return nil }
		delayed?.cancel()
		if let inFlight { return inFlight }
		let task = Task { [weak self] in
			guard let self else { return }
			defer { self.inFlight = nil }
			// The endpoint is optional. Keep queued edits on an older server,
			// an interrupted connection or a failed decode. Library sync proceeds.
			do { try await self.synchronize() } catch { return }
		}
		inFlight = task
		return task
	}

	private func synchronize() async throws {
		while active && !Task.isCancelled {
			let edits = checkpoint.pending.values.prefix(32).map { $0.submitted ?? $0.edit }
			for edit in edits { checkpoint.pending[edit.key]?.submitted = edit }
			if !edits.isEmpty { persist() }
			let page = try await exchange(ReaderStateRequest(cursor: checkpoint.cursor, edits: edits))
			guard active, !Task.isCancelled, page.cursor >= checkpoint.cursor,
				!page.hasMore || page.cursor > checkpoint.cursor,
				edits.allSatisfy({ edit in
					page.current.contains { $0.key == edit.key } || page.missing.contains(edit.key)
				}) else { return }

			for row in page.changes + page.current where row.revision > (self.row(for: row.key)?.revision ?? 0) {
				defaults.set(try JSONEncoder().encode(row), forKey: key + "." + row.key)
			}
			for edit in edits {
				guard let local = checkpoint.pending[edit.key], local.submitted == edit else { continue }
				guard let current = page.current.first(where: { $0.key == edit.key }) else {
					defaults.removeObject(forKey: key + "." + edit.key)
					checkpoint.pending[edit.key] = nil
					continue
				}
				// Only acknowledge the edit that was actually sent.
				checkpoint.pending[edit.key] = local.edit == edit ? nil : Pending(edit: ReaderStateEdit(
					key: edit.key, value: local.edit.value, baseRevision: current.revision,
				))
			}
			checkpoint.cursor = page.cursor
			persist()
			applySettings()
			if !page.hasMore && checkpoint.pending.isEmpty { return }
		}
	}

	private func persist() {
		if let data = try? JSONEncoder().encode(checkpoint) { defaults.set(data, forKey: key) }
	}

	private func row(for field: String) -> ReaderStateRow? {
		guard let data = defaults.data(forKey: key + "." + field) else { return nil }
		return try? JSONDecoder().decode(ReaderStateRow.self, from: data)
	}

	private func value(for field: String) -> ReaderStateValue? {
		checkpoint.pending[field]?.edit.value ?? row(for: field)?.value
	}

	private func applySettings() {
		settings.applySharedSettings(value(for:))
	}
}

extension Recommendation {
	/// Google Reader IDs are row numbers and can be reused after deletion.
	nonisolated var storedItemID: String? {
		if UUID(uuidString: id) != nil { return id }
		guard let nativeId, UUID(uuidString: nativeId) != nil else { return nil }
		return nativeId
	}

	nonisolated var positionKey: String? {
		storedItemID.map { "position:" + $0 }
	}
}
