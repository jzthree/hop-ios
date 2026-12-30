import XCTest

/// Search on the session wall: the first result must sit just under the
/// search field, never below a blank (Jian, Dec 30: "search often show large
/// blank space before any result"). Runs against the live hop, read-only:
/// it only types into the search field.
final class SearchProbe: XCTestCase {
    private var out: String { ProcessInfo.processInfo.environment["HOP_ROTATE_OUT"] ?? NSTemporaryDirectory() }
    private func shot(_ n: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: out + "/search-\(n).png"))
    }
    private var query: String { ProcessInfo.processInfo.environment["HOP_SEARCH_QUERY"] ?? "hop" }
    /// A word that names no session but is on some session's screen, so only
    /// "Found in output" answers it.
    private var outputQuery: String { ProcessInfo.processInfo.environment["HOP_SEARCH_OUTPUT_QUERY"] ?? "worked" }

    private func launch(tiles: Bool, grouped: Bool) throws -> XCUIApplication {
        let cookie = ProcessInfo.processInfo.environment["HOP_DEV_COOKIE"] ?? ""
        try XCTSkipUnless(!cookie.isEmpty)
        let app = XCUIApplication()
        app.launchEnvironment["HOP_DEV_COOKIE"] = cookie
        if tiles { app.launchEnvironment["HOP_DEV_TILES"] = "1" }
        app.launchArguments += ["-groupMode", grouped ? "used" : "recent", "-hop-ui-testing"]
        app.launch()
        return app
    }

    /// Points between the bottom of the search field and the top of the
    /// first session on screen; nil when no session is on screen at all.
    /// Every element with one of these id prefixes, from one snapshot of
    /// the app, so rows scrolling away mid-read can't fail the query.
    private func frames(_ app: XCUIApplication, _ prefixes: [String]) -> [(id: String, frame: CGRect)] {
        guard let root = try? app.snapshot() else { return [] }
        var out: [(String, CGRect)] = []
        func walk(_ e: XCUIElementSnapshot) {
            if prefixes.contains(where: { e.identifier.hasPrefix($0) }) { out.append((e.identifier, e.frame)) }
            e.children.forEach(walk)
        }
        walk(root)
        return out
    }

    private func gap(_ app: XCUIApplication, _ field: XCUIElement) -> CGFloat? {
        let fieldBottom = field.frame.maxY
        let screen = app.windows.firstMatch.frame
        let tops = frames(app, ["session ", "match "]).map(\.frame)
            .filter { !$0.isEmpty && $0.maxY > fieldBottom && $0.minY < screen.maxY }
            .map(\.minY)
        return tops.min().map { $0 - fieldBottom }
    }

    /// The sessions now on screen under the search field.
    private func onScreen(_ app: XCUIApplication, _ field: XCUIElement) -> Set<String> {
        let fieldBottom = field.frame.maxY, screen = app.windows.firstMatch.frame
        return Set(frames(app, ["session "])
            .filter { !$0.frame.isEmpty && $0.frame.maxY > fieldBottom && $0.frame.minY < screen.maxY }
            .map(\.id))
    }

    /// The first result must be on the first screen, within `limit` of the
    /// field (room for a section header); waits for late results.
    private func assertResultsAtTop(_ app: XCUIApplication, _ field: XCUIElement, _ what: String,
                                    limit: CGFloat = 100, file: StaticString = #filePath, line: UInt = #line) {
        var last: CGFloat?
        for _ in 0..<12 {
            last = gap(app, field)
            if let g = last, g <= limit { return }
            usleep(500_000)
        }
        shot("fail-\(what)")
        XCTFail("\(what): first result is \(last.map { "\(Int($0)) pt below the search field" } ?? "not on the screen")",
                file: file, line: line)
    }

    private func run(tiles: Bool, grouped: Bool, swipes: Int, tag: String, query: String? = nil, slow: Bool = false) throws {
        let query = query ?? self.query
        let app = try launch(tiles: tiles, grouped: grouped)
        let field = app.textFields["Search sessions by name"]
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        sleep(6)
        for _ in 0..<swipes { app.swipeUp(velocity: .fast) }
        sleep(1)
        shot("\(tag)-0-scrolled")
        let wallBefore = onScreen(app, field)
        field.tap()
        // Fast typing, one letter at a time, checked after each.
        var seen: [String] = []
        for (i, ch) in query.enumerated() {
            field.typeText(String(ch))
            // Where the first result is right away: a blank that clears in a
            // second or two is still what a person sees.
            seen.append("\(ch):" + (gap(app, field).map { "\(Int($0))" } ?? "none"))
            if slow { usleep(900_000) }
            if i == query.count - 1 { sleep(2) }
        }
        print("SEARCHGAP \(tag): \(seen.joined(separator: " "))")
        shot("\(tag)-1-typed")
        assertResultsAtTop(app, field, "\(tag) typed")
        // Deleting a letter widens the results; still at the top.
        field.typeText(XCUIKeyboardKey.delete.rawValue)
        assertResultsAtTop(app, field, "\(tag) one letter deleted")
        field.typeText(String(query.last!))
        // Results that come late ("Found in output") must not push it down.
        sleep(4)
        assertResultsAtTop(app, field, "\(tag) after late results")
        // Keyboard down by a drag, then up again.
        app.swipeDown()
        sleep(1)
        assertResultsAtTop(app, field, "\(tag) keyboard down")
        shot("\(tag)-2-keyboard-down")
        // Cleared: the wall is back, with sessions on screen.
        field.tap()
        app.buttons["Clear search"].tap()
        sleep(2)
        shot("\(tag)-3-cleared")
        // Cleared: the wall is back where it was, not at the top.
        if !wallBefore.isEmpty {
            let after = onScreen(app, field)
            XCTAssertFalse(after.isDisjoint(with: wallBefore),
                           "\(tag): after clearing, the wall shows \(after.sorted()) instead of where it was (\(wallBefore.sorted()))")
        }
    }

    func testTilesGroupedScrolledFarDown() throws { try run(tiles: true, grouped: true, swipes: 8, tag: "tiles-grouped-far") }
    func testTilesGroupedFromTheTop() throws { try run(tiles: true, grouped: true, swipes: 0, tag: "tiles-grouped-top") }
    func testTilesUngroupedScrolled() throws { try run(tiles: true, grouped: false, swipes: 4, tag: "tiles-flat") }
    func testOnlyOutputMatchesTilesScrolled() throws { try run(tiles: true, grouped: true, swipes: 8, tag: "output-tiles", query: outputQuery) }
    func testOnlyOutputMatchesTilesFlat() throws { try run(tiles: true, grouped: false, swipes: 8, tag: "output-flat", query: outputQuery) }
    func testTilesFromTheBottomTypedSlowly() throws { try run(tiles: true, grouped: true, swipes: 30, tag: "bottom-slow", slow: true) }
    func testTilesFlatFromTheBottomTypedSlowly() throws { try run(tiles: true, grouped: false, swipes: 30, tag: "bottom-flat-slow", slow: true) }
    func testListGroupedScrolled() throws { try run(tiles: false, grouped: true, swipes: 6, tag: "list-grouped") }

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
        field.typeText(query)
        sleep(3)
        shot("v1-typed")
    }
}
