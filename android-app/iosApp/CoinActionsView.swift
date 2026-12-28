import SwiftUI

struct EditCoinView: View {
    @ObservedObject var model: NumiModel
    let coin: Coin
    private let initialMaterials: [String: String]
    @Environment(\.dismiss) private var dismiss
    @State private var label: String
    @State private var year: String
    @State private var country: String
    @State private var denomination: String
    @State private var subject: String
    @State private var metal: String
    @State private var fineness: String
    @State private var mass: String
    @State private var massUnit: String
    @State private var finish: String
    @State private var grade: String
    @State private var purchasePrice: String
    @State private var purchaseDate: String
    @State private var purchaseSource: String
    @State private var notes: String
    @State private var saving = false
    @State private var error: String?
    init(model: NumiModel, coin: Coin) {
        self.model = model; self.coin = coin
        let p = coin.properties
        let normalizedFineness = p?.manualFields.contains("fineness") == true ? nil : coin.currentMaterialNormalization?.fineness?.partsPerThousand
        let savedFinish = p == nil ? coin.catalog?.quality : p?.value("finish", fallback: coin.catalog?.quality)
        let material = ["metal": coin.metal ?? "", "fineness": p?.value("fineness") ?? normalizedFineness ?? "", "finish": savedFinish ?? ""]
        initialMaterials = material
        _label = State(initialValue: coin.userLabel ?? coin.typeName ?? "")
        _year = State(initialValue: p?.value("year") ?? coin.year.map(String.init) ?? "")
        _country = State(initialValue: collectionCountry(p?.value("country", fallback: coin.catalog?.country)) ?? "")
        _denomination = State(initialValue: (p ?? CoinProperties()).denominationText(fallback: coin.catalog?.denomination))
        _subject = State(initialValue: p?.value("subject", fallback: coin.catalog?.subject) ?? "")
        _metal = State(initialValue: material["metal"] ?? "")
        _fineness = State(initialValue: material["fineness"] ?? "")
        _mass = State(initialValue: p?.value("mass", fallback: coin.catalog?.mass) ?? "")
        _massUnit = State(initialValue: p?.value("massUnit") ?? "g")
        _finish = State(initialValue: material["finish"] ?? "")
        _grade = State(initialValue: coin.gradeCode ?? "")
        _purchasePrice = State(initialValue: coin.purchasePriceMinor.map { String(format: "%.2f", Double($0) / 100).replacingOccurrences(of: ".00", with: "") } ?? "")
        _purchaseDate = State(initialValue: coin.purchaseDate.map { String($0.prefix(10)) } ?? "")
        _purchaseSource = State(initialValue: coin.purchaseSource ?? "")
        _notes = State(initialValue: coin.notes ?? "")
    }
    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    section("Монета") {
                        HStack(spacing: 8) {
                            field("Название", $label).accessibilityIdentifier("edit.name")
                            Button { label = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 20)) }
                                .frame(minWidth: 44, minHeight: 44).buttonStyle(.plain).foregroundColor(Cabinet.muted)
                                .disabled(label.isEmpty).accessibilityLabel("Очистить название").accessibilityIdentifier("edit.clearName")
                        }
                        CoinCountryField(text: $country)
                        field("Год", $year, .numberPad)
                        field("Номинал", $denomination)
                        field("Сюжет", $subject)
                    }
                    section("Характеристики") {
                        field("Металл", $metal)
                        HStack { field("Проба", $fineness, .decimalPad); field("Масса", $mass, .decimalPad) }
                        Picker("Единица массы", selection: $massUnit) { Text("г").tag("g"); Text("тр. унц.").tag("troy_oz") }.pickerStyle(.segmented)
                        field("Исполнение", $finish); field("Состояние или грейд", $grade)
                    }
                    section("Покупка") {
                        field("Цена, ₽", $purchasePrice, .decimalPad); field("Дата", $purchaseDate); field("Место", $purchaseSource)
                    }
                    section("Заметки") { field("Заметка", $notes) }
                    if let error { Text(error).foregroundColor(.orange) }
                }.padding(20).frame(maxWidth: 680)
            }.background(Cabinet.background.ignoresSafeArea()).navigationTitle("Изменить монету")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() }.disabled(saving) }
                    ToolbarItem(placement: .confirmationAction) { Button("Сохранить") { Task { await save() } }.disabled(saving).accessibilityIdentifier("edit.save") }
                }
        }.navigationViewStyle(.stack).preferredColorScheme(.dark).tint(Cabinet.copper)
    }
    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 13) { Text(title).font(.title3.weight(.medium)); content() }.cabinetPanel()
    }
    private func field(_ title: String, _ value: Binding<String>, _ keyboard: UIKeyboardType = .default) -> some View {
        TextField(title, text: value).keyboardType(keyboard).padding(.vertical, 7)
    }
    private func save() async {
        error = nil
        let parsedYear = year.nonempty.flatMap { Int($0) }
        guard year.nonempty == nil || parsedYear.map({ (1...9999).contains($0) }) == true else { error = "Проверьте год."; return }
        let price: Int64?
        if let raw = purchasePrice.nonempty {
            guard let amount = Decimal(string: raw.replacingOccurrences(of: ",", with: ".")), amount >= 0 else { error = "Проверьте цену покупки."; return }
            price = NSDecimalNumber(decimal: amount * 100).int64Value
        } else { price = nil }
        guard denomination.count <= 200 else { error = "Проверьте длину номинала."; return }
        let entered = ["country": country, "year": year, "subject": subject, "metal": metal,
            "fineness": fineness, "mass": mass, "massUnit": massUnit, "finish": finish]
            .mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var values = entered.filter { !$0.value.isEmpty }
        var manualFields = Set(values.keys)
        for (key, initial) in initialMaterials {
            if entered[key] == initial.trimmingCharacters(in: .whitespacesAndNewlines) {
                values[key] = coin.properties?.values[key]
                if coin.properties?.manualFields.contains(key) == true { manualFields.insert(key) }
                else { manualFields.remove(key) }
            } else {
                values[key] = entered[key]
                manualFields.insert(key)
            }
        }
        let properties = CoinProperties(values: values, manualFields: manualFields.sorted()).editingDenomination(denomination)
        let originalName = CoinName(label: coin.userLabel ?? coin.typeName,
            source: coin.userLabel?.nonempty == nil ? CoinName.automatic : coin.userLabelSource)
        let editedName = originalName.editing(label)
        let name = editedName.source == CoinName.automatic && editedName.label != nil
            ? editedName.recognizing(nil, catalogName: coin.typeName ?? editedName.label) : editedName
        guard (name.label?.count ?? 0) <= 200 else { error = "Сократите название до 200 символов."; return }
        let input = UpdateCoinInput(identifiedYear: parsedYear, userLabel: name.label,
            gradeCode: grade.nonempty?.uppercased(), purchasePriceMinor: price, purchaseCurrency: price == nil ? nil : "RUB",
            purchaseDate: purchaseDate.nonempty, purchaseSource: purchaseSource.nonempty, notes: notes.nonempty,
            properties: properties, userLabelSource: name.source)
        saving = true; defer { saving = false }
        do { try await model.updateCoin(coin.id, input: input); dismiss() }
        catch { self.error = error.localizedDescription }
    }
}

struct SaleCoinView: View {
    @ObservedObject var model: NumiModel
    let coin: Coin
    @Environment(\.dismiss) private var dismiss
    @State private var price = ""
    @State private var date = ""
    @State private var busy = false
    @State private var error: String?
    var body: some View {
        NavigationView {
            Form {
                Section("Продажа") {
                    TextField("Цена, ₽", text: $price).keyboardType(.decimalPad)
                    TextField("Дата", text: $date)
                }
                if let error { Text(error).foregroundColor(.orange) }
            }.navigationTitle("Отметить проданной")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("Сохранить") { Task { await save() } }.disabled(busy) }
                }
        }.navigationViewStyle(.stack).preferredColorScheme(.dark).tint(Cabinet.copper)
    }
    private func save() async {
        let minor: Int64?
        if let raw = price.nonempty {
            guard let amount = Decimal(string: raw.replacingOccurrences(of: ",", with: ".")), amount >= 0 else { error = "Проверьте цену продажи."; return }
            minor = NSDecimalNumber(decimal: amount * 100).int64Value
        } else { minor = nil }
        busy = true; defer { busy = false }
        do { try await model.markSold(coin.id, price: minor, date: date.nonempty); dismiss() }
        catch { self.error = error.localizedDescription }
    }
}

struct LinkedCatalogView: View {
    @ObservedObject var model: NumiModel
    let coin: Coin
    var yearReview: YearReview? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var detail: CatalogDetail?
    @State private var error: String?
    @State private var searching = false
    @State private var loadAttempt = 0
    var body: some View {
        Group {
            if coin.typeId == nil { searchView }
            else {
                NavigationView {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            if let detail {
                                let selectedIssue = detail.issues.first { $0.id == coin.issueId }
                                let photographs = detail.photoCandidates(for: selectedIssue)
                                if !photographs.isEmpty { CatalogCandidateGallery(api: model.api, candidates: photographs, sideBySide: selectedIssue != nil) }
                                else if selectedIssue != nil { Text("Фотографий этой разновидности пока нет").foregroundColor(Cabinet.muted) }
                                Text(detail.type.name).font(.system(size: 31, design: .serif))
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("Выпуск").font(.title3.weight(.medium))
                                    NumiFact(label: "Страна", value: detail.type.country)
                                    NumiFact(label: "Год", value: detail.type.year.map(String.init))
                                    NumiFact(label: "Номинал", value: detail.type.denomination)
                                    NumiFact(label: "Монетный двор", value: detail.mint)
                                    NumiFact(label: "Тираж", value: detail.type.mintage.map { $0.formatted() })
                                    Text("Характеристики").font(.title3.weight(.medium)).padding(.top, 8)
                                    NumiFact(label: "Металл", value: detail.type.materialLabel)
                                    NumiFact(label: "Состав", value: detail.type.composition)
                                    NumiFact(label: "Масса, г", value: detail.type.mass)
                                    NumiFact(label: "Диаметр, мм", value: detail.diameter)
                                    NumiFact(label: "Гурт", value: detail.edge)
                                    NumiFact(label: "Краузе (KM)", value: detail.kmNumber)
                                }.cabinetPanel()
                            } else if let error {
                                Text(error).foregroundColor(.orange)
                                Button("Повторить") { self.error = nil; loadAttempt += 1 }
                                    .accessibilityIdentifier("catalog.linked.retry")
                            } else {
                                ProgressView().frame(maxWidth: .infinity)
                                    .accessibilityIdentifier("catalog.linked.loading")
                            }
                            Button("Изменить определение") { searching = true }
                                .frame(maxWidth: .infinity).padding(15).background(Cabinet.panel).cornerRadius(16)
                                .accessibilityIdentifier("catalog.change")
                        }.padding(20).frame(maxWidth: 760).frame(maxWidth: .infinity)
                    }.background(Cabinet.background.ignoresSafeArea()).navigationTitle("Каталог")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Назад") { dismiss() } } }
                }.navigationViewStyle(.stack)
                    .fullScreenCover(isPresented: $searching) { searchView.sessionLoginOverlay(model: model) }
                    .task(id: loadAttempt) {
                        guard let id = coin.typeId, detail == nil else { return }
                        do {
                            let result = try await model.api.catalogDetail(id)
                            if !Task.isCancelled { detail = result }
                        } catch {
                            if !Task.isCancelled { self.error = "Не удалось загрузить карточку." }
                        }
                    }
            }
        }.preferredColorScheme(.dark).tint(Cabinet.copper)
    }
    private var searchView: some View {
        SpecimenSearchView(api: model.api, query: coin.properties?.value("subject") ?? "",
            country: coin.country ?? "", year: coin.year.map(String.init) ?? "",
            denomination: coin.properties?.denominationText(fallback: coin.catalog?.denomination) ?? coin.catalog?.denomination ?? "",
            metal: coin.metal ?? "", yearReview: coin.typeId == nil ? yearReview : nil,
            correctYear: { try await model.correctRecognizedYear(coin.id, year: $0) },
            confirm: { choice in try await model.linkSpecimen(coin.id, choice: choice) },
            onSaved: { searching = false; dismiss() })
    }
}
