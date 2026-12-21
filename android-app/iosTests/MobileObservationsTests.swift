import XCTest
@testable import Numi

final class MobileObservationsTests: XCTestCase {
    let event = MobileObservation(id: "one", kind: "active", occurredAt: "2026-10-01T20:59:00Z")
    func testReplayKeepsOriginalTimeAndDoesNotRequeueAfterAcknowledgement() {
        var queue = MobileObservationQueue()
        queue.add(event)
        queue.add(MobileObservation(id: "one", kind: "active", occurredAt: "2026-10-02T01:00:00Z"))
        XCTAssertEqual(queue.pending, [event])
        queue.acknowledge(["one"])
        queue.add(event)
        XCTAssertTrue(queue.pending.isEmpty)
    }
    func testAcknowledgementRetainsLaterEvents() {
        var queue = MobileObservationQueue()
        queue.add(event)
        let next = MobileObservation(id: "two", kind: "active", occurredAt: event.occurredAt)
        queue.add(next)
        queue.acknowledge(["one", "unknown"])
        XCTAssertEqual(queue.pending, [next])
        XCTAssertEqual(queue.sent, ["one"])
    }
    func testDayUsesMoscowMidnightAndStableUUID() {
        let first = MobileObservation.active(account: "a", now: Date(timeIntervalSince1970: 1790888340))
        let second = MobileObservation.active(account: "a", now: Date(timeIntervalSince1970: 1790888360))
        XCTAssertEqual(first.id, second.id)
        XCTAssertNotNil(UUID(uuidString: first.id))
        XCTAssertNotEqual(first.id, MobileObservation.active(account: "b", now: Date(timeIntervalSince1970: 1790888340)).id)
    }
    func testDiskQueueSurvivesRecreationAndKeepsAccountOwnership() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let disk = LibraryDisk(root: root)
        try await disk.queueObservation(event, account: "a")
        let reopened = LibraryDisk(root: root)
        let loaded = try await reopened.pendingObservations(account: "a")
        let other = try await reopened.pendingObservations(account: "b")
        XCTAssertEqual(loaded, [event]); XCTAssertTrue(other.isEmpty)
        try await reopened.acknowledgeObservations([event.id], account: "a")
        try await reopened.queueObservation(event, account: "a")
        let empty = try await reopened.pendingObservations(account: "a")
        XCTAssertTrue(empty.isEmpty)
    }
    func testDiagnosticQueuePartialAcknowledgementAndRestart() throws {
        var queue = MobileObservationQueue()
        let operation = UUID().uuidString
        let first = MobileDiagnostic(operationId: operation, name: "http_finished", stage: "save", level: "info")
        var second = first; second.id = UUID().uuidString; second.code = "future_code"
        var third = first; third.id = UUID().uuidString
        queue.add(event)
        queue.addDiagnostic(first); queue.addDiagnostic(second); queue.addDiagnostic(third)
        let data = try JSONEncoder().encode(queue)
        queue = try JSONDecoder().decode(MobileObservationQueue.self, from: data)
        let batch = try queue.batch(account: "a", maximum: 100)
        let sent = try XCTUnwrap(batch.diagnostics)
        XCTAssertEqual(sent.count, 3)
        XCTAssertEqual(try JSONSerialization.jsonObject(with: JSONEncoder().encode(sent[1].details)) as? [String: Int], ["sequence": 2])
        let ack = MobileObservationAck(acceptedIds: [event.id], acceptedDiagnosticIds: [first.id], rejectedDiagnostics: [
            DiagnosticRejection(id: second.id, code: "unsupported_diagnostic_schema", retryable: false),
            DiagnosticRejection(id: third.id, code: "temporary", retryable: true)])
        XCTAssertEqual(queue.acknowledge(ack, batch: batch), 3)
        XCTAssertEqual(queue.diagnostics?.map(\.id), [third.id])
        XCTAssertEqual(queue.rejected?.map { $0.event.id }, [second.id])
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        XCTAssertEqual(try encoder.encode(queue.diagnostics?.first), try encoder.encode(sent.last))
    }

    func testDiagnosticBatchLimitAndLegacyQueueDecode() throws {
        let legacy = Data("{\"pending\":[],\"sent\":[]}".utf8)
        var queue = try JSONDecoder().decode(MobileObservationQueue.self, from: legacy)
        queue.add(event)
        for _ in 0..<30 {
            queue.addDiagnostic(MobileDiagnostic(operationId: UUID().uuidString, name: "http_started", stage: "http",
                level: "info", details: ["sample": .text(String(repeating: "x", count: 3000))]))
        }
        let batch = try queue.batch(account: "a", maximum: 100)
        XCTAssertLessThanOrEqual(try JSONEncoder().encode(batch).count, 48 * 1024)
        XCTAssertNil(try queue.batch(account: "a", maximum: 1).diagnostics)
        queue.acknowledge([event.id])
        XCTAssertEqual(try queue.batch(account: "a", maximum: 1).diagnostics?.first?.id, batch.diagnostics?.first?.id)
    }
    func testAccumulatedQueueAndAttemptCounterSurviveRestart() throws {
        var queue = MobileObservationQueue()
        let operation = UUID().uuidString
        XCTAssertEqual(queue.nextHTTPAttempt(operationID: operation, requestKey: "POST/items"), 0)
        for _ in 0..<510 {
            let localID = UUID().uuidString
            queue.addDiagnostic(MobileDiagnostic(operationId: localID, name: "queue_state_changed", stage: "sync",
                level: "info", localId: localID))
        }
        queue = try JSONDecoder().decode(MobileObservationQueue.self, from: JSONEncoder().encode(queue))
        XCTAssertEqual(queue.nextHTTPAttempt(operationID: operation, requestKey: "POST/items"), 1)
        var confirmed = Set<String>()
        while !(queue.diagnostics ?? []).isEmpty {
            let batch = try queue.batch(account: "a", maximum: 100)
            let ids = (batch.diagnostics ?? []).map(\.id)
            XCTAssertFalse(ids.isEmpty)
            XCTAssertLessThanOrEqual(ids.count, 100)
            for id in ids { XCTAssertTrue(confirmed.insert(id).inserted) }
            XCTAssertEqual(queue.acknowledge(MobileObservationAck(acceptedIds: [], acceptedDiagnosticIds: ids), batch: batch), ids.count)
        }
        XCTAssertEqual(confirmed.count, 510)
    }
}
