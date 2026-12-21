import SwiftUI
import UIKit

@MainActor final class CatalogBrowserModel: ObservableObject {
    @Published var countries: [CatalogCountry] = []
    @Published var country: CatalogCountry?
    @Published var countryQuery = ""
    @Published var query = ""
    @Published var year = ""
    @Published var denomination = ""
    @Published var page: CatalogPage?
    @Published var selectedID: Int64?
    @Published var details: [Int64: CatalogDetail] = [:]
    @Published var markets: [Int64: MarketEvidence] = [:]
    @Published var loading = false
    @Published var error: String?
    let app: NumiModel
    init(app: NumiModel) { self.app = app }
    func loadCountries() async {
        guard countries.isEmpty, !loading else { return }
        loading = true; error = nil; defer { loading = false }
        do { countries = try await app.api.catalogCountries() }
        catch { self.error = "Не удалось загрузить страны." }
    }
    func search(reset: Bool = true) async {
        guard !loading else { return }
        if !year.isEmpty, Int(year).map({ (1...9999).contains($0) }) != true { error = "Проверьте год."; return }
        guard reset || page?.nextOffset != nil else { return }
        loading = true; error = nil; defer { loading = false }
        do {
            let offset = reset ? 0 : (page?.nextOffset ?? 0)
            var result = try await app.api.browseCatalog(country: country?.value ?? "", year: year,
                denomination: denomination, query: query, offset: offset)
            if !reset {
                let previous = page?.items ?? []
                let ids = Set(previous.map(\.id))
                result.items = previous + result.items.filter { !ids.contains($0.id) }
            }
            page = result
        } catch { self.error = "Не удалось загрузить каталог. Повторите запрос." }
    }
    func resetToCountries() {
        country = nil; page = nil; year = ""; denomination = ""; error = nil
    }
}

struct CatalogBrowserView: View {
    @StateObject private var browser: CatalogBrowserModel
    init(model: NumiModel) { _browser = StateObject(wrappedValue: CatalogBrowserModel(app: model)) }
    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .top) {
                Cabinet.background.ignoresSafeArea()
                if let id = browser.selectedID {
                    CatalogBrowseDetailView(browser: browser, id: id)
                        .id(id)
                        .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
                } else {
                    directory.frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
                }
            }.frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
        }.font(Golos.regular()).task { await browser.loadCountries() }
    }
    private var directory: some View {
        GeometryReader { viewport in
        VStack(spacing: 0) {
            HStack {
                if browser.country != nil || browser.page != nil { Button { browser.resetToCountries() } label: { Image(systemName: "chevron.left") } }
                Spacer(); Text("Каталог").font(Golos.heading(25, relativeTo: .title2)).accessibilityIdentifier("catalog.header"); Spacer()
                if browser.country != nil || browser.page != nil { Color.clear.frame(width: 20) }
            }.padding(.horizontal, 20).frame(height: 58)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    HStack {
                        TextField("Название или сюжет", text: $browser.query).submitLabel(.search)
                            .onSubmit { Task { await browser.search() } }
                        Button { Task { await browser.search() } } label: { Image(systemName: "magnifyingglass").font(.title2) }
                            .accessibilityLabel("Найти").disabled(browser.loading)
                            .accessibilityIdentifier("catalog.find")
                    }.padding(15).overlay(RoundedRectangle(cornerRadius: 16).stroke(Cabinet.muted.opacity(0.35)))
                    if let country = browser.country { Text(country.name).font(Golos.heading(31)) }
                    DisclosureGroup("Год и номинал") {
                        HStack {
                            TextField("Год", text: $browser.year).keyboardType(.numberPad)
                            Divider(); TextField("Номинал", text: $browser.denomination)
                                .submitLabel(.search).onSubmit { Task { await browser.search() } }
                        }.padding(14).background(Cabinet.panel).cornerRadius(14)
                    }.tint(Cabinet.copper)
                    if browser.loading { ProgressView().frame(maxWidth: .infinity) }
                    if let error = browser.error { ErrorBanner(text: error) { browser.error = nil } }
                    if let page = browser.page {
                        Text("Найдено монет: \(page.total)").font(Golos.label())
                        ForEach(page.items) { type in
                            HStack(spacing: 13) {
                                if let candidates = type.photoCandidates, !candidates.isEmpty {
                                    CatalogCandidateImage(api: browser.app.api, candidates: candidates, height: 88)
                                        .frame(width: 88)
                                }
                                Button { browser.selectedID = type.id } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 6) {
                                            Text(type.name).font(Golos.heading(17, relativeTo: .headline))
                                                .foregroundColor(Cabinet.ivory).multilineTextAlignment(.leading)
                                                .fixedSize(horizontal: false, vertical: true)
                                            Text([type.year.map(String.init) ?? type.yearStart.map { "\($0)–\(type.yearEnd ?? $0)" }, type.materialLabel].compactMap { $0 }.joined(separator: " · "))
                                                .font(Golos.regular(12, relativeTo: .caption)).foregroundColor(Cabinet.muted)
                                            let count = owned(type)
                                            if count > 0 { Text("В коллекции: \(count)").font(Golos.label(12, relativeTo: .caption)).foregroundColor(Cabinet.copper) }
                                        }
                                        Spacer(); Image(systemName: "chevron.right").foregroundColor(Cabinet.muted)
                                    }.frame(maxWidth: .infinity).contentShape(Rectangle())
                                }.buttonStyle(.plain).accessibilityIdentifier("catalog.result.\(type.id)")
                            }.padding(12).background(Cabinet.panel).cornerRadius(16)
                        }
                        if page.nextOffset != nil { Button("Показать ещё") { Task { await browser.search(reset: false) } }.frame(maxWidth: .infinity).padding(12) }
                    } else if browser.country == nil {
                        TextField("Страна", text: $browser.countryQuery).padding(15).overlay(RoundedRectangle(cornerRadius: 16).stroke(Cabinet.muted.opacity(0.35)))
                        ForEach(filteredCountries) { country in
                            NumiActionRow(title: country.name, detail: String(country.count)) {
                                browser.country = country; Task { await browser.search() }
                            }
                            Divider()
                        }
                    }
                }.padding(20).padding(.bottom, 18).frame(maxWidth: 760)
            }.frame(width: viewport.size.width, height: max(0, viewport.size.height - 58), alignment: .top)
        }.frame(width: viewport.size.width, height: viewport.size.height, alignment: .top)
        }
    }
    private var filteredCountries: [CatalogCountry] {
        guard !browser.countryQuery.isEmpty else { return browser.countries }
        return browser.countries.filter { country in
            country.name.localizedCaseInsensitiveContains(browser.countryQuery)
                || country.value.localizedCaseInsensitiveContains(browser.countryQuery)
                || (country.aliases ?? []).contains { $0.localizedCaseInsensitiveContains(browser.countryQuery) }
        }
    }
    private func owned(_ type: CatalogChoice) -> Int {
        let identities = Set((type.identityIds ?? []) + [type.id])
        return browser.app.coins.filter { $0.isInCollection && $0.typeId.map(identities.contains) == true }.count
    }
}

struct CatalogBrowseDetailView: View {
    @ObservedObject var browser: CatalogBrowserModel
    let id: Int64
    @State private var showMarket = false
    @State private var selectedIssue: Int64?
    @State private var showIssues = false
    @State private var saving = false
    @State private var saved = false
    @State private var loadError: String?
    @State private var saveError: String?
    @State private var loadAttempt = 0
    @State private var marketLoaded = false
    private var detail: CatalogDetail? { browser.details[id] }
    var body: some View {
        GeometryReader { viewport in
        VStack(spacing: 0) {
            HStack {
                Button {
                    loadError = nil
                    if showMarket { showMarket = false } else { browser.selectedID = nil }
                } label: { Image(systemName: "chevron.left") }
                Spacer(); Text(showMarket ? "Оценка и проходы" : "Монета").font(Golos.heading(17, relativeTo: .headline)).accessibilityIdentifier("catalog.detail.header"); Spacer(); Color.clear.frame(width: 20)
            }.padding(.horizontal, 20).frame(height: 58)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let loadError {
                        Text(loadError).foregroundColor(.orange)
                        Button("Повторить") { self.loadError = nil; loadAttempt += 1 }
                            .accessibilityIdentifier("catalog.retry")
                    } else if showMarket {
                        if let market = browser.markets[id] { MarketCard(market: market) }
                        else if marketLoaded {
                            Text("Данных о продажах и предложениях пока нет.").foregroundColor(Cabinet.muted)
                        }
                        else { ProgressView().frame(maxWidth: .infinity).accessibilityIdentifier("catalog.loading") }
                    } else if let detail {
                        CatalogCandidateGallery(api: browser.app.api, candidates: detail.type.photoCandidates ?? [])
                        Text(detail.type.name).font(Golos.heading(31)).fixedSize(horizontal: false, vertical: true)
                        let count = owned(detail.type)
                        if count > 0 { Text("В коллекции: \(count)").foregroundColor(Cabinet.copper) }
                        Button(saved ? "Добавлено" : count == 0 ? "Добавить в коллекцию" : "Добавить ещё экземпляр") {
                            saving = true; saveError = nil
                            Task {
                                do { try await browser.app.addCatalog(detail, issue: issue); saved = true }
                                catch { saveError = error.localizedDescription }
                                saving = false
                            }
                        }.disabled(saving || saved).frame(maxWidth: .infinity).padding(16).background(Cabinet.copper).foregroundColor(Cabinet.background).cornerRadius(16)
                        if let saveError { ErrorBanner(text: saveError) { self.saveError = nil } }
                        NumiActionRow(title: "Оценка и проходы") { showMarket = true }
                        facts(detail)
                        if !detail.issues.isEmpty {
                            NumiActionRow(title: "Выпуски и разновидности", detail: issueCaption) { showIssues.toggle() }
                            if showIssues { ForEach(detail.issues) { option in
                                Button { selectedIssue = selectedIssue == option.id ? nil : option.id } label: {
                                    HStack { Image(systemName: selectedIssue == option.id ? "largecircle.fill.circle" : "circle"); VStack(alignment: .leading) { Text(issueName(option)); if let n = option.mintage { Text("Тираж: \(n.formatted())").font(.caption).foregroundColor(Cabinet.muted) } }; Spacer() }.padding(.vertical, 8)
                                }.buttonStyle(.plain)
                            } }
                        }
                    } else { ProgressView().frame(maxWidth: .infinity).accessibilityIdentifier("catalog.loading") }
                }.padding(20).padding(.bottom, 20).frame(maxWidth: 760)
            }.frame(width: viewport.size.width, height: max(0, viewport.size.height - 58), alignment: .top)
        }.frame(width: viewport.size.width, height: viewport.size.height, alignment: .top)
            .task(id: "\(id):\(showMarket):\(loadAttempt)") { await loadDisplayedContent(market: showMarket) }
        }
    }
    private func loadDisplayedContent(market: Bool) async {
        do {
            if market, browser.markets[id] == nil, !marketLoaded {
                let result = try await browser.app.api.catalogMarket(id)
                if !Task.isCancelled {
                    browser.markets[id] = result
                    marketLoaded = true
                }
            } else if !market, detail == nil {
                let result = try await browser.app.api.catalogDetail(id)
                if !Task.isCancelled { browser.details[id] = result }
            }
        } catch {
            guard !Task.isCancelled else { return }
            loadError = market ? "Не удалось загрузить проходы." : "Не удалось загрузить карточку."
        }
    }
    private var issue: CatalogIssue? { detail?.issues.first { $0.id == selectedIssue } }
    private var issueCaption: String { issue.map(issueName) ?? String(detail?.issues.count ?? 0) }
    private func issueName(_ issue: CatalogIssue) -> String { [issue.yearLabel ?? issue.year.map(String.init), issue.mint, issue.variety].compactMap { $0?.nonempty }.joined(separator: " · ") }
    private func owned(_ type: CatalogChoice) -> Int {
        let identities = Set((type.identityIds ?? []) + [type.id])
        return browser.app.coins.filter { $0.isInCollection && $0.typeId.map(identities.contains) == true }.count
    }
    private func facts(_ detail: CatalogDetail) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Выпуск").font(Golos.heading(20, relativeTo: .title3))
            NumiFact(label: "Страна", value: detail.type.country)
            NumiFact(label: "Год", value: issue?.yearLabel ?? (issue?.year ?? detail.type.year).map(String.init))
            NumiFact(label: "Период", value: detail.era)
            NumiFact(label: "Номинал", value: detail.type.denomination)
            NumiFact(label: "Монетный двор", value: issue?.mint ?? detail.mint)
            NumiFact(label: "Тираж", value: (issue?.mintage ?? detail.type.mintage).map { $0.formatted() })
            Text("Характеристики").font(Golos.heading(20, relativeTo: .title3)).padding(.top, 6)
            NumiFact(label: "Металл", value: detail.type.materialLabel)
            NumiFact(label: "Состав", value: detail.type.composition)
            NumiFact(label: "Масса, г", value: detail.type.mass)
            NumiFact(label: "Диаметр, мм", value: detail.diameter)
            NumiFact(label: "Гурт", value: detail.edge)
            NumiFact(label: "Исполнение", value: detail.type.quality)
            Text("Каталожные номера").font(Golos.heading(20, relativeTo: .title3)).padding(.top, 6)
            NumiFact(label: "Банк России", value: detail.type.cbrNumber)
            NumiFact(label: "Биткин", value: detail.type.bitkinNumber)
            NumiFact(label: "Краузе (KM)", value: detail.kmNumber)
            if let subject = detail.type.subject?.nonempty, subject != detail.type.name { Text(subject) }
            if let design = detail.design?.nonempty { Text(design).foregroundColor(Cabinet.muted) }
        }.cabinetPanel()
    }
}

struct CatalogCandidateGallery: View {
    let api: NumiAPI
    let candidates: [CatalogPhotoCandidate]
    var body: some View {
        let sides = candidates.map(\.side).reduce(into: [String]()) { sides, side in
            if !sides.contains(side) { sides.append(side) }
        }
        if !sides.isEmpty {
            TabView {
                ForEach(sides.filter { $0 == "reverse" } + sides.filter { $0 != "reverse" }, id: \.self) { side in
                    CatalogCandidateImage(api: api, candidates: candidates.filter { $0.side == side }, height: 260)
                        .padding(.bottom, 20)
                }
            }.tabViewStyle(.page).frame(height: 310)
        }
    }
}

struct CatalogCandidateImage: View {
    let api: NumiAPI
    let candidates: [CatalogPhotoCandidate]
    let height: CGFloat
    @State private var image: UIImage?
    @State private var displayed: CatalogPhotoCandidate?
    var body: some View {
        VStack(spacing: 4) {
            if let image { Image(uiImage: image).resizable().scaledToFit().frame(height: height).cornerRadius(12) }
            if let displayed {
                ForEach(displayed.sources, id: \.self) { source in
                    if let url = URL(string: source.url), let scheme = url.scheme,
                       ["https", "http"].contains(scheme), url.host != nil {
                        Link(source.name, destination: url).font(.caption2)
                    }
                }
            }
        }.task(id: candidates) {
            image = nil; displayed = nil
            let reverse = candidates.filter { $0.side == "reverse" }
            let alternatives = candidates.filter { $0.side != "reverse" }
            if let (candidate, decoded) = await loadCatalogPhoto(reverse + alternatives, load: { address in
                guard let data = try? await api.imageData(address) else { return nil as UIImage? }
                return UIImage(data: data)
            }), !Task.isCancelled {
                image = decoded; displayed = candidate
            }
        }
    }
}
