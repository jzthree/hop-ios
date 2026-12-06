import XCTest
/// Appearance has one home, the wall's ⋯ menu: Dark (the default), Light,
/// Match iPhone (2026-12-05, "make a dark theme").
final class AppearanceProbe: XCTestCase {
    func testAppearanceFromTheWallMenu() throws {
        let env = ProcessInfo.processInfo.environment
        let cookie = env["HOP_DEV_COOKIE"] ?? ""
        #if targetEnvironment(simulator)
        try XCTSkipUnless(!cookie.isEmpty)
        #endif
        let out = env["HOP_ROTATE_OUT"] ?? NSTemporaryDirectory()
        let app = XCUIApplication()
        if !cookie.isEmpty { app.launchEnvironment["HOP_DEV_COOKIE"] = cookie }
        // (Not -termLight YES to mimic an install left on the old toggle: a
        // launch argument shadows every write to that key for the whole run.)
        app.launch()
        func shot(_ n: String) {
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: out + "/look-\(n).png"))
        }
        let settings = app.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 25))
        sleep(3); shot("1-default")
        // The menu is taller than the screen: Appearance is past its fold.
        func reveal() -> XCUIElement {
            let appearance = app.buttons["appearance"].firstMatch
            XCTAssertTrue(appearance.waitForExistence(timeout: 5))
            for _ in 0..<4 where !appearance.isHittable {
                app.buttons["Calendar"].firstMatch.swipeUp(velocity: .slow)
            }
            return appearance
        }
        func choose(_ title: String) {
            settings.tap()
            reveal().tap()
            let item = app.buttons[title].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 5), "no \(title) in Appearance")
            item.tap()
            sleep(2)
        }
        settings.tap()
        let appearance = reveal()
        sleep(1); shot("2-menu")
        appearance.tap()
        sleep(1); shot("3-choices")
        app.buttons["Light"].firstMatch.tap()
        sleep(2); shot("4-light")
        choose("Match iPhone")
        shot("5-system")
        choose("Dark")
        shot("6-dark")
    }

    /// Run with the simulator itself in dark: Match iPhone must draw dark.
    func testMatchIPhoneFollowsTheSystem() throws {
        let env = ProcessInfo.processInfo.environment
        let cookie = env["HOP_DEV_COOKIE"] ?? ""
        try XCTSkipUnless(!cookie.isEmpty)
        let out = env["HOP_ROTATE_OUT"] ?? NSTemporaryDirectory()
        let app = XCUIApplication()
        app.launchEnvironment["HOP_DEV_COOKIE"] = cookie
        app.launchArguments += ["-appearance", "system"]
        app.launch()
        XCTAssertTrue(app.buttons["Settings"].firstMatch.waitForExistence(timeout: 25))
        sleep(3)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: out + "/look-7-system-dark.png"))
    }
}
