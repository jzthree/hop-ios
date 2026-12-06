import XCTest
/// The viewer's Refresh (2026-12-06, "need refresh button too for hop view").
final class RefreshProbe: XCTestCase {
    private var out: String { ProcessInfo.processInfo.environment["HOP_ROTATE_OUT"] ?? NSTemporaryDirectory() }
    private func shot(_ n: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: out + "/refresh-\(n).png"))
    }
    private func launch(sheet: String? = nil) throws -> XCUIApplication {
        let cookie = ProcessInfo.processInfo.environment["HOP_DEV_COOKIE"] ?? ""
        try XCTSkipUnless(!cookie.isEmpty)
        let app = XCUIApplication()
        app.launchEnvironment["HOP_DEV_COOKIE"] = cookie
        if let sheet { app.launchEnvironment["HOP_DEV_SHEET"] = sheet }
        app.launch()
        return app
    }

    /// A stored result rewritten on the host shows its new text after a tap.
    /// The driver rewrites the file ("Version ONE" → "Version TWO") partway.
    func testRefreshFetchesTheResultAgain() throws {
        let app = try launch(sheet: "views")
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        field.tap(); field.typeText("Refresh probe"); sleep(1)
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Refresh probe'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        card.tap()
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.staticTexts["Version ONE"].waitForExistence(timeout: 15))
        shot("1-one")
        let refresh = app.buttons["refresh view"]
        XCTAssertTrue(refresh.exists)
        var two = false
        for _ in 0..<20 where !two {
            sleep(4)
            refresh.tap()
            two = web.staticTexts["Version TWO"].waitForExistence(timeout: 4)
        }
        shot("2-two")
        XCTAssertTrue(two, "Refresh never showed the rewritten file")
    }

    /// On a live server, Refresh reloads the page you followed a link to —
    /// it does not throw you back to where the app started.
    func testRefreshKeepsTheFollowedPage() throws {
        let app = try launch()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'app '")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        let web = app.webViews.firstMatch
        // The wiki reopens where it was left: the home page offers "site
        // map", the site map offers "Home". Either is a link to follow.
        let link = web.links.matching(NSPredicate(format: "label CONTAINS[c] 'site map' OR label ==[c] 'Home'")).firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 15))
        link.tap()
        sleep(4)
        let back = app.buttons["page back"]
        XCTAssertTrue(back.isEnabled)
        app.buttons["refresh view"].tap()
        sleep(5); shot("3-followed-refreshed")
        XCTAssertTrue(back.isEnabled, "Refresh lost the page's history")
    }
}
