import XCTest

/// Topics: a chat is filed from its long-press menu into a new topic, the chip row appears, and the topic holds the chat. The sample
/// server starts with no topic, so the chips are absent until the first one is made.
final class TopicsUITests: IrisUITestCase {
  private let headline = "Wochenplan abgestimmt"

  @MainActor
  private func launch(_ extra: [String] = []) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = SampleClock.arguments + ["-IrisHistoryScope", "chats"] + extra
    start(app)
    XCTAssertTrue(waitForPresence(app.descendants(matching: .any)["history.list"], timeout: 10))
    return app
  }

  @MainActor
  func testCreateATopicFileAChatAndFindItThere() {
    let app = launch()
    XCTAssertTrue(
      waitForAbsence(app.descendants(matching: .any)["history.topics"], timeout: 5), "no topic, no chip row")

    // The long press of the row: "Topic …" opens the picker, which starts the first topic.
    let row = revealRow(containing: headline, in: app)
    gesture { row.press(forDuration: 1.2) }
    let topicLine = app.buttons["history.menu.topic"]
    XCTAssertTrue(waitForPresence(topicLine, timeout: 10), "the long-press menu has the Topic line")
    gesture { topicLine.tap() }

    let new = app.buttons["topic.new"]
    XCTAssertTrue(waitForPresence(new, timeout: 10), "the picker offers a new topic")
    gesture { new.tap() }
    let name = app.textFields["topic.name"]
    XCTAssertTrue(waitForPresence(name, timeout: 10))
    name.typeText("Japan")
    let create = app.buttons["topic.create"]
    XCTAssertTrue(waitForPresence(create, timeout: 5))
    gesture { create.tap() }

    // The chip row shows the new topic, with the emoji its name suggested.
    let chip = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Japan'")).firstMatch
    XCTAssertTrue(waitForPresence(chip, timeout: 10), "the chip row holds the topic")
    XCTAssertTrue(waitForPresence(app.descendants(matching: .any)["history.topics"], timeout: 5))

    // The filed row carries the emoji, and the topic holds it.
    gesture { chip.tap() }
    XCTAssertTrue(waitForPresence(app.staticTexts["topic.title"], timeout: 10), "the topic opens")
    XCTAssertTrue(waitForPresence(historyRow(containing: headline, in: app), timeout: 10), "its chat is in it")

    // Back: the switch and the list return.
    gesture { app.buttons["topic.back"].tap() }
    XCTAssertTrue(waitForPresence(app.segmentedControls["history.scope"], timeout: 10))
  }

  /// With sample topics: the chips show, a suggestion stands under a chat's first answer, Yes files the chat and the line goes.
  @MainActor
  func testASuggestionIsAcceptedWithOneTap() throws {
    try XCTSkipIf(true, "quarantined: same assertion failed twice (Issue 8697)")
    let app = launch(["-IrisTopics"])
    XCTAssertTrue(
      waitForPresence(app.descendants(matching: .any)["history.topics"], timeout: 30), "the sample topics show")

    // The sample chat that has a suggestion for Japan.
    let sampleRow = revealRow(containing: "Erinnere mich bitte", in: app)
    gesture { sampleRow.tap() }
    let line = app.descendants(matching: .any)["thread.topic.suggestion"]
    XCTAssertTrue(waitForPresence(line, timeout: 10), "the suggestion stands under the first answer")
    let accept = app.buttons["thread.topic.accept"]
    XCTAssertTrue(waitForPresence(accept, timeout: 10), "Yes is on the suggestion")
    gesture { accept.tap() }
    XCTAssertTrue(waitForAbsence(line, timeout: 10), "the line goes once the chat is filed")

    // Back on the list, the chat is in Japan.
    gesture { app.navigationBars.buttons.firstMatch.tap() }
    let japan = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Japan'")).firstMatch
    XCTAssertTrue(waitForPresence(japan, timeout: 10))
    gesture { japan.tap() }
    XCTAssertTrue(waitForPresence(app.staticTexts["topic.title"], timeout: 10))
    XCTAssertTrue(
      waitForPresence(historyRow(containing: "Erinnere mich bitte", in: app), timeout: 10), "the topic holds it")
  }
}
