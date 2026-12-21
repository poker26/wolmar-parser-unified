import Foundation

struct MobileObservation: Codable, Equatable {
    let id: String
    let kind: String
    let occurredAt: String
    var itemId: String? = nil
    static func stableID(_ seed: String) -> String {
        let hex = String(LibraryDisk.hash(seed).prefix(32))
        let offsets = [0, 8, 12, 16, 20, 32]
        return (0..<5).map { index in
            let start = hex.index(hex.startIndex, offsetBy: offsets[index])
            let end = hex.index(hex.startIndex, offsetBy: offsets[index + 1])
            return String(hex[start..<end])
        }.joined(separator: "-")
    }
    static func active(account: String, now: Date = Date()) -> MobileObservation {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = Calendar(identifier: .gregorian)
        format.timeZone = TimeZone(identifier: "Europe/Moscow")
        format.dateFormat = "yyyy-MM-dd"
        return MobileObservation(id: stableID("active:\(account):\(format.string(from: now))"), kind: "active",
            occurredAt: ISO8601DateFormatter().string(from: now))
    }
    static func added(item: String, occurredAt: String) -> MobileObservation {
        MobileObservation(id: stableID("coin-added:\(item)"), kind: "coin_added", occurredAt: occurredAt, itemId: item)
    }
}
enum DiagnosticValue: Codable {
    case text(String), integer(Int64), flag(Bool)
    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let integer = try? value.decode(Int64.self) { self = .integer(integer) }
        else if let flag = try? value.decode(Bool.self) { self = .flag(flag) }
        else { self = .text(try value.decode(String.self)) }
    }
    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .text(let text): try value.encode(text)
        case .integer(let integer): try value.encode(integer)
        case .flag(let flag): try value.encode(flag)
        }
    }
}

func diagnosticUUID(_ value: String?) -> String? {
    guard let value, UUID(uuidString: value) != nil else { return nil }
    return value.lowercased()
}
struct DiagnosticReceipt {
    let requestId: String?
    let saveAttemptId: String?
    let httpStatus: Int?
}
final class DiagnosticOperation: @unchecked Sendable {
    @TaskLocal static var current: DiagnosticOperation? = nil
    let account: String
    let id: String
    let localId: String?
    private let lock = NSLock()
    private var receipt: DiagnosticReceipt?
    private var attempts: [String: Int] = [:]
    init(account: String, id: String = UUID().uuidString, localId: String? = nil) {
        self.account = account; self.id = id; self.localId = localId
    }
    func saveReceipt(_ value: DiagnosticReceipt) {
        lock.lock(); defer { lock.unlock() }; receipt = value
    }
    func lastSave() -> DiagnosticReceipt? {
        lock.lock(); defer { lock.unlock() }; return receipt
    }
    func attempt(_ key: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        let number = (attempts[key] ?? -1) + 1
        attempts[key] = number
        return number
    }
}
struct MobileDiagnostic: Codable {
    var id = UUID().uuidString.lowercased()
    var schemaVersion = 1
    let operationId: String
    let name: String
    let stage: String
    let level: String
    var occurredAt = ISO8601DateFormatter().string(from: Date())
    var requestId: String? = nil
    var saveAttemptId: String? = nil
    var localId: String? = nil
    var itemId: String? = nil
    var identificationSessionId: String? = nil
    var decisionId: String? = nil
    var clientMutationId: String? = nil
    var httpStatus: Int? = nil
    var retryCount: Int? = nil
    var code: String? = nil
    var message: String? = nil
    var stack: String? = nil
    var details: [String: DiagnosticValue] = [:]
}
struct DiagnosticRejection: Codable {
    var id: String? = nil
    var index: Int? = nil
    let code: String
    let retryable: Bool
}
struct RejectedDiagnostic: Codable {
    let event: MobileDiagnostic
    let code: String
}
struct MobileObservationBatch: Codable {
    let accountId: String
    let events: [MobileObservation]
    var diagnostics: [MobileDiagnostic]? = nil
}
struct MobileObservationAck: Codable {
    let acceptedIds: [String]
    var acceptedDiagnosticIds: [String]? = nil
    var rejectedDiagnostics: [DiagnosticRejection]? = nil
}
struct ObservationHTTPFailure: Error { let status: Int }

struct MobileObservationQueue: Codable {
    var pending: [MobileObservation] = []
    var sent: Set<String> = []
    var diagnostics: [MobileDiagnostic]? = nil
    var rejected: [RejectedDiagnostic]? = nil
    var sequences: [String: Int64]? = nil
    var httpAttempts: [String: Int]? = nil
    mutating func nextHTTPAttempt(operationID: String, requestKey: String) -> Int {
        let key = operationID + ":" + requestKey
        let next = (httpAttempts?[key] ?? -1) + 1
        if httpAttempts == nil { httpAttempts = [:] }
        httpAttempts?[key] = next
        return next
    }
    mutating func addDiagnostic(_ event: MobileDiagnostic) {
        guard diagnostics?.contains(where: { $0.id == event.id }) != true else { return }
        var ordered = event
        let sequence = (sequences?[event.operationId] ?? 0) + 1
        if sequences == nil { sequences = [:] }
        sequences?[event.operationId] = sequence
        ordered.details["sequence"] = .integer(sequence)
        if diagnostics == nil { diagnostics = [] }
        diagnostics?.append(ordered)
    }
    func batch(account: String, maximum: Int) throws -> MobileObservationBatch {
        let events = Array(pending.prefix(maximum))
        var selected: [MobileDiagnostic] = []
        for event in (diagnostics ?? []).prefix(max(0, maximum - events.count)) {
            let next = MobileObservationBatch(accountId: account, events: events, diagnostics: selected + [event])
            if try JSONEncoder().encode(next).count > 48 * 1024 && (!events.isEmpty || !selected.isEmpty) { break }
            selected.append(event)
        }
        return MobileObservationBatch(accountId: account, events: events, diagnostics: selected.isEmpty ? nil : selected)
    }
    mutating func acknowledge(_ ack: MobileObservationAck, batch: MobileObservationBatch) -> Int {
        let oldCount = pending.count + (diagnostics?.count ?? 0)
        acknowledge(ack.acceptedIds.filter { id in batch.events.contains { $0.id == id } })
        let sent = batch.diagnostics ?? []
        var removals = Set((ack.acceptedDiagnosticIds ?? []).map { $0.lowercased() }).intersection(sent.map { $0.id.lowercased() })
        for rejection in ack.rejectedDiagnostics ?? [] where !rejection.retryable {
            let event: MobileDiagnostic?
            if let id = rejection.id { event = sent.first { $0.id.lowercased() == id.lowercased() } }
            else if let index = rejection.index, sent.indices.contains(index) { event = sent[index] }
            else { event = nil }
            guard let event, !removals.contains(event.id.lowercased()) else { continue }
            if rejected == nil { rejected = [] }
            if rejected?.contains(where: { $0.event.id == event.id }) != true {
                rejected?.append(RejectedDiagnostic(event: event, code: rejection.code))
            }
            removals.insert(event.id.lowercased())
        }
        diagnostics?.removeAll { removals.contains($0.id.lowercased()) }
        return oldCount - pending.count - (diagnostics?.count ?? 0)
    }
    mutating func add(_ event: MobileObservation) {
        guard !sent.contains(event.id), !pending.contains(where: { $0.id == event.id }) else { return }
        pending.append(event)
    }
    mutating func acknowledge(_ ids: [String]) {
        let confirmed = Set(ids).intersection(pending.map(\.id))
        sent.formUnion(confirmed)
        pending.removeAll { confirmed.contains($0.id) }
    }
}
