import XCTest

/// The welcome screen's community links: Discord, email and GitHub issues sit
/// below the "Made by Graphic Meat" credit. They are not clicked here, which
/// would leave the app for a browser or Mail.
final class WelcomeLinksTests: XCTestCase {

    @MainActor
    func testCommunityLinksSitBelowTheCredit() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        let create = app.buttons["welcome-create"]
        if !create.waitForExistence(timeout: 10) {
            app.typeKey("n", modifierFlags: .command)
        }
        XCTAssertTrue(create.waitForExistence(timeout: 10), "No welcome screen")

        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = "welcome-links"
        shot.lifetime = .keepAlways
        add(shot)

        func element(_ id: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: id).firstMatch
        }

        let credit = element("welcome-credit")
        XCTAssertTrue(credit.exists, "welcome-credit missing")
        for id in ["welcome-discord", "welcome-email", "welcome-issues"] {
            let link = element(id)
            XCTAssertTrue(link.exists, "\(id) missing")
            guard link.exists, credit.exists else { continue }
            XCTAssertTrue(link.isHittable, "\(id) not hittable")
            XCTAssertGreaterThanOrEqual(link.frame.minY, credit.frame.maxY,
                                        "\(id) not below the credit")
        }
    }
}
