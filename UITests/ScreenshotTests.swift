import XCTest

/// App Store screenshots, taken on Jellyfin's public demo server (public domain and Creative Commons films).
/// Run with `scripts/screenshots.sh`, which pulls the images out of the test results.
@MainActor
final class ScreenshotTests: XCTestCase {
    let app = XCUIApplication()

    func testScreenshots() {
        continueAfterFailure = false
        app.launchArguments = ["-screenshots"]
        app.launch()
        // Signing in to the demo and loading Home takes a moment on a cold start.
        XCTAssert(app.staticTexts["Latest Movies"].waitForExistence(timeout: 60), "Home never loaded")
        settle()
        snap("1-home")

        open("Dracula, 1931")
        snap("2-detail")
        back()

        open("Pioneer One, 2010")
        snap("3-series")
        back()

        tab("Search")
        // Search indexes the whole library before it shows its suggestions.
        settle(10)
        snap("4-search")

        tab("Settings")
        settle()
        snap("5-settings")
    }

    // MARK: helpers

    private func snap(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Time for artwork to arrive and focus animations to finish.
    private func settle(_ seconds: TimeInterval = 4) {
        Thread.sleep(forTimeInterval: seconds)
    }

    private func open(_ title: String) {
        #if os(tvOS)
        focus(containing: title)
        XCUIRemote.shared.press(.select)
        #else
        // The poster, labelled exactly; a Continue Watching card's label runs on, and tapping its middle plays.
        let card = app.buttons.matching(NSPredicate(format: "label == %@", title)).firstMatch
        for _ in 0..<8 where !card.isHittable { app.swipeUp() }
        card.tap()
        #endif
        // The demo server resizes art on the fly, so a detail page's header can take a while.
        settle(12)
    }

    private func back() {
        #if os(tvOS)
        XCUIRemote.shared.press(.menu)
        #else
        app.navigationBars.buttons.element(boundBy: 0).tap()
        #endif
        settle(2)
    }

    private func tab(_ name: String) {
        #if os(tvOS)
        // Up until the tab bar has focus, then across to the tab.
        for _ in 0..<12 where !focused.label.contains("Home") && !focused.label.contains("Search") && !focused.label.contains("Settings") {
            XCUIRemote.shared.press(.up)
        }
        focusAlong(containing: name, direction: .right)
        XCUIRemote.shared.press(.select)
        #else
        // iPad draws the tabs along the top rather than in a tab bar.
        let bar = app.tabBars.buttons[name]
        (bar.exists ? bar : app.buttons.matching(NSPredicate(format: "label == %@", name)).firstMatch).tap()
        #endif
    }

    #if os(tvOS)
    private var focused: XCUIElement {
        app.descendants(matching: .any).element(matching: NSPredicate(format: "hasFocus == true"))
    }

    /// Down through the rows, along each, until something with `title` in its label has focus.
    private func focus(containing title: String) {
        for _ in 0..<10 {
            if focused.label.contains(title) { return }
            XCUIRemote.shared.press(.down)
            if focused.label.contains(title) { return }
            if focusAlong(containing: title, direction: .right, steps: 12) { return }
            for _ in 0..<12 { XCUIRemote.shared.press(.left) }
        }
        XCTFail("couldn't focus \(title)")
    }

    @discardableResult
    private func focusAlong(containing title: String, direction: XCUIRemote.Button, steps: Int = 6) -> Bool {
        for _ in 0..<steps {
            if focused.label.contains(title) { return true }
            XCUIRemote.shared.press(direction)
        }
        return focused.label.contains(title)
    }
    #endif
}
