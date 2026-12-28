import XCTest

final class CatalogIssuePhotoUITests: XCTestCase {
    func testIssueGalleryShowsTheSelectedSidesAndSources() throws {
        let bundle = Bundle(for: CatalogIssuePhotoUITests.self)
        let directory = try XCTUnwrap(bundle.url(forResource: "Fixtures", withExtension: nil))
            .appendingPathComponent("issue-photos")
        let data = try Data(contentsOf: directory.appendingPathComponent("44215.json"))
        let detail = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let issues = try XCTUnwrap(detail["issues"] as? [[String: Any]])
        let app = XCUIApplication()
        app.launchArguments = ["-numi-onboarding-fixture"]
        var environment = ["NUMI_ISSUE_DETAIL": String(decoding: data, as: UTF8.self)]
        for issue in issues {
            let id = try XCTUnwrap(issue["id"] as? NSNumber)
            for photo in issue["photoCandidates"] as? [[String: Any]] ?? [] {
                let side = try XCTUnwrap(photo["side"] as? String)
                let path = try XCTUnwrap(photo["url"] as? String)
                let key = try XCTUnwrap(path.split(separator: "/").last)
                let bytes = try Data(contentsOf: directory.appendingPathComponent("\(id.int64Value)-\(side).jpg"))
                environment["NUMI_ISSUE_PHOTO_" + String(key)] = bytes.base64EncodedString()
            }
        }
        app.launchEnvironment = environment
        app.launch()
        app.buttons["Открыть каталог"].tap()
        XCTAssertTrue(app.staticTexts["Россия"].waitForExistence(timeout: 10), app.debugDescription)
        app.staticTexts["Россия"].tap()
        XCTAssertTrue(app.buttons["catalog.result.44215"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["catalog.result.44215"].tap()
        let selector = app.buttons["catalog.issues"]
        XCTAssertTrue(selector.waitForExistence(timeout: 10), app.debugDescription)
        func choose(_ id: String) {
            for _ in 0..<4 { if selector.isHittable { break }; app.swipeDown() }
            XCTAssertTrue(selector.isHittable, app.debugDescription)
            selector.tap()
            let option = app.buttons["catalog.issue." + id]
            for _ in 0..<4 { if option.isHittable { break }; app.swipeUp() }
            XCTAssertTrue(option.isHittable, app.debugDescription)
            option.tap()
            for _ in 0..<3 { if selector.isHittable { break }; app.swipeDown() }
        }
        func source(_ ordinal: Int) -> XCUIElement {
            app.descendants(matching: .any)["catalog.source.\(ordinal)"].firstMatch
        }
        func verify(_ ordinal: Int, id: Int) {
            XCTAssertTrue(app.buttons["catalog.photo.reverse"].waitForExistence(timeout: 15), app.debugDescription)
            XCTAssertTrue(app.buttons["catalog.photo.obverse"].waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(source(ordinal).waitForExistence(timeout: 10), app.debugDescription)
            attach(app, "issue-\(id)")
        }
        choose("297212"); verify(53, id: 297212)
        app.buttons["catalog.photo.reverse"].tap()
        XCTAssertTrue(app.buttons["catalog.photo.close"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["capture.preview"].firstMatch.exists)
        app.buttons["catalog.photo.close"].tap()
        choose("297213"); verify(54, id: 297213)
        XCTAssertFalse(source(53).exists)
        choose("297214")
        XCTAssertTrue(app.staticTexts["catalog.issue.noPhotos"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["catalog.photo.reverse"].exists)
        XCTAssertFalse(source(54).exists)
        attach(app, "issue-297214")
        choose("297215")
        XCTAssertTrue(app.staticTexts["catalog.issue.noPhotos"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["catalog.photo.obverse"].exists)
        choose("all")
        XCTAssertTrue(app.buttons["catalog.photo.reverse"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["catalog.photo.obverse"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["catalog.source.https://coinsmoscow.ru/ru__product__catalogimp/#page=247&row=53"].firstMatch.waitForExistence(timeout: 5))
        attach(app, "issue-all")
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}
