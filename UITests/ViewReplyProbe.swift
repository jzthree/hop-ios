import XCTest
/// hop's Reply button on an HTML view (hop2 ed02f16): present, clear of the
/// bars, and its box above the keyboard. Nothing is sent.
final class ViewReplyProbe: XCTestCase {
    func testReplyButton() throws {
        let env = ProcessInfo.processInfo.environment
        let cookie = env["HOP_DEV_COOKIE"] ?? ""
        try XCTSkipUnless(!cookie.isEmpty)
        let out = env["HOP_ROTATE_OUT"] ?? NSTemporaryDirectory()
        let title = env["HOP_PROBE_TITLE"] ?? "Fiber-seq gain"
        let app = XCUIApplication()
        app.launchEnvironment["HOP_DEV_COOKIE"] = cookie
        app.launchEnvironment["HOP_DEV_SHEET"] = "views"
        app.launch()
        func shot(_ n: String) {
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: out + "/reply-\(n).png"))
        }
        let field = app.searchFields.firstMatch
        if field.waitForExistence(timeout: 20) { field.tap(); field.typeText(title); sleep(1) }
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 15))
        card.tap()
        sleep(8)
        shot("0-page")
        let web = app.webViews.firstMatch
        let reply = web.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'reply'")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 10), "no Reply button in the page")
        reply.tap(); sleep(2)
        shot("1-open")
        let box = web.textViews.firstMatch.exists ? web.textViews.firstMatch : web.textFields.firstMatch
        if box.exists { box.tap(); sleep(2); shot("2-keyboard") }
        try? app.debugDescription.write(toFile: out + "/reply-tree.txt", atomically: true, encoding: .utf8)
    }
}
