import XCTest
/// hop's walls on a page with scripts (hop2 db333fb, X-Hop-Page: 2), on a
/// throwaway view from a scratch session ("Wall test (scratch)").
final class WallProbe: XCTestCase {
    func testWalledPage() throws {
        let env = ProcessInfo.processInfo.environment
        let cookie = env["HOP_DEV_COOKIE"] ?? ""
        try XCTSkipUnless(!cookie.isEmpty)
        let out = env["HOP_ROTATE_OUT"] ?? NSTemporaryDirectory()
        let app = XCUIApplication()
        app.launchEnvironment["HOP_DEV_COOKIE"] = cookie
        app.launchEnvironment["HOP_DEV_SHEET"] = "views"
        if let m = env["HOP_KBLOG_MARKER"] { app.launchEnvironment["HOP_KBLOG_MARKER"] = m }
        app.launch()
        func shot(_ n: String) {
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: out + "/wall-\(n).png"))
        }
        func tree(_ n: String) {
            try? app.webViews.firstMatch.debugDescription.write(toFile: out + "/wall-\(n).txt", atomically: true, encoding: .utf8)
        }
        let field = app.searchFields.firstMatch
        if field.waitForExistence(timeout: 20) { field.tap(); field.typeText("Wall test"); sleep(1) }
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Wall test (scratch)")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 15))
        card.tap()
        let web = app.webViews.firstMatch
        _ = web.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'fetch:'")).firstMatch.waitForExistence(timeout: 25)
        sleep(3)
        shot("0-open"); tree("0-open")
        // data-hop-save: choose gamma.
        let pick = web.buttons.matching(NSPredicate(format: "label CONTAINS 'alpha' OR value CONTAINS 'alpha'")).firstMatch
        if pick.exists {
            pick.tap(); sleep(1)
            let g = app.buttons["gamma"].exists ? app.buttons["gamma"] : app.staticTexts["gamma"]
            if g.exists { g.tap() } else if app.pickerWheels.firstMatch.exists { app.pickerWheels.firstMatch.adjust(toPickerWheelValue: "gamma"); app.buttons["Done"].tap() }
            sleep(2)
        }
        shot("1-picked")
        // data-hop-send: the button asks first.
        let send = web.buttons["Send ping"]
        if send.exists { send.tap(); sleep(2) }
        shot("2-send"); tree("2-send")
        try? app.debugDescription.write(toFile: out + "/wall-2-app.txt", atomically: true, encoding: .utf8)
        // Dismiss whatever asked (Cancel / Escape) before going on.
        let dont = web.buttons["Don't send"]
        if dont.exists { dont.tap(); sleep(1) }
        shot("2b-declined")
        // A link to another view, before any zoom.
        let link = web.links["Link to other view"]
        if link.exists {
            link.tap()
            _ = web.staticTexts["Other view reached"].waitForExistence(timeout: 30)
            sleep(1)
        }
        shot("2c-link"); tree("2c-link")
        app.buttons["Back"].firstMatch.tap(); sleep(2)
        if card.waitForExistence(timeout: 5) {
            card.tap()
            _ = web.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'fetch:'")).firstMatch.waitForExistence(timeout: 30)
            sleep(2)
        }
        // Scroll and zoom.
        web.swipeUp(); sleep(1); shot("3-scrolled")
        web.swipeDown(); sleep(1)
        web.pinch(withScale: 2.0, velocity: 1.5); sleep(1); shot("4-zoomed")
        web.pinch(withScale: 0.5, velocity: -1.5); sleep(1)
        // Reopen: did the choice stay?
        app.buttons["Back"].firstMatch.tap(); sleep(2)
        if card.waitForExistence(timeout: 5) {
            card.tap()
            _ = web.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'fetch:'")).firstMatch.waitForExistence(timeout: 30)
            sleep(2)
        }
        shot("6-reopened"); tree("6-reopened")
    }
}
