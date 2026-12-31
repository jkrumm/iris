import XCTest

/// Speaking or typing to Hermes ends in that conversation and stays there, on the fake stack.
final class ConversationStartUITests: IrisUITestCase {
  @MainActor
  private func launch(_ arguments: [String] = []) -> XCUIApplication {
    let app = XCUIApplication()
    // A slow fake server: the running turn has to stay on screen long enough for a loaded runner to see it.
    app.launchArguments = SampleClock.arguments + ["-IrisFakeStepMs", "12000"] + arguments
    start(app)
    XCTAssertTrue(waitForPresence(element(app, "history.list"), timeout: 10))
    return app
  }

  @MainActor
  private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
    app.descendants(matching: .any)[identifier]
  }

  @MainActor
  private func text(_ app: XCUIApplication, containing words: String) -> XCUIElement {
    app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
  }

  /// Records a take with `button` and stops it.
  @MainActor
  private func take(_ app: XCUIApplication, with button: String) {
    let record = element(app, button)
    XCTAssertTrue(waitForPresence(record, timeout: 10))
    record.tap()
    let stop = element(app, "take.stop")
    XCTAssertTrue(waitForPresence(stop, timeout: 10))
    gesture { stop.tap() }
    XCTAssertTrue(waitForAbsence(element(app, "take.screen"), timeout: 15))
  }

  @MainActor
  private func typeReply(_ words: String, in app: XCUIApplication) {
    let field = element(app, "thread.reply.field")
    XCTAssertTrue(waitForPresence(field, timeout: 10))
    gesture { field.tap() }
    field.typeText(words)
    let send = app.buttons["thread.reply.send"]
    XCTAssertTrue(waitForPresence(send, timeout: 5))
    gesture { send.tap() }
  }

  @MainActor
  private func backToHistory(_ app: XCUIApplication) {
    let back = app.navigationBars.buttons.element(boundBy: 0)
    XCTAssertTrue(waitForPresence(back, timeout: 10))
    gesture { back.tap() }
    XCTAssertTrue(waitForPresence(element(app, "history.list"), timeout: 10))
    XCTAssertTrue(waitForPresence(element(app, "record.start"), timeout: 10), "Back is the History list")
  }

  @MainActor
  func testAHermesTakeEndsInItsConversationWithTheReplyStreaming() {
    let app = launch()
    take(app, with: "record.start")

    XCTAssertTrue(waitForPresence(element(app, "thread.view"), timeout: 10), "the take ends in its conversation")
    XCTAssertTrue(waitForPresence(app.navigationBars["New chat"], timeout: 5))
    XCTAssertTrue(waitForPresence(element(app, "thread.reply.field"), timeout: 10), "the reply bar is ready")
    XCTAssertTrue(waitForPresence(element(app, "thread.turn.streaming"), timeout: 60), "the reply streams in")
    XCTAssertTrue(element(app, "thread.reply.voice").isEnabled, "the microphone stays usable")
    XCTAssertTrue(waitForPresence(text(app, containing: "fake answer to your voice memo"), timeout: 40))
    backToHistory(app)
  }

  @MainActor
  func testAMessageSentWhileTheReplyRunsWaitsThenRunsInTheSameConversation() {
    // The first reply ends only after the follow-up is sent: typing it takes a loaded runner longer than any fixed step.
    let app = launch(["-IrisFakeHoldForFollowUp"])
    take(app, with: "record.start")
    XCTAssertTrue(waitForPresence(element(app, "thread.view"), timeout: 10))
    // The turn runs: its steps are on screen.
    XCTAssertTrue(waitForPresence(element(app, "thread.turn.activity"), timeout: 60))

    typeReply("And the Friday standup?", in: app)
    // The caption first: it lasts one step from here, the message stays.
    XCTAssertTrue(waitForPresence(text(app, containing: "Waiting for the current reply"), timeout: 10))
    XCTAssertTrue(waitForPresence(app.staticTexts["And the Friday standup?"], timeout: 10))

    XCTAssertTrue(waitForPresence(text(app, containing: "fake answer to your message"), timeout: 90))
    XCTAssertTrue(waitForPresence(element(app, "thread.view"), timeout: 2), "still the same conversation")
    XCTAssertTrue(waitForAbsence(text(app, containing: "Waiting for the current reply"), timeout: 5))
  }

  @MainActor
  func testATextToHermesOpensItsConversationAndAFollowUpLandsInIt() {
    let app = launch()
    let compose = element(app, "record.text")
    XCTAssertTrue(waitForPresence(compose, timeout: 10))
    compose.tap()
    let field = app.textViews["composer.field"]
    XCTAssertTrue(waitForPresence(field, timeout: 10))
    field.tap()
    field.typeText("Order a router")
    gesture { app.buttons["composer.send"].tap() }

    XCTAssertTrue(waitForPresence(element(app, "thread.view"), timeout: 15), "the text opens its conversation")
    XCTAssertTrue(waitForPresence(app.staticTexts["Order a router"], timeout: 10))
    XCTAssertTrue(waitForPresence(text(app, containing: "fake answer to your message"), timeout: 60))

    typeReply("And a switch?", in: app)
    XCTAssertTrue(waitForPresence(app.staticTexts["And a switch?"], timeout: 10))
    XCTAssertTrue(waitForPresence(app.staticTexts["Order a router"], timeout: 2), "both in one conversation")
    backToHistory(app)
  }

  private let chatRow = "How the step runner retries a failed step"
  private let chatReply = "And a hang guard, is that retried too?"

  /// Opens the sample chat on a place that survives the relaunch, then ends the app.
  @MainActor
  private func leaveTheAppOnTheChat(keeping place: [String]) {
    let app = launch(place)
    gesture { revealRow(containing: chatRow, in: app).tap() }
    XCTAssertTrue(waitForPresence(app.staticTexts[chatReply], timeout: 15))
    app.terminate()
  }

  @MainActor
  func testTheNextStartOpensTheConversationThatWasOnScreen() {
    let place = ["-IrisKeepPlace", UUID().uuidString]
    leaveTheAppOnTheChat(keeping: place)

    let app = XCUIApplication()
    app.launchArguments = SampleClock.arguments + place
    start(app)
    XCTAssertTrue(waitForPresence(app.staticTexts[chatReply], timeout: 20), "the conversation is on screen again")
    backToHistory(app)
  }

  @MainActor
  func testALinkWinsOverTheConversationThatWasOnScreen() {
    let place = ["-IrisKeepPlace", UUID().uuidString]
    leaveTheAppOnTheChat(keeping: place)

    let app = XCUIApplication()
    let other = "d2b1c8e3-5f72-4a49-8b26-4e9f7c3a8d51"
    app.launchArguments = SampleClock.arguments + place + ["-IrisOpenURL", "iris://memo/\(other)"]
    start(app)
    XCTAssertTrue(waitForPresence(app.staticTexts["Show me the migration for it."], timeout: 20))
    XCTAssertTrue(waitForAbsence(app.staticTexts[chatReply], timeout: 3))
    backToHistory(app)
  }

  @MainActor
  func testATranscriptTakeEndsOnTheList() {
    let app = launch()
    take(app, with: "record.transcribe")
    XCTAssertTrue(waitForPresence(element(app, "record.start"), timeout: 10))
    XCTAssertTrue(waitForAbsence(element(app, "thread.view"), timeout: 3))
    XCTAssertTrue(waitForAbsence(element(app, "memo.detail"), timeout: 1))
  }
}
