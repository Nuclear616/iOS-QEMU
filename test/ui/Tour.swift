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
        back()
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
        back()
        look("Settings again", 1)
        XCTAssertEqual(app.switches["Install Cydia or Sileo"].value as? String, "1")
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

    /// Waits until the version is set up.
    private func waitForStart(_ version: String) {
        if app.buttons["Start " + version].firstMatch.waitForExistence(timeout: 300) { return }
        XCTFail("\(version) is not ready.")
    }

    /// Shows what the app says if a test does not get to its end.
    override func tearDown() {
        guard testRun?.hasSucceeded == false else { return }
        picture("Problem in " + name.filter(\.isLetter))
        // A page on top of the others comes last.
        let shown = app.staticTexts.allElementsBoundByIndex.map(\.label)
        for text in shown.prefix(20) + shown.dropFirst(20).suffix(40) { print("SHOWN", text) }
    }

    /// The row of a device's page that leads to its files. A row is one button, whose name has all that the row says.
    private var allFiles: XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'All Files'")).firstMatch
    }

    /// Changes files of an iPhone with iPhone OS 1.0, and looks for the changes when its disk is read again. See tour.sh.
    func testFiles() throws {
        continueAfterFailure = false
        app.launchEnvironment["UI_TEST_JIT"] = "1"
        app.launch()
        let version = "iPhone OS 1.0, iPhone"
        app.buttons["iOS Versions"].firstMatch.tap()
        show("iPhone OS 1")
        app.buttons["Get " + version].tap()
        app.buttons["Home"].firstMatch.tap()
        waitForStart(version)
        picture("Files 0 Home")
        visible("Apps and files of iPhone OS 1.0").tap()
        XCTAssertTrue(allFiles.waitForExistence(timeout: 60))
        picture("Files 1 Device")
        allFiles.tap()
        open("etc")
        XCTAssertTrue(row("hosts").waitForExistence(timeout: 20), "A link to a folder")
        picture("Files 2 Folder")
        open("hosts")
        XCTAssertTrue(app.buttons["Edit as Text"].firstMatch.waitForExistence(timeout: 20))
        picture("Files 3 File")
        app.buttons["Edit as Text"].firstMatch.tap()
        let text = app.textViews.firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 20))
        XCTAssertTrue((text.value as? String ?? "").contains("localhost"), "\(text.value ?? "")")
        // At the end of the text
        text.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)).tap()
        text.typeText("\n10.1.2.3 test.example")
        picture("Files 4 Text")
        app.buttons["Apply"].firstMatch.tap()
        // The page of the file is under that of its text all the time, and each page has a button that goes back.
        XCTAssertTrue(app.buttons["Apply"].firstMatch.waitForNonExistence(timeout: 20))
        sleep(1)
        visible("Back").tap()
        XCTAssertTrue(app.buttons["Edit as Text"].firstMatch.waitForNonExistence(timeout: 20))
        app.swipeUp(velocity: .fast)
        visible("New Folder").tap()
        let name = app.alerts.textFields.firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.typeText("made")
        app.alerts.buttons["Create"].tap()
        sleep(1)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        for _ in 0..<4 where !app.buttons["Save Changes"].firstMatch.isHittable {
            visible("Back").tap()
            sleep(1)
        }
        picture("Files 5 Changed")
        app.buttons["Save Changes"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Save Changes"].firstMatch.waitForNonExistence(timeout: 120))
        XCTAssertTrue(allFiles.waitForExistence(timeout: 60))
        picture("Files 6 Saved")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Start " + version].firstMatch.waitForExistence(timeout: 20))
        // What was saved is there when the disk is read again.
        visible("Apps and files of iPhone OS 1.0").tap()
        XCTAssertTrue(allFiles.waitForExistence(timeout: 60))
        allFiles.tap()
        open("etc")
        XCTAssertTrue(row("made").waitForExistence(timeout: 20))
        open("hosts")
        app.buttons["Edit as Text"].firstMatch.tap()
        XCTAssertTrue(text.waitForExistence(timeout: 20))
        XCTAssertTrue((text.value as? String ?? "").contains("10.1.2.3 test.example"), "\(text.value ?? "")")
        print("FILES_TEST passed")
    }

    /// A file or folder in the list. Its button has the size in its name, too.
    private func row(_ name: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", name, name + ", ")).firstMatch
    }

    private func open(_ name: String) {
        XCTAssertTrue(row(name).waitForExistence(timeout: 20), "\(name) is not there.")
        for _ in 0..<10 where !row(name).isHittable { app.swipeUp() }
        row(name).tap()
    }

    /// The iPad turns the app, also while a page moves in and while a device runs. What it shows goes to the folder in
    /// PAD_PICTURES. See tour.sh.
    func testPad() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        continueAfterFailure = false
        app.launchEnvironment["UI_TEST_JIT"] = "1"
        app.launchEnvironment["UI_TEST_PAD"] = "1"
        app.launch()
        let sides: [UIDeviceOrientation] = [.landscapeLeft, .portraitUpsideDown, .landscapeRight, .portrait]
        for page in ["Home", "iOS Versions", "Settings"] {
            app.buttons[page].firstMatch.tap()
            for side in sides {
                turn(side)
                checkPage(page)
                if side == .landscapeLeft || side == .portrait { picture("\(page) \(side == .portrait ? "upright" : "turned")") }
            }
        }

        // Pages that move in while it turns, and back again
        for side in sides {
            app.buttons["Performance, Balanced"].firstMatch.tap()
            XCUIDevice.shared.orientation = side
            XCTAssertTrue(app.buttons["Back"].waitForExistence(timeout: 5))
            sleep(1)
            if side == .landscapeLeft { picture("Performance turned") }
            if side == .landscapeLeft {
                app.buttons["Back"].tap()
            } else if side == .landscapeRight {
                // Its button at the bottom leads back too.
                app.buttons.matching(NSPredicate(format: "label == 'Settings' AND identifier != 'Back'")).firstMatch.tap()
            } else {
                let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.001, dy: 0.5))
                edge.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)))
            }
            XCTAssertTrue(app.buttons["Performance, Balanced"].firstMatch.waitForExistence(timeout: 5), "Not back, side \(side.rawValue)")
            sleep(1)
            checkPage("Settings")
        }

        // The pages one after the other, as fast as it goes
        for _ in 0..<10 {
            for page in ["Home", "iOS Versions", "Settings"] { app.buttons[page].firstMatch.tap() }
        }
        checkPage("Settings")

        let version = "iPhone OS 1.0, iPhone"
        app.buttons["iOS Versions"].firstMatch.tap()
        show("iPhone OS 1")
        // Only what is on the screen can be tapped, not the pages of the others. They are still in the list of elements,
        // which even has those that are hidden from VoiceOver.
        app.buttons["Settings"].firstMatch.tap()
        app.buttons["Performance, Balanced"].firstMatch.tap()
        sleep(1)
        let back = app.buttons.matching(identifier: "Back").allElementsBoundByIndex.filter(\.isHittable)
        XCTAssertEqual(back.map(\.label), ["Settings"], "The page of iPhone OS 1 is still there.")
        app.buttons["iOS Versions"].firstMatch.tap()
        app.buttons["Get " + version].tap()
        turn(.landscapeRight)
        turn(.portrait)
        app.buttons["Home"].firstMatch.tap()
        waitForStart(version)

        for time in 1...3 {
            visible("Start " + version).tap()
            // It is an image or another kind of element, depending on the version of iOS.
            let screen = app.descendants(matching: .any)["Emulated display"].firstMatch
            XCTAssertTrue(screen.waitForExistence(timeout: 20))
            for side in sides {
                turn(side)
                let window = app.windows.firstMatch.frame
                for name in ["Home", "Sleep/Wake", "Volume up", "Pause", "Stop the device"] {
                    XCTAssertTrue(window.contains(app.buttons[name].firstMatch.frame), "\(name) is not on the screen.")
                }
                screen.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
                app.buttons["Home"].firstMatch.press(forDuration: 0.3)
                if time == 1 { picture("Device \(side.rawValue)") }
            }
            app.buttons["Pause"].tap()
            turn(.landscapeLeft)
            app.buttons["Resume"].tap()
            app.buttons["Stop the device"].tap()
            let stop = app.buttons["Stop"].firstMatch
            XCTAssertTrue(stop.waitForExistence(timeout: 5))
            sleep(1)
            if time == 1 { picture("Stop") }
            stop.tap()
            XCTAssertTrue(app.buttons["Start " + version].firstMatch.waitForExistence(timeout: 20))
            turn(.portrait)
            checkPage("Home")
        }
        picture("Home at the end")
        print("PAD_TEST passed")
    }

    /// The one that can be tapped. A page of another tab may have the same.
    private func visible(_ name: String) -> XCUIElement {
        let all = app.buttons.matching(identifier: name)
        for _ in 0..<20 {
            if let one = all.allElementsBoundByIndex.first(where: \.isHittable) { return one }
            sleep(1)
        }
        return all.firstMatch
    }

    private func turn(_ side: UIDeviceOrientation) {
        XCUIDevice.shared.orientation = side
        sleep(1)
        let window = app.windows.firstMatch.frame, size = window.size
        print("PAD \(Date().timeIntervalSince1970) side \(side.rawValue), window \(window)")
        XCTAssertEqual(size.width > size.height, side.isLandscape, "The app has not turned.")
    }

    /// The buttons at the bottom are in the window, and the chosen one is this.
    private func checkPage(_ page: String) {
        let window = app.windows.firstMatch.frame
        for name in ["Home", "iOS Versions", "Settings"] {
            let button = app.buttons[name].firstMatch
            XCTAssertTrue(button.isHittable && window.contains(button.frame), "\(name) is not on the screen.")
        }
        // A tap right after a turn takes a moment.
        let chosen = app.buttons[page].firstMatch
        for _ in 0..<5 where !chosen.isSelected { sleep(1) }
        XCTAssertTrue(chosen.isSelected, "\(page) is not chosen.")
    }

    private func picture(_ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["PAD_PICTURES"] else { return }
        let file = URL(fileURLWithPath: folder).appendingPathComponent("pad-\(name.lowercased().replacingOccurrences(of: " ", with: "-")).png")
        // As somebody sees it who turns the iPad. A PNG of the picture itself has it on its side.
        let screen = XCUIScreen.main.screenshot().image
        let format = UIGraphicsImageRendererFormat()
        format.scale = screen.scale
        let data = UIGraphicsImageRenderer(size: screen.size, format: format).pngData { _ in screen.draw(at: .zero) }
        XCTAssertNoThrow(try data.write(to: file))
    }

    /// Opens the page with the versions of this title.
    private func show(_ title: String) {
        let group = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title + ", ")).firstMatch
        // They may be further up or down.
        if !group.waitForExistence(timeout: 3) || !group.isHittable { for _ in 0..<3 { app.swipeDown() } }
        for _ in 0..<6 where !group.isHittable { app.swipeUp(velocity: .slow) }
        group.tap()
        // On a busy computer, a tap can get lost while the page still moves.
        for _ in 0..<5 {
            sleep(1)
            if !group.isHittable { return }
        }
        group.tap()
    }

    private func back() {
        let buttons = app.buttons.matching(identifier: "Back").allElementsBoundByIndex
        buttons.first { $0.isHittable }?.tap()
    }

    private func look(_ what: String, _ seconds: Double) {
        print("TOUR \(Date().timeIntervalSince1970) \(what)")
        Thread.sleep(forTimeInterval: seconds)
    }
}
