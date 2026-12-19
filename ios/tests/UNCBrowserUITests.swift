import XCTest

final class UNCBrowserUITests: XCTestCase {
    func testRunningZombiesBrowser() throws {
        guard let bundle = ProcessInfo.processInfo.environment["BO2_ZOMBIES_TEST_BUNDLE"] else {
            throw XCTSkip("Requires a simulator app with installed Zombies assets.")
        }
        let game = XCUIApplication(bundleIdentifier: bundle)
        game.launch()
        defer { game.terminate() }
        game.buttons["zms"].tap()
        game.sheets.buttons["Local Play"].tap()
        let servers = game.buttons["unc-servers-chip"]
        XCTAssertTrue(servers.waitForExistence(timeout: 90))
        servers.tap()
        XCTAssertTrue(game.tables["unc-browser"].waitForExistence(timeout: 10))
        XCTAssertTrue(game.buttons["Zombies"].isSelected)
        let updated = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "Updated"),
                                               object: game.staticTexts["unc-status"])
        XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 20), .completed)
        game.buttons["Recent"].tap()
        XCTAssertTrue(game.buttons["Recent"].isSelected)
        XCTAssertTrue(game.buttons["Zombies"].isSelected)
        game.buttons["Popular"].tap()
        XCTAssertTrue(game.buttons["Popular"].isSelected)
        game.buttons["unc-server-filters"].tap()
        game.buttons["Status"].tap()
        game.buttons["In Match"].tap()
        for row in game.tables["unc-browser"].cells.allElementsBoundByIndex {
            XCTAssertFalse(row.staticTexts.allElementsBoundByIndex.contains { $0.label.contains("In lobby") })
        }
        game.buttons["unc-find-match"].tap()
        XCTAssertTrue(game.sheets.buttons["Zombies"].exists)
        XCTAssertFalse(game.sheets.buttons["Team Deathmatch"].exists)
    }

    func testModsMenuOffersMultiplayerAndZombies() {
        let app = XCUIApplication()
        app.launch()
        let mods = app.buttons["launcher-mods"]
        XCTAssertTrue(mods.waitForExistence(timeout: 10))
        mods.tap()
        let menu = app.alerts["Mods"]
        XCTAssertTrue(menu.buttons["Play Custom Multiplayer Folder"].exists)
        XCTAssertTrue(menu.buttons["Play Zombies With Perk Limit Removed"].exists)
        menu.buttons["Cancel"].tap()
        XCTAssertTrue(mods.isHittable)
    }

    func testModeCardsOfferSteamLocalAndFilteredDirectory() throws {
        guard let bundle = ProcessInfo.processInfo.environment["BO2_COMBINED_TEST_BUNDLE"] else {
            throw XCTSkip("Requires a combined simulator app with game files and local ownership.")
        }
        let app = XCUIApplication(bundleIdentifier: bundle)
        app.launch()
        defer { app.terminate() }
        for (card, mode) in [("mps", "Multiplayer"), ("zms", "Zombies")] {
            app.buttons[card].tap()
            let menu = app.sheets[mode]
            XCTAssertTrue(menu.buttons["Play Online with Steam"].exists)
            XCTAssertTrue(menu.buttons["Local Play"].exists)
            menu.buttons["UNC Servers / Find Match"].tap()
            XCTAssertTrue(app.tables["unc-browser"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.segmentedControls["unc-filter"].buttons[mode].isSelected)
            XCTAssertTrue(app.buttons["unc-find-match"].exists)
            XCUIDevice.shared.press(.home)
            app.activate()
            XCTAssertTrue(app.tables["unc-browser"].exists)
            app.navigationBars.buttons["Done"].tap()
        }
    }
}
