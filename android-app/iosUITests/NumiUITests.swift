import XCTest

final class NumiUITests: XCTestCase {
    func testNotificationSettingsShowUnavailableProviderWithoutRequestingOsPermission() {
        let app = XCUIApplication()
        app.launchArguments = ["-numi-ui-fixture", "-numi-notifications-fixture"]
        app.launch()
        XCTAssertTrue(app.buttons["coin.demo-1"].waitForExistence(timeout: 10))
        app.buttons["Профиль"].firstMatch.tap()
        app.buttons["Уведомления"].firstMatch.tap()
        XCTAssertTrue(app.switches["На устройствах"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.switches["На устройствах"].isEnabled)
        XCTAssertTrue(app.switches["По электронной почте"].isEnabled)
        attach(app, "Notification preferences without APNs provider")
    }
    func testNotificationRowOpensFromItsEmptyCenterAndVerticalPadding() {
        let app=XCUIApplication()
        app.launchArguments=["-numi-ui-fixture","-numi-notifications-fixture"]
        app.launch()
        XCTAssertTrue(app.buttons["coin.demo-1"].waitForExistence(timeout:10))
        app.buttons["tab.profile"].tap()
        let row=app.buttons["Уведомления"].firstMatch
        for point in [CGVector(dx:0.5,dy:0.5),CGVector(dx:0.5,dy:0.1),CGVector(dx:0.95,dy:0.9)] {
            XCTAssertTrue(waitUntilHittable(row),app.debugDescription)
            row.coordinate(withNormalizedOffset:point).tap()
            XCTAssertTrue(app.switches["На устройствах"].waitForExistence(timeout:5),app.debugDescription)
            XCTAssertFalse(app.switches["На устройствах"].isEnabled)
            XCTAssertTrue(app.switches["По электронной почте"].isEnabled)
            attach(app,"Notification preferences opened from entire action row")
            app.buttons["Закрыть"].tap()
        }
        XCTAssertTrue(waitUntilHittable(row),app.debugDescription)
    }
    func testColdNotificationOpensEventWhenPreferencesFailAndReturnsToCollection() {
        let app = XCUIApplication()
        app.launchArguments = ["-numi-ui-fixture", "-numi-notifications-fixture", "-numi-open-notification-fixture", "-numi-notification-preferences-fail"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Предложение из наблюдения"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.navigationBars["Наблюдение"].exists)
        let offer = app.descendants(matching: .any).matching(identifier: "notification.openOffer")
        XCTAssertEqual(offer.count, 1)
        XCTAssertEqual(offer.firstMatch.label, "Открыть на Мешке")
        XCTAssertFalse(app.descendants(matching: .any)["notification.openSite"].exists)
        attach(app, "Cold notification event despite unavailable preferences")
        app.buttons["Закрыть"].firstMatch.tap()
        XCTAssertTrue(app.buttons["coin.demo-1"].waitForExistence(timeout: 5))
    }
    override func setUp() {
        super.setUp(); continueAfterFailure = false
        _ = addUIInterruptionMonitor(withDescription: "Password AutoFill save prompt") { [weak self] interruption in
            self?.dismissPasswordSavePrompt(interruption) ?? false
        }
    }
    /// Only the observed system password prompt is handled. Other interruptions still fail the test.
    @discardableResult private func dismissPasswordSavePrompt(_ root: XCUIElement) -> Bool {
        guard root.label == "Save Password?" || root.staticTexts["Save Password?"].exists else { return false }
        let decline = root.buttons["Not Now"].firstMatch
        guard decline.exists && decline.isHittable else { return false }
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "Password AutoFill prompt handled"
        attachment.lifetime = .keepAlways; add(attachment)
        decline.tap()
        return true
    }
    @discardableResult private func dismissKnownPasswordPrompt(_ app: XCUIApplication) -> Bool {
        if dismissPasswordSavePrompt(app) { return true }
        return dismissPasswordSavePrompt(XCUIApplication(bundleIdentifier: "com.apple.springboard"))
    }
    private func openAddFromCollection(_ app: XCUIApplication) {
        let add = app.buttons["album.add"]
        let screen = app.buttons["add.find"]
        XCTAssertTrue(add.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<3 {
            if screen.exists { return }
            dismissKnownPasswordPrompt(app)
            if waitUntilHittable(add, timeout: 4) { add.tap() }
            if screen.waitForExistence(timeout: 5) { return }
        }
        XCTAssertTrue(screen.exists, app.debugDescription)
    }
    func testQualityRequiredHidesOldPriceAndRequiresExplicitInput() {
        let app = XCUIApplication()
        app.launchArguments = ["-numi-ui-fixture", "-numi-quality-required"]
        app.launch()
        XCTAssertTrue(app.buttons["coin.demo-1"].waitForExistence(timeout: 10))
        app.buttons["coin.demo-1"].tap()
        XCTAssertTrue(app.staticTexts["coin.amount"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["coin.amount"].label, "Не установлено")
        app.buttons["coin.market"].tap()
        let field = app.textFields["valuation.quality"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Уточните сохранность."].exists)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "095")).firstMatch.exists)
        XCTAssertFalse(app.buttons["valuation.saveQuality"].isEnabled)
        XCTAssertFalse(app.buttons["valuation.refresh"].exists)
        attach(app, "Quality required without stale price")
        field.tap(); field.typeText("PF")
        XCTAssertTrue(app.buttons["valuation.saveQuality"].isEnabled)
        attach(app, "Quality entered explicitly")
    }
    func testUnlinkedRecognizedCoinWithEmptyMarketOffersCatalogInsteadOfValuation() {
        let app = XCUIApplication()
        app.launchArguments = ["-numi-ui-fixture", "-numi-unlinked-empty-market"]
        app.launch()
        XCTAssertTrue(app.buttons["coin.demo-1"].waitForExistence(timeout: 10))
        app.buttons["coin.demo-1"].tap()
        XCTAssertTrue(app.staticTexts["5 милс, Мальта, 1972 год"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["coin.market"].exists)
        XCTAssertFalse(app.buttons["valuation.refresh"].exists)
        XCTAssertTrue(app.buttons["coin.catalog"].exists)
        attach(app, "Unlinked Malta coin with empty market")
    }
    func testSavedEstimateStaysOnTheCardWithAtMostOneAction() {
        let app = XCUIApplication()
        for canRefresh in [false, true] {
            app.launchArguments = ["-numi-ui-fixture", "-numi-single-estimate"]
                + (canRefresh ? ["-numi-estimate-can-refresh"] : [])
            app.launch()
            let coin = app.buttons["coin.demo-1"]
            XCTAssertTrue(coin.waitForExistence(timeout: 10))
            coin.tap()
            XCTAssertTrue(app.staticTexts["coin.title"].waitForExistence(timeout: 5))
            let valuation = app.buttons.matching(identifier: "coin.market")
            let amount = app.staticTexts["coin.amount"].firstMatch
            let card = canRefresh ? valuation.firstMatch : amount
            XCTAssertTrue(card.waitForExistence(timeout: 5))
            for _ in 0..<3 where !card.isHittable { app.swipeUp(velocity: .slow) }
            XCTAssertTrue(card.isHittable)
            let displayed = amount.exists ? amount.label : nil
            XCTAssertTrue((displayed ?? card.label).contains("6"))
            XCTAssertFalse(app.staticTexts["Прогноз стоимости"].exists)
            XCTAssertFalse(app.buttons["forecast.recalculate"].exists)
            XCTAssertEqual(valuation.count, canRefresh ? 1 : 0)
            attach(app, canRefresh ? "One estimate action" : "Saved estimate without an action")
            if canRefresh {
                valuation.firstMatch.tap()
                let detailAmount = app.staticTexts["valuation.currentAmount"]
                XCTAssertTrue(detailAmount.waitForExistence(timeout: 5))
                if let displayed { XCTAssertEqual(detailAmount.label, displayed) }
                else { XCTAssertTrue(detailAmount.label.contains("6")) }
                XCTAssertEqual(app.buttons.matching(identifier: "valuation.refresh").count, 1)
            }
            app.terminate()
        }
    }
    func testRefreshShowsTheSelectedAmountOnTheSameScreen() {
        let app = XCUIApplication()
        app.launchArguments = ["-numi-ui-fixture", "-numi-valuation-starts-on-open"]
        app.launch()
        let coin = app.buttons["coin.demo-1"]
        XCTAssertTrue(coin.waitForExistence(timeout: 10))
        coin.tap()
        let valuation = app.buttons["coin.market"]
        XCTAssertTrue(waitUntilHittable(valuation), app.debugDescription)
        valuation.tap()
        XCTAssertFalse(app.staticTexts["valuation.currentAmount"].exists)
        app.buttons["valuation.refresh"].tap()
        let amount = app.staticTexts["valuation.currentAmount"]
        XCTAssertTrue(amount.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(amount.label.contains("250"))
    }
    func testFirstPartyReferenceSavesUnlinkedCoinAndDoesNotPrefillItsYearMetalOrGrade() {
        let app = beginCapture(extra: ["-numi-first-party-reference"])
        acceptPhoto(app); acceptPhoto(app)
        XCTAssertTrue(app.staticTexts["Похожий рисунок"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["add.confirm"].exists)
        XCTAssertFalse(app.buttons["add.candidate.372677"].exists)
        XCTAssertTrue(app.staticTexts["Похожий рисунок"].exists)
        attach(app, "First-party general design reference")
        app.buttons["add.back"].tap()
        let coin = app.buttons["coin.saved-first-coin"]
        XCTAssertTrue(coin.waitForExistence(timeout: 10), app.debugDescription); coin.tap()
        XCTAssertTrue(app.staticTexts["coin.title"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["coin.title"].label.contains("ESCUDO"))
        app.buttons["coin.edit"].tap()
        XCTAssertTrue(app.textFields["Год"].waitForExistence(timeout: 5))
        XCTAssertNotEqual(app.textFields["Год"].value as? String, "2000")
        XCTAssertNotEqual(app.textFields["Металл"].value as? String, "Никель")
        XCTAssertNotEqual(app.textFields["Состояние или грейд"].value as? String, "PF")
        attach(app, "Reference metadata did not fill coin fields")
    }
    func testRejectingFirstPartyReferenceKeepsBothPhotosForManualCorrection() {
        let app = beginCapture(extra: ["-numi-first-party-reference"])
        acceptPhoto(app); acceptPhoto(app)
        XCTAssertTrue(app.buttons["add.rejectReference"].waitForExistence(timeout: 10))
        app.buttons["add.rejectReference"].tap()
        XCTAssertTrue(app.images["add.photo.0"].exists); XCTAssertTrue(app.images["add.photo.1"].exists)
        XCTAssertTrue(app.textFields["add.label"].waitForExistence(timeout: 5))
        app.textFields["add.label"].tap(); app.textFields["add.label"].typeText("Моя монета")
        app.buttons["add.save"].tap()
        XCTAssertTrue(app.buttons["coin.saved-first-coin"].waitForExistence(timeout: 10))
    }
    func testFirstPartyAbstentionStillSavesCoinAndBothPhotos() { saveFirstPartyNoResult("-numi-first-party-abstain") }
    func testFirstPartyUnavailableStillSavesCoinAndBothPhotos() { saveFirstPartyNoResult("-numi-first-party-unavailable") }
    private func saveFirstPartyNoResult(_ flag: String) {
        let app = beginCapture(extra: [flag])
        acceptPhoto(app); acceptPhoto(app)
        XCTAssertTrue(app.buttons["add.manual"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["add.confirm"].exists)
        XCTAssertTrue(app.images["add.photo.0"].exists); XCTAssertTrue(app.images["add.photo.1"].exists)
        attach(app, "First-party no confident result with both photos")
        app.buttons["add.back"].tap()
        XCTAssertTrue(app.buttons["coin.saved-first-coin"].waitForExistence(timeout: 10), app.debugDescription)
    }
    func testAuctionStoryShowsCatalogExampleAndCanReturnToCollection() {
        let app = XCUIApplication()
        app.launchArguments = ["-numi-waiting-preview"]
        app.launch()
        XCTAssertTrue(app.staticTexts["recognition.timing"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["recognition.timing"].label, "Обычно это занимает 10–15 секунд.")
        XCTAssertTrue(app.staticTexts["За сколько покупают монеты?"].exists)
        XCTAssertTrue(app.staticTexts["Пример из каталога"].exists)
        attach(app, "Auction story, initial screen")
        app.swipeUp()
        XCTAssertTrue(app.staticTexts["31 963–42 908 ₽"].exists)
        attach(app, "Auction story, three verified sales")
        XCTAssertFalse(app.buttons["Следующая возможность"].exists)
        app.buttons["recognition.collection"].tap()
        XCTAssertTrue(app.staticTexts["fixture.collection"].waitForExistence(timeout: 5))
    }
    func testLongIdentificationChangesTimingMessage() {
        let app = XCUIApplication()
        app.launchArguments = ["-numi-waiting-preview", "-numi-long-wait", "-numi-waiting-large-text"]
        app.launch()
        XCTAssertTrue(app.staticTexts["recognition.timing"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["recognition.timing"].label, "Определение занимает больше времени.")
        attach(app, "Auction story, long wait")
    }
    func testLeavingIdentificationKeepsBothPhotosAndReturnsToItsResult() {
        verifyLeavingIdentification(extra: [])
    }
    func testAcknowledgedCaptureAppearsWhenLaterSyncFails() {
        verifyLeavingIdentification(extra: ["-numi-sync-after-save-fails"])
    }
    private func verifyLeavingIdentification(extra: [String]) {
        let app = beginCapture(extra: ["-numi-identification-waiting"] + extra)
        acceptPhoto(app); acceptPhoto(app)
        XCTAssertTrue(app.buttons["recognition.collection"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["recognition.collection"].tap()
        XCTAssertTrue(app.buttons["album.add"].waitForExistence(timeout: 5), app.debugDescription)
        let savedCoin = app.buttons["coin.saved-first-coin"]
        XCTAssertTrue(savedCoin.waitForExistence(timeout: 60), app.debugDescription)
        XCTAssertTrue(waitUntilHittable(savedCoin), app.debugDescription)
        savedCoin.tap()
        XCTAssertTrue(app.staticTexts["coin.title"].waitForExistence(timeout: 10), app.debugDescription)
        let first = app.descendants(matching: .any)["coin.photo.0"].firstMatch
        let second = app.descendants(matching: .any)["coin.photo.1"].firstMatch
        XCTAssertTrue(waitUntilHittable(first), app.debugDescription)
        for _ in 0..<3 {
            if second.exists && second.isHittable { break }
            XCTAssertTrue(waitUntilHittable(first), app.debugDescription)
            let start = first.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
            let end = first.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: end)
            if second.waitForExistence(timeout: 3) && second.isHittable { break }
        }
        XCTAssertTrue(waitUntilHittable(second), app.debugDescription)
        let candidate = app.buttons["coin.recognitionCandidate.42"]
        for _ in 0..<3 {
            if candidate.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(waitUntilHittable(candidate), app.debugDescription)
        attach(app, "Result after leaving the auction story")
    }
    func testExpiredSessionOverCaptureKeepsBothPhotosAndReturnsAfterLogin() {
        let app = XCUIApplication()
        app.launchArguments = ["-numi-onboarding-fixture", "-numi-capture-fixture", "-numi-session-expiry"]
        app.launch(); app.buttons["Уже есть аккаунт? Войти"].tap()
        XCTAssertTrue(app.textFields["login.email"].waitForExistence(timeout: 10))
        app.textFields["login.email"].tap(); app.textFields["login.email"].typeText("new@example.invalid")
        app.secureTextFields["login.password"].tap(); app.secureTextFields["login.password"].typeText("test-password")
        app.buttons["login.submit"].tap()
        openAddFromCollection(app)
        acceptPhoto(app); acceptPhoto(app)
        XCTAssertTrue(app.staticTexts["Войдите снова"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(app.textFields["login.email"].value as? String, "new@example.invalid")
        attach(app, "Expired session over captured photos")
        app.buttons["login.cancel"].tap()
        XCTAssertTrue(app.buttons["add.identify"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.images["add.photo.0"].exists); XCTAssertTrue(app.images["add.photo.1"].exists)
        app.buttons["add.identify"].tap()
        XCTAssertTrue(app.staticTexts["Войдите снова"].waitForExistence(timeout: 5))
        app.secureTextFields["login.password"].tap(); app.secureTextFields["login.password"].typeText("test-password")
        app.buttons["login.submit"].tap()
        XCTAssertTrue(app.buttons["add.identify"].waitForExistence(timeout: 10))
        dismissKnownPasswordPrompt(app)
        XCTAssertTrue(app.images["add.photo.0"].exists); XCTAssertTrue(app.images["add.photo.1"].exists)
        app.buttons["add.identify"].tap()
        XCTAssertTrue(app.buttons["add.candidate.42"].waitForExistence(timeout: 10), app.debugDescription)
        attach(app, "Captured photos after renewed session")
    }
    func testLinkedCoinOwnNameAppearsInCardAndCollectionAndCanBeCleared() {
        let app = beginCapture()
        acceptPhoto(app); acceptPhoto(app)
        XCTAssertTrue(app.buttons["add.candidate.42"].waitForExistence(timeout: 10))
        app.buttons["add.candidate.42"].tap()
        let coin = app.buttons["coin.saved-first-coin"]
        XCTAssertTrue(app.buttons["coin.edit"].waitForExistence(timeout: 5)); app.buttons["coin.edit"].tap()
        let name = app.textFields["edit.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["edit.clearName"].isEnabled)
        app.buttons["edit.clearName"].tap()
        XCTAssertFalse(app.buttons["edit.clearName"].isEnabled)
        name.tap(); name.typeText("Подарок от дедушки")
        XCTAssertEqual(name.value as? String, "Подарок от дедушки")
        app.buttons["edit.save"].tap()
        XCTAssertTrue(app.staticTexts["coin.title"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["coin.title"].label, "Подарок от дедушки")
        attach(app, "Linked coin custom name")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(coin.waitForExistence(timeout: 5)); XCTAssertTrue(coin.label.contains("Подарок от дедушки"))
        coin.tap(); app.buttons["coin.edit"].tap()
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        app.buttons["edit.clearName"].tap()
        XCTAssertFalse(app.buttons["edit.clearName"].isEnabled)
        app.buttons["edit.save"].tap()
        XCTAssertTrue(app.staticTexts["coin.title"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["coin.title"].label, "25 рублей. Камчатская экспедиция")
        attach(app, "Linked coin restored catalog name")
    }
    func testCollectionFiltersStaySelectedAfterDetailAndOverviewReturn() {
        let app = XCUIApplication(); app.launchArguments = ["-numi-ui-fixture"]; app.launch()
        XCTAssertTrue(app.buttons["album.filters"].waitForExistence(timeout: 10))
        app.buttons["album.filters"].tap()
        let country = app.buttons["filters.choice.Россия"]
        XCTAssertTrue(country.waitForExistence(timeout: 5)); country.tap()
        XCTAssertEqual(app.buttons["filters.apply"].label, "Показать монеты")
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = "Collection filters"; attachment.lifetime = .keepAlways; add(attachment)
        app.buttons["filters.apply"].tap()
        XCTAssertTrue(app.buttons["coin.demo-1"].waitForExistence(timeout: 5)); XCTAssertFalse(app.buttons["coin.demo-2"].exists)
        app.buttons["coin.demo-1"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["coin.demo-1"].waitForExistence(timeout: 5)); XCTAssertFalse(app.buttons["coin.demo-2"].exists)
        app.buttons["tab.overview"].tap(); app.buttons["tab.collection"].tap()
        XCTAssertTrue(app.buttons["coin.demo-1"].waitForExistence(timeout: 5)); XCTAssertFalse(app.buttons["coin.demo-2"].exists)
        app.swipeDown()
        app.buttons["album.filters"].tap(); app.buttons["filters.reset"].tap(); app.buttons["filters.apply"].tap()
        XCTAssertTrue(app.buttons["coin.demo-2"].waitForExistence(timeout: 5))
    }
    func testCancelFiltersDoesNotChangeCollectionAndSearchMatchesAnyWordOrder() {
        let app = XCUIApplication(); app.launchArguments = ["-numi-ui-fixture"]; app.launch()
        XCTAssertTrue(app.buttons["album.filters"].waitForExistence(timeout: 10))
        app.buttons["album.filters"].tap(); app.buttons["filters.choice.Россия"].tap(); app.buttons["filters.cancel"].tap()
        XCTAssertTrue(app.buttons["coin.demo-2"].waitForExistence(timeout: 5))
        let search = app.textFields["album.search"]
        XCTAssertTrue(waitUntilHittable(search), app.debugDescription)
        for _ in 0..<3 {
            if app.keyboards.firstMatch.exists { break }
            search.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            _ = app.keyboards.firstMatch.waitForExistence(timeout: 3)
        }
        XCTAssertTrue(app.keyboards.firstMatch.exists, app.debugDescription)
        search.typeText("2004 Russia экспедиция")
        XCTAssertTrue(app.buttons["coin.demo-1"].waitForExistence(timeout: 5)); XCTAssertFalse(app.buttons["coin.demo-2"].exists)
    }
    func testOverviewShowsDailyHistoryAndReturnsToCollection() {
        let app = XCUIApplication(); app.launchArguments = ["-numi-ui-fixture"]; app.launch()
        XCTAssertTrue(app.buttons["tab.overview"].waitForExistence(timeout: 10)); app.buttons["tab.overview"].tap()
        for _ in 0..<3 {
            if app.staticTexts["overview.history.title"].isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(app.staticTexts["overview.history.title"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["overview.history.total"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["overview.history.chart"].exists)
        XCTAssertTrue(app.staticTexts["overview.history.change"].label.contains("25%"))
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = "Collection daily value history"; attachment.lifetime = .keepAlways; add(attachment)
        let tab = app.buttons["tab.collection"]
        XCTAssertTrue(waitUntilHittable(tab), app.debugDescription)
        tab.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["album.filters"].waitForExistence(timeout: 5), app.debugDescription)
    }
    func testOverviewKeepsPreviousEstimateBeforeFirstRecalculation() {
        let app = XCUIApplication(); app.launchArguments = ["-numi-ui-fixture", "-numi-overview-before-recalculation"]; app.launch()
        XCTAssertTrue(app.buttons["tab.overview"].waitForExistence(timeout: 10)); app.buttons["tab.overview"].tap()
        XCTAssertTrue(app.staticTexts["overview.current.total"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["overview.current.total"].label.filter { $0.isNumber }, "15000")
        XCTAssertFalse(app.staticTexts["overview.history.title"].exists)
    }
    private func waitUntilHittable(_ element: XCUIElement, timeout: TimeInterval = 10) -> Bool {
        guard element.waitForExistence(timeout: timeout) else { return false }
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: element)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }
    func testNewAccountAddsFirstCatalogCoin() {
        let app = XCUIApplication(); app.launchArguments = ["-numi-onboarding-fixture"]; app.launch()
        app.buttons["Уже есть аккаунт? Войти"].tap()
        XCTAssertTrue(app.buttons["auth.register"].waitForExistence(timeout: 10))
        app.buttons["auth.register"].tap()
        app.textFields["login.email"].tap(); app.textFields["login.email"].typeText("new@example.invalid")
        app.swipeUp(); app.buttons["login.submit"].tap()
        openAddFromCollection(app)
        let country = app.textFields["match.country"]
        let find = app.buttons["add.find"]
        for _ in 0..<3 {
            if country.exists { break }
            dismissKnownPasswordPrompt(app)
            if waitUntilHittable(find, timeout: 5) { find.tap() }
            if country.waitForExistence(timeout: 5) { break }
        }
        XCTAssertTrue(country.waitForExistence(timeout: 10), app.debugDescription)
        app.textFields["match.country"].tap(); app.textFields["match.country"].typeText("Россия")
        app.buttons["match.search"].tap()
        let catalogResult = app.buttons["match.result.type:42"]
        XCTAssertTrue(catalogResult.waitForExistence(timeout: 10), app.debugDescription)
        app.swipeUp()
        XCTAssertTrue(waitUntilHittable(catalogResult), app.debugDescription)
        catalogResult.tap()
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = "First coin"; attachment.lifetime = .keepAlways; add(attachment)
        XCTAssertFalse(app.buttons["match.confirm"].exists)
        XCTAssertTrue(app.buttons["coin.saved-first-coin"].waitForExistence(timeout: 10))
        app.buttons["coin.saved-first-coin"].tap()
        XCTAssertTrue(app.staticTexts["Тираж"].waitForExistence(timeout: 5))
    }
    func testExactRecognitionSavesCatalogTypeAndBothPhotosWithoutConfirmation() {
        let app=beginCapture(extra:["-numi-auto-exact"])
        acceptPhoto(app);acceptPhoto(app)
        XCTAssertTrue(app.staticTexts["coin.title"].waitForExistence(timeout:15),app.debugDescription)
        XCTAssertFalse(app.buttons["add.confirm"].exists)
        XCTAssertTrue(app.buttons["coin.market"].waitForExistence(timeout:5),app.debugDescription)
        let attachment=XCTAttachment(screenshot:app.screenshot())
        attachment.name="Automatic exact catalog type";attachment.lifetime = .keepAlways;add(attachment)
    }
    func testRecognitionSearchBackReturnsToChoicesAndOneTapOpensSavedCard() {
        let app = beginCapture()
        acceptPhoto(app)
        acceptPhoto(app)
        let candidate = app.buttons["add.candidate.42"]
        XCTAssertTrue(candidate.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["add.save"].exists)
        XCTAssertFalse(app.buttons["Отметить проданной"].exists)
        XCTAssertFalse(app.buttons["coin.market"].exists)
        XCTAssertFalse(app.buttons["add.confirm"].exists)
        app.buttons["add.find"].tap()
        XCTAssertTrue(app.buttons["match.back"].waitForExistence(timeout: 5))
        app.buttons["match.back"].tap()
        XCTAssertTrue(candidate.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["add.confirm"].exists)
        XCTAssertFalse(app.textFields["add.label"].exists)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Recognition choice after search back"; attachment.lifetime = .keepAlways; add(attachment)
        candidate.tap()
        XCTAssertTrue(app.staticTexts["coin.title"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["coin.actions"].tap()
        app.buttons["coin.delete"].tap()
        let deleteAlert = app.alerts["Удалить монету?"]
        XCTAssertTrue(deleteAlert.waitForExistence(timeout: 5), app.debugDescription)
        // SwiftUI exposes nested accessibility nodes for this single control.
        let confirmDelete = deleteAlert.buttons.matching(identifier: "coin.confirmDelete").firstMatch
        XCTAssertTrue(waitUntilHittable(confirmDelete), app.debugDescription)
        confirmDelete.tap()
        XCTAssertTrue(app.buttons["album.add"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["coin.saved-first-coin"].exists)
        app.buttons["tab.overview"].tap(); app.buttons["tab.collection"].tap()
        XCTAssertFalse(app.buttons["coin.saved-first-coin"].exists)
    }
    func testManualPropertiesAreSeparateAndBackReturnsToChoices() {
        let app = beginCapture()
        acceptPhoto(app); acceptPhoto(app)
        XCTAssertTrue(app.buttons["add.candidate.42"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["add.manual"].waitForExistence(timeout: 10))
        app.buttons["add.manual"].tap()
        XCTAssertTrue(app.textFields["add.label"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["add.country"].value as? String, "Россия")
        let country = app.textFields["add.country"]
        country.tap(); country.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 6) + "SU")
        app.buttons["country.suggestion.СССР"].tap()
        XCTAssertEqual(country.value as? String, "СССР")
        attach(app, "Soviet country name")
        XCTAssertFalse(app.buttons["add.confirm"].exists)
        app.buttons["add.back"].tap()
        XCTAssertTrue(app.buttons["add.candidate.42"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields["add.label"].exists)
    }
    func testCaptureGuidesBothSidesAndRetakeCancellationKeepsFirstPhoto() {
        let app = beginCapture()
        XCTAssertFalse(app.buttons["add.save"].exists)
        XCTAssertEqual(app.buttons["add.camera"].label, "Снять одну сторону")
        attach(app, "Capture empty")
        XCTAssertLessThan(app.staticTexts["add.captureHeading"].frame.minY, app.frame.height * 0.3)
        XCTAssertTrue(app.buttons["add.camera"].isHittable)
        acceptPhoto(app)
        XCTAssertTrue(app.buttons["add.camera"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["add.camera"].label, "Снять другую сторону")
        XCTAssertFalse(app.buttons["add.save"].exists)
        XCTAssertTrue(app.images["add.photo.0"].exists)
        XCTAssertFalse(app.images["add.photo.1"].exists)
        attach(app, "Capture first side")
        app.buttons["add.back"].tap()
        XCTAssertTrue(app.buttons["album.add"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'coin.'")).firstMatch.exists)
        app.buttons["album.add"].tap()
        XCTAssertTrue(app.images["add.photo.0"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["add.camera"].label, "Снять другую сторону")
        attach(app, "Capture restored first side")
        XCTAssertLessThan(app.staticTexts["add.captureHeading"].frame.minY, app.frame.height * 0.3)
        XCTAssertTrue(app.buttons["add.camera"].isHittable)
        app.buttons["add.retake.0"].tap()
        XCTAssertTrue(app.buttons["fixture.cancel"].waitForExistence(timeout: 5))
        app.buttons["fixture.cancel"].tap()
        XCTAssertTrue(app.images["add.photo.0"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["add.camera"].label, "Снять другую сторону")
        acceptPhoto(app)
        XCTAssertTrue(app.buttons["add.candidate.42"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.images["add.photo.0"].exists); XCTAssertTrue(app.images["add.photo.1"].exists)
        XCTAssertFalse(app.buttons["add.camera"].exists)
        XCTAssertFalse(app.buttons["add.identify"].exists)
        attach(app, "Capture automatic identification")
    }
    func testIdentificationFailureKeepsBothPhotosAndAllowsManualSave() {
        let app = beginCapture(extra: ["-numi-identification-failure"])
        acceptPhoto(app); acceptPhoto(app)
        let retry = app.buttons["add.identify"]
        let failed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND label == %@ AND hittable == true", "Повторить определение"), object: retry)
        XCTAssertEqual(XCTWaiter.wait(for: [failed], timeout: 15), .completed, app.debugDescription)
        XCTAssertTrue(app.images["add.photo.0"].exists); XCTAssertTrue(app.images["add.photo.1"].exists)
        attach(app, "Capture identification failed")
        app.buttons["add.manual"].tap()
        XCTAssertTrue(app.textFields["add.label"].waitForExistence(timeout: 5))
        app.textFields["add.label"].tap(); app.textFields["add.label"].typeText("Моя монета")
        app.buttons["add.save"].tap()
        XCTAssertTrue(app.buttons["coin.saved-first-coin"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["coin.saved-first-coin"].tap()
        XCTAssertTrue(app.staticTexts["Моя монета"].waitForExistence(timeout: 5))
        let photo = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Фото монеты")).firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 5), app.debugDescription)
    }
    private func beginCapture(extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-numi-onboarding-fixture", "-numi-capture-fixture"] + extra
        app.launch(); app.buttons["Добавить монету"].tap()
        XCTAssertTrue(app.buttons["add.camera"].waitForExistence(timeout: 10), app.debugDescription)
        return app
    }
    private func acceptPhoto(_ app: XCUIApplication) {
        XCTAssertTrue(waitUntilHittable(app.buttons["add.camera"]))
        app.buttons["add.camera"].tap()
        XCTAssertTrue(app.buttons["fixture.shutter"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["fixture.shutter"].tap()
        let accept = app.buttons["capture.accept"]
        if !waitUntilHittable(accept, timeout: 4) { dismissKnownPasswordPrompt(app) }
        XCTAssertTrue(waitUntilHittable(accept), app.debugDescription)
        accept.tap()
    }
    private func attach(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
    func testRecoveryRejectsWrongCodeAndOpensAlbumAfterValidCode() {
        let app = XCUIApplication(); app.launchArguments = ["-numi-onboarding-fixture"]; app.launch()
        app.buttons["Уже есть аккаунт? Войти"].tap()
        XCTAssertTrue(app.buttons["auth.forgot"].waitForExistence(timeout: 10))
        app.buttons["auth.forgot"].tap()
        app.textFields["login.email"].tap(); app.textFields["login.email"].typeText("new@example.invalid")
        app.buttons["login.submit"].tap()
        XCTAssertTrue(app.textFields["auth.code"].waitForExistence(timeout: 5))
        app.textFields["auth.code"].tap(); app.textFields["auth.code"].typeText("WRONG")
        app.swipeUp(); app.buttons["login.submit"].tap()
        XCTAssertTrue(app.staticTexts["Код не подошёл или истёк. Запросите новый код."].waitForExistence(timeout: 5), app.debugDescription)
        let code = app.textFields["auth.code"]; code.tap(); code.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 5) + "TEST-CODE-1234")
        app.swipeUp(); app.buttons["login.submit"].tap()
        XCTAssertTrue(app.buttons["album.add"].waitForExistence(timeout: 10), app.debugDescription)
    }
    func testAlbumCardAndOverview() {
        let app = XCUIApplication()
        app.launchArguments = ["-numi-ui-fixture"]
        app.launch()
        XCTAssertTrue(app.textFields["album.search"].waitForExistence(timeout: 15))
        XCTAssertEqual(app.buttons["coin.demo-1"].frame.minY, app.buttons["coin.demo-2"].frame.minY, accuracy: 2)
        let album = XCTAttachment(screenshot: app.screenshot()); album.name = "Album"; album.lifetime = .keepAlways; add(album)
        app.buttons["coin.demo-1"].tap()
        XCTAssertTrue(app.staticTexts["Тираж"].waitForExistence(timeout: 5))
        let card = XCTAttachment(screenshot: app.screenshot()); card.name = "Coin card"; card.lifetime = .keepAlways; add(card)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["tab.overview"].tap()
        XCTAssertTrue(app.staticTexts["Учтено 1 из 2 монет"].waitForExistence(timeout: 5))
        let overview = XCTAttachment(screenshot: app.screenshot()); overview.name = "Overview"; overview.lifetime = .keepAlways; add(overview)
        app.buttons["tab.collection"].tap()
        let search = app.textFields["album.search"]
        search.tap(); search.typeText("no-match")
        XCTAssertTrue(app.staticTexts["Монеты не найдены."].waitForExistence(timeout: 5))
    }
    func testWholeCollectionRevaluationFromOverview() {
        let app = XCUIApplication(); app.launchArguments = ["-numi-ui-fixture"]; app.launch()
        XCTAssertTrue(app.buttons["tab.overview"].waitForExistence(timeout: 10))
        app.buttons["tab.overview"].tap()
        let button = app.buttons["recalculate-collection"]
        XCTAssertTrue(waitUntilHittable(button), app.debugDescription)
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: button)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed)
        button.tap()
        XCTAssertTrue(app.staticTexts["Пересчёт завершён. Обработано монет: 2."].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Недостаточно данных для оценки 1 монет."].exists)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Whole collection revaluation"; attachment.lifetime = .keepAlways; add(attachment)
    }
    func testStoreScreenshots() {
        let app = XCUIApplication()
        app.launchArguments = ["-numi-store-fixture"]
        app.launch()
        XCTAssertTrue(app.buttons["coin.demo-1"].waitForExistence(timeout: 15), app.debugDescription)
        let photo = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Фото монеты")).firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 10), "Фото должны загрузиться до съёмки витрины.")
        let album = XCTAttachment(screenshot: app.screenshot())
        album.name = "Store album"
        album.lifetime = .keepAlways
        add(album)

        app.buttons["coin.demo-1"].tap()
        XCTAssertTrue(app.staticTexts["Металл"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(photo.waitForExistence(timeout: 10), "На карточке должно быть фото монеты.")
        let card = XCTAttachment(screenshot: app.screenshot())
        card.name = "Store coin"
        card.lifetime = .keepAlways
        add(card)

        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["coin.demo-2"].tap()
        XCTAssertTrue(app.staticTexts["1000 шиллингов. Леопард"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(photo.waitForExistence(timeout: 10), "На карточке должно быть фото золотой монеты.")
        let gold = XCTAttachment(screenshot: app.screenshot())
        gold.name = "Store gold coin"
        gold.lifetime = .keepAlways
        add(gold)
    }
    func testGuestCanOpenCatalog() {
        let app = XCUIApplication(); app.launchArguments = ["-numi-onboarding-fixture"]; app.launch()
        app.buttons["Открыть каталог"].tap()
        XCTAssertTrue(app.staticTexts["Россия"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["tab.catalog"].exists)
    }
    func testCatalogDetailAndMarketRetryOnTheSameScreen() {
        let app = XCUIApplication()
        app.launchArguments = ["-numi-ui-fixture", "-numi-catalog-retry"]
        app.launch()
        app.buttons["tab.catalog"].tap()
        let filters = app.buttons["Год и номинал"].firstMatch
        XCTAssertTrue(waitUntilHittable(filters), app.debugDescription)
        filters.tap()
        XCTAssertTrue(app.textFields["Номинал"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == %@", "Найти")).count, 1)
        filters.tap()
        let country = app.staticTexts["Россия"]
        XCTAssertTrue(country.waitForExistence(timeout: 10))
        country.tap()
        let result = app.buttons["catalog.result.42"]
        XCTAssertTrue(result.waitForExistence(timeout: 10))
        result.tap()
        let retry = app.buttons["catalog.retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Не удалось загрузить карточку."].exists)
        XCTAssertFalse(app.descendants(matching: .any)["catalog.loading"].exists)
        retry.tap()
        let market = app.buttons["Оценка и проходы"].firstMatch
        XCTAssertTrue(waitUntilHittable(market), app.debugDescription)
        market.tap()
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Не удалось загрузить проходы."].exists)
        XCTAssertFalse(app.descendants(matching: .any)["catalog.loading"].exists)
        retry.tap()
        XCTAssertTrue(app.staticTexts["Монета на рынке"].waitForExistence(timeout: 10))
        XCTAssertFalse(retry.exists)

        app.terminate()
        app.launchArguments = ["-numi-ui-fixture", "-numi-quality-required", "-numi-catalog-retry"]
        app.launch()
        let coin = app.buttons["coin.demo-1"]
        XCTAssertTrue(coin.waitForExistence(timeout: 10))
        coin.tap()
        let linkedCatalog = app.buttons["coin.catalog"]
        for _ in 0..<4 where !linkedCatalog.isHittable { app.swipeUp() }
        XCTAssertTrue(waitUntilHittable(linkedCatalog), app.debugDescription)
        linkedCatalog.tap()
        let linkedRetry = app.buttons["catalog.linked.retry"]
        XCTAssertTrue(linkedRetry.waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any)["catalog.linked.loading"].exists)
        linkedRetry.tap()
        XCTAssertTrue(app.staticTexts["Выпуск"].waitForExistence(timeout: 10))
        XCTAssertFalse(linkedRetry.exists)
    }
    func testAccountDeletionShowsConsequencesBeforeConfirmation() {
        let app = XCUIApplication()
        app.launchArguments = ["-numi-ui-fixture", "-numi-deletion-warning"]
        app.launch()
        app.buttons["tab.profile"].tap()
        let data = app.buttons["Данные коллекции"].firstMatch
        XCTAssertTrue(waitUntilHittable(data), app.debugDescription)
        data.tap()
        let delete = app.buttons["Удалить аккаунт"].firstMatch
        XCTAssertTrue(waitUntilHittable(delete), app.debugDescription)
        delete.tap()
        let warning = app.staticTexts["profile.delete.consequences"]
        XCTAssertTrue(warning.waitForExistence(timeout: 5))
        XCTAssertTrue(warning.label.contains("7 дней"))
        XCTAssertTrue(warning.label.contains("коллекции и фотографий"))
        let confirm = app.buttons["profile.data.confirm"]
        XCTAssertFalse(confirm.isEnabled)
        let password = app.secureTextFields["Пароль"]
        password.tap()
        password.typeText("wrong-password")
        XCTAssertTrue(waitUntilHittable(confirm), app.debugDescription)
        confirm.tap()
        XCTAssertTrue(app.staticTexts["Неверный пароль."].waitForExistence(timeout: 5))
        app.buttons["Закрыть"].tap()
        XCTAssertTrue(app.staticTexts["Профиль"].exists)
    }
    func testCatalogStaysAtTopAcrossDirectoryResultsAndDetail() {
        let app = XCUIApplication(); app.launchArguments = ["-numi-ui-fixture"]; app.launch()
        app.buttons["tab.catalog"].tap()
        let header = app.staticTexts["catalog.header"]
        XCTAssertTrue(header.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertLessThan(header.frame.minY, app.frame.height * 0.2)

        let country = app.staticTexts["Россия"]
        XCTAssertTrue(country.waitForExistence(timeout: 10), app.debugDescription)
        country.tap()
        let result = app.buttons["catalog.result.42"]
        XCTAssertTrue(result.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertLessThan(header.frame.minY, app.frame.height * 0.2)

        result.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let detailHeader = app.staticTexts["catalog.detail.header"]
        XCTAssertTrue(detailHeader.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertLessThan(detailHeader.frame.minY, app.frame.height * 0.2)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Catalog detail layout"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
