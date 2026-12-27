import XCTest

/// Drives the app in the simulator against a real pai-sho peer on this Mac.
/// The invitation comes from the PAI_SHO_INVITE environment variable, and the
/// port the peer exposes from PAI_SHO_PORT; xcodebuild passes both through as
/// TEST_RUNNER_PAI_SHO_INVITE and TEST_RUNNER_PAI_SHO_PORT. Skipped without
/// them.
final class PaiShoUITests: XCTestCase {
    func testAcceptAndOpenAPort() throws {
        let env = ProcessInfo.processInfo.environment
        guard let invite = env["PAI_SHO_INVITE"], let port = env["PAI_SHO_PORT"] else {
            throw XCTSkip("set TEST_RUNNER_PAI_SHO_INVITE and TEST_RUNNER_PAI_SHO_PORT")
        }
        let expect = env["PAI_SHO_EXPECT"] ?? ""

        // The phone takes an invitation by scanning it, which a simulator
        // cannot do, so the test hands it over with the -invite launch
        // argument. That opens the same sheet a scan does.
        let app = XCUIApplication()
        app.launchArguments = ["-invite", invite]
        app.launch()
        let name = app.textFields["name"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.tap()
        name.typeText("mac")
        attach(app, "accept-sheet")
        app.buttons["Accept"].tap()

        let row = app.buttons["port-\(port)"]
        XCTAssertTrue(row.waitForExistence(timeout: 60), "port \(port) never listed")
        let bound = NSPredicate(format: "isHittable == true")
        expectation(for: bound, evaluatedWith: row)
        waitForExpectations(timeout: 60)
        attach(app, "peers")
        row.tap()

        if !expect.isEmpty {
            let text = app.webViews.staticTexts[expect]
            XCTAssertTrue(text.waitForExistence(timeout: 30), "page never showed \(expect)")
        }
        attach(app, "page")
    }

    /// The App Store screenshots: the add sheet, the peer with its ports, and
    /// one port's page. PAI_SHO_SHOTS_NAME names the peer; PAI_SHO_PORT is
    /// the port whose page is shown. Skipped without PAI_SHO_SHOTS_NAME.
    func testStoreScreenshots() throws {
        let env = ProcessInfo.processInfo.environment
        guard let invite = env["PAI_SHO_INVITE"], let port = env["PAI_SHO_PORT"],
              let peer = env["PAI_SHO_SHOTS_NAME"], let expect = env["PAI_SHO_EXPECT"]
        else { throw XCTSkip("set TEST_RUNNER_PAI_SHO_SHOTS_NAME, _INVITE, _PORT and _EXPECT") }

        // Upright, an iPad folds the peer list away. Sideways, it shows the
        // list beside the page.
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCUIDevice.shared.orientation = .landscapeLeft
        }
        let app = XCUIApplication()
        app.launchArguments = ["-invite", invite]
        app.launch()
        let name = app.textFields["name"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.tap()
        // A fresh simulator's keyboard shows a one-time typing tip over the sheet.
        let tip = app.buttons["Continue"]
        sleep(1)
        if tip.exists { tip.tap() }
        name.typeText(peer)
        attachScreen("1-add")
        app.buttons["Accept"].tap()

        let row = app.buttons["port-\(port)"]
        XCTAssertTrue(row.waitForExistence(timeout: 60), "port \(port) never listed")
        expectation(for: NSPredicate(format: "isHittable == true"), evaluatedWith: row)
        waitForExpectations(timeout: 60)
        sleep(2)
        attachScreen("2-peers")
        row.tap()
        XCTAssertTrue(app.webViews.staticTexts[expect].waitForExistence(timeout: 30), "page never showed \(expect)")
        sleep(2)
        attachScreen("3-page")
    }

    /// An invitation that expired is refused, with a message, and adds no
    /// peer. A fresh one from the same machine goes through, and a long press
    /// on a peer forgets it.
    func testExpiredInvitation() throws {
        let env = ProcessInfo.processInfo.environment
        guard let invite = env["PAI_SHO_INVITE"], let port = env["PAI_SHO_PORT"],
              let key = invite.split(separator: ".").first
        else { throw XCTSkip("set TEST_RUNNER_PAI_SHO_INVITE and _PORT") }
        let stale = "\(key).\(String(repeating: "00", count: 16))"

        func take(_ invitation: String, as peer: String) -> XCUIApplication {
            let app = XCUIApplication()
            app.launchArguments = ["-invite", invitation]
            app.launch()
            let name = app.textFields["name"]
            XCTAssertTrue(name.waitForExistence(timeout: 10))
            name.tap()
            sleep(1)
            if app.buttons["Continue"].exists { app.buttons["Continue"].tap() }
            name.typeText(peer)
            app.buttons["Accept"].tap()
            return app
        }

        var app = take(stale, as: "old")
        let refusal = app.staticTexts["This invitation has expired or was already used."]
        XCTAssertTrue(refusal.waitForExistence(timeout: 20), "the refusal was never shown")
        XCTAssertFalse(app.buttons["Accept"].isEnabled, "the dead code is still there to accept")
        XCTAssertTrue(app.buttons["Scan a new one"].exists)
        attach(app, "1-refused")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.staticTexts["No peers"].waitForExistence(timeout: 5), "a refused invitation left a peer behind")

        app.terminate()
        app = take(invite, as: "demo")
        XCTAssertTrue(app.buttons["port-\(port)"].waitForExistence(timeout: 60), "a fresh invitation never got through")
        XCTAssertTrue(app.descendants(matching: .any)["peer-demo"].exists, "the peer isn't under the name it was given")
        sleep(2)
        attach(app, "2-fresh")

        app.buttons["port-\(port)"].press(forDuration: 1.5)
        let forget = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Forget '")).firstMatch
        XCTAssertTrue(forget.waitForExistence(timeout: 5))
        attach(app, "3-menu")
        forget.tap()
        let confirm = app.buttons["Forget"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        attach(app, "4-confirm")
        confirm.tap()
        XCTAssertTrue(app.staticTexts["No peers"].waitForExistence(timeout: 10))
        attach(app, "5-gone")
    }

    /// A peer can be renamed after it's added: long-press its port, Rename.
    func testRename() throws {
        let env = ProcessInfo.processInfo.environment
        guard let invite = env["PAI_SHO_INVITE"], let port = env["PAI_SHO_PORT"]
        else { throw XCTSkip("set TEST_RUNNER_PAI_SHO_INVITE and _PORT") }
        let app = XCUIApplication()
        app.launchArguments = ["-invite", invite]
        app.launch()
        let name = app.textFields["name"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.tap()
        sleep(1)
        if app.buttons["Continue"].exists { app.buttons["Continue"].tap() }
        name.typeText("demo")
        app.buttons["Accept"].tap()
        XCTAssertTrue(app.buttons["port-\(port)"].waitForExistence(timeout: 60))
        sleep(2)
        attach(app, "1-added")

        app.buttons["port-\(port)"].press(forDuration: 1.5)
        let rename = app.buttons["Rename"]
        XCTAssertTrue(rename.waitForExistence(timeout: 5))
        attach(app, "2-menu")
        rename.tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        if let old = field.value as? String {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count))
        }
        field.typeText("laptop")
        attach(app, "3-typing")
        app.alerts.buttons["Rename"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["peer-laptop"].waitForExistence(timeout: 10))
        sleep(1)
        attach(app, "4-renamed")

        // pai-sho keeps the name: it's still there after a restart.
        app.terminate()
        app.launchArguments = []
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["peer-laptop"].waitForExistence(timeout: 30))
    }

    /// The credits under the peer list, and the licences they open.
    func testAcknowledgements() throws {
        let env = ProcessInfo.processInfo.environment
        guard let invite = env["PAI_SHO_INVITE"], let port = env["PAI_SHO_PORT"]
        else { throw XCTSkip("set TEST_RUNNER_PAI_SHO_INVITE and _PORT") }

        let app = XCUIApplication()
        app.launchArguments = ["-invite", invite]
        app.launch()
        let name = app.textFields["name"]
        if name.waitForExistence(timeout: 10) {
            name.tap()
            sleep(1)
            if app.buttons["Continue"].exists { app.buttons["Continue"].tap() }
            name.typeText("demo")
            app.buttons["Accept"].tap()
        }
        XCTAssertTrue(app.buttons["port-\(port)"].waitForExistence(timeout: 60), "port \(port) never listed")
        let credits = app.buttons["acknowledgements"]
        XCTAssertTrue(credits.waitForExistence(timeout: 10))
        sleep(2)
        attach(app, "credits")
        credits.tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'number 0'")).firstMatch.waitForExistence(timeout: 10))
        sleep(1)
        attach(app, "acknowledgements")
    }

    /// A browser's controls under the page: back and forward through its
    /// history, and a button out to the main screen from anywhere in it.
    func testPageControls() throws {
        let env = ProcessInfo.processInfo.environment
        guard let invite = env["PAI_SHO_INVITE"], let port = env["PAI_SHO_PORT"],
              let expect = env["PAI_SHO_EXPECT"]
        else { throw XCTSkip("set TEST_RUNNER_PAI_SHO_INVITE, _PORT and _EXPECT") }

        let app = XCUIApplication()
        app.launchArguments = ["-invite", invite]
        app.launch()
        let name = app.textFields["name"]
        if name.waitForExistence(timeout: 10) {
            name.tap()
            name.typeText("mac")
            app.buttons["Accept"].tap()
        }
        let row = app.buttons["port-\(port)"]
        XCTAssertTrue(row.waitForExistence(timeout: 60), "port \(port) never listed")
        row.tap()
        let first = app.webViews.staticTexts[expect]
        XCTAssertTrue(first.waitForExistence(timeout: 30), "page never showed \(expect)")
        let back = app.buttons["back"], forward = app.buttons["forward"]
        XCTAssertFalse(back.isEnabled, "back with no history")

        // Somewhere new in the page, then back and forward again.
        app.webViews.links.matching(NSPredicate(format: "label BEGINSWITH '#'")).firstMatch.tap()
        XCTAssertTrue(app.webViews.staticTexts["page two"].waitForExistence(timeout: 10))
        attach(app, "page-two")
        XCTAssertTrue(back.isEnabled)
        back.tap()
        XCTAssertTrue(first.waitForExistence(timeout: 10), "back did not go back")
        XCTAssertTrue(forward.isEnabled)
        forward.tap()
        XCTAssertTrue(app.webViews.staticTexts["page two"].waitForExistence(timeout: 10), "forward did not go forward")

        // Out to the main screen, with history still behind the page.
        app.buttons["peers"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 10), "did not reach the main screen")
        attach(app, "main-screen")

        // In again: the page is where it was left, as a browser's tab is.
        row.tap()
        XCTAssertTrue(app.webViews.staticTexts["page two"].waitForExistence(timeout: 10), "the page started over")
        XCTAssertTrue(back.isEnabled, "the page's history was lost")
    }

    /// A page that failed to load loads once its server is back: with Reload,
    /// and by going out to the main screen and in again. PAI_SHO_SWITCH is an
    /// address on this Mac whose /up and /down start and stop the port's
    /// server.
    func testLoadsAfterAFailure() throws {
        let env = ProcessInfo.processInfo.environment
        guard let invite = env["PAI_SHO_INVITE"], let port = env["PAI_SHO_PORT"],
              let expect = env["PAI_SHO_EXPECT"], let control = env["PAI_SHO_SWITCH"]
        else { throw XCTSkip("set TEST_RUNNER_PAI_SHO_INVITE, _PORT, _EXPECT and _SWITCH") }
        func turn(_ way: String) throws {
            _ = try Data(contentsOf: XCTUnwrap(URL(string: control + way)))
        }
        try turn("/down")

        let app = XCUIApplication()
        app.launchArguments = ["-invite", invite]
        app.launch()
        let name = app.textFields["name"]
        if name.waitForExistence(timeout: 10) {
            name.tap()
            name.typeText("mac")
            app.buttons["Accept"].tap()
        }
        let row = app.buttons["port-\(port)"]
        let failed = app.staticTexts["The page did not load"]
        let page = app.webViews.staticTexts[expect]
        XCTAssertTrue(row.waitForExistence(timeout: 60), "port \(port) never listed")
        row.tap()
        XCTAssertTrue(failed.waitForExistence(timeout: 40), "the page did not fail")
        try turn("/up")
        app.buttons["reload"].tap()
        XCTAssertTrue(page.waitForExistence(timeout: 15), "Reload did not load it")
        attach(app, "after-reload")

        // A fresh start, as the page has loaded in this one.
        try turn("/down")
        app.terminate()
        app.launchArguments = []
        app.launch()
        XCTAssertTrue(row.waitForExistence(timeout: 60), "port \(port) not listed again")
        row.tap()
        XCTAssertTrue(failed.waitForExistence(timeout: 40), "the page did not fail again")
        app.buttons["peers"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 10), "did not reach the main screen")
        try turn("/up")
        row.tap()
        XCTAssertTrue(page.waitForExistence(timeout: 15), "the page stayed empty")
        attach(app, "in-again")
    }

    /// Out to the main screen from another page of the site and back in:
    /// that page, not the port's front page.
    func testKeepsTheTabAcrossPages() throws {
        let env = ProcessInfo.processInfo.environment
        guard let invite = env["PAI_SHO_INVITE"], let port = env["PAI_SHO_PORT"],
              let expect = env["PAI_SHO_EXPECT"]
        else { throw XCTSkip("set TEST_RUNNER_PAI_SHO_INVITE, _PORT and _EXPECT") }

        let app = XCUIApplication()
        app.launchArguments = ["-invite", invite]
        app.launch()
        let name = app.textFields["name"]
        if name.waitForExistence(timeout: 10) {
            name.tap()
            name.typeText("mac")
            app.buttons["Accept"].tap()
        }
        let row = app.buttons["port-\(port)"]
        XCTAssertTrue(row.waitForExistence(timeout: 60), "port \(port) never listed")
        row.tap()
        XCTAssertTrue(app.webViews.staticTexts[expect].waitForExistence(timeout: 30))
        let link = env["PAI_SHO_LINK"] ?? "other page", there = env["PAI_SHO_THERE"] ?? "the other page"
        let contents = app.webViews.staticTexts["contents"]
        if !app.webViews.links[link].isHittable, contents.exists { contents.tap() }
        app.webViews.links[link].firstMatch.tap()
        XCTAssertTrue(app.webViews.staticTexts[there].waitForExistence(timeout: 10))
        attach(app, "there")

        app.buttons["peers"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        attach(app, "home")
        row.tap()
        sleep(2)
        attach(app, "back-in")
        XCTAssertTrue(app.webViews.staticTexts[there].exists, "back at the front page")
    }

    /// Back from the background, the page stays on screen while pai-sho
    /// restarts and its port comes back, rather than a "not reachable"
    /// screen in its place.
    func testReturnKeepsThePage() throws {
        let env = ProcessInfo.processInfo.environment
        guard let invite = env["PAI_SHO_INVITE"], let port = env["PAI_SHO_PORT"],
              let expect = env["PAI_SHO_EXPECT"]
        else { throw XCTSkip("set TEST_RUNNER_PAI_SHO_INVITE, _PORT and _EXPECT") }

        let app = XCUIApplication()
        app.launchArguments = ["-invite", invite]
        app.launch()
        let name = app.textFields["name"]
        if name.waitForExistence(timeout: 10) {
            name.tap()
            name.typeText("mac")
            app.buttons["Accept"].tap()
        }
        let row = app.buttons["port-\(port)"]
        XCTAssertTrue(row.waitForExistence(timeout: 60), "port \(port) never listed")
        row.tap()
        XCTAssertTrue(app.webViews.staticTexts[expect].waitForExistence(timeout: 30))

        XCUIDevice.shared.press(.home)
        sleep(4)
        app.activate()
        attach(app, "back")
        XCTAssertFalse(app.staticTexts["Not reachable yet"].exists, "the page was replaced")
        XCTAssertTrue(app.webViews.firstMatch.exists, "the page is gone")
        sleep(1)
        attach(app, "back-1s")
        XCTAssertTrue(app.webViews.staticTexts[expect].waitForExistence(timeout: 30))
        attach(app, "back-later")
    }

    /// A link that opens a new tab (n2's card links do) opens the peer's
    /// page in place, rather than nothing happening.
    func testNewTabLinkOpensHere() throws {
        let env = ProcessInfo.processInfo.environment
        guard let invite = env["PAI_SHO_INVITE"], let port = env["PAI_SHO_PORT"],
              let expect = env["PAI_SHO_EXPECT"]
        else { throw XCTSkip("set TEST_RUNNER_PAI_SHO_INVITE, _PORT and _EXPECT") }

        let app = XCUIApplication()
        app.launchArguments = ["-invite", invite]
        app.launch()
        let name = app.textFields["name"]
        if name.waitForExistence(timeout: 10) {
            name.tap()
            name.typeText("mac")
            app.buttons["Accept"].tap()
        }
        let row = app.buttons["port-\(port)"]
        XCTAssertTrue(row.waitForExistence(timeout: 60), "port \(port) never listed")
        row.tap()
        XCTAssertTrue(app.webViews.staticTexts[expect].waitForExistence(timeout: 30))
        app.webViews.links["new tab"].tap()
        XCTAssertTrue(app.webViews.staticTexts["opened in place"].waitForExistence(timeout: 10), "the link did nothing")
        attach(app, "opened")
    }

    /// A link to a file rather than a page opens it in Quick Look, whose Share
    /// has Print, and Done goes back to the page as it was. The page links
    /// "a PDF", "a picture" and "another page".
    func testFileOpensInQuickLook() throws {
        let env = ProcessInfo.processInfo.environment
        guard let invite = env["PAI_SHO_INVITE"], let port = env["PAI_SHO_PORT"],
              let expect = env["PAI_SHO_EXPECT"]
        else { throw XCTSkip("set TEST_RUNNER_PAI_SHO_INVITE, _PORT and _EXPECT") }

        let app = XCUIApplication()
        app.launchArguments = ["-invite", invite]
        app.launch()
        let name = app.textFields["name"]
        if name.waitForExistence(timeout: 10) {
            name.tap()
            name.typeText("mac")
            app.buttons["Accept"].tap()
        }
        let row = app.buttons["port-\(port)"]
        XCTAssertTrue(row.waitForExistence(timeout: 60), "port \(port) never listed")
        row.tap()
        let page = app.webViews.staticTexts[expect]
        XCTAssertTrue(page.waitForExistence(timeout: 30), "page never showed \(expect)")

        // Quick Look's own buttons, by identifier: on iOS 27 Done is an X
        // labelled "close".
        let done = app.buttons["QLOverlayDoneButtonAccessibilityIdentifier"].firstMatch
        let share = app.buttons["QLOverlayDefaultActionButtonAccessibilityIdentifier"].firstMatch

        app.webViews.links["a PDF"].tap()
        XCTAssertTrue(done.waitForExistence(timeout: 30), "the PDF never opened in Quick Look")
        attach(app, "pdf")
        share.tap()
        XCTAssertTrue(app.cells["Print"].waitForExistence(timeout: 10), "Share has no Print")
        attach(app, "share")
        app.otherElements["PopoverDismissRegion"].firstMatch.tap()
        done.tap()
        XCTAssertTrue(page.waitForExistence(timeout: 10), "Done did not go back to the page")
        attach(app, "back")

        app.webViews.links["a picture"].tap()
        // On iOS 27 a picture opens with Quick Look's bars hidden, and a
        // tap on it shows them.
        let picture = app.otherElements["Image canvas"]
        XCTAssertTrue(picture.waitForExistence(timeout: 30), "the picture never opened in Quick Look")
        attach(app, "picture")
        if !done.waitForExistence(timeout: 3) { picture.tap() }
        XCTAssertTrue(done.waitForExistence(timeout: 10), "Quick Look has no Done for the picture")
        attach(app, "picture-bars")
        done.tap()
        XCTAssertTrue(page.waitForExistence(timeout: 10), "Done did not go back to the page")

        // A page still opens in place.
        app.webViews.links["another page"].tap()
        XCTAssertTrue(app.webViews.staticTexts["opened in place"].waitForExistence(timeout: 10), "the page did not open")
    }

    /// Switch the process off and on, and open Scan, which in the simulator has
    /// no camera and says so.
    func testStopStartAndScan() {
        let app = XCUIApplication()
        app.launch()

        XCTAssertTrue(app.staticTexts["Running"].waitForExistence(timeout: 10))
        attach(app, "running")
        // The switch itself sits at the right of its row.
        let toggle = app.switches["running"].coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5))
        toggle.tap()
        XCTAssertTrue(app.staticTexts["Stopped"].waitForExistence(timeout: 10))
        attach(app, "stopped")
        toggle.tap()
        XCTAssertTrue(app.staticTexts["Running"].waitForExistence(timeout: 10))

        app.buttons["Scan"].tap()
        XCTAssertTrue(app.navigationBars["Scan"].waitForExistence(timeout: 10))
        let none = app.staticTexts["No camera"]
        if none.waitForExistence(timeout: 5) {
            attach(app, "scan-no-camera")
        } else {
            attach(app, "scan")
        }
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["Scan"].waitForExistence(timeout: 10))
    }

    /// A page's own text box near the top, opened: it stays on screen with
    /// the keyboard up. And the end of a long page scrolls clear of the
    /// buttons under it.
    func testPageEdges() throws {
        let env = ProcessInfo.processInfo.environment
        guard let invite = env["PAI_SHO_INVITE"], let port = env["PAI_SHO_PORT"],
              let expect = env["PAI_SHO_EXPECT"]
        else { throw XCTSkip("set TEST_RUNNER_PAI_SHO_INVITE, _PORT and _EXPECT") }

        let app = XCUIApplication()
        app.launchArguments = ["-invite", invite]
        app.launch()
        let name = app.textFields["name"]
        if name.waitForExistence(timeout: 10) {
            name.tap()
            name.typeText("mac")
            app.buttons["Accept"].tap()
        }
        let row = app.buttons["port-\(port)"]
        XCTAssertTrue(row.waitForExistence(timeout: 60), "port \(port) never listed")
        row.tap()
        XCTAssertTrue(app.webViews.staticTexts[expect].waitForExistence(timeout: 30))
        sleep(1)
        attach(app, "page")
        // The start page itself, scrolled all the way down.
        for _ in 0..<25 { app.webViews.firstMatch.swipeUp(velocity: .fast) }
        sleep(2)
        attach(app, "page-bottom")
        for _ in 0..<25 { app.webViews.firstMatch.swipeDown(velocity: .fast) }
        sleep(1)
        // The same, with no typing first.
        if let tap = env["PAI_SHO_TAP_FIRST"], !tap.isEmpty {
            openAndScroll(app, tap, twice: true)
            return
        }
        let box = app.webViews.textFields.firstMatch
        XCTAssertTrue(box.waitForExistence(timeout: 10))
        box.tap()
        sleep(2)
        attach(app, "box-open")
        box.typeText("test")
        sleep(1)
        attach(app, "box-typed")
        box.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4))
        attach(app, "box-cleared")
        let done = app.toolbars.buttons["Done"]
        if done.exists { done.tap() } else { app.webViews.staticTexts[expect].firstMatch.tap() }
        sleep(1)

        // A short page about one screen tall, opened after typing, scrolled
        // down: the keyboard going away must not take the page's end back
        // under the buttons.
        if let tap = env["PAI_SHO_TAP"], !tap.isEmpty {
            openAndScroll(app, tap, twice: true)
            return
        }

        // The end of a long page, scrolled all the way down: clear of the
        // buttons, with the page showing through the strip behind them.
        guard let long = env["PAI_SHO_LONG"], !long.isEmpty else { return }
        // The page's contents fold, at the left of its bar.
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 31, dy: 87)).tap()
        sleep(1)
        attach(app, "contents")
        app.webViews.links[long].firstMatch.tap()
        sleep(3)
        // Reading down: the buttons step aside; a little back up, they return.
        for _ in 0..<3 { app.webViews.firstMatch.swipeUp() }
        sleep(1)
        attach(app, "reading")
        app.webViews.firstMatch.swipeDown()
        sleep(1)
        attach(app, "back-up")
        for _ in 0..<25 { app.webViews.firstMatch.swipeUp(velocity: .fast) }
        sleep(2)
        attach(app, "bottom")
    }

    /// Opens the thread whose card shows `text`, scrolls to its end, and
    /// attaches that. After the keyboard, the first tap only picks the card.
    private func openAndScroll(_ app: XCUIApplication, _ text: String, twice: Bool) {
        let card = app.webViews.firstMatch.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).element(boundBy: 0)
        card.tap()
        sleep(1)
        if twice, card.exists, card.isHittable {
            card.tap()
            sleep(2)
        }
        attach(app, "tapped")
        // A thread opens at its newest card, its end: back up, then read down.
        for _ in 0..<4 { app.webViews.firstMatch.swipeDown() }
        app.webViews.firstMatch.swipeUp()
        sleep(1)
        attach(app, "tapped-reading")
        for _ in 0..<25 { app.webViews.firstMatch.swipeUp(velocity: .fast) }
        sleep(2)
        attach(app, "tapped-bottom")
    }

    /// Shares the newest photo in Photos to Pai Sho, and sends it to the
    /// first port listed. The simulator's Pai Sho must already have a peer
    /// sharing a port with it. PAI_SHO_SHOTS, when set, is a folder each step
    /// writes a screenshot to.
    func testShareAPhoto() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["PAI_SHO_SHARE"] != nil else { throw XCTSkip("set TEST_RUNNER_PAI_SHO_SHARE") }
        let shots = env["PAI_SHO_SHOTS"]
        func shot(_ app: XCUIApplication, _ name: String) {
            attach(app, name)
            if let shots {
                try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(shots)/\(name).png"))
            }
        }
        // Opening the app saves its key and peers for the extension.
        let app = XCUIApplication()
        app.launch()
        sleep(5)

        let photos = XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow")
        photos.launch()
        sleep(3)
        if photos.buttons["Continue"].exists { photos.buttons["Continue"].tap(); sleep(2) }
        shot(photos, "1-photos")
        let cell = photos.cells.firstMatch
        let first = cell.waitForExistence(timeout: 5) ? cell : photos.images.firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10), "no photo")
        first.tap()
        sleep(2)
        photos.buttons["Share"].firstMatch.tap()
        sleep(3)
        shot(photos, "2-sheet")
        let paiSho = photos.cells["Pai Sho"].exists ? photos.cells["Pai Sho"] : photos.buttons["Pai Sho"].firstMatch
        XCTAssertTrue(paiSho.waitForExistence(timeout: 10), "Pai Sho not in the share sheet")
        paiSho.tap()
        sleep(8)
        shot(photos, "3-pai-sho")
        let row = photos.buttons.matching(NSPredicate(format: "label CONTAINS ':'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 60), "no port listed")
        row.tap()
        sleep(3)
        shot(photos, "4-sent")
    }

    /// Shares a web page from Safari to Pai Sho, and sends it to the port that
    /// takes text. The peer must share PAI_SHO_PORT, a site whose share target
    /// takes text, and may share others that take only files, which must not
    /// be listed. PAI_SHO_LINK is the page to share.
    func testShareALink() throws {
        let env = ProcessInfo.processInfo.environment
        guard let invite = env["PAI_SHO_INVITE"], let port = env["PAI_SHO_PORT"], let link = env["PAI_SHO_LINK"], let page = URL(string: link)
        else { throw XCTSkip("set TEST_RUNNER_PAI_SHO_INVITE, _PORT and _LINK") }
        let app = XCUIApplication()
        app.launchArguments = ["-invite", invite]
        app.launch()
        let name = app.textFields["name"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.tap()
        name.typeText("mac")
        app.buttons["Accept"].tap()
        XCTAssertTrue(app.buttons["port-\(port)"].waitForExistence(timeout: 60), "port \(port) never listed")
        sleep(3)

        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        safari.open(page)
        sleep(5)
        attach(safari, "safari")
        let share = safari.buttons["ShareButton"].firstMatch
        if !share.waitForExistence(timeout: 5) { safari.buttons["MoreMenuButton"].firstMatch.tap(); sleep(1) }
        attach(safari, "menu")
        (share.exists ? share : safari.buttons["Share"].firstMatch).tap()
        sleep(3)
        attach(safari, "sheet")
        let paiSho = safari.cells["Pai Sho"].exists ? safari.cells["Pai Sho"] : safari.buttons["Pai Sho"].firstMatch
        XCTAssertTrue(paiSho.waitForExistence(timeout: 10), "Pai Sho not in the share sheet")
        paiSho.tap()
        let rows = safari.buttons.matching(NSPredicate(format: "label CONTAINS ':'"))
        let row = rows.matching(NSPredicate(format: "label CONTAINS %@", port)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 60), "port \(port) not listed")
        sleep(5)
        XCTAssertTrue(safari.staticTexts["Send the link to"].exists || safari.staticTexts["SEND THE LINK TO"].exists, "the heading names a link")
        XCTAssertEqual(rows.matching(NSPredicate(format: "label BEGINSWITH 'mac'")).count, 1, "only the site that takes text is listed")
        attach(safari, "pai-sho")
        row.tap()
        // "Sent to" shows for a second, then the sheet closes. It stays open
        // when a send fails.
        XCTAssertTrue(safari.staticTexts["Send the link to"].waitForNonExistence(timeout: 20), "never sent")
        XCTAssertTrue(safari.buttons["Cancel"].waitForNonExistence(timeout: 5), "the sheet never closed")
        attach(safari, "sent")
    }

    /// The whole screen: an app's own picture is cut off when an iPad is
    /// sideways. This one is whole, but lies on its side: `sips -r 270`.
    private func attachScreen(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
