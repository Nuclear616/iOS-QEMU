import XCTest

/// Goes through the app like somebody who shows it, while tour.sh records the screen. It gets iPhone OS 1.0 on the way,
/// so it needs the internet.
final class Tour: XCTestCase {
    private let app = XCUIApplication()

    func testTour() throws {
        continueAfterFailure = false
        app.launchEnvironment["UI_TEST_JIT"] = "1"
        app.launch()
        look("Home", 3)

        app.buttons["iOS Versions"].tap()
        look("All versions, without the betas", 3)
        show("iOS 8")
        look("iOS 8.2 and 8.4.1", 3)
        app.buttons["iOS Versions"].firstMatch.tap()
        look("Back", 1)

        show("iPhone OS 1")
        look("iPhone OS 1", 2)
        let version = "iPhone OS 1.0, iPhone"
        app.buttons["Get " + version].tap()
        look("It is downloaded and set up", 4)
        app.buttons["Settings"].tap()
        look("Settings", 3)
        app.buttons["Performance, Balanced"].tap()
        look("Performance, Balanced, Quality", 2)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Performance, '")).firstMatch.tap()
        look("Performance", 3)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Balanced, '")).firstMatch.tap()
        app.buttons["Settings"].firstMatch.tap()
        look("Settings again", 1)
        XCTAssertEqual(app.switches["Install Cydia"].value as? String, "1")
        look("Setup assistant", 1)
        let assistant = app.switches["Start with “Hello”"]
        // The switch itself is at the right end of the row.
        assistant.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        look("Setup assistant on", 2)
        XCTAssertEqual(assistant.value as? String, "1")
        app.buttons["Internet"].tap()
        look("Modern web pages", 4)
        XCTAssertEqual(app.switches["Modern Web Pages"].value as? String, "1")

        app.buttons["Home"].tap()
        XCTAssertTrue(app.buttons["Start " + version].waitForExistence(timeout: 300))
        look("Ready to start", 4)
        XCTAssertTrue(app.staticTexts["CYDIA"].exists)
    }

    /// Opens or closes the versions with this title.
    private func show(_ title: String) {
        let group = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title + ", ")).firstMatch
        for _ in 0..<6 where !group.isHittable { app.swipeUp(velocity: .slow) }
        group.tap()
    }

    private func look(_ what: String, _ seconds: Double) {
        print("TOUR \(Date().timeIntervalSince1970) \(what)")
        Thread.sleep(forTimeInterval: seconds)
    }
}
