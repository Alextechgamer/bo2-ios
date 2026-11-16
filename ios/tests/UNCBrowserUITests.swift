import XCTest

final class UNCBrowserUITests: XCTestCase {
    func testDirectoryAndSteamNavigation() {
        let app = XCUIApplication()
        app.launch()
        app.buttons["unc-servers"].tap()
        XCTAssertTrue(app.tables["unc-browser"].waitForExistence(timeout: 5))
        let status = app.staticTexts["unc-status"]
        // Navigation must work even when the public directory is empty or offline.
        let loaded = NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@", "Updated", "Could not")
        expectation(for: loaded, evaluatedWith: status)
        waitForExpectations(timeout: 15)
        app.tables["unc-browser"].buttons["Multiplayer"].tap()
        XCTAssertTrue(app.tables["unc-browser"].buttons["Multiplayer"].isSelected)
        app.tables["unc-browser"].buttons["Zombies"].tap()
        XCTAssertTrue(app.tables["unc-browser"].buttons["Zombies"].isSelected)
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.tables["unc-browser"].waitForExistence(timeout: 5))
        app.navigationBars.buttons["Done"].tap()
        // Dismiss during a refresh, then reopen: no stale callback or modal trap.
        app.buttons["unc-servers"].tap()
        app.navigationBars.buttons["Done"].tap()
        app.buttons["mps"].tap()
        XCTAssertTrue(app.buttons["Play Online with Steam"].exists)
        app.buttons["Cancel"].tap()
        app.buttons["zms"].tap()
        XCTAssertTrue(app.buttons["Play Online with Steam"].exists)
        app.buttons["Cancel"].tap()
        app.buttons["Game Files"].tap()
        XCTAssertTrue(app.buttons["Use Imported Files"].exists)
        app.buttons["Download from Steam"].tap()
        XCTAssertTrue(app.staticTexts["Sign in to Steam first, then tap Game Files again."].waitForExistence(timeout: 5))
        XCTAssertEqual(app.state, .runningForeground)
    }
}
