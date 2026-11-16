import XCTest

final class UNCBrowserUITests: XCTestCase {
    func testDirectoryAndSteamNavigation() {
        let app = XCUIApplication()
        app.launch()
        app.buttons["unc-servers"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Browse only.")).firstMatch.waitForExistence(timeout: 5))
        let status = app.staticTexts["unc-status"]
        let loaded = NSPredicate(format: "label CONTAINS %@", "Updated")
        expectation(for: loaded, evaluatedWith: status)
        waitForExpectations(timeout: 15)
        XCTAssertGreaterThan(app.tables.cells.count, 0)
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
