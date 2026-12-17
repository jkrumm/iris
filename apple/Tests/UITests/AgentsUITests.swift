import XCTest

/// The Agents tab on the sample questions and pins of the fake composition.
final class AgentsUITests: IrisUITestCase {
  @MainActor
  private func launch() -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = SampleClock.arguments
    start(app)
    XCTAssertTrue(waitForPresence(app.descendants(matching: .any)["history.list"], timeout: 10))
    return app
  }

  @MainActor
  private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any)[identifier].firstMatch
  }

  @MainActor
  private func openAgents(_ app: XCUIApplication) {
    app.tabBars.buttons["Agents"].tap()
    XCTAssertTrue(waitForPresence(element("agents.view", in: app), timeout: 10))
  }

  /// The three record buttons are on the Agents tab and not on Settings; Text opens the composer from there.
  @MainActor
  func testTheRecordButtonsAreOnAgentsAndNotOnSettings() {
    let app = launch()
    openAgents(app)
    for identifier in ["record.start", "record.transcribe", "record.text"] {
      XCTAssertTrue(waitForPresence(element(identifier, in: app), timeout: 10), "\(identifier) on Agents")
    }
    element("record.text", in: app).tap()
    XCTAssertTrue(waitForPresence(app.buttons["composer.send"], timeout: 10), "Text opens the composer")
    app.buttons["composer.cancel"].tap()
    XCTAssertTrue(waitForAbsence(app.buttons["composer.send"], timeout: 10))

    app.tabBars.buttons["Settings"].tap()
    XCTAssertTrue(waitForPresence(element("settings.view", in: app), timeout: 10))
    XCTAssertTrue(waitForAbsence(element("record.start", in: app), timeout: 5), "Settings has no record buttons")
  }

  @MainActor
  func testAnsweringAnAskLowersTheBadge() {
    let app = launch()
    openAgents(app)
    let count = element("agents.openCount", in: app)
    XCTAssertTrue(waitForPresence(count, timeout: 10))
    XCTAssertEqual(count.label, "2")
    let badged = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "value CONTAINS '2'"), object: app.tabBars.buttons["Agents"])
    XCTAssertEqual(XCTWaiter().wait(for: [badged], timeout: 10), .completed)

    element("ask.option.now", in: app).tap()

    let one = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == '1'"), object: count)
    XCTAssertEqual(XCTWaiter().wait(for: [one], timeout: 10), .completed)
    let lowered = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "value CONTAINS '1'"), object: app.tabBars.buttons["Agents"])
    XCTAssertEqual(XCTWaiter().wait(for: [lowered], timeout: 10), .completed)
  }

  /// The tap on an ask notification: the app opens on the Agents tab with that ask shown in full, though it is not the most urgent.
  @MainActor
  func testAnAskNotificationTapOpensTheAskInTheAgentsTab() {
    let app = XCUIApplication()
    app.launchArguments = SampleClock.arguments + ["-IrisOpenAsk", "ask-report"]
    start(app)
    XCTAssertTrue(waitForPresence(element("agents.view", in: app), timeout: 15))
    XCTAssertTrue(waitForPresence(element("ask.option.short", in: app), timeout: 10))
  }

  @MainActor
  func testAPinCanBeHiddenAndShownAgain() {
    let app = launch()
    openAgents(app)
    let header = element("pin.header.usage", in: app)
    XCTAssertTrue(waitForPresence(header, timeout: 10))
    header.scrollIntoClearBand(of: element("agents.view", in: app), app: app)
    header.press(forDuration: 1.2)
    let hide = app.buttons["Hide on this device"]
    XCTAssertTrue(waitForPresence(hide, timeout: 10))
    hide.tap()
    XCTAssertTrue(waitForAbsence(element("pin.header.usage", in: app), timeout: 10))

    app.tabBars.buttons["Settings"].tap()
    let restore = app.buttons["settings.hidden.usage"]
    XCTAssertTrue(waitForPresence(element("settings.view", in: app), timeout: 10))
    var scrolls = 0
    while scrolls < 6, presence(of: restore, within: 2) == false {
      element("settings.view", in: app).swipeUp()
      scrolls += 1
    }
    XCTAssertTrue(waitForPresence(restore, timeout: 10))
    restore.scrollIntoClearBand(of: element("settings.view", in: app), app: app)
    restore.tap()
    XCTAssertTrue(waitForAbsence(restore, timeout: 10))

    openAgents(app)
    XCTAssertTrue(waitForPresence(element("pin.header.usage", in: app), timeout: 10))
  }

  @MainActor
  func testAnArtifactOpensFromTheListAndLeadsToItsConversation() {
    let app = launch()
    openAgents(app)
    let row = element("agents.artifacts", in: app)
    var scrolls = 0
    while scrolls < 6, presence(of: row, within: 2) == false {
      element("agents.view", in: app).swipeUp()
      scrolls += 1
    }
    XCTAssertTrue(waitForPresence(row, timeout: 10))
    // The last row of the screen: scrolled to the end it is clear of the floating bars.
    element("agents.view", in: app).swipeUp()
    row.tap()

    let item = element("artifacts.item", in: app)
    XCTAssertTrue(waitForPresence(item, timeout: 10))
    item.tap()
    XCTAssertTrue(waitForPresence(element("artifact.viewer.close", in: app), timeout: 10))

    element("artifacts.conversation", in: app).tap()
    XCTAssertTrue(waitForPresence(element("thread.view", in: app), timeout: 10))
  }
}
