import Foundation

struct AcceptedResponse: Decodable { let accepted: Bool }
struct ItemResponse: Decodable { let item: Coin }
struct SavedCoinResponse: Decodable {
    let item: Coin
    let photos: [CoinPhoto]?
    private enum RootKeys: String, CodingKey { case item }
    private enum PhotoKeys: String, CodingKey { case photos }
    init(from decoder: Decoder) throws {
        let root = try decoder.container(keyedBy: RootKeys.self)
        let nested = try root.superDecoder(forKey: .item)
        item = try Coin(from: nested)
        photos = try nested.container(keyedBy: PhotoKeys.self).decodeIfPresent([CoinPhoto].self, forKey: .photos)
    }
}
struct PhotosResponse: Decodable { let photos: [CoinPhoto] }
struct PhotoResponse: Decodable { let photo: CoinPhoto }
struct PhotoUploadTarget: Decodable { let method: String; let url: String; let headers: [String: String]; let expiresAt: String }
struct PhotoUploadIntentResponse: Decodable { let photo: CoinPhoto; let upload: PhotoUploadTarget }

enum AccountAction { case login, register, reset }
func validateAccount(email: String, password: String, confirmation: String, action: AccountAction) throws {
    let address = email.trimmingCharacters(in: .whitespacesAndNewlines)
    guard address.contains("@"), !address.contains(where: { $0.isWhitespace }) else {
        throw NumiError.server("Проверьте адрес почты.")
    }
    if action != .login {
        // Match the server's UTF-16 length check, including non-ASCII passwords.
        guard (10...128).contains(password.utf16.count) else { throw NumiError.server("Пароль должен содержать от 10 до 128 символов.") }
        guard password == confirmation else { throw NumiError.server("Пароли не совпадают.") }
    }
    guard !password.isEmpty else { throw NumiError.server("Введите пароль.") }
}
func apiErrorMessage(_ code: String) -> String? {
    ["invalid_email": "Проверьте адрес почты.",
     "weak_password": "Пароль должен содержать от 10 до 128 символов.",
     "email_taken": "Аккаунт с такой почтой уже существует. Войдите или восстановите пароль.",
     "invalid_reset_code": "Код не подошёл или истёк. Запросите новый код.",
     "password_reset_unavailable": "Не удалось отправить письмо. Повторите позже.",
     "recognition_unavailable": "Не удалось запустить определение. Повторите попытку.",
     "recognition_failed": "Не удалось определить монету. Повторите попытку или найдите её в каталоге.",
     "invalid_recognition_response": "Не удалось определить монету. Повторите попытку или найдите её в каталоге.",
     "image_too_large": "Фотографии слишком большие. Выберите другие снимки.",
     "identification_session_unavailable": "Срок хранения загруженных фото истёк. Монета сохранена на устройстве. Сообщите об ошибке разработчику.",
     "identification_session_not_found": "Сервер не нашёл загруженные фото. Монета сохранена на устройстве. Сообщите об ошибке разработчику.",
     "identity_required": "Выберите монету из каталога или укажите название."][code]
}

struct CatalogChoice: Codable, Identifiable {
    let id: Int64
    var name: String; var year: Int?; var yearStart: Int? = nil; var yearEnd: Int? = nil
    var country: String?; var metal: String?; var mintage: Int64?; var thumb: String?
    var reverseImage: String? = nil; var denomination: String? = nil; var mass: String? = nil
    var composition: String? = nil; var subject: String? = nil; var quality: String? = nil
    var cbrNumber: String? = nil; var bitkinNumber: String? = nil; var identityIds: [Int64]? = nil
    var photoCandidates: [CatalogPhotoCandidate]? = nil
    var materialNormalization: MaterialNormalization? = nil
    enum CodingKeys: String, CodingKey {
        case id, name = "name_full", year, yearStart = "year_start", yearEnd = "year_end"
        case country, metal, mintage, thumb, reverseImage = "image_url_rev", denomination, mass
        case composition, subject, quality, cbrNumber = "cbr_cat_num", bitkinNumber = "bitkin_number"
        case identityIds = "identity_ids", photoCandidates, materialNormalization
    }
    var materialLabel: String? { materialNormalization?.materialGroup.label ?? metal }
    var caption: String { [year.map(String.init), country, metal.map(metalName)].compactMap { $0?.nonempty }.joined(separator: " · ") }
}
struct CatalogCountry: Codable, Identifiable {
    var value: String; var name: String; var count: Int; var aliases: [String]?
    var id: String { value }
}
struct CatalogCountries: Codable { var countries: [CatalogCountry] }
struct CatalogPage: Codable {
    var total: Int; var items: [CatalogChoice]
    var catalogContractVersion: Int?; var photoContractVersion: String?
    var directoryVersion: String?; var directorySha256: String?
    var offset: Int?; var limit: Int?; var hasMore: Bool?
    var nextOffset: Int? {
        if hasMore == false { return nil }
        if hasMore == true, let offset, let limit, limit > 0 { return offset + limit }
        return items.count < total ? items.count : nil
    }
}
struct CatalogPhotoSource: Codable, Hashable {
    let name: String; let url: String
    var page: Int? = nil; var ordinal: Int? = nil; var attribution: String? = nil
    var caption: String {
        let base = attribution?.nonempty ?? ([name] + (page.map { ["с. \($0)"] } ?? [])).joined(separator: ", ")
        guard let ordinal else { return base }
        let position = "№\(ordinal)"
        return base.replacingOccurrences(of: " ", with: "").contains(position) ? base : "\(base), \(position)"
    }
}
struct CatalogPhotoCandidate: Codable, Hashable {
    let side: String; let url: String; let verified: Bool
    let sources: [CatalogPhotoSource]
}

func loadCatalogPhoto<Image>(_ candidates: [CatalogPhotoCandidate],
                             load: (String) async -> Image?) async -> (CatalogPhotoCandidate, Image)? {
    for candidate in candidates {
        if Task.isCancelled { return nil }
        if let image = await load(candidate.url), !Task.isCancelled { return (candidate, image) }
    }
    return nil
}
struct CatalogIssue: Codable, Identifiable {
    let id: Int64; var year: Int?; var yearLabel: String?; var mint: String?
    var variety: String?; var mintage: Int64?
    var photoCandidates: [CatalogPhotoCandidate]? = nil
}
struct CatalogDetail: Codable {
    var type: CatalogChoice; var diameter: String?; var edge: String?; var mint: String?
    var era: String?; var kmNumber: String?; var ruler: String?; var issuer: String?
    var design: String?; var issues: [CatalogIssue]
    var catalogContractVersion: Int?; var photoContractVersion: String?
    func photoCandidates(for issue: CatalogIssue? = nil) -> [CatalogPhotoCandidate] {
        if let issue { return issue.photoCandidates ?? [] }
        return type.photoCandidates ?? []
    }
    func snapshot(_ issue: CatalogIssue? = nil) -> CatalogSnapshot {
        CatalogSnapshot(detailsVersion: 1, denomination: type.denomination, mass: type.mass,
            composition: type.composition, subject: type.subject, quality: type.quality,
            reverseImageUrl: type.reverseImage, year: issue?.year ?? type.year,
            country: type.country, era: era, metal: type.metal, mint: issue?.mint ?? mint,
            mintage: issue == nil ? type.mintage : issue?.mintage, imageUrl: type.thumb,
            cbrNumber: type.cbrNumber, bitkinNumber: type.bitkinNumber)
    }
}
struct IdentifiedFields: Codable {
    var country: String?; var denominationValue: String?; var denominationUnit: String?; var year: Int?
    var metal: String?; var ruler: String?; var mint: String?; var confidence: Double?
    var slabStatus: String?; var gradingCompanyCode: String?; var gradingCompanyRaw: String?
    var gradeCode: String?; var gradeSource: String?; var slabCertificateNumber: String?
    var objectKind: String? = nil
    var isNonCoin: Bool { ["medal", "token", "souvenir"].contains(objectKind ?? "") }
}
struct IdentificationCandidate: Codable, Identifiable {
    let id: Int64; var name: String; var country: String?; var year: Int?; var denomination: String?
    var issueId: Int64?; var issueYear: Int?; var issueMatch: String?
    var matchLevel: String?; var referenceTypeId: Int64?; var exactIdentityAccepted: Bool?
    var catalogReference: IdentificationCatalogReference?
    var metal: String? = nil; var composition: String? = nil; var kmNumber: String? = nil
    var mass: Double? = nil; var diameter: Double? = nil
    var mintage: Int64? = nil; var bitkinNumber: String? = nil
    var physicalDetails: [String] {
        var result = [String]()
        if let km = kmNumber?.nonempty { result.append(km.uppercased().hasPrefix("KM") ? km : "KM " + km) }
        if let material = (composition ?? metal)?.nonempty { result.append(material) }
        if let mass, mass.isFinite, mass > 0 { result.append(mass.formatted(.number.precision(.fractionLength(0...6))) + " г") }
        if let diameter, diameter.isFinite, diameter > 0 { result.append(diameter.formatted(.number.precision(.fractionLength(0...6))) + " мм") }
        return result
    }
    var isReference: Bool { matchLevel != nil || exactIdentityAccepted == false || catalogReference != nil }
    var referenceID: Int64 { referenceTypeId ?? catalogReference?.typeId ?? id }
    func snapshot() -> CatalogSnapshot {
        CatalogSnapshot(denomination: denomination,
            mass: mass.flatMap { $0.isFinite && $0 > 0 ? String($0) : nil },
            composition: composition, year: year, country: country, metal: metal,
            mintage: mintage, bitkinNumber: bitkinNumber)
    }
}
struct IdentificationCatalogReference: Codable {
    let typeId: Int64
    var name: String
    var country: String?; var year: Int?; var denomination: String?; var metal: String?; var quality: String?
    var bitkinNumber: String?; var mintage: Int64?; var source: String?
}
struct RecognitionEvidence: Codable {
    var strategy: String?; var modelSha256: String?; var indexSha256: String?; var policySha256: String?; var reason: String?
}
struct RecognitionError: Codable { var code: String }
struct YearReview: Codable {
    var status: String?; var observedYear: Int?; var suggestedYears: [Int]?; var automaticCorrection: Bool?
    func choices(for year: String) -> [Int] {
        guard let current = Int(year), current == observedYear, status == "review", automaticCorrection != true else { return [] }
        return Array(Set(suggestedYears ?? [])).filter { $0 != current && (1...9999).contains($0) }.sorted()
    }
}
struct CatalogDecision: Codable {
    var yearReview: YearReview? = nil
    var version: String?; var scope: String?; var status: String?; var reason: String?; var literalMintVerified: Bool?
}
struct IdentificationResult: Codable {
    var identificationSessionId: String?; var requestId: String?; var recognizedName: String?
    var catalogMatch: String; var extracted: IdentifiedFields; var candidates: [IdentificationCandidate]
    var designMatch: String?; var catalogSearchStatus: String?; var referenceTypeId: Int64?
    var exactIdentityAccepted: Bool?; var recognitionEvidence: RecognitionEvidence?; var recognitionError: RecognitionError?
    var catalogDecision: CatalogDecision? = nil
    var decisionState: String? = nil
    var decisionId: String? = nil
    var decisionRevision: Int64? = nil
    var isAwaitingDecision: Bool { decisionState == "pending" || decisionState == "executing" }
    var hasDesignContract: Bool {
        designMatch != nil || catalogSearchStatus != nil || exactIdentityAccepted == false || candidates.contains(where: \.isReference)
    }
    func canAssignType(_ candidate: IdentificationCandidate) -> Bool {
        !isAwaitingDecision && !extracted.isNonCoin && !hasDesignContract && !candidate.isReference
    }
    var automaticExactCandidate: IdentificationCandidate? {
        guard decisionState == "completed", decisionId?.nonempty != nil, decisionRevision != nil,
              exactIdentityAccepted == true, let referenceTypeId else { return nil }
        return candidates.first { $0.id == referenceTypeId && canAssignType($0) }
    }
}
struct SpecimenChoice: Decodable {
    let key: String
    let kind: String
    let id: String
    let typeId: Int64?
    let name: String
    let country: String?
    let year: Int?
    let denomination: String?
    let metal: String?
    let mass: String?
    let subject: String?
    let quality: String?
    let thumb: String?
    let sourceUrl: String?
    var selectedYear: Int? = nil
    var photoCandidates: [CatalogPhotoCandidate]? = nil
    var catalogChoice: CatalogChoice? {
        guard let typeId else { return nil }
        return CatalogChoice(id: typeId, name: name, year: year, country: country, metal: metal,
            thumb: thumb, denomination: denomination, mass: mass, subject: subject, quality: quality)
    }
}
struct SpecimenSearchResponse: Decodable {
    let total: Int
    let items: [SpecimenChoice]
    var denominations: [SpecimenSearchFacet]? = nil
    var years: [SpecimenSearchFacet]? = nil
}
struct SpecimenSearchFacet: Decodable, Identifiable {
    let value: String
    let count: Int
    var id: String { value }
}
struct IdentificationEvidence: Codable {
    var strategy = "qwen_single_pass_v1"
    var catalogMatch: String; var proposedTypeIds: [Int64]; var decision: String
    var recognizedName: String?; var extracted: IdentifiedFields
}
struct CreateCoinInput: Codable {
    var typeId: Int64?; var issueId: Int64?; var identifiedYear: Int?; var userLabel: String?
    var identificationRequestId: String?; var gradeCode: String?
    var slabStatus = "unknown"; var gradingCompanyCode: String?; var gradeSource = "unknown"
    var slabCertificateNumber: String?; var purchasePriceMinor: Int64?; var purchaseCurrency: String?
    var purchaseDate: String?; var purchaseSource: String?
    var notes: String?; var identificationEvidence: IdentificationEvidence?
    var properties: CoinProperties? = nil
    var userLabelSource: String? = nil
}
extension CreateCoinInput {
    func matches(_ other: Self) throws -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self) == encoder.encode(other)
    }
}
struct PendingCoin: Codable, Identifiable {
    let id: String
    var input: CreateCoinInput; var coin: Coin; var sessionID: String?; var photoKeys: [String]
    var remoteCoin: Coin?
    var remotePhotos: [CoinPhoto]? = nil
    var recognitionHint: SavedRecognitionHint? = nil
}
struct SavedRecognitionHint: Codable {
    var result: IdentificationResult
    var decision: String?
}
struct UpdateCoinInput: Codable {
    var identifiedYear: Int?
    var userLabel: String?
    var gradeCode: String?
    var purchasePriceMinor: Int64?
    var purchaseCurrency: String?
    var purchaseDate: String?
    var purchaseSource: String?
    var notes: String?
    var properties: CoinProperties
    var userLabelSource: String? = nil
    enum CodingKeys: String, CodingKey {
        case identifiedYear, userLabel, gradeCode, purchasePriceMinor, purchaseCurrency,
             purchaseDate, purchaseSource, notes, properties, userLabelSource
    }
    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encodeIfPresent(identifiedYear, forKey: .identifiedYear)
        try values.encode(userLabel, forKey: .userLabel)
        try values.encodeIfPresent(userLabelSource, forKey: .userLabelSource)
        try values.encodeIfPresent(gradeCode, forKey: .gradeCode)
        try values.encodeIfPresent(purchasePriceMinor, forKey: .purchasePriceMinor)
        try values.encodeIfPresent(purchaseCurrency, forKey: .purchaseCurrency)
        try values.encodeIfPresent(purchaseDate, forKey: .purchaseDate)
        try values.encodeIfPresent(purchaseSource, forKey: .purchaseSource)
        try values.encodeIfPresent(notes, forKey: .notes)
        try values.encode(properties, forKey: .properties)
    }
}
struct LinkCatalogInput: Codable {
    var typeId: Int64?; var issueId: Int64?; var identifiedYear: Int?; var properties: CoinProperties
    var userLabel: String? = nil
    var userLabelSource: String? = nil
    enum CodingKeys: String, CodingKey { case typeId, issueId, identifiedYear, properties, userLabel, userLabelSource }
    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(typeId, forKey: .typeId)
        try values.encode(issueId, forKey: .issueId)
        try values.encodeIfPresent(identifiedYear, forKey: .identifiedYear)
        try values.encode(properties, forKey: .properties)
        try values.encode(userLabel, forKey: .userLabel)
        try values.encodeIfPresent(userLabelSource, forKey: .userLabelSource)
    }
}
struct SoldCoinInput: Codable {
    var soldPriceMinor: Int64?
    var soldCurrency: String? = "RUB"
    var soldAt: String?
}
struct PhotoUploadIntentInput: Codable { var side: String; var mimeType: String; var byteSize: Int; var sortOrder: Int }
struct PhotoCompleteInput: Codable { var photoId: String }
struct CollectionExport: Codable { let id: String; var status: String; var byteSize: Int64?; var itemCount: Int?; var photoCount: Int? }
struct ExportCreateResponse: Decodable { let export: CollectionExport; let created: Bool }
struct ExportDownload: Decodable { let url: String; let expiresAt: String; let fileName: String }
struct ExportStatusResponse: Decodable { let export: CollectionExport; let download: ExportDownload? }
struct AccountDeletionResponse: Decodable { let deletionId: String; let status: String; let executeAt: String }
struct CoinMultipart {
    let body: Data; let contentType: String
    init(images: [Data], boundary: String = "numi-" + UUID().uuidString) throws {
        guard (1...2).contains(images.count), images.allSatisfy({ !$0.isEmpty }), images.reduce(0, { $0 + $1.count }) <= 12 * 1024 * 1024 else {
            throw NumiError.server("Выберите две фотографии монеты общим размером до 12 МБ.")
        }
        var result = Data()
        for (index, image) in images.enumerated() {
            result.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"images\"; filename=\"coin-\(index + 1).jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8))
            result.append(image); result.append(Data("\r\n".utf8))
        }
        result.append(Data("--\(boundary)--\r\n".utf8))
        body = result; contentType = "multipart/form-data; boundary=\(boundary)"
    }
}
