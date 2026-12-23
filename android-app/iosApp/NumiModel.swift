import Foundation
import SwiftUI

@MainActor final class NumiModel: ObservableObject {
    @Published private(set) var user: NumiUser?
    @Published private(set) var library = LibrarySnapshot()
    @Published private(set) var pendingCoins: [PendingCoin] = []
    @Published var loading = true
    @Published var signingIn = false
    @Published var syncing = false
    @Published var progress = ""
    @Published var error: String?
    @Published var needsLogin = false
    @Published private(set) var sessionLoginPresenter: UUID?
    private var sessionLoginPresenters: [UUID] = []
    @Published var mediaRevision = 0
    @Published var startInCatalog = false
    @Published var startWithAdd = false
    @Published var loadingMarket: Set<String> = []
    @Published var marketErrors: [String: String] = [:]
    @Published var dataBusy = false
    @Published var revaluationBusy = false
    @Published var collectionRevaluation: CollectionRevaluationJob?
    @Published var revaluationError: String?
    @Published var notice: String?
    @Published private(set) var collectionSummary: CollectionValuationOverview?
    @Published private var cachedCollectionPerformance: CachedCollectionPerformance?
    @Published private var visibleSaleComparison: CollectionSaleComparison?
    @Published var exportFile: URL?
    @Published private(set) var localToRemote: [String: String] = [:]
    let api: NumiAPI
    let disk: LibraryDisk
    private let mediaTestSession: URLSession?
    private var bootstrapped = false
    private var revision = 0
    private var fixture = false
    private var syncRequested = false
    private var summaryRefreshRequested = false
    private var captureActive = false
    private var recognitionRequests = 0
    weak var activeAddCoinDraft: AddCoinModel?
    private var mediaBatchTask: Task<Int, Never>?
    var transferDeferred: Bool { captureActive || recognitionRequests > 0 }
    private var observationFlushAccount: String?
    private let telemetryEnabled: Bool
    private var enqueuing = false
    private var syncWaiters: [CheckedContinuation<Void, Never>] = []
    @Published private(set) var deletingCoinIDs: Set<String> = []
    private var deletedCoinIDs: Set<String> = []
    private var valuationRecoveryTask: Task<Void, Never>?
    private var recoveringValuations = false
    @Published private(set) var calculatingCoinIDs: Set<String> = []
    @Published private(set) var collectionValuationRevision = 0
    private var valuationRequests: [String: String] = [:]
    private var revaluationRequests: [String: String] = [:]
    @Published private(set) var valuationErrors: [String: String] = [:]

    init(api: NumiAPI = NumiAPI(), disk: LibraryDisk = LibraryDisk(), telemetryEnabled: Bool = true, mediaTestSession: URLSession? = nil) {
        self.api = api; self.disk = disk
        self.telemetryEnabled = telemetryEnabled
        self.mediaTestSession = mediaTestSession
    }
    static func forApp() -> NumiModel {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-numi-onboarding-fixture") || arguments.contains("-numi-ui-fixture") || arguments.contains("-numi-store-fixture") {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [OnboardingFixtureProtocol.self]
            let vault = SessionVault(service: "numi-onboarding-ui-" + UUID().uuidString)
            let guestVault = GuestVault(service: "numi-onboarding-guest-ui-" + UUID().uuidString)
            if arguments.contains("-numi-ui-fixture") || arguments.contains("-numi-store-fixture") {
                try? vault.write(SavedSession(user: NumiUser(id: "ui-fixture", email: "demo@example.invalid"),
                    cookies: [SavedCookie(name: "__Host-wolmar_session", value: "fixture", expires: nil), SavedCookie(name: "__Host-wolmar_csrf", value: "csrf-fixture", expires: nil)]))
            }
            let disk = LibraryDisk(root: FileManager.default.temporaryDirectory.appendingPathComponent("numi-ui-" + UUID().uuidString))
            return NumiModel(api: NumiAPI(session: URLSession(configuration: config), vault: vault, guestVault: guestVault), disk: disk, telemetryEnabled: false)
        }
        #endif
        return NumiModel()
    }
    var coins: [Coin] {
        let shadowed = Set(pendingCoins.compactMap { $0.remoteCoin?.id })
        let hidden = deletingCoinIDs.union(deletingCoinIDs.map { resolvedCoinID($0) }).union(deletedCoinIDs)
        return (pendingCoins.map(\.coin) + library.items.values.filter { !shadowed.contains($0.id) })
            .filter { !hidden.contains($0.id) }
            .sorted { ($0.createdAt ?? "", $0.id) > ($1.createdAt ?? "", $1.id) }
    }
    private var collectionPerformanceKey: String? {
        guard pendingCoins.isEmpty, deletingCoinIDs.isEmpty else { return nil }
        let identity = library.items.values.sorted { $0.id < $1.id }.map { coin in
            "\(coin.id):\(coin.version):\(coin.status):\(coin.currentValuationAvailability?.referenceID ?? "")"
        }.joined(separator: "\n")
        return LibraryDisk.hash(identity)
    }
    var collectionPerformance: CollectionPerformance? {
        guard let cachedCollectionPerformance, cachedCollectionPerformance.localKey == collectionPerformanceKey,
              cachedCollectionPerformance.value.matches(collectionSummary) else { return nil }
        return cachedCollectionPerformance.value
    }
    func saleComparison(for coin: Coin) -> CollectionSaleComparison? {
        visibleSaleComparison.flatMap { $0.matches(coin) ? $0 : nil }
    }
    func activateSessionLoginPresenter(_ id: UUID) {
        sessionLoginPresenters.removeAll { $0 == id }
        sessionLoginPresenters.append(id)
        sessionLoginPresenter = sessionLoginPresenters.last
    }
    func deactivateSessionLoginPresenter(_ id: UUID) {
        sessionLoginPresenters.removeAll { $0 == id }
        sessionLoginPresenter = sessionLoginPresenters.last
    }
    func setCaptureActive(_ active: Bool) {
        captureActive = active
        if active { mediaBatchTask?.cancel() }
        else { resumeDeferredTransfers() }
    }
    func beginRecognition() {
        recognitionRequests += 1
        mediaBatchTask?.cancel()
    }
    func endRecognition() {
        recognitionRequests = max(0, recognitionRequests - 1)
        resumeDeferredTransfers()
    }
    private func resumeDeferredTransfers() {
        guard !transferDeferred else { return }
        if syncRequested && !syncing, let account = user?.id {
            let token = revision
            Task { guard current(account, token) else { return }; await sync() }
        }
        if summaryRefreshRequested, let account = user?.id {
            let token = revision
            summaryRefreshRequested = false
            Task { guard current(account, token) else { return }; await refreshCollectionSummary() }
        }
        Task { await flushObservations() }
        requestValuationRecovery()
    }
    private func continueSync(_ account: String, _ token: Int) -> Bool {
        guard current(account, token) else { return false }
        if transferDeferred { syncRequested = true; return false }
        return true
    }
    func resolvedCoinID(_ id: String) -> String { localToRemote[id] ?? id }
    func isCollectionItemVisible(_ id: String) -> Bool {
        !deletedCoinIDs.contains(id) && !deletingCoinIDs.contains(id) &&
            !deletingCoinIDs.contains(where: { resolvedCoinID($0) == id })
    }
    func recordForegroundActivity() async {
        guard let account = user?.id, !fixture else { return }
        if await api.requiresAuthentication(account: account) { needsLogin = true; return }
        requestValuationRecovery()
        guard telemetryEnabled else { return }
        do {
            try await disk.queueObservation(.active(account: account), account: account)
            await disk.diagnostic(DiagnosticOperation(account: account), "queue_state_changed", stage: "startup",
                details: ["pendingCount": .integer(Int64(pendingCoins.count)), "reason": .text("observed")])
            await flushObservations()
        } catch { /* Analytics availability must not block the collection. */ }
    }
    private func flushObservations() async {
        guard let account = user?.id, !fixture, telemetryEnabled, !transferDeferred, observationFlushAccount != account else { return }
        guard !(await api.requiresAuthentication(account: account)) else { return }
        let token = revision
        observationFlushAccount = account
        defer { if observationFlushAccount == account { observationFlushAccount = nil } }
        do {
            var maximum = 100
            while current(account, token) && !transferDeferred {
                let batch = try await disk.observationBatch(account: account, maximum: maximum)
                guard current(account, token), !transferDeferred else { return }
                if batch.events.isEmpty && (batch.diagnostics ?? []).isEmpty { return }
                let response: MobileObservationAck
                do { response = try await api.mobileObservations(batch) }
                catch let failure as ObservationHTTPFailure where [400, 413].contains(failure.status) {
                    if maximum > 1 { maximum = max(1, maximum / 2); continue }
                    guard batch.events.isEmpty, let event = batch.diagnostics?.first else { return }
                    response = MobileObservationAck(acceptedIds: [], rejectedDiagnostics: [
                        DiagnosticRejection(id: event.id, code: "http_\(failure.status)", retryable: false)])
                }
                let changed = try await disk.acknowledgeBatch(response, batch: batch)
                if changed == 0 { return }
                maximum = 100
            }
        } catch { /* Retry the durable queue on foreground and synchronization. */ }
    }
    private func waitForSync() async {
        guard syncing else { return }
        await withCheckedContinuation { syncWaiters.append($0) }
    }
    func bootstrap() async {
        guard !bootstrapped else { return }
        bootstrapped = true
        if telemetryEnabled { await api.setDiagnosticDisk(disk) }
        await api.setAuthenticationRequiredHandler { [weak self] account in
            Task { @MainActor [weak self] in
                guard let self, self.user?.id == account,
                      await self.api.requiresAuthentication(account: account) else { return }
                self.needsLogin = true
                self.error = nil
            }
        }
        defer { loading = false }
        do {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-numi-store-fixture") {
                fixture = true
                user = NumiUser(id: "ui-fixture", email: "demo@example.invalid", displayName: "Коллекционер")
                library = try Self.storeFixtureLibrary()
                collectionSummary = Self.fixtureCollectionSummary()
                try await Self.seedFixturePhotos(disk: disk, account: "ui-fixture")
                mediaRevision += 1
                return
            }
            if ProcessInfo.processInfo.arguments.contains("-numi-ui-fixture") {
                fixture = true
                user = NumiUser(id: "ui-fixture", email: "demo@example.invalid", displayName: "Коллекционер")
                _ = try await api.restore()
                library = try Self.fixtureLibrary()
                if ProcessInfo.processInfo.arguments.contains("-numi-golos-preview") {
                    library.items["demo-1"]?.typeName = "25 рублей. Вторая Камчатская экспедиция. Памятная монета Банка России"
                    library.items["demo-1"]?.valuation = CoinValuation(id: "preview", currency: "RUB",
                        status: "ready", amountMinor: 1_234_567_890_125)
                    library.items["demo-1"]?.valuationAvailability = ValuationAvailability(
                        contract: "numi-collection-valuation-v1", itemVersion: 1, state: "market",
                        reason: nil, canRecalculate: true, currency: "RUB", amountMinor: 1_234_567_890_125,
                        snapshotId: "preview", calculatedAt: nil)
                    if let photo = UIImage(named: "MarketStoryCoin")?.jpegData(compressionQuality: 0.95) {
                        library.photos["golos-photo"] = CoinPhoto(id: "golos-photo", itemId: "demo-1",
                            side: "obverse", byteSize: Int64(photo.count), status: "ready", sortOrder: 0)
                        try await disk.storeImage(photo, account: "ui-fixture", key: "photo:golos-photo:")
                    }
                }
                if ProcessInfo.processInfo.arguments.contains("-numi-quality-required") {
                    library.items["demo-1"]?.typeId = 42
                    library.items["demo-1"]?.gradeCode = nil
                    library.items["demo-1"]?.valuation = CoinValuation(id: "quality-required",
                        medianMinor: 509500, status: "insufficient_data", abstainReason: "grade_required")
                    library.items["demo-1"]?.valuationAvailability = ValuationAvailability(
                        contract: "numi-collection-valuation-v1", itemVersion: 1, state: "missing_inputs",
                        reason: "grade_required", canRecalculate: false, currency: nil, amountMinor: nil,
                        snapshotId: nil, calculatedAt: nil)
                    library.markets["demo-1"] = MarketEvidence(activity: MarketActivity(), gradeBuckets: [], events: [])
                }
                if ProcessInfo.processInfo.arguments.contains("-numi-unlinked-empty-market") {
                    library.items["demo-1"]?.typeId = nil
                    library.items["demo-1"]?.typeName = nil
                    library.items["demo-1"]?.userLabel = "5 милс, Мальта, 1972 год"
                    library.items["demo-1"]?.properties = CoinProperties(values: ["country": "Malta", "year": "1972", "metal": "copper"])
                    library.items["demo-1"]?.valuation = CoinValuation(id: "empty-attempt", status: "insufficient_data")
                    library.markets["demo-1"] = MarketEvidence(activity: MarketActivity(), gradeBuckets: [], events: [])
                }
                if ProcessInfo.processInfo.arguments.contains("-numi-single-estimate") {
                    let canRefresh = ProcessInfo.processInfo.arguments.contains("-numi-estimate-can-refresh")
                    library.items["demo-1"]?.valuation = CoinValuation(id: "selected", currency: "RUB",
                        status: "ready", calculatedAt: "2026-11-06", amountMinor: 600)
                    library.items["demo-1"]?.forecast = CollectionForecast(
                        contract: "numi-saved-collection-forecast-v1", status: "available", itemVersion: 1,
                        currency: "RUB", medianMinor: 900, calculatedAt: "2026-11-06", valuationId: "unselected-estimate")
                    library.items["demo-1"]?.forecastAvailability = ForecastAvailability(
                        contract: "numi-collection-forecast-availability-v1", kind: "forecast",
                        status: canRefresh ? "available" : "unavailable", canRecalculate: canRefresh)
                    library.items["demo-1"]?.valuationAvailability = ValuationAvailability(
                        contract: "numi-collection-valuation-v1", itemVersion: 1, state: "missing_inputs",
                        reason: nil, canRecalculate: canRefresh, currency: nil, amountMinor: nil,
                        snapshotId: nil, calculatedAt: nil)
                    library.markets["demo-1"] = MarketEvidence(activity: MarketActivity(), gradeBuckets: [], events: [])
                }
                if ProcessInfo.processInfo.arguments.contains("-numi-valuation-starts-on-open") {
                    library.items["demo-1"]?.valuation = nil
                    library.items["demo-1"]?.valuationAvailability = ValuationAvailability(
                        contract: "numi-collection-valuation-v1", itemVersion: 1, state: "temporarily_unavailable",
                        reason: nil, canRecalculate: true, currency: nil, amountMinor: nil,
                        snapshotId: nil, calculatedAt: nil)
                    library.markets["demo-1"] = MarketEvidence(activity: MarketActivity(), gradeBuckets: [], events: [])
                }
                collectionSummary = Self.fixtureCollectionSummary(
                    recorded: !ProcessInfo.processInfo.arguments.contains("-numi-overview-before-recalculation"))
                return
            }
            #endif
            user = try await api.restore()
            if let user {
                needsLogin = await api.requiresAuthentication(account: user.id)
                library = try await disk.load(account: user.id)
                pendingCoins = try await disk.loadPending(account: user.id)
                collectionSummary = try? await disk.loadCollectionSummary(account: user.id)
                cachedCollectionPerformance = try? await disk.loadCollectionPerformance(account: user.id)
                Task { await recordForegroundActivity() }
                if library.cursor == nil || !pendingCoins.isEmpty { Task { await sync() } }
            }
        } catch { self.error = error.localizedDescription }
    }
    func startGuest(catalog: Bool = false, add: Bool = false) async {
        error = nil; startInCatalog = catalog; startWithAdd = add
        setCaptureActive(add)
        do {
            let guest = try await api.localGuest()
            user = guest
            library = try await disk.load(account: guest.id)
            pendingCoins = try await disk.loadPending(account: guest.id)
            collectionSummary = try? await disk.loadCollectionSummary(account: guest.id)
            cachedCollectionPerformance = try? await disk.loadCollectionPerformance(account: guest.id)
            visibleSaleComparison = nil
            Task { await recordForegroundActivity() }
            Task { await sync() }
        } catch { self.error = error.localizedDescription }
    }
    func signIn(email: String, password: String, action: AccountAction = .login, code: String = "") async {
        guard !signingIn else { return }
        signingIn = true; error = nil
        defer { signingIn = false }
        do {
            let previousAccount = user?.id
            let authenticated: NumiUser
            switch action {
            case .login: authenticated = try await api.login(email: email, password: password)
            case .register:
                authenticated = user?.guest == true
                    ? try await api.registerGuest(email: email, password: password)
                    : try await api.register(email: email, password: password)
            case .reset: authenticated = try await api.resetPassword(email: email, code: code, password: password)
            }
            revision += 1
            valuationRecoveryTask?.cancel(); valuationRecoveryTask = nil
            calculatingCoinIDs = []; valuationErrors = [:]
            mediaBatchTask?.cancel(); syncRequested = false
            summaryRefreshRequested = false
            let sameAccount = previousAccount == authenticated.id
            if !sameAccount { deletingCoinIDs = []; deletedCoinIDs = []; localToRemote = [:] }
            syncing = false; progress = ""; loadingMarket = []; marketErrors = [:]
            user = authenticated
            if telemetryEnabled, let previousAccount, previousAccount != authenticated.id {
                await disk.diagnostic(DiagnosticOperation(account: authenticated.id), "operation_completed", stage: "account_transfer",
                    details: ["fromAccountId": .text(previousAccount), "toAccountId": .text(authenticated.id)])
            }
            collectionRevaluation = nil; revaluationBusy = false; revaluationError = nil
            collectionSummary = nil
            cachedCollectionPerformance = nil; visibleSaleComparison = nil
            if !sameAccount {
                library = LibrarySnapshot(); pendingCoins = []
                library = try await disk.load(account: authenticated.id)
                pendingCoins = try await disk.loadPending(account: authenticated.id)
            }
            collectionSummary = try? await disk.loadCollectionSummary(account: authenticated.id)
            cachedCollectionPerformance = try? await disk.loadCollectionPerformance(account: authenticated.id)
            mediaRevision += 1
            needsLogin = false
            Task { await recordForegroundActivity() }
            Task { await sync() }
        } catch { self.error = error.localizedDescription }
    }
    func signOut() async {
        NotificationCoordinator.shared.invalidate(clearEnableIntent: true)
        collectionRevaluation = nil; revaluationBusy = false; revaluationError = nil
        revision += 1
        valuationRecoveryTask?.cancel(); valuationRecoveryTask = nil
        calculatingCoinIDs = []; valuationErrors = [:]
        mediaBatchTask?.cancel(); captureActive = false; recognitionRequests = 0
        collectionSummary = nil
        cachedCollectionPerformance = nil; visibleSaleComparison = nil
        deletingCoinIDs = []; deletedCoinIDs = []
        syncing = false
        localToRemote = [:]
        do {
            try await api.logout()
            user = nil; library = LibrarySnapshot(); error = nil; needsLogin = false
            pendingCoins = []; syncRequested = false
            summaryRefreshRequested = false
            loadingMarket = []; marketErrors = [:]
        } catch { self.error = error.localizedDescription }
    }
    func exportCollection(password: String) async {
        guard !dataBusy, !password.isEmpty else { error = "Введите пароль."; return }
        dataBusy = true; error = nil; notice = nil
        defer { dataBusy = false }
        do {
            let created = try await api.requestExport(password: password)
            for _ in 0..<120 {
                let status = try await api.exportStatus(created.export.id)
                if status.export.status == "ready", let download = status.download,
                   let url = URL(string: download.url), url.scheme == "https" {
                    let (data, response) = try await URLSession.shared.data(from: url)
                    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), !data.isEmpty else { throw NumiError.unavailable }
                    let target = FileManager.default.temporaryDirectory.appendingPathComponent(download.fileName)
                    try data.write(to: target, options: .atomic)
                    exportFile = target; notice = "Архив готов."
                    return
                }
                if ["failed", "expired"].contains(status.export.status) { throw NumiError.server("Не удалось подготовить архив.") }
                try await Task.sleep(nanoseconds: 1_000_000_000)
            }
            throw NumiError.server("Архив ещё создаётся. Повторите загрузку позже.")
        } catch { self.error = error.localizedDescription }
    }
    func deleteAccount(password: String) async -> Bool {
        guard let account = user?.id, !dataBusy, !password.isEmpty else { error = "Введите пароль."; return false }
        dataBusy = true; error = nil
        defer { dataBusy = false }
        do {
            _ = try await api.deleteAccount(password: password)
            try await disk.clear(account: account)
            revision += 1; user = nil; library = LibrarySnapshot(); pendingCoins = []
            mediaBatchTask?.cancel(); captureActive = false; recognitionRequests = 0; syncRequested = false
            summaryRefreshRequested = false
            collectionSummary = nil
            cachedCollectionPerformance = nil; visibleSaleComparison = nil
            syncing = false; loadingMarket = []; marketErrors = [:]; needsLogin = false
            localToRemote = [:]
            return true
        } catch { self.error = error.localizedDescription; return false }
    }
    private func current(_ account: String, _ token: Int) -> Bool { user?.id == account && revision == token }
    func sync(includePhotos: Bool = true) async {
        guard let account = user?.id, !fixture else { return }
        await DiagnosticOperation.$current.withValue(DiagnosticOperation(account: account)) {
            await syncInOperation(includePhotos: includePhotos, account: account)
        }
    }
    private func syncInOperation(includePhotos: Bool, account: String) async {
        guard user?.id == account else { return }
        if await api.requiresAuthentication(account: account) { needsLogin = true; syncRequested = false; return }
        guard !transferDeferred else { syncRequested = true; return }
        guard !syncing else { syncRequested = true; return }
        let token = revision
        syncRequested = false
        syncing = true; progress = "Синхронизация монет…"; error = nil
        defer {
            if current(account, token) {
                syncing = false; progress = ""
                requestValuationRecovery()
                Task { await flushObservations() }
                if syncRequested && !transferDeferred {
                    syncRequested = false
                    Task { guard current(account, token) else { return }; await sync() }
                }
            }
            let waiters = syncWaiters; syncWaiters.removeAll()
            waiters.forEach { $0.resume() }
        }
        do {
            if user?.guest == true { try await api.ensureGuestSession() }
            guard continueSync(account, token) else { return }
            try await sendPending(account: account, token: token)
            guard continueSync(account, token) else { return }
            var candidate = library
            var resetting = false
            var didReset = false
            var materialDirectory: String?
            var denominationPin: String?
            repeat {
                guard continueSync(account, token) else { return }
                let page: SyncPage
                do { page = try await api.sync(cursor: candidate.cursor) }
                catch is SyncResetRequired {
                    guard !didReset else { throw NumiError.invalidSync }
                    candidate = LibrarySnapshot(); resetting = true; didReset = true
                    continue
                }
                guard current(account, token) else { return }
                materialDirectory = page.materialNormalizationStatus == "available" ? page.directorySha256 : nil
                denominationPin = page.denominationPin
                candidate = try candidate.applying(page).removing(deletedCoinIDs)
                // A cursor reset replaces the visible snapshot only after the full new snapshot arrives.
                if !resetting || !page.hasMore {
                    library = candidate
                    // Publish before suspension; a deletion during disk I/O must not be overwritten.
                    try await disk.save(library, account: account)
                    guard current(account, token) else { return }
                }
                progress = "Синхронизация · \(candidate.items.count) монет"
                if !page.hasMore { break }
            } while true
            try await refreshCachedCollectionProjections(account: account, token: token, directory: materialDirectory, pin: denominationPin)
            guard continueSync(account, token) else { return }
            guard continueSync(account, token) else { return }
            guard includePhotos else { return }
            let jobs = mediaJobs()
            let loader = MediaLoader(api: api, disk: disk, testSession: mediaTestSession)
            var failed = 0
            // Four independent transfers overlap while keeping decoding and memory use bounded.
            for offset in stride(from: 0, to: jobs.count, by: 4) {
                guard continueSync(account, token) else { return }
                let batch = Array(jobs[offset..<min(offset + 4, jobs.count)])
                let task = Task {
                    await withTaskGroup(of: Bool.self, returning: Int.self) { group in
                        for job in batch {
                            group.addTask {
                                do {
                                    try await loader.run(job, account: account, admitted: { await self.continueSync(account, token) })
                                    return true
                                } catch { return false }
                            }
                        }
                        var failures = 0
                        for await success in group { if !success { failures += 1 } }
                        return failures
                    }
                }
                mediaBatchTask = task
                failed += await task.value
                mediaBatchTask = nil
                guard continueSync(account, token) else { return }
                mediaRevision += 1
                progress = "Фото · \(min(offset + 4, jobs.count)) из \(jobs.count)"
            }
            guard current(account, token) else { return }
            library.syncedAt = Date()
            try await disk.save(library, account: account)
            Task { await flushObservations() }
            if failed > 0 { error = "Не удалось загрузить фото: \(failed). Повторите синхронизацию." }
        } catch {
            guard current(account, token) else { return }
            self.error = error.localizedDescription
            if case NumiError.sessionExpired = error { needsLogin = true }
        }
    }
    private func refreshCachedCollectionProjections(account: String, token: Int, directory: String?, pin: String?) async throws {
        var missing = Set(library.items.values.filter {
            (directory != nil && $0.materialNormalization?.directorySha256 != directory) ||
            (pin != nil && $0.denominationNormalization?.denominationPin != pin)
        }.map(\.id))
        var missingValuations = Set(library.items.values.filter { $0.selectedValuationRead != true }.map(\.id))
        guard !missing.isEmpty || !missingValuations.isEmpty else { return }
        var cursor: String?
        var cursors = Set<String>()
        var updates = [Coin]()
        repeat {
            guard continueSync(account, token) else { return }
            let page: CollectionProjectionPage
            do { page = try await api.collectionProjections(cursor: cursor, directory: directory, pin: pin) }
            catch NumiError.sessionExpired { throw NumiError.sessionExpired }
            catch { return }
            guard current(account, token), pin == nil || page.denominationPin == pin,
                  directory == nil || (page.materialNormalizationStatus == "available" && page.directorySha256 == directory) else { return }
            updates += page.items.filter {
                let projection = missing.remove($0.id) != nil
                let valuation = missingValuations.remove($0.id) != nil
                return projection || valuation
            }
            cursor = page.nextCursor
        } while (!missing.isEmpty || !missingValuations.isEmpty) && cursor.map({ cursors.insert($0).inserted }) == true
        guard current(account, token), !updates.isEmpty else { return }
        library.cacheCollectionProjections(updates.filter { !deletedCoinIDs.contains($0.id) }, directory: directory, pin: pin)
        try await disk.save(library, account: account)
    }
    func searchCollectionDenomination(_ input: String) async -> DenominationMatches {
        guard let account = user?.id else { return DenominationMatches(saved: nil) }
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = revision
        do {
            if user?.guest == true { try await api.ensureGuestSession() }
            do { return try await downloadDenominationMatches(query, account: account, token: token) }
            catch is DenominationSearchConflict {
                return try await downloadDenominationMatches(query, account: account, token: token)
            }
        } catch is URLError {
            return await savedDenominationMatches(query, account: account, token: token)
        } catch NumiError.unavailable {
            return await savedDenominationMatches(query, account: account, token: token)
        } catch is DenominationSearchUnavailable {
            return await savedDenominationMatches(query, account: account, token: token)
        } catch {
            return DenominationMatches(saved: nil)
        }
    }

    private func savedDenominationMatches(_ query: String, account: String, token: Int) async -> DenominationMatches {
        let saved = try? await disk.loadDenominationMatches(account: account)
        guard current(account, token), saved?.query == query else { return DenominationMatches(saved: nil) }
        return DenominationMatches(saved: saved, cached: true)
    }

    private func downloadDenominationMatches(_ query: String, account: String, token: Int) async throws -> DenominationMatches {
        var cursor: String?
        var cursors = Set<String>()
        var interpretation: DenominationProjection?
        var matched = [Coin]()
        repeat {
            try Task.checkCancellation()
            guard current(account, token) else { throw CancellationError() }
            let page = try await api.collectionDenominations(query, cursor: cursor, pin: interpretation?.denominationPin)
            guard let result = page.denominationInterpretation, result.contractVersion == 1,
                  result.filterKey?.nonempty != nil, result.denominationPin == page.denominationPin,
                  interpretation.map({ $0.filterKey == result.filterKey && $0.denominationPin == result.denominationPin }) ?? true,
                  page.items.allSatisfy({ $0.denominationNormalization?.denominationPin == result.denominationPin }) else {
                throw NumiError.invalidResponse
            }
            interpretation = result
            matched += page.items
            cursor = page.nextCursor
            if let cursor, !cursors.insert(cursor).inserted { throw NumiError.invalidResponse }
        } while cursor != nil
        try Task.checkCancellation()
        guard current(account, token), let interpretation else { throw CancellationError() }
        let pending = Set(pendingCoins.compactMap { $0.remoteCoin?.id })
        var matches = [String: DenominationMatch]()
        for item in matched {
            guard let projection = item.denominationNormalization, library.items[item.id]?.version == item.version,
                  !pending.contains(item.id), !deletedCoinIDs.contains(item.id) else { continue }
            library.items[item.id]?.denominationNormalization = projection
            matches[item.id] = DenominationMatch(version: item.version, sourceHash: projection.sourceHash)
        }
        let saved = SavedDenominationMatches(query: query, interpretation: interpretation, matches: matches)
        try? await disk.save(library, account: account)
        guard current(account, token) else { throw CancellationError() }
        try? await disk.saveDenominationMatches(saved, account: account)
        return DenominationMatches(saved: saved)
    }

    func addCatalog(_ detail: CatalogDetail, issue: CatalogIssue? = nil) async throws {
        guard let account = user?.id else { throw NumiError.sessionExpired }
        let id = UUID().uuidString
        let snapshot = detail.snapshot(issue)
        let properties = CoinProperties(values: [
            "country": snapshot.country ?? "", "year": snapshot.year.map(String.init) ?? "",
            "metal": snapshot.metal ?? "", "subject": snapshot.subject ?? ""
        ].filter { !$0.value.isEmpty })
        let name = CoinName(label: nil, source: nil).selecting(detail.type.name)
        let input = CreateCoinInput(typeId: detail.type.id, issueId: issue?.id,
            identifiedYear: issue?.year ?? detail.type.year, userLabel: name.label,
            identificationRequestId: nil, gradeCode: nil, properties: properties, userLabelSource: name.source)
        let coin = Coin(id: id, version: 0, typeId: detail.type.id, issueId: issue?.id,
            identifiedYear: issue?.year ?? detail.type.year, typeName: detail.type.name,
            userLabel: name.label, identificationStatus: "catalog_selected", gradeCode: nil,
            slabStatus: "unknown", gradingCompanyCode: nil, slabCertificateNumber: nil,
            purchasePriceMinor: nil, purchaseCurrency: nil, purchaseDate: nil,
            purchaseSource: nil, notes: nil, status: "active", soldPriceMinor: nil,
            soldCurrency: nil, soldAt: nil, createdAt: ISO8601DateFormatter().string(from: Date()),
            updatedAt: nil, properties: properties, catalog: snapshot, krauseReference: nil, valuation: nil,
            userLabelSource: name.source)
        _ = account
        try await enqueue(PendingCoin(id: id, input: input, coin: coin, sessionID: nil, photoKeys: []))
    }
    func linkCatalog(_ suppliedID: String, choice: CatalogChoice) async throws {
        guard let account = user?.id else { throw NumiError.sessionExpired }
        let token = revision
        await waitForSync()
        guard current(account, token) else { throw CancellationError() }
        let coinID = resolvedCoinID(suppliedID)
        guard let coin = coins.first(where: { $0.id == coinID }), !deletingCoinIDs.contains(coinID) else { throw NumiError.storage }
        var values = coin.properties?.values ?? [:]
        if values["country"]?.nonempty == nil, let value = choice.country { values["country"] = value }
        if values["year"]?.nonempty == nil, let value = choice.year { values["year"] = String(value) }
        if values["metal"]?.nonempty == nil, let value = choice.metal { values["metal"] = value }
        let properties = CoinProperties(values: values, manualFields: coin.properties?.manualFields ?? [])
        let name = CoinName(label: coin.userLabel, source: coin.userLabelSource).selecting(choice.name)
        if let index = pendingCoins.firstIndex(where: { $0.id == coinID }), pendingCoins[index].remoteCoin == nil {
            let previous = pendingCoins[index]
            pendingCoins[index].input.typeId = choice.id
            pendingCoins[index].input.issueId = nil
            pendingCoins[index].input.identifiedYear = choice.year ?? coin.identifiedYear
            pendingCoins[index].input.userLabel = name.label
            pendingCoins[index].input.userLabelSource = name.source
            pendingCoins[index].input.properties = properties
            pendingCoins[index].coin.typeId = choice.id
            pendingCoins[index].coin.typeName = choice.name
            pendingCoins[index].coin.userLabel = name.label
            pendingCoins[index].coin.userLabelSource = name.source
            pendingCoins[index].coin.identifiedYear = choice.year ?? coin.identifiedYear
            pendingCoins[index].coin.properties = properties
            pendingCoins[index].coin.catalog = CatalogSnapshot(year: choice.year, country: choice.country, metal: choice.metal,
                mintage: choice.mintage, imageUrl: choice.thumb)
            pendingCoins[index].coin.valuation = nil
            pendingCoins[index].coin.valuationAvailability = nil
            pendingCoins[index].coin.clearForecast()
            pendingCoins[index].coin.denominationNormalization = nil
            do { try await disk.savePending(pendingCoins, account: account) }
            catch { if current(account, token), let idx = pendingCoins.firstIndex(where: { $0.id == coinID }) { pendingCoins[idx] = previous }; throw error }
        } else {
            let remote = pendingCoins.first(where: { $0.id == coinID })?.remoteCoin ?? coin
            var updated = try await api.linkCatalog(remote.id, version: remote.version,
                input: LinkCatalogInput(typeId: choice.id, issueId: nil,
                    identifiedYear: choice.year ?? coin.identifiedYear, properties: properties,
                    userLabel: name.label, userLabelSource: name.source))
            updated.valuation = nil
            guard current(account, token), !deletedCoinIDs.contains(remote.id) else { throw CancellationError() }
            if let index = pendingCoins.firstIndex(where: { $0.id == coinID }) {
                pendingCoins[index].remoteCoin = updated
                pendingCoins[index].input.typeId = updated.typeId
                pendingCoins[index].input.userLabel = updated.userLabel
                pendingCoins[index].input.userLabelSource = updated.userLabelSource
                pendingCoins[index].coin.typeId = updated.typeId
                pendingCoins[index].coin.issueId = updated.issueId
                pendingCoins[index].coin.identifiedYear = updated.identifiedYear
                pendingCoins[index].coin.typeName = updated.typeName
                pendingCoins[index].coin.userLabel = updated.userLabel
                pendingCoins[index].coin.userLabelSource = updated.userLabelSource
                pendingCoins[index].coin.properties = updated.properties
                pendingCoins[index].coin.catalog = updated.catalog
                pendingCoins[index].coin.valuation = updated.valuation
                try await disk.savePending(pendingCoins, account: account)
            }
            library.items[updated.id] = updated
            try await disk.save(library, account: account)
        }
        mediaRevision += 1
        requestValuationRecovery()
    }
    func linkSpecimen(_ coinID: String, choice: SpecimenChoice) async throws {
        guard let account = user?.id else { throw NumiError.sessionExpired }
        let token = revision
        await waitForSync()
        guard current(account, token) else { throw CancellationError() }
        let id = resolvedCoinID(coinID)
        guard let coin = coins.first(where: { $0.id == id }), !deletingCoinIDs.contains(id) else { throw NumiError.storage }
        var values = coin.properties?.values ?? [:]
        let facts = ["country": choice.country, "year": choice.year.map(String.init), "metal": choice.metal,
                     "mass": choice.mass, "subject": choice.subject, "finish": choice.quality]
        for (key, value) in facts where values[key]?.nonempty == nil {
            if !(coin.properties?.manualFields.contains(key) ?? false) { values[key] = value?.nonempty }
        }
        var properties = CoinProperties(values: values, manualFields: coin.properties?.manualFields ?? [])
        if properties.denominationText().isEmpty, let denomination = choice.denomination,
           !properties.manualFields.contains(where: { $0.hasPrefix("denomination") }) {
            properties.values["denominationText"] = denomination
        }
        let name = CoinName(label: coin.userLabel, source: coin.userLabelSource).selecting(choice.name)
        if let selectedYear = choice.selectedYear {
            properties.values["year"] = String(selectedYear)
            if !properties.manualFields.contains("year") { properties.manualFields.append("year") }
        }
        let input = LinkCatalogInput(typeId: choice.typeId, issueId: nil,
            identifiedYear: choice.selectedYear ?? coin.year ?? choice.year, properties: properties, userLabel: name.label, userLabelSource: name.source)
        if let index = pendingCoins.firstIndex(where: { $0.id == id }), pendingCoins[index].remoteCoin == nil {
            let previous = pendingCoins[index]
            pendingCoins[index].input.typeId = input.typeId; pendingCoins[index].input.issueId = nil
            pendingCoins[index].input.identifiedYear = input.identifiedYear; pendingCoins[index].input.userLabel = input.userLabel
            pendingCoins[index].input.userLabelSource = input.userLabelSource
            pendingCoins[index].input.properties = properties; pendingCoins[index].input.identificationEvidence = nil
            pendingCoins[index].coin.typeId = input.typeId; pendingCoins[index].coin.issueId = nil
            pendingCoins[index].coin.typeName = input.typeId == nil ? nil : choice.name
            pendingCoins[index].coin.userLabel = input.userLabel; pendingCoins[index].coin.identifiedYear = input.identifiedYear
            pendingCoins[index].coin.userLabelSource = input.userLabelSource
            pendingCoins[index].coin.properties = properties; pendingCoins[index].coin.valuation = nil
            pendingCoins[index].coin.valuationAvailability = nil
            pendingCoins[index].coin.clearForecast()
            pendingCoins[index].coin.denominationNormalization = nil
            pendingCoins[index].coin.catalog = choice.catalogChoice.map { CatalogDetail(type: $0, issues: []).snapshot() }
            do { try await disk.savePending(pendingCoins, account: account) }
            catch { if current(account, token), let idx = pendingCoins.firstIndex(where: { $0.id == id }) { pendingCoins[idx] = previous }; throw error }
        } else {
            let remote = pendingCoins.first(where: { $0.id == id })?.remoteCoin ?? coin
            var updated = try await api.linkCatalog(remote.id, version: remote.version, input: input)
            updated.valuation = nil
            guard current(account, token), !deletedCoinIDs.contains(remote.id) else { throw CancellationError() }
            if let index = pendingCoins.firstIndex(where: { $0.id == id }) {
                pendingCoins[index].remoteCoin = updated
                // Keep the local key stable until pending photo delivery completes.
                var localCoin = pendingCoins[index].coin
                localCoin.typeId = updated.typeId; localCoin.typeName = updated.typeName
                localCoin.issueId = updated.issueId; localCoin.identifiedYear = updated.identifiedYear
                localCoin.userLabel = updated.userLabel; localCoin.properties = updated.properties
                localCoin.userLabelSource = updated.userLabelSource
                localCoin.catalog = updated.catalog; localCoin.valuation = updated.valuation
                pendingCoins[index].coin = localCoin
                try await disk.savePending(pendingCoins, account: account)
            }
            library.items[updated.id] = updated; library.markets.removeValue(forKey: updated.id)
            try await disk.save(library, account: account)
        }
        mediaRevision += 1
        requestValuationRecovery()
    }
    func mediaJobs() -> [MediaJob] {
        var jobs = [MediaJob]()
        for photo in library.photos.values where photo.status == "ready" && library.items[photo.itemId] != nil {
            jobs.append(MediaJob(key: photo.cacheKey, url: photo.originalUrl ?? photo.displayUrl, photoID: photo.id, size: photo.byteSize, sha256: photo.sha256))
        }
        for coin in coins where library.photos(for: coin).isEmpty {
            if let address = coin.catalog?.imageUrl, URL(string: address)?.scheme == "https" {
                jobs.append(MediaJob(key: "catalog:" + address, url: address, photoID: nil, size: nil, sha256: nil))
            }
        }
        return jobs
    }
    func photoKeys(for coin: Coin) -> [String] {
        if let pending = pendingCoins.first(where: { $0.id == coin.id }) { return pending.photoKeys }
        return library.photos(for: coin).map(\.cacheKey)
    }
    func coverKey(_ coin: Coin) -> String? {
        pendingCoins.first(where: { $0.id == coin.id })?.photoKeys.first ?? library.photos(for: coin).first?.cacheKey ?? coin.catalog?.imageUrl.map { "catalog:" + $0 }
    }
    func enqueue(_ pending: PendingCoin) async throws {
        guard let account = user?.id, !enqueuing else { throw NumiError.storage }
        guard !pendingCoins.contains(where: { $0.id == pending.id }) else { return }
        let token = revision
        enqueuing = true
        defer { enqueuing = false }
        // Mutate before awaiting the disk actor so concurrent acknowledgements cannot be overwritten.
        let operation = DiagnosticOperation(account: account, id: pending.id, localId: pending.id)
        if telemetryEnabled { await disk.diagnostic(operation, "operation_started", stage: "add_coin") }
        guard current(account, token) else { throw CancellationError() }
        pendingCoins.append(pending)
        do { try await disk.savePending(pendingCoins, account: account) }
        catch {
            if current(account, token) { pendingCoins.removeAll { $0.id == pending.id } }
            if telemetryEnabled { await disk.diagnostic(operation, "local_commit_failed", stage: "add_coin", error: error) }
            throw error
        }
        guard current(account, token) else { throw CancellationError() }
        mediaRevision += 1
        if telemetryEnabled { await disk.diagnostic(operation, "local_commit_succeeded", stage: "add_coin",
            details: ["pendingPhotos": .integer(Int64(pending.photoKeys.count))]) }
        Task { await sync() }
    }
    /// Apply recognition only to the same, still unedited local capture.
    func updateCapture(_ replacement: PendingCoin, replacing baseline: PendingCoin) async throws {
        guard let account = user?.id, replacement.id == baseline.id,
              let index = pendingCoins.firstIndex(where: { $0.id == baseline.id }),
              !deletingCoinIDs.contains(baseline.id) else { throw CancellationError() }
        let previous = pendingCoins[index]
        guard previous.remoteCoin == nil, previous.photoKeys == baseline.photoKeys,
              try previous.input.matches(baseline.input),
              previous.coin.status == baseline.coin.status else { throw CancellationError() }
        var updated = replacement
        updated.coin.createdAt = previous.coin.createdAt
        pendingCoins[index] = updated
        let token = revision
        do { try await disk.savePending(pendingCoins, account: account) }
        catch {
            if current(account, token), let i = pendingCoins.firstIndex(where: { $0.id == baseline.id }) {
                pendingCoins[i] = previous
            }
            throw error
        }
        guard current(account, token) else { throw CancellationError() }
        mediaRevision += 1
    }
    func recognitionHint(for coinID: String) async -> SavedRecognitionHint? {
        guard let account = user?.id else { return nil }
        let token = revision
        if let pending = pendingCoins.first(where: { $0.id == coinID || $0.remoteCoin?.id == coinID }) {
            return pending.recognitionHint
        }
        let hint = try? await disk.loadRecognitionHint(account: account, coinID: resolvedCoinID(coinID))
        return current(account, token) ? hint : nil
    }
    func checkRecognitionResult(for suppliedID: String) async throws -> SavedRecognitionHint? {
        guard let account = user?.id else { throw NumiError.sessionExpired }
        let token = revision
        beginRecognition()
        defer { endRecognition() }
        await waitForSync()
        let coinID = resolvedCoinID(suppliedID)
        guard current(account, token), let coin = coins.first(where: { $0.id == coinID }),
              coin.typeId == nil, let hint = await recognitionHint(for: coinID),
              current(account, token), hint.result.isAwaitingDecision,
              let sessionID = hint.result.identificationSessionId else { return nil }
        let keys = photoKeys(for: coin)
        let result = try await api.identificationResult(sessionID: sessionID)
        guard current(account, token), !deletingCoinIDs.contains(coinID),
              let latest = coins.first(where: { $0.id == coinID }), latest.typeId == nil,
              photoKeys(for: latest) == keys else { return nil }
        let updated = SavedRecognitionHint(result: result, decision: hint.decision)
        if let index = pendingCoins.firstIndex(where: { $0.id == coinID || $0.remoteCoin?.id == coinID }) {
            pendingCoins[index].recognitionHint = updated
            do { try await disk.savePending(pendingCoins, account: account) }
            catch {
                if current(account, token), let index = pendingCoins.firstIndex(where: { $0.id == coinID || $0.remoteCoin?.id == coinID }) {
                    pendingCoins[index].recognitionHint = hint
                }
                throw error
            }
        } else {
            try await disk.saveRecognitionHint(updated, account: account, coinID: coinID)
        }
        return current(account, token) ? updated : nil
    }
    private struct DiagnosticLocalCommitFailure: Error { let cause: Error }
    private func commitSideEffect(_ operation: DiagnosticOperation, remote: Coin, stage: String,
                                  write: () async throws -> Void) async throws {
        do { try await write() }
        catch is CancellationError { throw CancellationError() }
        catch {
            await disk.diagnostic(operation, "local_commit_failed", stage: stage, receipt: operation.lastSave(),
                itemId: remote.id, error: error, details: ["mappingStored": .flag(true)])
            throw DiagnosticLocalCommitFailure(cause: error)
        }
    }
    private func sendPending(account: String, token: Int) async throws {
        var failed = Set<String>()
        var firstFailure: Error?
        let sync = DiagnosticOperation.current ?? DiagnosticOperation(account: account)
        await disk.diagnostic(sync, "queue_state_changed", stage: "sync",
            details: ["pendingCount": .integer(Int64(pendingCoins.count)), "reason": .text("observed")])
        while let first = pendingCoins.first(where: { !deletingCoinIDs.contains($0.id) && !failed.contains($0.id) }) {
            guard continueSync(account, token) else { return }
            let operation = DiagnosticOperation(account: account, id: first.id, localId: first.id)
            do {
                try await DiagnosticOperation.$current.withValue(operation) {
                    try await sendPendingCoin(first, account: account, token: token, operation: operation)
                }
            } catch let error as DiagnosticLocalCommitFailure {
                failed.insert(first.id); firstFailure = error.cause
            } catch is CancellationError {
                await disk.diagnostic(operation, "operation_interrupted", stage: "save")
                throw CancellationError()
            } catch NumiError.sessionExpired {
                throw NumiError.sessionExpired
            } catch NumiError.unavailable {
                throw NumiError.unavailable
            } catch {
                failed.insert(first.id); firstFailure = error
                await disk.diagnostic(operation, "queue_state_changed", stage: "save", error: error,
                    details: ["reason": .text("pending_record_retained")])
            }
        }
        await disk.diagnostic(sync, "queue_state_changed", stage: "sync",
            details: ["pendingCount": .integer(Int64(pendingCoins.count)), "reason": .text("processed")])
        if let firstFailure { throw firstFailure }
    }
    private func sendPendingCoin(_ first: PendingCoin, account: String, token: Int, operation: DiagnosticOperation) async throws {
        await disk.diagnostic(operation, "operation_started", stage: "save",
            details: ["pendingPhotos": .integer(Int64(first.photoKeys.count)), "reason": .text("pending_create")])
        guard continueSync(account, token) else { return }
        progress = "Отправка монеты…"
        var remote: Coin
        let savedPhotos: [CoinPhoto]?
        if let saved = first.remoteCoin { remote = saved; savedPhotos = first.remotePhotos }
        else {
            let saved = try await api.createWithPhotos(first)
            remote = saved.item; savedPhotos = saved.photos
        }
        guard current(account, token) else { return }
        guard let index = pendingCoins.firstIndex(where: { $0.id == first.id }) else { return }
        pendingCoins[index].remoteCoin = remote
        pendingCoins[index].remotePhotos = savedPhotos
        do { try await disk.savePending(pendingCoins, account: account) }
        catch {
            if current(account, token), let index = pendingCoins.firstIndex(where: { $0.id == first.id }) {
                pendingCoins[index].remoteCoin = first.remoteCoin
                pendingCoins[index].remotePhotos = first.remotePhotos
            }
            await disk.diagnostic(operation, "local_commit_failed", stage: "save", receipt: operation.lastSave(),
                itemId: remote.id, error: error, details: ["mappingStored": .flag(first.remoteCoin != nil)])
            throw DiagnosticLocalCommitFailure(cause: error)
        }
        await disk.diagnostic(operation, "local_commit_succeeded", stage: "save", receipt: operation.lastSave(),
            itemId: remote.id, details: ["version": .integer(remote.version)])
        // A retry can return a card saved before the collector edited the local draft.
        // Its identity is already durable. Reapply explicit draft edits through the ordinary update.
        if operation.lastSave()?.httpStatus == 200 || first.remoteCoin != nil {
            if let latest = library.items[remote.id], latest.version > remote.version { remote = latest }
            if let currentPending = pendingCoins.first(where: { $0.id == first.id }) {
                let input = currentPending.input
                var properties = remote.properties ?? CoinProperties(values: [:])
                var changed = false
                for field in input.properties?.manualFields ?? [] {
                    let value = input.properties?.values[field] ?? ""
                    if properties.values[field] != value || !properties.manualFields.contains(field) {
                        properties.values[field] = value
                        if !properties.manualFields.contains(field) { properties.manualFields.append(field) }
                        changed = true
                    }
                }
                let name = input.userLabelSource == CoinName.user ? input.userLabel : remote.userLabel
                let source = input.userLabelSource == CoinName.user ? input.userLabelSource : remote.userLabelSource
                let notes = input.notes ?? remote.notes
                let price = input.purchasePriceMinor ?? remote.purchasePriceMinor
                let currency = input.purchaseCurrency ?? remote.purchaseCurrency
                let date = input.purchaseDate ?? remote.purchaseDate
                let purchaseSource = input.purchaseSource ?? remote.purchaseSource
                if changed || name != remote.userLabel || notes != remote.notes || price != remote.purchasePriceMinor ||
                    currency != remote.purchaseCurrency || date != remote.purchaseDate || purchaseSource != remote.purchaseSource {
                    remote = try await api.update(remote.id, version: remote.version, input: UpdateCoinInput(
                        identifiedYear: properties.manualFields.contains("year") ? properties.values["year"].flatMap(Int.init) : remote.identifiedYear,
                        userLabel: name, gradeCode: remote.gradeCode, purchasePriceMinor: price, purchaseCurrency: currency,
                        purchaseDate: date, purchaseSource: purchaseSource, notes: notes, properties: properties, userLabelSource: source))
                    guard current(account, token), let index = pendingCoins.firstIndex(where: { $0.id == first.id }) else { return }
                    pendingCoins[index].remoteCoin = remote
                    try await commitSideEffect(operation, remote: remote, stage: "retained_edits") {
                        try await disk.savePending(pendingCoins, account: account)
                    }
                }
            }
        }
        if let hint = first.recognitionHint {
            try await commitSideEffect(operation, remote: remote, stage: "recognition_hint") {
                try await disk.saveRecognitionHint(hint, account: account, coinID: remote.id)
            }
        }
        if let createdAt = first.coin.createdAt {
            try? await disk.queueObservation(.added(item: remote.id, occurredAt: createdAt), account: account)
        }
        Task { await flushObservations() }
        guard current(account, token) else { return }
        let photos: [CoinPhoto]
        guard continueSync(account, token) else { return }
        if first.photoKeys.isEmpty { photos = [] }
        else if first.sessionID != nil {
            let transferred: [CoinPhoto]
            if let savedPhotos { transferred = savedPhotos }
            else { transferred = try await api.photos(itemID: remote.id) }
            var matched = [CoinPhoto]()
            for (position, key) in first.photoKeys.enumerated() {
                guard let ready = try await disk.recoverStagedPhoto(transferred, account: account,
                    key: key, itemID: remote.id, index: position)
                else { throw NumiError.invalidResponse }
                matched.append(ready)
            }
            photos = matched
        }
        else {
            var uploaded = [CoinPhoto]()
            let existing = try await api.photos(itemID: remote.id)
            for (index, key) in first.photoKeys.enumerated() {
                guard continueSync(account, token) else { return }
                guard let data = await disk.image(account: account, key: key) else {
                    await disk.diagnostic(operation, "local_commit_failed", stage: "photo", receipt: operation.lastSave(),
                        itemId: remote.id, error: NumiError.storage,
                        details: ["fileExists": .flag(false), "side": .text(index == 0 ? "obverse" : "reverse"), "mappingStored": .flag(true)])
                    throw DiagnosticLocalCommitFailure(cause: NumiError.storage)
                }
                guard continueSync(account, token) else { return }
                if let ready = recoveredUpload(existing, itemID: remote.id, data: data, index: index) {
                    uploaded.append(ready)
                } else {
                    uploaded.append(try await api.uploadPhoto(itemID: remote.id, data: data, index: index))
                }
            }
            photos = uploaded
        }
        guard first.photoKeys.isEmpty || photos.count == first.photoKeys.count else { throw NumiError.invalidResponse }
        guard current(account, token) else { return }
        for photo in photos where photo.sortOrder < first.photoKeys.count && photo.sortOrder >= 0 {
            try await commitSideEffect(operation, remote: remote, stage: "photo") {
                try await disk.copyImage(account: account, from: first.photoKeys[photo.sortOrder], to: photo.cacheKey)
                let originalKey = "original:" + first.photoKeys[photo.sortOrder]
                if await disk.hasImage(account: account, key: originalKey) {
                    try await disk.copyImage(account: account, from: originalKey, to: "original:" + photo.cacheKey)
                }
            }
        }
        guard current(account, token) else { return }
        let latestRemote = library.items[remote.id].flatMap { $0.version > remote.version ? $0 : nil } ?? remote
        library.items[remote.id] = latestRemote
        for photo in photos { library.photos[photo.id] = photo }
        do { try await disk.save(library, account: account) }
        catch {
            await disk.diagnostic(operation, "local_commit_failed", stage: "library", receipt: operation.lastSave(),
                itemId: remote.id, error: error, details: ["mappingStored": .flag(true)])
            throw DiagnosticLocalCommitFailure(cause: error)
        }
        guard current(account, token) else { return }
        if first.sessionID != nil {
            try? await disk.recordAddition("staged_photos_acknowledged", account: account, localID: first.id,
                sessionID: first.sessionID, requestID: first.input.identificationRequestId)
        }
        localToRemote[first.id] = remote.id
        // A completed transfer must never leave a draft that can recreate this coin.
        try await commitSideEffect(operation, remote: remote, stage: "draft_acknowledgement") {
            try await disk.clearAddDraft(account: account, matching: first.id)
        }
        // The remote item is durable before removing its pending record.
        let savedPending = pendingCoins.first { $0.id == first.id }
        pendingCoins.removeAll { $0.id == first.id }
        do { try await disk.savePending(pendingCoins, account: account) }
        catch {
            if current(account, token), let savedPending, !pendingCoins.contains(where: { $0.id == first.id }) { pendingCoins.append(savedPending) }
            await disk.diagnostic(operation, "local_commit_failed", stage: "queue_acknowledgement", receipt: operation.lastSave(),
                itemId: remote.id, error: error, details: ["mappingStored": .flag(true)])
            throw DiagnosticLocalCommitFailure(cause: error)
        }
        await disk.diagnostic(operation, "operation_completed", stage: "save", itemId: remote.id,
            details: ["pendingPhotos": .integer(0)])
        guard current(account, token) else { return }
        mediaRevision += 1
    }
    func refreshCoinValuationAvailability(_ id: String) async {
        guard let account = user?.id, !syncing, !fixture, let saved = library.items[id], saved.status == "active",
              !calculatingCoinIDs.contains(id),
              !pendingCoins.contains(where: { $0.id == id || $0.remoteCoin?.id == id }) else { return }
        let token = revision
        do {
            let remote = try await api.item(id)
            guard !Task.isCancelled, current(account, token), !deletedCoinIDs.contains(id), !deletingCoinIDs.contains(id),
                  !pendingCoins.contains(where: { $0.id == id || $0.remoteCoin?.id == id }),
                  var latest = library.items[id], latest.version == saved.version, latest.sameValuationInputs(as: saved),
                  latest.valuation?.id == saved.valuation?.id, latest.valuationAvailability == saved.valuationAvailability,
                  latest.forecast == saved.forecast, latest.forecastAvailability == saved.forecastAvailability,
                  !calculatingCoinIDs.contains(id),
                  remote.id == id, remote.version == saved.version else { return }
            latest.valuation = remote.valuation
            latest.selectedValuationRead = true
            latest.valuationAvailability = remote.currentValuationAvailability
            latest.forecast = remote.forecast
            latest.forecastAvailability = remote.currentForecastAvailability
            library.items[id] = latest
            try await disk.save(library, account: account)
        } catch {
            guard !Task.isCancelled, current(account, token) else { return }
            if case NumiError.sessionExpired = error { needsLogin = true }
        }
    }
    func loadMarket(_ id: String, refresh: Bool = false) async {
        guard let account = user?.id, library.items[id] != nil, !fixture, !syncing, !loadingMarket.contains(id), refresh || library.markets[id] == nil else { return }
        let token = revision
        loadingMarket.insert(id)
        marketErrors[id] = nil
        let itemVersion = library.items[id]?.version
        defer { loadingMarket.remove(id) }
        do {
            let market = try await api.market(itemID: id)
            guard current(account, token), !syncing, library.items[id]?.version == itemVersion else { return }
            library.markets[id] = market
            try await disk.save(library, account: account)
            marketErrors[id] = nil
        } catch {
            guard current(account, token) else { return }
            marketErrors[id] = error is CancellationError ? nil : "Не удалось обновить проходы."
            if case NumiError.sessionExpired = error { needsLogin = true }
        }
    }
    func loadSaleComparison(_ coin: Coin) async {
        guard let account = user?.id, !fixture, coin.status == "sold", library.items[coin.id]?.version == coin.version,
              !pendingCoins.contains(where: { $0.id == coin.id || $0.remoteCoin?.id == coin.id }) else { return }
        let token = revision
        func stillCurrent() -> Bool {
            !Task.isCancelled && current(account, token) && !deletedCoinIDs.contains(coin.id) &&
                library.items[coin.id].map { $0.status == "sold" && $0.version == coin.version } == true
        }
        let saved = try? await disk.loadSaleComparison(account: account, itemID: coin.id)
        guard stillCurrent() else { return }
        if let saved, saved.matches(coin) { visibleSaleComparison = saved }
        do {
            let result = try await api.loadSaleComparison(itemID: coin.id)
            guard stillCurrent() else { return }
            let matching = result.flatMap { $0.matches(coin) ? $0 : nil }
            visibleSaleComparison = matching
            try? await disk.saveSaleComparison(matching, account: account, itemID: coin.id)
        } catch {
            if current(account, token), case NumiError.sessionExpired = error { needsLogin = true }
        }
    }
    func correctRecognizedYear(_ suppliedID: String, year: Int) async throws {
        guard (1000...2200).contains(year),
              let coin = coins.first(where: { $0.id == resolvedCoinID(suppliedID) }),
              coin.typeId == nil else { throw NumiError.storage }
        var properties = coin.properties ?? CoinProperties()
        properties.values["year"] = String(year)
        if !properties.manualFields.contains("year") { properties.manualFields.append("year") }
        try await updateCoin(suppliedID, input: UpdateCoinInput(identifiedYear: year,
            userLabel: coin.userLabel, gradeCode: coin.gradeCode,
            purchasePriceMinor: coin.purchasePriceMinor, purchaseCurrency: coin.purchaseCurrency,
            purchaseDate: coin.purchaseDate, purchaseSource: coin.purchaseSource,
            notes: coin.notes, properties: properties, userLabelSource: coin.userLabelSource))
    }
    func updateCoin(_ suppliedID: String, input: UpdateCoinInput) async throws {
        guard let account = user?.id else { throw NumiError.sessionExpired }
        let token = revision
        await waitForSync()
        guard current(account, token) else { throw CancellationError() }
        let id = resolvedCoinID(suppliedID)
        guard let coin = coins.first(where: { $0.id == id }), !deletingCoinIDs.contains(id) else { throw NumiError.storage }
        let pending = pendingCoins.first(where: { $0.id == id })
        var remoteUpdate: Coin?
        if pending == nil || pending?.remoteCoin != nil {
            let remote = pending?.remoteCoin ?? coin
            remoteUpdate = try await api.update(remote.id, version: remote.version, input: input)
            if let updated = remoteUpdate, !updated.sameValuationInputs(as: coin) { remoteUpdate?.valuation = nil }
            guard current(account, token), !deletedCoinIDs.contains(remote.id) else { throw CancellationError() }
        }
        if let index = pendingCoins.firstIndex(where: { $0.id == id }) {
            let previous = pendingCoins[index]
            pendingCoins[index].input.identifiedYear = input.identifiedYear
            pendingCoins[index].input.userLabel = input.userLabel
            pendingCoins[index].input.userLabelSource = input.userLabelSource
            pendingCoins[index].input.gradeCode = input.gradeCode
            pendingCoins[index].input.purchasePriceMinor = input.purchasePriceMinor
            pendingCoins[index].input.purchaseCurrency = input.purchaseCurrency
            pendingCoins[index].input.purchaseDate = input.purchaseDate
            pendingCoins[index].input.purchaseSource = input.purchaseSource
            pendingCoins[index].input.notes = input.notes
            pendingCoins[index].input.properties = input.properties
            pendingCoins[index].coin.identifiedYear = input.identifiedYear
            pendingCoins[index].coin.userLabel = input.userLabel
            pendingCoins[index].coin.userLabelSource = input.userLabelSource
            pendingCoins[index].coin.gradeCode = input.gradeCode
            pendingCoins[index].coin.purchasePriceMinor = input.purchasePriceMinor
            pendingCoins[index].coin.purchaseCurrency = input.purchaseCurrency
            pendingCoins[index].coin.purchaseDate = input.purchaseDate
            pendingCoins[index].coin.purchaseSource = input.purchaseSource
            pendingCoins[index].coin.notes = input.notes
            pendingCoins[index].coin.properties = input.properties
            if !pendingCoins[index].coin.sameValuationInputs(as: coin) {
                pendingCoins[index].coin.valuation = nil
                pendingCoins[index].coin.valuationAvailability = nil
                pendingCoins[index].coin.clearForecast()
                pendingCoins[index].coin.denominationNormalization = nil
            }
            if let remoteUpdate { pendingCoins[index].remoteCoin = remoteUpdate }
            do { try await disk.savePending(pendingCoins, account: account) }
            catch { if current(account, token), let idx = pendingCoins.firstIndex(where: { $0.id == id }) { pendingCoins[idx] = previous }; throw error }
        }
        if let updated = remoteUpdate {
            library.items[updated.id] = updated
            try await disk.save(library, account: account)
        }
        requestValuationRecovery()
    }
    func recalculateCollection() async { await watchRevaluation(start: true) }

    func browseCollection(_ selection: CollectionSelection) async throws -> CollectionProjectionPage {
        guard let account = user?.id else { throw NumiError.sessionExpired }
        let token = revision
        var rows: [Coin] = []
        var cursor: String?
        var directory: String?
        var pin: String?
        var cursors = Set<String>()
        var page: CollectionProjectionPage
        repeat {
            page = try await api.collectionProjections(cursor: cursor, directory: directory, pin: pin, selection: selection)
            rows.append(contentsOf: page.items)
            directory = page.directorySha256 ?? directory
            pin = page.denominationPin ?? pin
            cursor = page.nextCursor
            if let cursor, !cursors.insert(cursor).inserted { throw NumiError.unavailable }
        } while cursor != nil
        try Task.checkCancellation()
        guard current(account, token) else { throw CancellationError() }
        for coin in rows where !deletedCoinIDs.contains(coin.id) && !deletingCoinIDs.contains(coin.id) &&
            !pendingCoins.contains(where: { $0.id == coin.id || $0.remoteCoin?.id == coin.id }) {
            if coin.version >= (library.items[coin.id]?.version ?? 0) {
                var updated = coin
                updated.initialValuationAttemptVersion = library.items[coin.id]?.initialValuationAttemptVersion
                library.items[coin.id] = updated
            }
        }
        try await disk.save(library, account: account)
        page.items = rows.filter { isCollectionItemVisible($0.id) }
        return page
    }

    var hasLocalUIFixtures: Bool { fixture }

    func refreshCollectionSummary() async {
        guard let account = user?.id, !fixture else { return }
        guard !transferDeferred else { summaryRefreshRequested = true; return }
        summaryRefreshRequested = false
        let token = revision
        let localKey = collectionPerformanceKey
        do {
            if user?.guest == true { try await api.ensureGuestSession() }
            guard current(account, token) else { return }
            guard !transferDeferred else { summaryRefreshRequested = true; return }
            let response = try await api.collectionSummary()
            guard var overview = response.valuationSummary,
                  overview.contract == "numi-collection-valuation-v1", current(account, token),
                  overview.asOf >= (collectionSummary?.asOf ?? "") else { return }
            overview.primaryTotal = response.primaryTotal
            overview.valueHistory = response.valueHistory
            collectionSummary = overview
            let forecast = response.forecastSummary.flatMap { $0.isSupported ? $0 : nil }
            if let localKey, localKey == collectionPerformanceKey, let value = response.collectionPerformance,
               value.matches(overview) {
                cachedCollectionPerformance = CachedCollectionPerformance(localKey: localKey, value: value)
            } else {
                cachedCollectionPerformance = nil
            }
            let performance = cachedCollectionPerformance
            try? await disk.saveCollectionSummary(overview, account: account)
            guard current(account, token), collectionSummary == overview else { return }
            try? await disk.saveCollectionForecastSummary(forecast, account: account)
            guard current(account, token), collectionSummary == overview else { return }
            try? await disk.saveCollectionPerformance(performance, account: account)
        } catch {
            // Keep the latest server overview available offline.
        }
    }
    func resumeCollectionRevaluation() async { await watchRevaluation(start: false) }
    private func watchRevaluation(start: Bool) async {
        guard let account = user?.id, !revaluationBusy else { return }
        let token = revision
        revaluationBusy = true; revaluationError = nil
        defer {
            if current(account, token) {
                revaluationBusy = false
                requestValuationRecovery()
            }
        }
        do {
            if start {
                await waitForSync()
                await sync(includePhotos: false)
                if let error { throw NumiError.server(error) }
                guard pendingCoins.isEmpty else { throw NumiError.server("Не удалось отправить изменения коллекции.") }
            }
            guard current(account, token) else { return }
            var job: CollectionRevaluationJob?
            if start {
                let requestID = revaluationRequests[account] ?? UUID().uuidString
                revaluationRequests[account] = requestID
                job = try await api.startCollectionRevaluation(requestID: requestID)
                revaluationRequests.removeValue(forKey: account)
            } else {
                job = try await api.collectionRevaluation()
            }
            while current(account, token) {
                collectionRevaluation = job
                guard job?.running == true else {
                    if job != nil {
                        await waitForSync()
                        await sync(includePhotos: false)
                        if let error { throw NumiError.server(error) }
                    }
                    if job?.status == "completed" { await refreshCollectionSummary() }
                    break
                }
                try await Task.sleep(nanoseconds: 1_500_000_000)
                job = try await api.collectionRevaluation()
            }
        } catch is CancellationError { }
        catch { if current(account, token) && (start || collectionRevaluation?.running == true) { revaluationError = error.localizedDescription } }
    }

    private func requestValuationRecovery() {
        guard let account = user?.id, valuationRecoveryTask == nil, !recoveringValuations, !fixture,
              !transferDeferred, !syncing, !revaluationBusy else { return }
        let token = revision
        valuationRecoveryTask = Task {
            guard current(account, token) else { return }
            await recoverMissingValuations()
            if current(account, token) { valuationRecoveryTask = nil }
        }
    }
    /// Missing results live in the saved collection, so a restart does not lose the work.
    func recoverMissingValuations() async {
        guard let account = user?.id, !fixture, !transferDeferred, !syncing, !revaluationBusy,
              !recoveringValuations else { return }
        let token = revision
        recoveringValuations = true
        defer { recoveringValuations = false }
        guard !(await api.requiresAuthentication(account: account)), current(account, token) else { return }
        for coin in coins where coin.needsInitialValuation {
            guard current(account, token), !transferDeferred, !revaluationBusy,
                  !(await api.requiresAuthentication(account: account)) else { return }
            do { try await recalculateCoin(coin.id) }
            catch is CancellationError { }
            catch { if current(account, token) { valuationErrors[coin.id] = error.localizedDescription } }
        }
    }
    func recalculateCoin(_ id: String) async throws {
        guard let account = user?.id else { throw NumiError.sessionExpired }
        guard coins.contains(where: { $0.id == id || $0.id == resolvedCoinID(id) }) else { return }
        let token = revision
        guard !calculatingCoinIDs.contains(id) else { return }
        calculatingCoinIDs.insert(id); valuationErrors.removeValue(forKey: id)
        defer { if current(account, token) { calculatingCoinIDs.remove(id) } }
        if pendingCoins.contains(where: { $0.id == id && $0.remoteCoin == nil }) {
            if syncing { await waitForSync() } else { await sync() }
        }
        guard current(account, token) else { throw NumiError.sessionExpired }
        let remoteID = resolvedCoinID(id)
        let pending = pendingCoins.first(where: { $0.id == id })
        guard let expected = pending?.remoteCoin ?? library.items[remoteID],
              let specimen = coins.first(where: { $0.id == id || $0.id == remoteID }),
              !deletedCoinIDs.contains(remoteID), !deletingCoinIDs.contains(id) else { throw NumiError.unavailable }
        guard specimen.sameValuationInputs(as: expected) else { throw NumiError.unavailable }
        let availability: ValuationAvailability?
        if let saved = expected.currentValuationAvailability { availability = saved }
        else {
            let current = try await api.item(expected.id)
            availability = current.version == expected.version ? current.currentValuationAvailability : nil
        }
        guard availability?.canRecalculate == true, current(account, token) else { return }
        let key = "\(account):\(expected.id):\(expected.version)"
        let requestID = valuationRequests[key] ?? UUID().uuidString
        valuationRequests[key] = requestID
        _ = try await api.recalculate(itemID: expected.id, requestID: requestID)
        let updated = try await api.item(expected.id)
        valuationRequests.removeValue(forKey: key)
        guard current(account, token), updated.version == expected.version,
               !deletedCoinIDs.contains(expected.id), !deletingCoinIDs.contains(id),
               let currentCoin = coins.first(where: { $0.id == id || $0.id == remoteID }),
               currentCoin.sameValuationInputs(as: specimen) else { throw CancellationError() }
        let projection = updated.currentValuationAvailability
        if let index = pendingCoins.firstIndex(where: { $0.id == id }) {
            pendingCoins[index].coin.valuation = updated.valuation
            pendingCoins[index].coin.valuationAvailability = projection
            pendingCoins[index].coin.selectedValuationRead = true
            pendingCoins[index].coin.initialValuationAttemptVersion = updated.version
            pendingCoins[index].remoteCoin?.valuation = updated.valuation
            pendingCoins[index].remoteCoin?.valuationAvailability = projection
            pendingCoins[index].remoteCoin?.selectedValuationRead = true
            pendingCoins[index].remoteCoin?.initialValuationAttemptVersion = updated.version
            try await disk.savePending(pendingCoins, account: account)
        }
        library.items[expected.id]?.valuation = updated.valuation
        library.items[expected.id]?.valuationAvailability = projection
        library.items[expected.id]?.selectedValuationRead = true
        library.items[expected.id]?.initialValuationAttemptVersion = updated.version
        collectionValuationRevision += 1
        try await disk.save(library, account: account)
    }

    func setValuationQuality(_ id: String, grade: String) async throws {
        guard let coin = coins.first(where: { $0.id == resolvedCoinID(id) || $0.id == id }),
              let value = grade.nonempty else { throw NumiError.storage }
        try await updateCoin(id, input: UpdateCoinInput(identifiedYear: coin.identifiedYear,
            userLabel: coin.userLabel, gradeCode: value.uppercased(), purchasePriceMinor: coin.purchasePriceMinor,
            purchaseCurrency: coin.purchaseCurrency, purchaseDate: coin.purchaseDate, purchaseSource: coin.purchaseSource,
            notes: coin.notes, properties: coin.properties ?? CoinProperties(), userLabelSource: coin.userLabelSource))
        try await recalculateCoin(id)
    }
    func markSold(_ id: String, price: Int64?, date: String?) async throws {
        guard let account = user?.id, let coin = coins.first(where: { $0.id == id }) else { throw NumiError.storage }
        if let index = pendingCoins.firstIndex(where: { $0.id == id }) {
            pendingCoins[index].coin.status = "sold"; pendingCoins[index].coin.soldPriceMinor = price; pendingCoins[index].coin.soldAt = date
            pendingCoins[index].coin.soldCurrency = price == nil ? nil : "RUB"
            pendingCoins[index].coin.valuationAvailability = nil
            pendingCoins[index].coin.clearForecast()
            try await disk.savePending(pendingCoins, account: account)
        } else {
            let updated = try await api.markSold(id, version: coin.version, input: SoldCoinInput(soldPriceMinor: price, soldAt: date))
            library.items[id] = updated; try await disk.save(library, account: account)
        }
    }
    func activate(_ id: String) async throws {
        guard let account = user?.id, let coin = coins.first(where: { $0.id == id }) else { throw NumiError.storage }
        if let index = pendingCoins.firstIndex(where: { $0.id == id }) {
            pendingCoins[index].coin.status = "active"; pendingCoins[index].coin.soldPriceMinor = nil; pendingCoins[index].coin.soldAt = nil
            pendingCoins[index].coin.soldCurrency = nil
            pendingCoins[index].coin.valuationAvailability = nil
            pendingCoins[index].coin.clearForecast()
            try await disk.savePending(pendingCoins, account: account)
        } else {
            let updated = try await api.activate(id, version: coin.version)
            library.items[id] = updated; try await disk.save(library, account: account)
        }
    }
    func deleteCoin(_ id: String) async throws {
        guard let account = user?.id, !deletingCoinIDs.contains(id),
              coins.contains(where: { $0.id == id }) else { throw NumiError.storage }
        let token = revision
        deletingCoinIDs.insert(id)
        defer { if current(account, token) { deletingCoinIDs.remove(id) } }
        // An in-flight create may already have a server ID. Finish it before deleting that ID.
        if pendingCoins.contains(where: { $0.id == id }) { await waitForSync() }
        guard current(account, token) else { throw CancellationError() }
        let remoteID = resolvedCoinID(id)
        let pending = pendingCoins.first(where: { $0.id == id })
        if let remote = pending?.remoteCoin ?? library.items[remoteID] {
            try await api.delete(remote.id, version: remote.version)
            guard current(account, token) else { throw CancellationError() }
            deletedCoinIDs.insert(remote.id)
        }
        deletedCoinIDs.insert(id)
        library = library.removing(deletedCoinIDs)
        try await disk.save(library, account: account)
        guard current(account, token) else { throw CancellationError() }
        let oldPending = pendingCoins
        pendingCoins.removeAll { $0.id == id }
        do { try await disk.savePending(pendingCoins, account: account) }
        catch {
            if current(account, token) {
                pendingCoins = oldPending
                if pending?.remoteCoin == nil && library.items[remoteID] == nil { deletedCoinIDs.remove(id) }
            }
            throw error
        }
        try await disk.clearAddDraft(account: account, matching: id)
        marketErrors.removeValue(forKey: remoteID)
        mediaRevision += 1
    }
    #if DEBUG
    static func fixtureCollectionSummary(recorded: Bool = true) -> CollectionValuationOverview {
        CollectionValuationOverview(contract: "numi-collection-valuation-v1", currency: "RUB", totalMinor: 1500000,
            asOf: "2026-10-14T10:00:00Z", collectionVersion: "fixture-2", eligibleCount: 2, coveredCount: 1,
            marketCount: 1, metalCount: 0, snapshots: [],
            primaryTotal: CollectionTotal(contract: "numi-collection-primary-valuation-v1", currency: "RUB",
                coveredCount: 1, unvaluedCount: 1, totalMinor: 1500000, requestId: recorded ? "fixture-last" : nil),
            valueHistory: recorded ? fixtureValueHistory() : nil)
    }
    static func fixtureValueHistory() -> CollectionValueHistory {
        CollectionValueHistory(points: [
            CollectionValuePoint(date: "2026-10-12", activeCount: 2, valuedCount: 1, floorOnlyCount: 0, unvaluedCount: 1,
                marketTotalMinor: 1200000, floorOnlyTotalMinor: 0, conservativeTotalMinor: 1200000, capturedAt: "2026-10-12T10:00:00Z"),
            CollectionValuePoint(date: "2026-10-14", activeCount: 2, valuedCount: 1, floorOnlyCount: 0, unvaluedCount: 1,
                marketTotalMinor: 1500000, floorOnlyTotalMinor: 0, conservativeTotalMinor: 1500000, capturedAt: "2026-10-14T10:00:00Z",
                requestId: "fixture-last")
        ])
    }
    static func seedFixturePhotos(disk: LibraryDisk, account: String) async throws {
        let photos = [
            ("kamchatka-2003-front", "photo:demo-photo-1:"),
            ("kamchatka-2003-back", "photo:demo-photo-2:"),
            ("somalia-leopard-2019", "photo:demo-photo-3:"),
            ("mongolia-snow-leopard-2017", "photo:demo-photo-4:")
        ]
        for (name, key) in photos {
            guard let url = Bundle.main.url(forResource: name, withExtension: "jpg") ??
                Bundle.main.url(forResource: name, withExtension: "jpg", subdirectory: "ScreenshotPhotos") else { throw NumiError.storage }
            try await disk.storeImage(Data(contentsOf: url), account: account, key: key)
        }
    }
    static func fixtureLibrary() throws -> LibrarySnapshot {
        let json = """
        {"changes":[{"seq":"1","entityKind":"item","entityId":"demo-1","itemId":"demo-1","operation":"upsert","item":{"id":"demo-1","version":1,"typeName":"25 рублей. Камчатская экспедиция","identifiedYear":2004,"gradeCode":"PF","status":"active","catalog":{"country":"Россия","metal":"silver","mintage":1000},"valuation":{"id":"v1","status":"ready","medianMinor":1500000,"lowMinor":1200000,"highMinor":1800000,"currency":"RUB","confidence":0.8,"rangeAvailable":true}}},{"seq":"2","entityKind":"item","entityId":"demo-2","itemId":"demo-2","operation":"upsert","item":{"id":"demo-2","version":1,"typeName":"Монета без оценки","status":"active","catalog":{"country":"Монголия","metal":"silver"}}}],"nextCursor":"fixture","hasMore":false}
        """
        var result = try LibrarySnapshot().applying(JSONDecoder().decode(SyncPage.self, from: Data(json.utf8)))
        result.syncedAt = Date(timeIntervalSince1970: 1789257600)
        return result
    }
    static func storeFixtureLibrary() throws -> LibrarySnapshot {
        let json = """
        {"changes":[
          {"seq":"1","entityKind":"item","entityId":"demo-1","itemId":"demo-1","operation":"upsert","item":{"id":"demo-1","version":1,"typeName":"25 рублей. Первая Камчатская экспедиция","identifiedYear":2003,"gradeCode":"PF","status":"active","createdAt":"2026-09-15T12:00:00Z","catalog":{"year":2003,"country":"Россия","metal":"silver"}}},
          {"seq":"2","entityKind":"item","entityId":"demo-2","itemId":"demo-2","operation":"upsert","item":{"id":"demo-2","version":1,"typeId":847137,"typeName":"1000 шиллингов. Леопард","identifiedYear":2019,"status":"active","createdAt":"2026-09-15T11:00:00Z","catalog":{"year":2019,"country":"Сомали","metal":"gold"}}},
          {"seq":"3","entityKind":"item","entityId":"demo-3","itemId":"demo-3","operation":"upsert","item":{"id":"demo-3","version":1,"typeId":847138,"typeName":"500 тугриков. Снежный барс","identifiedYear":2017,"gradeCode":"PF","status":"active","createdAt":"2026-09-15T10:00:00Z","catalog":{"year":2017,"country":"Монголия","metal":"silver"}}},
          {"seq":"4","entityKind":"photo","entityId":"demo-photo-1","itemId":"demo-1","operation":"upsert","photo":{"id":"demo-photo-1","itemId":"demo-1","side":"obverse","byteSize":491614,"status":"ready","sortOrder":0}},
          {"seq":"5","entityKind":"photo","entityId":"demo-photo-2","itemId":"demo-1","operation":"upsert","photo":{"id":"demo-photo-2","itemId":"demo-1","side":"reverse","byteSize":281872,"status":"ready","sortOrder":1}},
          {"seq":"6","entityKind":"photo","entityId":"demo-photo-3","itemId":"demo-2","operation":"upsert","photo":{"id":"demo-photo-3","itemId":"demo-2","side":"obverse","byteSize":421732,"status":"ready","sortOrder":0}},
          {"seq":"7","entityKind":"photo","entityId":"demo-photo-4","itemId":"demo-3","operation":"upsert","photo":{"id":"demo-photo-4","itemId":"demo-3","side":"obverse","byteSize":418332,"status":"ready","sortOrder":0}}
        ],"nextCursor":"fixture","hasMore":false}
        """
        var result = try LibrarySnapshot().applying(JSONDecoder().decode(SyncPage.self, from: Data(json.utf8)))
        result.syncedAt = Date(timeIntervalSince1970: 1789257600)
        return result
    }
    #endif
}
