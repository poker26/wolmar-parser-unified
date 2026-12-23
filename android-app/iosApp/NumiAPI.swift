import Foundation
import Security
import CryptoKit

struct SavedCookie: Codable {
    var name: String; var value: String; var expires: Date?
}
struct SavedSession: Codable {
    var user: NumiUser; var cookies: [SavedCookie]
    var authenticationRequired: Bool? = nil
}
struct SessionVault {
    var service = "ru.begemot26.numismat.session"
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: "active-session"]
    }
    func read() throws -> SavedSession? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let result = SecItemCopyMatching(request as CFDictionary, &value)
        if result == errSecItemNotFound { return nil }
        guard result == errSecSuccess else { throw NumiError.keychain(result) }
        guard let data = value as? Data else { throw NumiError.storage }
        return try JSONDecoder().decode(SavedSession.self, from: data)
    }
    func write(_ session: SavedSession) throws {
        let data = try JSONEncoder().encode(session)
        let updates: [String: Any] = [kSecValueData as String: data]
        let result = SecItemUpdate(query as CFDictionary, updates as CFDictionary)
        if result == errSecItemNotFound {
            var insert = query
            insert[kSecValueData as String] = data
            insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let added = SecItemAdd(insert as CFDictionary, nil)
            guard added == errSecSuccess else { throw NumiError.keychain(added) }
        } else if result != errSecSuccess { throw NumiError.keychain(result) }
    }
    func clear() throws {
        let result = SecItemDelete(query as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw NumiError.keychain(result) }
    }
}

private final class OriginRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        let original = task.originalRequest?.url
        completionHandler(request.url?.scheme == original?.scheme && request.url?.host == original?.host && request.url?.port == original?.port ? request : nil)
    }
}
actor NumiAPI {
    let baseURL: URL
    private let session: URLSession
    private let vault: SessionVault
    private let guestVault: GuestVault
    private var cookies: [SavedCookie] = []
    private var user: NumiUser?
    private var generation = 0
    private var authenticationRequired = false
    private var diagnosticDisk: LibraryDisk?
    func setDiagnosticDisk(_ disk: LibraryDisk) { diagnosticDisk = disk }
    private var authenticationHandler: (@Sendable (String) -> Void)?
    private(set) var lastRecognitionTiming: RecognitionTiming?

    init(baseURL: URL = URL(string: "https://coins.begemot26.ru/")!, session: URLSession? = nil,
         vault: SessionVault = SessionVault(), guestVault: GuestVault = GuestVault()) {
        self.baseURL = baseURL
        self.vault = vault
        self.guestVault = guestVault
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 180
        self.session = session ?? URLSession(configuration: configuration, delegate: OriginRedirectDelegate(), delegateQueue: nil)
    }
    func restore() throws -> NumiUser? {
        if let saved = try vault.read() {
            user = saved.user; cookies = saved.cookies
            authenticationRequired = saved.authenticationRequired == true && !saved.user.guest
        }
        else if let guest = try guestVault.read() { user = NumiUser(id: guest.id, email: "", isGuest: true) }
        return user
    }
    func setAuthenticationRequiredHandler(_ handler: @escaping @Sendable (String) -> Void) {
        authenticationHandler = handler
    }
    func requiresAuthentication(account: String) -> Bool {
        user?.id == account && authenticationRequired
    }
    private func requireAuthentication() {
        guard let user, !user.guest else { return }
        authenticationRequired = true
        try? vault.write(SavedSession(user: user, cookies: cookies, authenticationRequired: true))
        authenticationHandler?(user.id)
    }
    private func checkAuthentication(_ path: String) throws {
        if authenticationRequired && path.hasPrefix("api/v1/") &&
            (!path.hasPrefix("api/v1/auth/") || path == "api/v1/auth/me") && !path.hasPrefix("api/v1/catalog/") {
            requireAuthentication()
            throw NumiError.sessionExpired
        }
    }
    func mobileObservations(_ batch: MobileObservationBatch) async throws -> MobileObservationAck {
        guard user?.id == batch.accountId else { throw CancellationError() }
        try await ensureGuestSession()
        guard user?.id == batch.accountId else { throw CancellationError() }
        return try await request("api/v1/analytics/mobile-observations", method: "POST", body: JSONEncoder().encode(batch))
    }
    func notificationOwner() -> PushAccount? {
        guard let user, !user.guest, !authenticationRequired else { return nil }
        return PushAccount(id: user.id, sessionRevision: generation)
    }
    private func checkNotificationOwner(_ owner: PushAccount) throws {
        guard notificationOwner() == owner else { throw CancellationError() }
    }
    func notificationSettings(owner: PushAccount) async throws -> NotificationSettings {
        try checkNotificationOwner(owner)
        return try await request("api/v1/notifications/preferences")
    }
    func patchNotificationSettings(owner: PushAccount, revision: Int, patch: [String: Any]) async throws -> NotificationSettings {
        try checkNotificationOwner(owner)
        return try await request("api/v1/notifications/preferences", method: "PATCH",
                                 body: JSONSerialization.data(withJSONObject: patch), headers: ["If-Match": String(revision)])
    }
    func registerNotificationDevice(owner: PushAccount, installation: String, input: NotificationDeviceInput) async throws -> NotificationDeviceAck {
        try checkNotificationOwner(owner)
        return try await request("api/v1/notifications/devices/" + escaped(installation), method: "PUT", body: JSONEncoder().encode(input))
    }
    func revokeNotificationDevice(owner: PushAccount, installation: String) async throws {
        try checkNotificationOwner(owner)
        let _: NotificationActionAck = try await request("api/v1/notifications/devices/" + escaped(installation), method: "DELETE")
    }
    func requestNotificationEmail(owner: PushAccount) async throws {
        try checkNotificationOwner(owner)
        let _: NotificationActionAck = try await request("api/v1/notifications/email/request", method: "POST", body: Data("{}".utf8))
    }
    func notificationEvent(owner: PushAccount, id: String) async throws -> ObservationEventDetails {
        try checkNotificationOwner(owner)
        guard ObservationPush(eventId: id, userId: owner.id).isValid else { throw NumiError.invalidResponse }
        return try await request("api/v1/notifications/events/" + escaped(id))
    }
    func localGuest() throws -> NumiUser {
        let proof = try guestVault.loadOrCreate()
        let guest = NumiUser(id: proof.id, email: "", isGuest: true)
        user = guest
        return guest
    }
    func ensureGuestSession() async throws {
        guard user?.guest == true else { return }
        if cookies.contains(where: { $0.name.hasSuffix("wolmar_session") && !$0.value.isEmpty }) { return }
        _ = try await startGuest()
    }
    func startGuest() async throws -> NumiUser {
        let proof = try guestVault.loadOrCreate()
        let body = try JSONEncoder().encode(proof)
        cookies = []
        let response: UserResponse = try await request("api/v1/auth/guest", method: "POST", body: body)
        guard cookies.contains(where: { $0.name.hasSuffix("wolmar_session") && !$0.value.isEmpty }) else { throw NumiError.invalidResponse }
        guard response.user.id == proof.id else { throw NumiError.invalidResponse }
        var guest = response.user; guest.isGuest = true
        user = guest
        try vault.write(SavedSession(user: guest, cookies: cookies))
        return guest
    }
    func registerGuest(email: String, password: String) async throws -> NumiUser {
        let proof = try guestVault.loadOrCreate()
        let body = try JSONEncoder().encode(["id": proof.id, "secret": proof.secret,
                                             "email": email.trimmingCharacters(in: .whitespacesAndNewlines), "password": password])
        let response: UserResponse = try await request("api/v1/auth/guest/register", method: "POST", body: body)
        var account = response.user; account.isGuest = false
        user = account
        try vault.write(SavedSession(user: account, cookies: cookies))
        try guestVault.clear()
        return account
    }
    func login(email: String, password: String) async throws -> NumiUser {
        try await authenticate("login", fields: ["email": email.trimmingCharacters(in: .whitespacesAndNewlines), "password": password])
    }
    func register(email: String, password: String) async throws -> NumiUser {
        try await authenticate("register", fields: ["email": email.trimmingCharacters(in: .whitespacesAndNewlines), "password": password])
    }
    func requestPasswordReset(email: String) async throws {
        let body = try JSONEncoder().encode(["email": email.trimmingCharacters(in: .whitespacesAndNewlines)])
        let response: AcceptedResponse = try await request("api/v1/auth/password-reset/request", method: "POST", body: body)
        guard response.accepted else { throw NumiError.invalidResponse }
    }
    func resetPassword(email: String, code: String, password: String) async throws -> NumiUser {
        try await authenticate("password-reset/confirm", fields: ["email": email.trimmingCharacters(in: .whitespacesAndNewlines), "code": code.trimmingCharacters(in: .whitespacesAndNewlines), "password": password])
    }
    private func authenticate(_ path: String, fields: [String: String]) async throws -> NumiUser {
        generation += 1
        let revision = generation
        let previousUser = user; let previousCookies = cookies
        let previousAuthenticationRequired = authenticationRequired
        cookies = []
        user = nil
        do {
            let body = try JSONEncoder().encode(fields)
            let response: UserResponse = try await request("api/v1/auth/" + path, method: "POST", body: body)
            guard revision == generation else { throw CancellationError() }
            guard cookies.contains(where: { $0.name.hasSuffix("wolmar_session") && !$0.value.isEmpty }) else { throw NumiError.invalidResponse }
            try vault.write(SavedSession(user: response.user, cookies: cookies))
            user = response.user; authenticationRequired = false
            return response.user
        } catch {
            if revision == generation {
                user = previousUser; cookies = previousCookies
                authenticationRequired = previousAuthenticationRequired
            }
            throw error
        }
    }
    func logout() throws {
        let request = makeRequest("api/v1/auth/logout", method: "POST", body: Data("{}".utf8))
        try vault.clear()
        generation += 1
        cookies = []
        user = nil
        authenticationRequired = false
        // Local sign-out has already completed; a failed network request cannot restore the session.
        let transport = session
        Task { _ = try? await transport.data(for: request) }
    }
    func sync(cursor: String?) async throws -> SyncPage {
        var parts = URLComponents()
        parts.queryItems = [URLQueryItem(name: "limit", value: "200")]
        if let cursor { parts.queryItems?.append(URLQueryItem(name: "cursor", value: cursor)) }
        return try await request("api/v1/collection/sync?" + (parts.percentEncodedQuery ?? ""))
    }
    func collectionProjections(cursor: String?, directory: String?, pin: String?,
                               selection: CollectionSelection? = nil) async throws -> CollectionProjectionPage {
        var parts = URLComponents()
        parts.queryItems = [URLQueryItem(name: "limit", value: "100")]
        if let selection {
            parts.queryItems?.append(contentsOf: [
                URLQueryItem(name: "materialGroups", value: "1"),
                URLQueryItem(name: "sort", value: selection.sort),
                selection.sold ? URLQueryItem(name: "status", value: "sold") : URLQueryItem(name: "scope", value: "owned"),
            ])
            if !selection.query.isEmpty { parts.queryItems?.append(URLQueryItem(name: "q", value: selection.query)) }
            for country in selection.countries.sorted() {
                parts.queryItems?.append(URLQueryItem(name: selection.countries.count == 1 ? "country" : "countries", value: country))
            }
            for material in selection.materialGroupIDs.sorted() {
                parts.queryItems?.append(URLQueryItem(name: selection.materialGroupIDs.count == 1 ? "materialGroupId" : "materialGroupIds", value: material))
            }
            for (name, value) in [("yearFrom", selection.yearFrom), ("yearTo", selection.yearTo),
                                  ("denomination", selection.denomination), ("grade", selection.grade)] where !value.isEmpty {
                parts.queryItems?.append(URLQueryItem(name: name, value: value))
            }
            if selection.unlinked { parts.queryItems?.append(URLQueryItem(name: "unlinked", value: "1")) }
        }
        if let directory { parts.queryItems?.append(URLQueryItem(name: "materialDirectorySha256", value: directory)) }
        if let pin { parts.queryItems?.append(URLQueryItem(name: "denominationPin", value: pin)) }
        if let cursor { parts.queryItems?.append(URLQueryItem(name: "cursor", value: cursor)) }
        let query = (parts.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
        var page: CollectionProjectionPage = try await request("api/v1/collection/items?" + query)
        for index in page.items.indices { page.items[index].selectedValuationRead = true }
        return page
    }
    func collectionDenominations(_ query: String, cursor: String?, pin: String?) async throws -> CollectionDenominationPage {
        var parts = URLComponents()
        parts.queryItems = [URLQueryItem(name: "limit", value: "100"), URLQueryItem(name: "denomination", value: query)]
        if let cursor { parts.queryItems?.append(URLQueryItem(name: "cursor", value: cursor)) }
        if let pin { parts.queryItems?.append(URLQueryItem(name: "denominationPin", value: pin)) }
        return try await request("api/v1/collection/items?" + (parts.percentEncodedQuery ?? ""))
    }
    func market(itemID: String) async throws -> MarketEvidence? {
        let response: MarketResponse = try await request("api/v1/collection/items/\(escaped(itemID))/market")
        return response.market
    }
    func recalculate(itemID: String, requestID: String = UUID().uuidString) async throws -> CoinValuation {
        struct ValuationResponse: Decodable { let valuation: CoinValuation }
        let response: ValuationResponse = try await request(
            "api/v1/collection/items/\(escaped(itemID))/valuation/recalculate",
            method: "POST", body: Data("{}".utf8), headers: ["Idempotency-Key": requestID])
        return response.valuation
    }
    func startCollectionRevaluation(requestID: String) async throws -> CollectionRevaluationJob? {
        let response: CollectionRevaluationResponse = try await request("api/v1/collection/valuation/recalculate",
            method: "POST", body: JSONEncoder().encode(CollectionRevaluationRequest(requestId: requestID)))
        return response.job
    }
    func collectionRevaluation() async throws -> CollectionRevaluationJob? {
        let response: CollectionRevaluationResponse = try await request("api/v1/collection/valuation/recalculation")
        return response.job
    }
    func collectionSummary() async throws -> CollectionSummary {
        try await request("api/v1/collection/summary?withValueHistory=1")
    }
    func loadSaleComparison(itemID: String) async throws -> CollectionSaleComparison? {
        struct Response: Decodable { let saleComparison: CollectionSaleComparison? }
        do {
            let response: Response = try await request("api/v1/collection/items/\(escaped(itemID))/sale-comparison")
            return response.saleComparison
        } catch is SaleComparisonNotFound { return nil }
    }
    func photoURL(id: String) async throws -> String {
        let response: PhotoURLResponse = try await request("api/v1/collection/photos/\(escaped(id))/url")
        return response.url
    }
    func searchSpecimens(query: String, country: String, year: String, denomination: String,
                         metal: String, offset: Int = 0) async throws -> SpecimenSearchResponse {
        var parts = URLComponents()
        parts.queryItems = [URLQueryItem(name: "catalogOnly", value: "1"), URLQueryItem(name: "offset", value: String(offset))]
        for (key, value) in [("q", query), ("country", country), ("year", year),
                             ("denomination", denomination), ("metal", metal)] {
            let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { parts.queryItems?.append(URLQueryItem(name: key, value: text)) }
        }
        return try await request("api/v1/collection/specimen-search?" + (parts.percentEncodedQuery ?? ""))
    }
    func catalogCountries() async throws -> [CatalogCountry] {
        let response: CatalogCountries = try await request("api/v1/catalog/countries?directory=2")
        return response.countries
    }
    func browseCatalog(country: String, year: String, denomination: String, query: String, offset: Int = 0) async throws -> CatalogPage {
        var parts = URLComponents()
        parts.queryItems = [URLQueryItem(name: "offset", value: String(offset))]
        for pair in [("country", country), ("year", year), ("denomination", denomination), ("q", query)] where !pair.1.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.queryItems?.append(URLQueryItem(name: pair.0, value: pair.1.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        return try await request("api/v1/catalog/search?" + (parts.percentEncodedQuery ?? ""))
    }
    func catalogDetail(_ id: Int64) async throws -> CatalogDetail {
        try await request("api/v1/catalog/types/\(id)")
    }
    func catalogMarket(_ id: Int64) async throws -> MarketEvidence? {
        let response: MarketResponse = try await request("api/v1/catalog/types/\(id)/market")
        return response.market
    }
    func imageData(_ address: String) async throws -> Data {
        guard let url = URL(string: address, relativeTo: baseURL)?.absoluteURL, url.scheme == "https" else { throw NumiError.invalidResponse }
        let revision = generation
        let ownOrigin = url.host == baseURL.host && url.port == baseURL.port && url.scheme == baseURL.scheme
        if ownOrigin { try checkAuthentication(String(url.path.dropFirst())) }
        var request = URLRequest(url: url); request.timeoutInterval = 60
        if ownOrigin {
            let active = cookies.filter { $0.expires.map { $0 > Date() } ?? true }
            if !active.isEmpty { request.setValue(active.map { "\($0.name)=\($0.value)" }.joined(separator: "; "), forHTTPHeaderField: "Cookie") }
        }
        let (data, response) = try await session.data(for: request)
        guard revision == generation else { throw CancellationError() }
        if ownOrigin, (response as? HTTPURLResponse)?.statusCode == 401 { requireAuthentication(); throw NumiError.sessionExpired }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, !data.isEmpty else { throw NumiError.invalidResponse }
        return data
    }
    func identify(_ images: [Data]) async throws -> IdentificationResult {
        let started = ProcessInfo.processInfo.systemUptime
        let multipart = try CoinMultipart(images: images)
        let timing = RecognitionMetricsDelegate(started: started, prepared: ProcessInfo.processInfo.systemUptime)
        do {
            let result: IdentificationResult = try await request("api/v1/collection/identify", method: "POST", body: multipart.body,
                contentType: multipart.contentType, timeout: 150,
                headers: ["X-Numi-Identification-Contract": "general-design-v1"], timing: timing)
            lastRecognitionTiming = timing.finish(requestID: result.requestId)
            return result
        } catch {
            lastRecognitionTiming = timing.finish(requestID: nil)
            throw error
        }
    }
    func identificationResult(sessionID: String) async throws -> IdentificationResult {
        let response: IdentificationResult = try await request("api/v1/collection/identifications/\(escaped(sessionID))/result")
        guard response.identificationSessionId == sessionID else { throw NumiError.invalidResponse }
        return response
    }
    func create(_ pending: PendingCoin) async throws -> Coin {
        let saved = try await createWithPhotos(pending)
        return saved.item
    }
    func createWithPhotos(_ pending: PendingCoin) async throws -> SavedCoinResponse {
        let path = pending.sessionID.map { "api/v1/collection/identifications/\(escaped($0))/save" } ?? "api/v1/collection/items"
        return try await request(path, method: "POST", body: JSONEncoder().encode(pending.input),
                                 headers: ["Idempotency-Key": pending.id])
    }
    func photos(itemID: String) async throws -> [CoinPhoto] {
        let response: PhotosResponse = try await request("api/v1/collection/items/\(escaped(itemID))/photos")
        return response.photos
    }
    func uploadPhoto(itemID: String, data: Data, index: Int) async throws -> CoinPhoto {
        do { return try await sendPhoto(itemID: itemID, data: data, index: index) }
        catch {
            if error is CancellationError { throw error }
            if case NumiError.sessionExpired = error { throw error }
            if let photos = try? await photos(itemID: itemID),
               let ready = recoveredUpload(photos, itemID: itemID, data: data, index: index) { return ready }
            throw error
        }
    }
    private func sendPhoto(itemID: String, data: Data, index: Int) async throws -> CoinPhoto {
        let operation = DiagnosticOperation.current
        let side = index == 0 ? "obverse" : "reverse"
        let metadata: [String: DiagnosticValue] = ["side": .text(side), "fileExists": .flag(true),
            "byteSize": .integer(Int64(data.count)), "sha256": .text(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())]
        if let operation { await diagnosticDisk?.diagnostic(operation, "photo_prepared", stage: "photo", itemId: itemID, details: metadata) }
        let intentInput = PhotoUploadIntentInput(side: side, mimeType: "image/jpeg", byteSize: data.count, sortOrder: index)
        let intent: PhotoUploadIntentResponse = try await request("api/v1/collection/items/\(escaped(itemID))/photos/upload-intent",
            method: "POST", body: JSONEncoder().encode(intentInput))
        guard let url = URL(string: intent.upload.url), url.scheme == "https", intent.upload.method.uppercased() == "PUT" else { throw NumiError.invalidResponse }
        var upload = URLRequest(url: url); upload.httpMethod = "PUT"; upload.httpBody = data
        for (key, value) in intent.upload.headers { upload.setValue(value, forHTTPHeaderField: key) }
        let uploadAttempt: Int?
        if let operation, let diagnosticDisk {
            uploadAttempt = await diagnosticDisk.nextHTTPAttempt(operation: operation, key: "PUT/photo/" + side)
            await diagnosticDisk.diagnostic(operation, "http_started", stage: "photo_upload", itemId: itemID,
                retryCount: uploadAttempt, details: ["side": .text(side), "uploadId": .text(intent.photo.id), "method": .text("PUT")])
        } else { uploadAttempt = nil }
        let raw: URLResponse
        do {
            let (_, response) = try await session.data(for: upload)
            raw = response
        } catch {
            if let operation { await diagnosticDisk?.diagnostic(operation, "http_failed", stage: "photo_upload", itemId: itemID,
                retryCount: uploadAttempt, error: error, details: ["side": .text(side), "uploadId": .text(intent.photo.id)]) }
            throw error
        }
        let status = (raw as? HTTPURLResponse)?.statusCode
        if let operation {
            await diagnosticDisk?.diagnostic(operation, "http_finished", stage: "photo_upload",
                receipt: DiagnosticReceipt(requestId: nil, saveAttemptId: nil, httpStatus: status), itemId: itemID,
                retryCount: uploadAttempt, code: status.flatMap { (200..<300).contains($0) ? nil : "http_\($0)" },
                details: ["side": .text(side), "uploadId": .text(intent.photo.id), "method": .text("PUT")])
        }
        guard let status, (200..<300).contains(status) else { throw NumiError.unavailable }
        let completed: PhotoResponse = try await request("api/v1/collection/items/\(escaped(itemID))/photos/complete",
            method: "POST", body: JSONEncoder().encode(PhotoCompleteInput(photoId: intent.photo.id)))
        if let operation {
            await diagnosticDisk?.diagnostic(operation, "photo_delivered", stage: "photo", itemId: itemID,
                details: metadata.merging(["uploadId": .text(intent.photo.id), "ready": .flag(true)]) { _, new in new })
        }
        return completed.photo
    }
    func item(_ id: String) async throws -> Coin {
        let response: ItemResponse = try await request("api/v1/collection/items/\(escaped(id))")
        var item = response.item
        item.selectedValuationRead = true
        return item
    }
    func update(_ id: String, version: Int64, input: UpdateCoinInput) async throws -> Coin {
        let response: ItemResponse = try await request("api/v1/collection/items/\(escaped(id))", method: "PATCH",
            body: JSONEncoder().encode(input), headers: ["If-Match": "\"\(version)\""])
        return response.item
    }
    func linkCatalog(_ id: String, version: Int64, input: LinkCatalogInput) async throws -> Coin {
        let response: ItemResponse = try await request("api/v1/collection/items/\(escaped(id))", method: "PATCH",
            body: JSONEncoder().encode(input), headers: ["If-Match": "\"\(version)\""])
        return response.item
    }
    func markSold(_ id: String, version: Int64, input: SoldCoinInput) async throws -> Coin {
        let response: ItemResponse = try await request("api/v1/collection/items/\(escaped(id))/sold", method: "POST",
            body: JSONEncoder().encode(input), headers: ["If-Match": "\"\(version)\""])
        return response.item
    }
    func activate(_ id: String, version: Int64) async throws -> Coin {
        let response: ItemResponse = try await request("api/v1/collection/items/\(escaped(id))/activate", method: "POST",
            body: Data("{}".utf8), headers: ["If-Match": "\"\(version)\""])
        return response.item
    }
    func delete(_ id: String, version: Int64) async throws {
        try checkAuthentication("api/v1/collection/items")
        let revision = generation
        let outgoing = makeRequest("api/v1/collection/items/\(escaped(id))", method: "DELETE", body: nil)
        var request = outgoing
        request.setValue("\"\(version)\"", forHTTPHeaderField: "If-Match")
        do {
            let (_, raw) = try await session.data(for: request)
            guard revision == generation else { throw CancellationError() }
            if (raw as? HTTPURLResponse)?.statusCode == 401 { requireAuthentication(); throw NumiError.sessionExpired }
            guard let response = raw as? HTTPURLResponse, response.statusCode == 204 else { throw NumiError.invalidResponse }
        } catch let error as NumiError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw NumiError.unavailable }
    }
    func requestExport(password: String) async throws -> ExportCreateResponse {
        try await request("api/v1/collection/exports", method: "POST", body: JSONEncoder().encode(["password": password]))
    }
    func exportStatus(_ id: String) async throws -> ExportStatusResponse {
        try await request("api/v1/collection/exports/\(escaped(id))")
    }
    func deleteAccount(password: String) async throws -> AccountDeletionResponse {
        let response: AccountDeletionResponse = try await request("api/v1/account/deletion", method: "POST",
            body: JSONEncoder().encode(["password": password]))
        try vault.clear(); generation += 1; cookies = []; user = nil
        return response
    }
    private func escaped(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
    }
    private func makeRequest(_ path: String, method: String = "GET", body: Data? = nil) -> URLRequest {
        var request = URLRequest(url: URL(string: path, relativeTo: baseURL)!.absoluteURL)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("ios", forHTTPHeaderField: "X-Numi-Platform")
        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
            request.setValue(version, forHTTPHeaderField: "X-Numi-App-Version")
        }
        if let region = Locale.current.regionCode?.uppercased(),
           region.range(of: "^[A-Z]{2}$", options: .regularExpression) != nil {
            request.setValue(region, forHTTPHeaderField: "X-Numi-Region")
        }
        if body != nil { request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type") }
        let active = cookies.filter { $0.expires.map { $0 > Date() } ?? true }
        if !active.isEmpty { request.setValue(active.map { "\($0.name)=\($0.value)" }.joined(separator: "; "), forHTTPHeaderField: "Cookie") }
        if method != "GET", let csrf = active.first(where: { $0.name == "__Host-wolmar_csrf" || $0.name == "wolmar_csrf" }) {
            request.setValue(csrf.value, forHTTPHeaderField: "X-CSRF-Token")
        }
        return request
    }
    private func request<T: Decodable>(_ path: String, method: String = "GET", body: Data? = nil,
                                      contentType: String? = nil, timeout: TimeInterval? = nil,
                                      headers extraHeaders: [String: String] = [:], timing: RecognitionMetricsDelegate? = nil) async throws -> T {
        try checkAuthentication(path)
        let revision = generation
        let traced = path.hasPrefix("api/v1/collection/") || path.hasPrefix("api/v1/catalog/")
        let operation = traced ? user.map { DiagnosticOperation.current ?? DiagnosticOperation(account: $0.id) } : nil
        if let operation, operation.account != user?.id { throw CancellationError() }
        let template = String(path.split(separator: "?", maxSplits: 1)[0])
            .replacingOccurrences(of: "[0-9a-fA-F-]{36}|(?<=/)[0-9]+(?=/|$)", with: "{id}", options: .regularExpression)
        let attempt: Int?
        if let operation, let diagnosticDisk {
            attempt = await diagnosticDisk.nextHTTPAttempt(operation: operation, key: method + template)
            guard revision == generation, user?.id == operation.account else { throw CancellationError() }
        } else { attempt = operation?.attempt(method + template) }
        let start = ProcessInfo.processInfo.systemUptime
        let data: Data; let raw: URLResponse
        var outgoing = makeRequest(path, method: method, body: body)
        if let contentType { outgoing.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        if let timeout { outgoing.timeoutInterval = timeout }
        for (key, value) in extraHeaders { outgoing.setValue(value, forHTTPHeaderField: key) }
        if let operation {
            outgoing.setValue(operation.id, forHTTPHeaderField: "X-Numi-Operation-ID")
            await diagnosticDisk?.diagnostic(operation, "http_started", stage: "http",
                mutationId: extraHeaders["Idempotency-Key"], retryCount: attempt,
                details: ["method": .text(method), "path": .text(template)])
            guard revision == generation, user?.id == operation.account else { throw CancellationError() }
        }
        do {
            if let timing { (data, raw) = try await session.data(for: outgoing, delegate: timing) }
            else { (data, raw) = try await session.data(for: outgoing) }
        }
        catch {
            if let operation {
                await diagnosticDisk?.diagnostic(operation, error is CancellationError ? "operation_interrupted" : "http_failed",
                    stage: "http", mutationId: extraHeaders["Idempotency-Key"], retryCount: attempt, error: error,
                    details: ["method": .text(method), "path": .text(template),
                              "elapsedMs": .integer(Int64((ProcessInfo.processInfo.systemUptime - start) * 1000))])
            }
            if error is CancellationError { throw CancellationError() }
            throw NumiError.unavailable
        }
        guard let response = raw as? HTTPURLResponse else { throw NumiError.invalidResponse }
        if let operation {
            let receipt = DiagnosticReceipt(requestId: response.value(forHTTPHeaderField: "X-Request-Id"),
                saveAttemptId: response.value(forHTTPHeaderField: "X-Numi-Save-Attempt-ID"), httpStatus: response.statusCode)
            if method == "POST", template == "api/v1/collection/items" || template.hasSuffix("/save") { operation.saveReceipt(receipt) }
            let payload = !(200..<300).contains(response.statusCode) || path.hasPrefix("api/v1/collection/identify") || path.hasSuffix("/result")
                ? (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) : nil
            let code = (payload?["error"] as? [String: Any])?["code"] as? String
            var details: [String: DiagnosticValue] = ["method": .text(method), "path": .text(template),
                "elapsedMs": .integer(Int64((ProcessInfo.processInfo.systemUptime - start) * 1000))]
            if let echoed = diagnosticUUID(response.value(forHTTPHeaderField: "X-Numi-Operation-ID")) {
                details["serverOperationId"] = .text(echoed)
            }
            await diagnosticDisk?.diagnostic(operation, "http_finished", stage: "http",
                receipt: receipt, mutationId: extraHeaders["Idempotency-Key"], retryCount: attempt,
                code: code ?? ((200..<300).contains(response.statusCode) ? nil : "http_\(response.statusCode)"),
                details: details)
            if let payload, let recognition = payload["recognitionError"] as? [String: Any] {
                await diagnosticDisk?.diagnostic(operation, "recognition_failed", stage: "recognition", receipt: receipt,
                    sessionId: payload["identificationSessionId"] as? String, decisionId: payload["decisionId"] as? String,
                    code: recognition["code"] as? String)
            }
        }
        guard revision == generation else { throw CancellationError() }
        let headers = response.allHeaderFields.reduce(into: [String: String]()) { result, pair in result[String(describing: pair.key)] = String(describing: pair.value) }
        for cookie in HTTPCookie.cookies(withResponseHeaderFields: headers, for: baseURL)
        where ["__Host-wolmar_session", "__Host-wolmar_csrf", "wolmar_session", "wolmar_csrf"].contains(cookie.name) {
            cookies.removeAll { $0.name == cookie.name }
            if !cookie.value.isEmpty, cookie.expiresDate.map({ $0 > Date() }) ?? true {
                cookies.append(SavedCookie(name: cookie.name, value: cookie.value, expires: cookie.expiresDate))
            }
        }
        if response.statusCode == 401 {
            let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let code = (payload?["error"] as? [String: Any])?["code"] as? String
            if code == "invalid_credentials" { throw NumiError.invalidCredentials }
            if code == "reauthentication_failed" { throw NumiError.server("Неверный пароль.") }
            if (!path.hasPrefix("api/v1/auth/") || path == "api/v1/auth/me") && !path.hasPrefix("api/v1/catalog/") { requireAuthentication() }
            throw path.contains("auth/login") ? NumiError.invalidCredentials : NumiError.sessionExpired
        }
        if let user { try vault.write(SavedSession(user: user, cookies: cookies, authenticationRequired: authenticationRequired)) }
        if !(200..<300).contains(response.statusCode) {
            if [404, 409].contains(response.statusCode) && path.hasPrefix("api/v1/collection/items/") && path.hasSuffix("/sale-comparison") {
                throw SaleComparisonNotFound()
            }
            if path == "api/v1/analytics/mobile-observations" { throw ObservationHTTPFailure(status: response.statusCode) }
            if path.hasPrefix("api/v1/notifications/") { throw NotificationFailure(status: response.statusCode) }
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            if (json?["error"] as? [String: Any])?["resetRequired"] as? Bool == true { throw SyncResetRequired() }
            let code = (json?["error"] as? [String: Any])?["code"] as? String
            if path == "api/v1/account/deletion" {
                if code == "deletion_already_scheduled" {
                    throw NumiError.server("Удаление аккаунта уже запланировано.")
                }
                throw NumiError.server("Не удалось запросить удаление аккаунта. Повторите попытку.")
            }
            if path.hasPrefix("api/v1/collection/items?") {
                if response.statusCode == 409 && ["denomination_version_changed", "denomination_filter_changed"].contains(code ?? "") {
                    throw DenominationSearchConflict()
                }
                if response.statusCode == 503 && code == "denomination_projection_unavailable" {
                    throw DenominationSearchUnavailable()
                }
            }
            if let code, let message = apiErrorMessage(code) { throw NumiError.server(message) }
            if response.statusCode == 429 { throw NumiError.server("Сервер ограничил запросы. Сообщите об этой ошибке разработчику.") }
            throw NumiError.server("Не удалось выполнить запрос. Код сервера: \(response.statusCode).")
        }
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch {
            if let operation {
                await diagnosticDisk?.diagnostic(operation, "response_decode_failed", stage: "http",
                    receipt: DiagnosticReceipt(requestId: response.value(forHTTPHeaderField: "X-Request-Id"),
                        saveAttemptId: response.value(forHTTPHeaderField: "X-Numi-Save-Attempt-ID"), httpStatus: response.statusCode),
                    code: "invalid_response", error: error)
            }
            throw NumiError.invalidResponse
        }
    }
}
struct SyncResetRequired: Error {}
struct DenominationSearchConflict: Error {}
struct DenominationSearchUnavailable: Error {}
