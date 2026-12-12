import XCTest
/// The wall's search: the first result must be on the first screen (Jian,
/// 2026-12-11: "search seems bugged as first result is shown more than one
/// screen below").
final class SearchProbe: XCTestCase {
    private var out: String { ProcessInfo.processInfo.environment["HOP_ROTATE_OUT"] ?? NSTemporaryDirectory() }
    private func shot(_ n: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: out + "/search-\(n).png"))
    }

    func testFirstResultOnFirstScreen() throws {
        let cookie = ProcessInfo.processInfo.environment["HOP_DEV_COOKIE"] ?? ""
        try XCTSkipUnless(!cookie.isEmpty)
        let app = XCUIApplication()
        app.launchEnvironment["HOP_DEV_COOKIE"] = cookie
        // Jian's phone: the tile wall, grouped by most used.
        app.launchEnvironment["HOP_DEV_TILES"] = "1"
        app.launchArguments += ["-groupMode", "used", "-hop-ui-testing"]
        app.launch()
        let field = app.textFields["Search sessions by name"]
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        sleep(6)
        shot("0-wall")
        // Scrolled down the wall first — past the briefing, into the tiles.
        let swipes = Int(ProcessInfo.processInfo.environment["HOP_SEARCH_SWIPES"] ?? "3") ?? 3
        for _ in 0..<swipes { app.swipeUp(); sleep(1) }
        shot("0b-scrolled")
        let query = ProcessInfo.processInfo.environment["HOP_SEARCH_QUERY"] ?? "hop"
        field.tap()
        field.typeText(query)
        sleep(5)
        shot("1-typed")
        // What a phone user sees next: the keyboard dismissed by a drag.
        app.swipeDown()
        sleep(2)
        shot("2-after-swipe")
    }

    /// The Views gallery's search, scrolled first and from the top.
    func testViewsSearch() throws {
        let cookie = ProcessInfo.processInfo.environment["HOP_DEV_COOKIE"] ?? ""
        try XCTSkipUnless(!cookie.isEmpty)
        let app = XCUIApplication()
        app.launchEnvironment["HOP_DEV_COOKIE"] = cookie
        app.launchEnvironment["HOP_DEV_SHEET"] = "views"
        app.launchArguments += ["-hop-ui-testing"]
        app.launch()
        sleep(8)
        shot("v0-views")
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        field.tap()
        field.typeText(ProcessInfo.processInfo.environment["HOP_SEARCH_QUERY"] ?? "hop")
        sleep(3)
        shot("v1-typed")
    }
}
