import XCTest
/// A pinned app (hop pin — the lab wiki) is a row on the wall and in the
/// drawer, and a tap opens its page (2026-11-29).
final class PinnedAppProbe: XCTestCase {
    func testOpenPinnedApp() throws {
        let cookie = ProcessInfo.processInfo.environment["HOP_DEV_COOKIE"] ?? ""
        #if targetEnvironment(simulator)
        try XCTSkipUnless(!cookie.isEmpty)
        #endif
        let out = ProcessInfo.processInfo.environment["HOP_ROTATE_OUT"] ?? NSTemporaryDirectory()
        let app = XCUIApplication()
        if !cookie.isEmpty { app.launchEnvironment["HOP_DEV_COOKIE"] = cookie }
        app.launch()
        sleep(6)
        func shot(_ n: String) {
            let s = XCUIScreen.main.screenshot()
            try? s.pngRepresentation.write(to: URL(fileURLWithPath: out + "/pin-\(n).png"))
        }
        shot("wall")
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'app '")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        sleep(6); shot("open")
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 10))
        // Back/forward: off on arrival, back lights after following a link.
        let back = app.buttons["page back"], fwd = app.buttons["page forward"]
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        XCTAssertFalse(back.isEnabled)
        XCTAssertFalse(fwd.isEnabled)
        let link = app.webViews.firstMatch.links.matching(NSPredicate(format: "label CONTAINS[c] 'site map'")).firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 10))
        link.tap()
        sleep(4); shot("followed")
        XCTAssertTrue(back.isEnabled)
        back.tap()
        sleep(4); shot("back")
        XCTAssertTrue(fwd.isEnabled)
        fwd.tap()
        sleep(3); shot("forward")
        try? app.debugDescription.write(toFile: out + "/pin-tree.txt", atomically: true, encoding: .utf8)
    }
}
