import XCTest

/// Attach → Choose file → pick attach-probe.txt from On My iPhone; the
/// landed host path is typed into the session (Jian: "attach files as well
/// as photos"). Needs the file in the simulator's Files local storage and a
/// shell session (HOP_PROBE_SESSION) to type into.
final class AttachFileProbe: XCTestCase {
    func testChooseFileTypesItsPath() throws {
        let env = ProcessInfo.processInfo.environment
        let cookie = env["HOP_DEV_COOKIE"] ?? ""
        try XCTSkipUnless(!cookie.isEmpty)
        let out = env["HOP_ROTATE_OUT"] ?? NSTemporaryDirectory()
        let app = XCUIApplication()
        app.launchEnvironment["HOP_DEV_COOKIE"] = cookie
        app.launchArguments += ["-hop-ui-testing"]
        app.launchEnvironment["HOP_DEV_OPEN"] = env["HOP_PROBE_SESSION"] ?? "attach-probe"
        app.launchEnvironment["HOP_DEV_SCOPE"] = "all"
        app.launch()
        func shot(_ n: String) {
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: out + "/attach-\(n).png"))
        }
        XCTAssertTrue(app.buttons["escape"].waitForExistence(timeout: 25))
        app.buttons["hide keyboard"].firstMatch.tap()
        sleep(1)
        app.buttons["Terminal actions"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Attach"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["Attach"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Choose file"].firstMatch.waitForExistence(timeout: 4))
        app.buttons["Choose file"].firstMatch.tap()
        sleep(3); shot("1-picker")
        // The picker: Browse → On My iPhone → the file (by its full name —
        // the session behind is called attach-probe too).
        let browse = app.buttons["Browse"].firstMatch
        if browse.waitForExistence(timeout: 4) { browse.tap(); sleep(1); browse.tap(); sleep(1) }
        let local = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'On My iPhone'")).firstMatch
        if local.waitForExistence(timeout: 4) { local.tap(); sleep(2) }
        shot("2-browse")
        let file = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'attach-probe.txt' OR label BEGINSWITH 'attach-probe,'")).firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 6), "file not found in the picker")
        file.tap()
        if app.buttons["Open"].waitForExistence(timeout: 2) { app.buttons["Open"].tap() }
        sleep(5); shot("3-after")
    }
}
