import XCTest
/// Jian: "the press and select is hard to use for some reason". The two
/// things a finger does after the hold, in a plain shell with scrollback:
/// hold-and-drag in ONE motion (iOS text everywhere extends the selection
/// as you drag), and hold, lift, then drag the end handle. Each copies and
/// prints what it got; the asserts say what a person expects.
final class SelectDragProbe: XCTestCase {
    private let marker = "/tmp/hop-probe-seldrag.txt"
    private let copied = "/tmp/hop-probe-seldrag-copy.txt"

    private func post(_ path: String, _ body: [String: Any], _ cookie: String) -> Bool {
        var req = URLRequest(url: URL(string: "https://hop.zhoulab.io/\(path)")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("tunnel_session=\(cookie)", forHTTPHeaderField: "Cookie")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        var ok = false
        let sem = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: req) { _, r, _ in
            ok = (r as? HTTPURLResponse)?.statusCode == 200; sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 10)
        return ok
    }

    private func trace() -> String { (try? String(contentsOfFile: marker, encoding: .utf8)) ?? "" }

    /// A scratch shell full of short numbered words, keyboard down.
    private func openShell(_ scratch: String) throws -> XCUIApplication {
        let cookie = ProcessInfo.processInfo.environment["HOP_DEV_COOKIE"] ?? ""
        try XCTSkipUnless(!cookie.isEmpty)
        _ = post("api/sessions/delete", ["name": scratch], cookie)
        sleep(1)
        XCTAssertTrue(post("api/sessions", ["name": scratch, "type": "terminal"], cookie))
        addTeardownBlock { [self] in _ = post("api/sessions/delete", ["name": scratch], cookie) }
        try? FileManager.default.removeItem(atPath: marker)
        try? FileManager.default.removeItem(atPath: copied)
        let app = XCUIApplication()
        app.launchEnvironment["HOP_DEV_COOKIE"] = cookie
        app.launchArguments += ["-hop-ui-testing"]
        app.launchEnvironment["HOP_DEV_OPEN"] = scratch
        app.launchEnvironment["HOP_DEV_SCOPE"] = "all"
        app.launchEnvironment["HOP_SELECT_MARKER"] = marker
        app.launchEnvironment["HOP_COPY_MARKER"] = copied
        app.launch()
        XCTAssertTrue(app.buttons["escape"].waitForExistence(timeout: 25))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
        sleep(1)
        app.typeText("clear; for i in $(seq 10 69); do echo word$i alpha beta; done\n")
        sleep(2)
        app.buttons["hide keyboard"].firstMatch.tap()
        sleep(2)
        return app
    }

    private func copyNow(_ app: XCUIApplication, _ label: String) -> String {
        let copy = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Copy")).firstMatch
        let shown = copy.waitForExistence(timeout: 5)
        try? XCUIScreen.main.screenshot().pngRepresentation
            .write(to: URL(fileURLWithPath: "/tmp/hop-probe-seldrag-\(label).png"))
        if shown { copy.tap(); sleep(1) }
        let text = (try? String(contentsOfFile: copied, encoding: .utf8)) ?? "<nothing copied>"
        print("PROBE-TRACE \(label):\n" + trace())
        print("COPIED \(label): \(text.debugDescription)")
        return text
    }

    /// The cell size the hold reported (`hold-cell … cell=WxH`).
    private func cellSize() -> CGSize? {
        guard let r = trace().range(of: #"cell=([0-9.]+)x([0-9.]+)"#, options: .regularExpression) else { return nil }
        let parts = trace()[r].dropFirst(5).split(separator: "x").compactMap { Double($0) }
        return parts.count == 2 ? CGSize(width: parts[0], height: parts[1]) : nil
    }

    /// Hold on a word and, without lifting, drag three rows down.
    func testHoldThenDragSelectsARange() throws {
        let app = try openShell("SelDragProbeA")
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.40))
        from.press(forDuration: 0.7, thenDragTo: from.withOffset(CGVector(dx: 60, dy: 50)),
                   withVelocity: 120, thenHoldForDuration: 0.3)
        XCTAssertFalse(app.keys["e"].exists, "the hold raised the keyboard")
        let text = copyNow(app, "holddrag")
        XCTAssertTrue(text.hasPrefix("word"), "hold-then-drag lost the held word: \(text.debugDescription)")
        XCTAssertTrue(text.contains("\n"), "hold-then-drag copied \(text.debugDescription): one word, not a range")
    }

    /// Hold on a word, lift, then drag the END handle three rows down.
    func testEndHandleDragExtends() throws {
        let app = try openShell("SelDragProbeB")
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.40))
        from.press(forDuration: 0.7)
        sleep(1)
        guard let cell = cellSize() else { return XCTFail("no hold-cell trace:\n" + trace()) }
        // The word under the finger is "wordNN" (6 cells) starting at col 0:
        // the end handle sits at its right edge, on the same row.
        let pressX = 0.04 * app.frame.width
        let col0 = floor(pressX / cell.width)
        let endX = (6 - col0) * cell.width - (pressX - col0 * cell.width)
        let handle = from.withOffset(CGVector(dx: endX - 2, dy: 0))
        handle.press(forDuration: 0.05, thenDragTo: handle.withOffset(CGVector(dx: 0, dy: cell.height * 3)),
                     withVelocity: 100, thenHoldForDuration: 0.3)
        XCTAssertFalse(app.keys["e"].exists, "the hold raised the keyboard")
        let text = copyNow(app, "handle")
        XCTAssertTrue(text.hasPrefix("word"), "handle drag lost the start: \(text.debugDescription)")
        XCTAssertEqual(text.components(separatedBy: "\n").count, 4, "handle drag copied \(text.debugDescription)")
        // Done selecting: a tap on the terminal is "give me the keyboard".
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)).tap()
        XCTAssertTrue(app.keys["e"].waitForExistence(timeout: 5), "a tap after selecting did not bring the keyboard back")
    }
}
