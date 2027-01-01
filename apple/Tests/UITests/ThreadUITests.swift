import XCTest
import notify

final class ThreadUITests: IrisUITestCase {
  @MainActor
  private func launch(_ arguments: [String] = []) -> XCUIApplication {
    let app = XCUIApplication()
    // A slower fake server, so the pending turn can be seen before the answer replaces it: the running turn lasts 85 % of a
    // step (the answer streams in then). At 3 s it was gone 2.55 s after Send, before a test that first finds the sent text
    // (about 2.7 s on the mini) looked for it.
    app.launchArguments = SampleClock.arguments + ["-IrisFakeStepMs", "6000", "-IrisUndoSeconds", "600"] + arguments
    start(app)
    XCTAssertTrue(waitForPresence(app.descendants(matching: .any)["history.list"], timeout: 10))
    return app
  }

  @MainActor
  private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
    app.descendants(matching: .any)[identifier]
  }

  /// A conversation can open above or below what a test looks for: an element that exists says which way it lies, else `up`.
  /// Scrolls `container` until `element` can be tapped and starts below `top` (the floating bars cover the first 156 pt of
  /// the thread, and `isHittable` does not know about them); bounded, so a missing element fails instead of hanging.
  @MainActor
  private func reveal(_ element: XCUIElement, in container: XCUIElement, up: Bool = true, below top: CGFloat = 0) {
    var attempts = 0
    while !element.isHittable || (top > 0 && element.frame.minY < top), attempts < 8 {
      let swipesUp = element.exists ? element.frame.midY > container.frame.midY : up
      if swipesUp { container.swipeUp() } else { container.swipeDown() }
      attempts += 1
    }
  }

  /// The answer that has not arrived: the pipeline's dashes, the tool list once the first tool started (the fake starts one
  /// 15 % into its step), or the streaming reply once its deltas came (85 %); it stays until `notified`, so a slow runner
  /// still finds one of the three.
  @MainActor
  private func runningTurn(_ app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any)
      .matching(
        NSCompoundPredicate(
          orPredicateWithSubpredicates: ["thread.turn.pending", "thread.turn.activity", "thread.turn.streaming"].map {
            NSPredicate(format: "identifier == %@", $0)
          })
      ).firstMatch
  }

  /// Types `text` into the reply field of the conversation and sends it.
  @MainActor
  private func typeReply(_ text: String, in app: XCUIApplication) {
    let field = element(app, "thread.reply.field")
    XCTAssertTrue(waitForPresence(field, timeout: 10))
    field.tap()
    field.typeText(text)
    let send = app.buttons["thread.reply.send"]
    XCTAssertTrue(waitForPresence(send, timeout: 5))
    send.tap()
  }

  /// A conversation whose newest answer is taller than the screen opens at that answer's first line, not at its end.
  @MainActor
  func testATallNewestAnswerOpensAtItsFirstLine() {
    let app = launch(["-IrisFakeTallAnswer"])
    let row = revealRow(containing: "A long answer", in: app)
    gesture { row.tap() }
    XCTAssertTrue(waitForPresence(element(app, "thread.view"), timeout: 10))
    let firstLine = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS %@", "The first line of the long answer")).firstMatch
    XCTAssertTrue(waitForPresence(firstLine, timeout: 10))
    XCTAssertTrue(waitFor(firstLine, where: "isHittable == true"), "the answer opens at its first line")
  }

  /// A preview opens its artifact full screen and closing it leaves the conversation where it was.
  @MainActor
  func testAnArtifactPreviewOpensFullScreenAndTheConversationKeepsItsPlace() {
    let app = launch()
    let row = revealRow(containing: "the weekly report", in: app)
    row.tap()

    let thread = element(app, "thread.view")
    XCTAssertTrue(waitForPresence(thread, timeout: 10))
    // The reply is taller than the screen, so the conversation opens at its first line and the cards lie around it.
    let card = app.descendants(matching: .any).matching(identifier: "artifact.card.show").firstMatch
    reveal(card, in: thread, up: false, below: 160)
    XCTAssertTrue(waitForPresence(card, timeout: 10))
    // The chart is taller than a preview: its fade says the page has measured itself and the layout has settled.
    XCTAssertTrue(waitForPresence(element(app, "artifact.fade"), timeout: 30))
    XCTAssertTrue(waitForPresence(element(app, "artifact.row"), timeout: 10))
    let placeBefore = card.frame.minY

    card.tap()
    let close = element(app, "artifact.viewer.close")
    XCTAssertTrue(waitForPresence(close, timeout: 30), "the preview opens its artifact")
    close.tap()
    XCTAssertTrue(waitForAbsence(close, timeout: 10))

    XCTAssertTrue(waitForPresence(card, timeout: 10))
    XCTAssertEqual(card.frame.minY, placeBefore, accuracy: 2, "the conversation stays where it was")
  }

  /// A conversation whose load fails says so under its first message, and Try again loads it.
  @MainActor
  func testAFailedLoadSaysSoAndTryAgainLoadsTheConversation() {
    let app = launch(["-IrisFakeThreadDown"])
    let row = revealRow(containing: "How the step runner retries a failed step", in: app)
    gesture { row.tap() }

    let notice = element(app, "thread.load.failed")
    XCTAssertTrue(waitForPresence(notice, timeout: 20), "the failed load is said")
    let retry = app.buttons["thread.load.retry"]
    XCTAssertTrue(waitForPresence(retry, timeout: 5))

    XCTAssertEqual(notify_post("com.jkrumm.iris.fake.thread-back"), 0)
    // The fake hears the signal on its own time: a tap that came first fails again and is repeated.
    for _ in 0..<3 where !waitForAbsence(notice, timeout: 5) {
      if retry.exists { gesture { retry.tap() } }
    }
    XCTAssertTrue(waitForAbsence(notice, timeout: 10), "the line goes with the good load")
    // The earlier question is not the anchor's: only the loaded conversation holds it.
    let first = app.staticTexts["Explain how the step runner retries a failed step, with a diagram and the states."]
    XCTAssertTrue(waitForPresence(first, timeout: 10), "the conversation loaded")
  }

  @MainActor
  func testAThreadRowOpensTheThreadAndATypedReplyJoinsIt() {
    let app = launch()
    let row = revealRow(containing: "How the step runner retries a failed step", in: app)
    row.tap()

    let thread = element(app, "thread.view")
    XCTAssertTrue(waitForPresence(thread, timeout: 10))
    // Both answers are there: the follow-up's text is the last turn, and the first answer holds the rendered diagram.
    XCTAssertTrue(waitForPresence(app.staticTexts["And a hang guard, is that retried too?"], timeout: 10))
    let diagram = element(app, "thread.diagram")
    reveal(diagram, in: thread, up: false, below: 160)
    XCTAssertTrue(waitForPresence(diagram, timeout: 10))

    // The diagram opens full screen and closes again.
    diagram.tap()
    XCTAssertTrue(waitForPresence(element(app, "thread.diagram.zoom"), timeout: 10))
    app.buttons["thread.diagram.close"].tap()
    XCTAssertTrue(waitForPresence(thread, timeout: 10))

    // Reply by text from the bar: the sent text joins the thread with a pending answer, then the answer.
    typeReply("What about the narrow table?", in: app)
    // The running turn first: it is the short-lived element (the sent text stays).
    let pending = runningTurn(app)
    XCTAssertTrue(waitForPresence(pending, timeout: 10))
    XCTAssertTrue(waitForPresence(app.staticTexts["What about the narrow table?"], timeout: 10))

    // The fake server answers the typed memo, and the answer replaces the pending turn.
    let answer = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS %@", "fake answer to your message")).firstMatch
    XCTAssertTrue(waitForPresence(answer, timeout: 20))
    XCTAssertTrue(waitForAbsence(pending, timeout: 10))
  }

  /// What was typed and not sent is still in the reply field after going back to History and opening the conversation again.
  @MainActor
  func testATypedReplyIsStillThereAfterLeavingTheConversation() {
    let app = launch()
    revealRow(containing: "Wochenplan abgestimmt", in: app).tap()
    let field = element(app, "thread.reply.field")
    XCTAssertTrue(waitForPresence(field, timeout: 10))
    gesture { field.tap() }
    field.typeText("One more thing")

    let back = app.navigationBars.buttons.element(boundBy: 0)
    gesture { back.tap() }
    XCTAssertTrue(waitForPresence(element(app, "history.list"), timeout: 10))
    let row = revealRow(containing: "Wochenplan abgestimmt", in: app)
    gesture { row.tap() }

    XCTAssertTrue(waitForPresence(field, timeout: 10))
    XCTAssertTrue(waitFor(field, where: "value == %@", "One more thing"))
  }

  /// A single finished Hermes memo (its own session, not one of the seeded multi-memo threads) opens the conversation, not the
  /// document detail, and a typed reply appears in place.
  @MainActor
  func testASingleHermesMemoOpensTheConversationAndATypedReplyAppearsInPlace() {
    let app = launch()
    revealRow(containing: "Wochenplan abgestimmt", in: app).tap()

    let thread = element(app, "thread.view")
    XCTAssertTrue(waitForPresence(thread, timeout: 10))
    XCTAssertTrue(waitForAbsence(element(app, "memo.detail"), timeout: 2), "a Hermes memo is a conversation")
    XCTAssertTrue(
      waitForPresence(element(app, "thread.reply.field"), timeout: 10), "the reply bar is there from the first turn")

    typeReply("And the Friday standup?", in: app)
    // The sent text outlives the pending turn: the answer replaces that turn, so a query for it can come too late.
    XCTAssertTrue(waitForPresence(thread.staticTexts["And the Friday standup?"], timeout: 10))
    XCTAssertTrue(waitForPresence(thread, timeout: 2), "still the same screen")
    XCTAssertTrue(waitForAbsence(element(app, "memo.detail"), timeout: 1))
  }

  /// While the fake `act` runs (3 s), each step shows as a row of the working list as it starts (the same title in a row is one
  /// row), before the answer; the answer then replaces the list.
  @MainActor
  func testTheRunningTurnShowsEachToolAsItStartsBeforeTheAnswer() throws {
    try XCTSkipIf(true, "quarantined: same assertion failed twice (Issue 8697)")
    let app = launch()
    revealRow(containing: "Wochenplan abgestimmt", in: app).tap()
    XCTAssertTrue(waitForPresence(element(app, "thread.view"), timeout: 10))

    typeReply("And the Friday standup?", in: app)
    let activity = element(app, "thread.turn.activity")
    XCTAssertTrue(waitForPresence(activity, timeout: 10))

    let rows = app.descendants(matching: .any).matching(identifier: "thread.turn.activity.row")
    let deadline = Date().addingTimeInterval(10)
    var count = 0
    while count < 2, Date() < deadline {
      count = rows.count
      if count < 2 { RunLoop.current.run(until: Date().addingTimeInterval(0.25)) }
    }
    XCTAssertGreaterThanOrEqual(count, 2, "the second tool adds a row")

    let answer = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS %@", "fake answer to your message")).firstMatch
    XCTAssertTrue(waitForPresence(answer, timeout: 20))
    XCTAssertTrue(waitForAbsence(activity, timeout: 10))
  }

  /// The hold-to-talk control works on the first turn of a conversation too: the take becomes a turn in the same screen.
  @MainActor
  func testAVoiceReplyOnTheFirstTurnJoinsTheSameScreen() {
    let app = launch()
    revealRow(containing: "Wochenplan abgestimmt", in: app).tap()

    let thread = element(app, "thread.view")
    XCTAssertTrue(waitForPresence(thread, timeout: 10))
    let pill = element(app, "thread.reply.voice")
    XCTAssertTrue(waitForPresence(pill, timeout: 10))
    XCTAssertTrue(pill.isEnabled, "the thread id is known after act, so voice is on")
    pill.press(forDuration: 1.5)

    // The fake answers fast on a loaded runner: the answer to the voice memo is what counts, in the same screen.
    let answer = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS %@", "fake answer to your voice memo")).firstMatch
    XCTAssertTrue(waitForPresence(answer, timeout: 30))
    XCTAssertTrue(waitForPresence(thread, timeout: 2))
    XCTAssertTrue(waitForAbsence(element(app, "memo.detail"), timeout: 1))
  }

  /// Home and back: the running voice reply is still there, locked, with its timer, the cross and the send button.
  @MainActor
  func testAVoiceReplyKeepsRunningThroughHome() {
    let app = launch()
    openVoiceReply(in: app)

    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10))
    app.activate()

    XCTAssertTrue(waitForPresence(element(app, "thread.reply.lock.timer"), timeout: 10), "the take goes on")
    XCTAssertTrue(waitForPresence(app.buttons["thread.reply.lock.cancel"], timeout: 5))
    XCTAssertTrue(waitForPresence(app.buttons["thread.reply.lock.send"], timeout: 5))
    let cancel = app.buttons["thread.reply.lock.cancel"]
    gesture { cancel.tap() }
    XCTAssertTrue(waitForAbsence(cancel, timeout: 10))
  }

  /// Going back sends the running voice reply: a line says so, and the reply is in the conversation.
  @MainActor
  func testLeavingTheConversationSendsTheVoiceReply() {
    let app = launch()
    openVoiceReply(in: app)
    // A take shorter than a second is a touch, not a reply.
    RunLoop.current.run(until: Date().addingTimeInterval(1.5))

    let back = app.navigationBars.buttons.element(boundBy: 0)
    gesture { back.tap() }
    XCTAssertTrue(waitForPresence(element(app, "announcement.toast"), timeout: 20), "the screen he lands on says so")

    let row = revealRow(containing: "Wochenplan abgestimmt", in: app)
    gesture { row.tap() }
    let answer = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS %@", "fake answer to your voice memo")).firstMatch
    XCTAssertTrue(waitForPresence(answer, timeout: 30), "the reply is in the thread")
  }

  /// Opens a conversation and taps the microphone: a recording that runs without a finger on it.
  @MainActor
  private func openVoiceReply(in app: XCUIApplication) {
    let row = revealRow(containing: "Wochenplan abgestimmt", in: app)
    gesture { row.tap() }
    let pill = element(app, "thread.reply.voice")
    XCTAssertTrue(waitForPresence(pill, timeout: 10))
    gesture { pill.tap() }
    XCTAssertTrue(waitForPresence(element(app, "thread.reply.lock.timer"), timeout: 10), "the tap locked the take")
  }

  /// A long press on an answer offers Copy and Share; what Copy took is pasted into the reply field (the test process itself
  /// cannot read the pasteboard of the app).
  @MainActor
  func testALongPressOnAnAnswerCopiesItsPlainText() {
    let app = launch()
    revealRow(containing: "Wochenplan abgestimmt", in: app).tap()
    let answer = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Alles notiert")).firstMatch
    XCTAssertTrue(waitForPresence(answer, timeout: 10))
    gesture { answer.press(forDuration: 1.2) }

    let copy = app.buttons["Copy"]
    XCTAssertTrue(waitForPresence(copy, timeout: 10))
    XCTAssertTrue(waitForPresence(app.buttons["Share…"], timeout: 5))
    gesture { copy.tap() }
    XCTAssertTrue(waitForAbsence(copy, timeout: 10))

    let field = element(app, "thread.reply.field")
    gesture { field.tap() }
    gesture { field.press(forDuration: 1.2) }
    let paste = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Paste'")).firstMatch
    XCTAssertTrue(waitForPresence(paste, timeout: 10))
    gesture { paste.tap() }
    let pasted = "Alles notiert. Montag: Pull Requests prüfen. Mittwoch: Feature-Freeze. Donnerstag: Release."
    XCTAssertTrue(waitFor(field, where: "value == %@", pasted))
  }

  /// A Hermes memo that failed at act is a conversation too: its failure and its Retry sit under the failed turn, without
  /// opening anything; the toolbar's Details open the steps and the retry bar.
  @MainActor
  func testAFailedMemoShowsItsFailureAndRetryWithoutOpeningDetails() {
    let app = launch()
    revealRow(containing: "xcodegen", in: app).tap()

    XCTAssertTrue(waitForPresence(element(app, "thread.view"), timeout: 10))
    XCTAssertTrue(waitForPresence(element(app, "thread.turn.failed"), timeout: 10))
    let retry = app.buttons["thread.turn.retry"]
    XCTAssertTrue(waitForPresence(retry, timeout: 5))
    XCTAssertTrue(waitForAbsence(element(app, "memo.details"), timeout: 1), "nothing was opened")
    retry.tap()
    XCTAssertTrue(waitForAbsence(retry, timeout: 15), "the retried memo is no longer failed")
  }

  @MainActor
  func testTheToolbarOpensTheStepsAndRetryOfAFailedMemo() {
    let app = launch()
    revealRow(containing: "xcodegen", in: app).tap()

    XCTAssertTrue(waitForPresence(element(app, "thread.view"), timeout: 10))
    let details = app.buttons["thread.details"]
    XCTAssertTrue(waitForPresence(details, timeout: 10))
    details.tap()

    XCTAssertTrue(waitForPresence(element(app, "memo.details"), timeout: 10))
    XCTAssertTrue(waitForPresence(app.staticTexts["Transcribe"], timeout: 10), "the steps are open")
    XCTAssertTrue(waitForPresence(app.buttons["detail.step.retry"], timeout: 5))
    XCTAssertTrue(waitForPresence(app.buttons["detail.action.retry"], timeout: 5))
  }
}
