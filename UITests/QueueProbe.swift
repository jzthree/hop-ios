import XCTest
/// The queue card, on a real session's queue (buttons inert in the dev sheet).
final class QueueProbe: XCTestCase {
    func testQueueCard() throws {
        let env = ProcessInfo.processInfo.environment
        let cookie = env["HOP_DEV_COOKIE"] ?? ""
        try XCTSkipUnless(!cookie.isEmpty)
        let out = env["HOP_ROTATE_OUT"] ?? NSTemporaryDirectory()
        let app = XCUIApplication()
        app.launchEnvironment["HOP_DEV_COOKIE"] = cookie
        app.launchEnvironment["HOP_DEV_SHEET"] = "queue"
        app.launchArguments += ["-hop-ui-testing"]
        app.launch()
        let chip = app.buttons["queue chip"]
        XCTAssertTrue(chip.waitForExistence(timeout: 40))
        sleep(1)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: out + "/queue-0-folded.png"))
        chip.tap(); sleep(1)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: out + "/queue-1-open.png"))
    }
}
