import Foundation
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

actor LibraryDisk {
    private let root: URL
    init(root: URL? = nil) {
        self.root = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Numi", isDirectory: true)
    }
    nonisolated static func hash(_ value: String) -> String { SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined() }
    private func folder(account: String) -> URL { root.appendingPathComponent(Self.hash(account), isDirectory: true) }
    private func observationQueue(account: String) throws -> MobileObservationQueue {
        let url = folder(account: account).appendingPathComponent("mobile-observations.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return MobileObservationQueue() }
        return try JSONDecoder().decode(MobileObservationQueue.self, from: Data(contentsOf: url))
    }
    private func saveObservations(_ queue: MobileObservationQueue, account: String) throws {
        let target = folder(account: account)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try JSONEncoder().encode(queue).write(to: target.appendingPathComponent("mobile-observations.json"),
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    func queueObservation(_ event: MobileObservation, account: String) throws {
        var queue = try observationQueue(account: account)
        queue.add(event)
        try saveObservations(queue, account: account)
    }
    func pendingObservations(account: String) throws -> [MobileObservation] {
        try observationQueue(account: account).pending
    }
    func acknowledgeObservations(_ ids: [String], account: String) throws {
        var queue = try observationQueue(account: account)
        queue.acknowledge(ids)
        try saveObservations(queue, account: account)
    }
    func observationBatch(account: String, maximum: Int) throws -> MobileObservationBatch {
        try observationQueue(account: account).batch(account: account, maximum: maximum)
    }
    func acknowledgeBatch(_ ack: MobileObservationAck, batch: MobileObservationBatch) throws -> Int {
        var queue = try observationQueue(account: batch.accountId)
        let count = queue.acknowledge(ack, batch: batch)
        try saveObservations(queue, account: batch.accountId)
        return count
    }
    func nextHTTPAttempt(operation: DiagnosticOperation, key: String) -> Int {
        guard diagnosticUUID(operation.account) != nil, diagnosticUUID(operation.id) != nil else { return operation.attempt(key) }
        do {
            var queue = try observationQueue(account: operation.account)
            let next = queue.nextHTTPAttempt(operationID: operation.id, requestKey: key)
            try saveObservations(queue, account: operation.account)
            return next
        } catch { return operation.attempt(key) }
    }
    func diagnostic(_ operation: DiagnosticOperation, _ name: String, stage: String,
                    receipt: DiagnosticReceipt? = nil, itemId: String? = nil,
                    sessionId: String? = nil, decisionId: String? = nil, mutationId: String? = nil,
                    retryCount: Int? = nil, code: String? = nil, error: Error? = nil,
                    details: [String: DiagnosticValue] = [:]) {
        guard diagnosticUUID(operation.account) != nil, diagnosticUUID(operation.id) != nil else { return }
        let safeCode = code.flatMap { $0.range(of: "^[a-zA-Z0-9_.-]{1,200}$", options: .regularExpression) != nil ? $0 : nil }
        var event = MobileDiagnostic(operationId: operation.id, name: name, stage: stage,
            level: error != nil || safeCode != nil ? "error" : "info")
        event.localId = diagnosticUUID(operation.localId)
        event.itemId = diagnosticUUID(itemId)
        event.identificationSessionId = diagnosticUUID(sessionId)
        event.decisionId = diagnosticUUID(decisionId)
        event.clientMutationId = diagnosticUUID(mutationId)
        event.requestId = diagnosticUUID(receipt?.requestId)
        event.saveAttemptId = diagnosticUUID(receipt?.saveAttemptId)
        event.httpStatus = receipt?.httpStatus
        event.retryCount = retryCount
        event.code = safeCode ?? error.map { String(describing: type(of: $0)) }
        event.message = error.map { String(reflecting: type(of: $0)) }
        if error != nil { event.stack = Thread.callStackSymbols.prefix(30).joined(separator: "\n") }
        event.details = details
        do {
            var queue = try observationQueue(account: operation.account)
            queue.addDiagnostic(event)
            try saveObservations(queue, account: operation.account)
        } catch { NSLog("Mobile diagnostic persistence failed") }
    }
    func load(account: String) throws -> LibrarySnapshot {
        let url = folder(account: account).appendingPathComponent("collection.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return LibrarySnapshot() }
        return try JSONDecoder().decode(LibrarySnapshot.self, from: Data(contentsOf: url))
    }
    func loadBrowser(account: String) throws -> CollectionBrowserState {
        let url = folder(account: account).appendingPathComponent("collection-browser.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return CollectionBrowserState() }
        return try JSONDecoder().decode(CollectionBrowserState.self, from: Data(contentsOf: url))
    }
    func saveBrowser(_ state: CollectionBrowserState, account: String) throws {
        let target = folder(account: account)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try JSONEncoder().encode(state).write(to: target.appendingPathComponent("collection-browser.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    func saveRecognitionTiming(_ timing: RecognitionTiming, account: String, localID: String? = nil) throws {
        if let localID {
            diagnostic(DiagnosticOperation(account: account, id: localID, localId: localID),
                "recognition_timing", stage: "recognition",
                receipt: DiagnosticReceipt(requestId: timing.requestID, saveAttemptId: nil, httpStatus: timing.statusCode),
                details: ["totalMs": .integer(Int64(timing.totalMs)), "preparationMs": .integer(Int64(timing.preparationMs))])
        }
        let target = folder(account: account)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try JSONEncoder().encode(timing).write(to: target.appendingPathComponent("recognition-timing.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    func recordAddition(_ stage: String, account: String, localID: String, sessionID: String?, requestID: String?) throws {
        let pattern = "^[A-Za-z0-9_-]{1,128}$"
        guard ["coin_local_retained", "coin_addition_finished", "staged_photos_acknowledged"].contains(stage),
              localID.range(of: pattern, options: .regularExpression) != nil else { return }
        diagnostic(DiagnosticOperation(account: account, id: localID, localId: localID), stage,
            stage: "addition", receipt: DiagnosticReceipt(requestId: requestID, saveAttemptId: nil, httpStatus: nil), sessionId: sessionID)
        var event: [String: Any] = ["stage": stage, "localID": localID,
            "occurredAt": ISO8601DateFormatter().string(from: Date())]
        if let sessionID, sessionID.range(of: pattern, options: .regularExpression) != nil { event["identificationSessionId"] = sessionID }
        if let requestID, requestID.range(of: pattern, options: .regularExpression) != nil { event["requestId"] = requestID }
        var line = try JSONSerialization.data(withJSONObject: event); line.append(10)
        let target = folder(account: account)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let url = target.appendingPathComponent("addition-diagnostics.jsonl")
        if FileManager.default.fileExists(atPath: url.path) {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd(); try handle.write(contentsOf: line)
        } else { try line.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
    }
    func loadCollectionSummary(account: String) throws -> CollectionValuationOverview? {
        let url = folder(account: account).appendingPathComponent("collection-summary.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(CollectionValuationOverview.self, from: Data(contentsOf: url))
    }
    func saveCollectionSummary(_ summary: CollectionValuationOverview, account: String) throws {
        let target = folder(account: account)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try JSONEncoder().encode(summary).write(to: target.appendingPathComponent("collection-summary.json"),
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    func loadCollectionForecastSummary(account: String) throws -> CollectionForecastSummary? {
        let url = folder(account: account).appendingPathComponent("collection-forecast-summary.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let summary = try JSONDecoder().decode(CollectionForecastSummary.self, from: Data(contentsOf: url))
        return summary.isSupported ? summary : nil
    }
    func saveCollectionForecastSummary(_ summary: CollectionForecastSummary?, account: String) throws {
        let target = folder(account: account)
        let url = target.appendingPathComponent("collection-forecast-summary.json")
        if let summary {
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            try JSONEncoder().encode(summary).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } else if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }
    func loadCollectionPerformance(account: String) throws -> CachedCollectionPerformance? {
        let url = folder(account: account).appendingPathComponent("collection-performance.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(CachedCollectionPerformance.self, from: Data(contentsOf: url))
    }
    func saveCollectionPerformance(_ result: CachedCollectionPerformance?, account: String) throws {
        let target = folder(account: account)
        let url = target.appendingPathComponent("collection-performance.json")
        if let result {
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            try JSONEncoder().encode(result).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } else if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }
    func loadSaleComparison(account: String, itemID: String) throws -> CollectionSaleComparison? {
        let url = folder(account: account).appendingPathComponent("sale-comparison-\(Self.hash(itemID)).json")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(CollectionSaleComparison.self, from: Data(contentsOf: url))
    }
    func saveSaleComparison(_ result: CollectionSaleComparison?, account: String, itemID: String) throws {
        let target = folder(account: account)
        let url = target.appendingPathComponent("sale-comparison-\(Self.hash(itemID)).json")
        if let result {
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            try JSONEncoder().encode(result).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } else if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }
    func loadDenominationMatches(account: String) throws -> SavedDenominationMatches? {
        let url = folder(account: account).appendingPathComponent("collection-denomination.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(SavedDenominationMatches.self, from: Data(contentsOf: url))
    }
    func saveDenominationMatches(_ matches: SavedDenominationMatches, account: String) throws {
        let target = folder(account: account)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try JSONEncoder().encode(matches).write(to: target.appendingPathComponent("collection-denomination.json"),
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    func save(_ snapshot: LibrarySnapshot, account: String) throws {
        let folder = folder(account: account)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(snapshot).write(to: folder.appendingPathComponent("collection.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    func loadPending(account: String) throws -> [PendingCoin] {
        let url = folder(account: account).appendingPathComponent("pending-coins.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([PendingCoin].self, from: Data(contentsOf: url))
    }
    func savePending(_ pending: [PendingCoin], account: String) throws {
        let folder = folder(account: account)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(pending).write(to: folder.appendingPathComponent("pending-coins.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    func loadAddDraft(account: String) throws -> AddCoinDraft? {
        let url = folder(account: account).appendingPathComponent("add-coin-draft.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(AddCoinDraft.self, from: Data(contentsOf: url))
    }
    func loadRecognitionHint(account: String, coinID: String) throws -> SavedRecognitionHint? {
        let url = folder(account: account).appendingPathComponent("recognition-" + Self.hash(coinID) + ".json")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(SavedRecognitionHint.self, from: Data(contentsOf: url))
    }
    func saveRecognitionHint(_ hint: SavedRecognitionHint, account: String, coinID: String) throws {
        let folder = folder(account: account)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(hint).write(to: folder.appendingPathComponent("recognition-" + Self.hash(coinID) + ".json"),
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    func saveAddDraft(_ draft: AddCoinDraft, account: String) throws {
        let folder = folder(account: account)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(draft).write(to: folder.appendingPathComponent("add-coin-draft.json"),
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    func clearAddDraft(account: String, matching id: String? = nil) throws {
        if let id, try loadAddDraft(account: account)?.id != id { return }
        let url = folder(account: account).appendingPathComponent("add-coin-draft.json")
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
    func copyImage(account: String, from: String, to: String) throws {
        let folder = folder(account: account)
        let data = try Data(contentsOf: folder.appendingPathComponent(Self.hash(from) + ".jpg"))
        try data.write(to: folder.appendingPathComponent(Self.hash(to) + ".jpg"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    func hasImage(account: String, key: String) -> Bool {
        FileManager.default.fileExists(atPath: folder(account: account).appendingPathComponent(Self.hash(key) + ".jpg").path)
    }
    func image(account: String, key: String) -> Data? {
        try? Data(contentsOf: folder(account: account).appendingPathComponent(Self.hash(key) + ".jpg"))
    }
    func previewImage(account: String, key: String?) -> Data? {
        guard let key, !key.isEmpty else { return nil }
        return image(account: account, key: "original:" + key) ?? image(account: account, key: key)
    }
    func storeImage(_ data: Data, account: String, key: String) throws {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1200
              ] as CFDictionary) else { throw NumiError.corruptPhoto }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { throw NumiError.storage }
        CGImageDestinationAddImage(destination, thumbnail, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw NumiError.storage }
        let folder = folder(account: account)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try (output as Data).write(to: folder.appendingPathComponent(Self.hash(key) + ".jpg"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    // Request bytes retain their identity; previews may use storeImage separately.
    func storeTransferImage(_ data: Data, account: String, key: String) throws {
        try storeOriginal(data, account: account, key: key)
    }
    func recoverStagedPhoto(_ photos: [CoinPhoto], account: String, key: String,
                            itemID: String, index: Int) async throws -> CoinPhoto? {
        if let cached = image(account: account, key: key),
           let ready = recoveredUpload(photos, itemID: itemID, data: cached, index: index) { return ready }
        // Older drafts cached a second JPEG encoding. Rebuild only from the retained original,
        // and accept it only if the server hash, owner and slot confirm the exact bytes.
        guard let original = image(account: account, key: "original:" + key),
              let prepared = try? await Task.detached(priority: .userInitiated, operation: {
                  try prepareCoinImage(original)
              }).value,
              let ready = recoveredUpload(photos, itemID: itemID, data: prepared, index: index) else { return nil }
        try storeTransferImage(prepared, account: account, key: key)
        return ready
    }
    func storeOriginal(_ data: Data, account: String, key: String) throws {
        guard CGImageSourceCreateWithData(data as CFData, nil) != nil else { throw NumiError.corruptPhoto }
        let folder = folder(account: account)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: folder.appendingPathComponent(Self.hash(key) + ".jpg"),
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    func clear(account: String) throws {
        let target = folder(account: account)
        if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
    }
}

struct MediaJob: Sendable {
    let key: String; let url: String?; let photoID: String?; let size: Int64?; let sha256: String?
}
struct MediaLoader {
    let api: NumiAPI; let disk: LibraryDisk
    var testSession: URLSession? = nil
    // Media requests never carry account cookies to signed object-storage URLs.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.timeoutIntervalForRequest = 25
        configuration.timeoutIntervalForResource = 60
        return URLSession(configuration: configuration)
    }()
    func run(_ job: MediaJob, account: String, admitted: @Sendable () async -> Bool = { true }) async throws {
        guard !Task.isCancelled, await admitted() else { throw CancellationError() }
        if await disk.hasImage(account: account, key: job.key) { return }
        var address = job.url
        var original = job.url == nil
        if address == nil, let id = job.photoID { address = try await api.photoURL(id: id) }
        guard var url = address.flatMap(URL.init(string:)), url.scheme == "https" else { throw NumiError.invalidResponse }
        guard !Task.isCancelled, await admitted() else { throw CancellationError() }
        let transport = testSession ?? Self.session
        var (data, response) = try await transport.data(from: url)
        if let http = response as? HTTPURLResponse, [401, 403, 404].contains(http.statusCode), let id = job.photoID {
            guard !Task.isCancelled, await admitted() else { throw CancellationError() }
            guard let refreshed = URL(string: try await api.photoURL(id: id)), refreshed.scheme == "https" else { throw NumiError.invalidResponse }
            url = refreshed
            original = true
            (data, response) = try await transport.data(from: url)
        }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw NumiError.unavailable }
        if original {
            guard let size = job.size, let hash = job.sha256, Int64(data.count) == size,
                  SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined().lowercased() == hash.lowercased() else { throw NumiError.corruptPhoto }
        }
        try await disk.storeImage(data, account: account, key: job.key)
    }
}
