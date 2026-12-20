import XCTest

/// Record from anywhere: start on History, browse with the banner, come back through it, stop. On fake capture.
final class TakeUITests: IrisUITestCase {
  @MainActor
  private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
    app.descendants(matching: .any)[identifier]
  }

  @MainActor
  func testStartFromHistoryBrowseWithTheBannerReturnAndStop() {
    let app = XCUIApplication()
    app.launchArguments = SampleClock.arguments
    start(app)
    XCTAssertTrue(waitForPresence(element(app, "history.list"), timeout: 10))

    // Start from History: the record control above the tab bar opens the take screen.
    let record = element(app, "record.start")
    XCTAssertTrue(waitForPresence(record, timeout: 10))
    record.tap()
    XCTAssertTrue(waitForPresence(element(app, "take.screen"), timeout: 10))
    XCTAssertTrue(waitForPresence(element(app, "take.timer"), timeout: 2))
    XCTAssertTrue(waitForAbsence(element(app, "take.banner"), timeout: 1), "the full screen replaces the banner")

    // Browse: minimizing leaves the compact banner, and it follows to another tab.
    element(app, "take.minimize").tap()
    XCTAssertTrue(waitForPresence(element(app, "take.banner"), timeout: 10))
    XCTAssertTrue(waitForAbsence(element(app, "take.screen"), timeout: 1))
    app.tabBars.buttons["Agents"].tap()
    XCTAssertTrue(waitForPresence(element(app, "agents.view"), timeout: 10))
    XCTAssertTrue(waitForPresence(element(app, "take.banner"), timeout: 10), "the banner stays on every screen")
    app.tabBars.buttons["History"].tap()

    // Tapping the banner returns to the full take.
    let open = element(app, "take.banner.open")
    XCTAssertTrue(waitForPresence(open, timeout: 10))
    open.tap()
    XCTAssertTrue(waitForPresence(element(app, "take.screen"), timeout: 10))

    // Stop: the take ends and sends; neither the screen nor the banner stays, and the app is in its conversation.
    element(app, "take.stop").tap()
    XCTAssertTrue(waitForAbsence(element(app, "take.screen"), timeout: 15))
    XCTAssertTrue(waitForAbsence(element(app, "take.banner"), timeout: 15))
    XCTAssertTrue(waitForPresence(element(app, "thread.view"), timeout: 10))
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(waitForPresence(element(app, "history.list"), timeout: 10))
    XCTAssertTrue(waitForPresence(element(app, "record.start"), timeout: 10), "the record control is back")
  }

  @MainActor
  func testTheLiveTranscriptAppearsWhileRecordingAndGoesWithTheTake() {
    let app = XCUIApplication()
    app.launchArguments = SampleClock.arguments
    start(app)
    XCTAssertTrue(waitForPresence(element(app, "history.list"), timeout: 10))

    element(app, "record.start").tap()
    XCTAssertTrue(waitForPresence(element(app, "take.screen"), timeout: 10))
    // The scripted recognizer follows the fake microphone: its first words appear on the take screen.
    let preview = element(app, "take.preview")
    XCTAssertTrue(waitForPresence(preview, timeout: 15))
    XCTAssertTrue(
      waitFor(preview, where: "value CONTAINS[c] %@", "Remind me", timeout: 15), "the preview shows the first words")

    gesture { element(app, "take.discard").tap() }
    let confirm = app.buttons["take.discard.confirm"].firstMatch
    XCTAssertTrue(waitForPresence(confirm, timeout: 10))
    gesture { confirm.tap() }
    XCTAssertTrue(waitForAbsence(element(app, "take.screen"), timeout: 15))
    XCTAssertTrue(waitForAbsence(preview, timeout: 2), "the transcript goes with the take")
  }

  @MainActor
  func testDiscardingTheTakeLeavesNothingBehind() {
    let app = XCUIApplication()
    app.launchArguments = SampleClock.arguments
    start(app)
    XCTAssertTrue(waitForPresence(element(app, "history.list"), timeout: 10))

    element(app, "record.start").tap()
    XCTAssertTrue(waitForPresence(element(app, "take.screen"), timeout: 10))
    element(app, "take.discard").tap()
    let confirm = app.buttons["take.discard.confirm"].firstMatch
    XCTAssertTrue(waitForPresence(confirm, timeout: 10))
    confirm.tap()

    XCTAssertTrue(waitForAbsence(element(app, "take.screen"), timeout: 15))
    XCTAssertTrue(waitForAbsence(element(app, "take.banner"), timeout: 1))
  }
}
