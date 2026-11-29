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
        let close = app.buttons.matching(NSPredicate(format: "label == 'Close' OR label == 'Done'")).firstMatch
        if close.exists { close.tap() } else { app.swipeDown() }
        sleep(2)
        // From inside a terminal, through the drawer.
        let session = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'session '")).firstMatch
        if session.exists {
            session.tap(); sleep(3)
            let back = app.buttons["Back to sessions"]
            _ = back
            app.swipeRight()  // opens the drawer from the left edge in a terminal
        }
        try? app.debugDescription.write(toFile: out + "/pin-tree.txt", atomically: true, encoding: .utf8)
    }
}
