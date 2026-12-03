import XCTest
/// Agent accounts on the phone: the list, and a sign-in started and
/// cancelled on a folder that is already signed out (2026-12-03).
final class AgentAccountsProbe: XCTestCase {
    func testAgentAccounts() throws {
        let env = ProcessInfo.processInfo.environment
        let cookie = env["HOP_DEV_COOKIE"] ?? ""
        #if targetEnvironment(simulator)
        try XCTSkipUnless(!cookie.isEmpty)
        #endif
        let out = env["HOP_ROTATE_OUT"] ?? NSTemporaryDirectory()
        let app = XCUIApplication()
        if !cookie.isEmpty { app.launchEnvironment["HOP_DEV_COOKIE"] = cookie }
        app.launchEnvironment["HOP_DEV_SHEET"] = "accounts"
        app.launch()
        func shot(_ n: String) {
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: out + "/acct-\(n).png"))
        }
        XCTAssertTrue(app.staticTexts["accounts progress"].waitForExistence(timeout: 30))
        sleep(2); shot("list")
        guard let target = env["HOP_PROBE_SIGNIN"], !target.isEmpty else { return }
        let button = app.buttons["sign in \(target)"]
        for _ in 0..<8 where !button.isHittable { app.swipeUp() }
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        button.tap()
        // A folder whose login is still good finishes on its own; one that
        // needs the browser shows its link and the code box.
        let open = app.buttons["open sign-in page"]
        let done = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Signed in as'")).firstMatch
        let deadline = Date().addingTimeInterval(40)
        while Date() < deadline && !open.exists && !done.exists { sleep(1) }
        sleep(1); shot("signing-in")
        if done.exists { return }
        XCTAssertTrue(open.exists)
        XCTAssertTrue(app.textFields["sign-in code"].exists)
        app.buttons["Cancel sign-in"].tap()
        sleep(3); shot("cancelled")
        XCTAssertTrue(app.staticTexts["Cancelled"].waitForExistence(timeout: 10))
    }
}
