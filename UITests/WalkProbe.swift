import XCTest
/// Taps on a Claude-shaped screen (Jian, 2026-12-11: "i seem to trigger
/// inadverdently a lot of up arrows which show historical commands").
/// The driver runs a fake composer in session `walk-probe` that logs every
/// byte it receives (`hopa term new walk-probe`, then in it
/// `python3 tools/fake-composer.py <log>`); the test taps the output above the composer, then the
/// composer itself, and the driver reads the log: no ↑ for the first tap,
/// a walk for the second.
final class WalkProbe: XCTestCase {
    private var out: String { ProcessInfo.processInfo.environment["HOP_ROTATE_OUT"] ?? NSTemporaryDirectory() }
    private func shot(_ n: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: out + "/walk-\(n).png"))
    }
    private func mark(_ s: String) {
        let p = out + "/walk-marks.txt"
        if !FileManager.default.fileExists(atPath: p) { FileManager.default.createFile(atPath: p, contents: nil) }
        if let fh = FileHandle(forWritingAtPath: p) {
            fh.seekToEndOfFile(); fh.write(Data("\(Date().timeIntervalSince1970) \(s)\n".utf8)); try? fh.close()
        }
    }

    func testTapAboveTheComposerSendsNoArrows() throws {
        let cookie = ProcessInfo.processInfo.environment["HOP_DEV_COOKIE"] ?? ""
        try XCTSkipUnless(!cookie.isEmpty)
        let app = XCUIApplication()
        app.launchEnvironment["HOP_DEV_COOKIE"] = cookie
        app.launchEnvironment["HOP_DEV_OPEN"] = "walk-probe"
        app.launchEnvironment["HOP_DEV_SCOPE"] = "all"
        app.launchEnvironment["HOP_SELECT_MARKER"] = out + "/walk-trace.txt"
        app.launch()
        sleep(8)
        // Rows measured on the iPhone 17 Pro sim: the grid starts ~130pt down,
        // 14.7pt a row; normalized y = (130 + (row + 0.5) * 14.73) / 874.
        func y(_ row: Int) -> Double { (130 + (Double(row) + 0.5) * 14.73) / 874 }
        // An empty row below the composer: a focus tap, raising the keyboard.
        mark("tap blank row 26")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: y(26))).tap()
        sleep(4)
        shot("1-open")
        for row in [8, 10] {
            mark("tap output row \(row)")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: y(row))).tap()
            sleep(3)
        }
        shot("2-output-tapped")
        // Composer rows above the cursor (row 22): the walk still goes there.
        for row in [18, 14] {
            mark("tap composer row \(row)")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: y(row))).tap()
            sleep(3)
        }
        shot("3-composer-tapped")
        mark("done")
    }
}
