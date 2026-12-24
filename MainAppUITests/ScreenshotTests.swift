import XCTest

/// Проходит по основным экранам и сохраняет снимки: они попадают в артефакты сборки.
@MainActor
final class ScreenshotTests: XCTestCase {
    override func setUp() async throws {
        continueAfterFailure = false
    }

    func testStart() {
        open("01-start")
    }

    func testStartWithLargeText() {
        open("02-start-large-text", arguments: [
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL",
        ])
    }

    private func open(_ name: String, arguments: [String] = []) {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        XCTAssertTrue(app.staticTexts["app-name"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["version"].isHittable)
        // Дверь открывается около секунды; снимок нужен после неё.
        Thread.sleep(forTimeInterval: 2)

        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
