import XCTest
/// Usage, as the Mac's ⌘⇧U: the wall's pies, Limits and Tokens.
final class UsageProbe: XCTestCase {
    private var out: String { ProcessInfo.processInfo.environment["HOP_ROTATE_OUT"] ?? NSTemporaryDirectory() }
    private func shot(_ n: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: out + "/usage-\(n).png"))
    }

    func testUsage() throws {
        let cookie = ProcessInfo.processInfo.environment["HOP_DEV_COOKIE"] ?? ""
        try XCTSkipUnless(!cookie.isEmpty)
        let app = XCUIApplication()
        app.launchEnvironment["HOP_DEV_COOKIE"] = cookie
        app.launchArguments += ["-hop-ui-testing"]
        app.launch()
        let glance = app.buttons["usage glance"]
        XCTAssertTrue(glance.waitForExistence(timeout: 40))
        shot("0-wall")
        glance.tap()
        sleep(4)
        shot("1-limits")
        app.buttons["Tokens"].tap()
        sleep(8)
        shot("2-tokens")
    }
}
