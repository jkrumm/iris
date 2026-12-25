import XCTest

/// The reply flow of a thread, walked once per appearance with a screenshot attached at every step, for the owner's
/// async review (docs/design/README.md). The fake pipeline answers a typed memo as it does a voice one, so the text reply runs
/// to its answer too. `scripts/reply-flow-shots.sh` runs it and exports the PNGs; every other run skips it, because the flows
/// are asserted by `ThreadUITests` and `CaptureUITests` and a green run throws the pictures away.
final class ReplyFlowReviewUITests: IrisUITestCase {
  private let takesPictures = ProcessInfo.processInfo.environment["IRIS_REPLY_FLOW_SHOTS"] == "1"

  override func setUpWithError() throws {
    try XCTSkipUnless(takesPictures, "this class runs under scripts/reply-flow-shots.sh")
  }

  /// The appearance outlives the test on the simulator, and every UI test class that runs after this one expects light.
  override func tearDown() {
    // The app ends first: switching appearance under a running app is what the next launch would have to terminate.
    super.tearDown()
    guard takesPictures else { return }
    MainActor.assumeIsolated { XCUIDevice.shared.appearance = .light }
  }

  @MainActor
  func testTextReplyLight() {
    textReply(appearance: .light, name: "light")
  }

  @MainActor
  func testTextReplyDark() {
    textReply(appearance: .dark, name: "dark")
  }

  @MainActor
  func testVoiceReplyLight() {
    voiceReply(appearance: .light, name: "light")
  }

  @MainActor
  func testVoiceReplyDark() {
    voiceReply(appearance: .dark, name: "dark")
  }

  @MainActor
  func testLockedRecordingLight() {
    lockedRecording(appearance: .light, name: "light")
  }

  @MainActor
  func testLockedRecordingDark() {
    lockedRecording(appearance: .dark, name: "dark")
  }

  /// Launches in `appearance` and opens the seeded chat thread: question, rendered answer, follow-up, the reply bar.
  @MainActor
  private func openThread(appearance: XCUIDevice.Appearance, name: String, stepMs: Int = 3000) -> XCUIApplication {
    XCUIDevice.shared.appearance = appearance

    let app = XCUIApplication()
    // A slower fake server, so the pending turn is still there when the screenshot is taken.
    app.launchArguments = SampleClock.arguments + ["-IrisFakeStepMs", "\(stepMs)"]
    start(app)
    let list = app.descendants(matching: .any)["history.list"]
    XCTAssertTrue(waitForPresence(list, timeout: 10))

    let row = revealRow(containing: "How the step runner retries a failed step", in: app)
    row.tap()

    XCTAssertTrue(waitForPresence(app.descendants(matching: .any)["thread.view"], timeout: 10))
    XCTAssertTrue(waitForPresence(app.staticTexts["And a hang guard, is that retried too?"], timeout: 10))
    shot(name, "1-thread")
    return app
  }

  @MainActor
  private func textReply(appearance: XCUIDevice.Appearance, name: String) {
    // The typed turn's pending bubble ends at its first tool, 15 % into the step: 20 s keeps it on screen for 3 s.
    let app = openThread(appearance: appearance, name: name, stepMs: 20_000)

    // The reply bar's field is bound to the thread.
    let field = app.descendants(matching: .any)["thread.reply.field"]
    XCTAssertTrue(waitForPresence(field, timeout: 5))
    field.tap()
    field.typeText("What about the narrow table?")
    let send = app.buttons["thread.reply.send"]
    XCTAssertTrue(waitForPresence(send, timeout: 5))
    shot(name, "2-text-composer")

    // Sent: the typed turn joins the thread with a pending answer, then the answer replaces it.
    send.tap()
    XCTAssertTrue(waitForPresence(app.staticTexts["What about the narrow table?"], timeout: 10))
    let pending = app.descendants(matching: .any)["thread.turn.pending"]
    let answer = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS %@", "fake answer to your message")).firstMatch
    XCTAssertTrue(awaitPending(pending, orAnswer: answer), "the pending turn shows before its answer")
    shot(name, "3-text-pending")
    XCTAssertTrue(waitForPresence(answer, timeout: 60))
    waitForFinishedTurn(app, timeout: 60)
    shot(name, "3b-text-answer")
  }

  @MainActor
  private func voiceReply(appearance: XCUIDevice.Appearance, name: String) {
    let app = openThread(appearance: appearance, name: name)

    // Hold to talk: the fake microphone feeds the real recorder pipeline, the outbox uploads and completes the memo.
    let pill = app.descendants(matching: .any)["thread.reply.voice"]
    XCTAssertTrue(waitForPresence(pill, timeout: 10))
    XCTAssertTrue(pill.isEnabled)
    pill.press(forDuration: 1.5)

    // The voice turn shows pending, then the answer replaces it.
    let pending = app.descendants(matching: .any)["thread.turn.pending"]
    let answer = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS %@", "fake answer to your voice memo")).firstMatch
    XCTAssertTrue(awaitPending(pending, orAnswer: answer), "the pending turn shows before its answer")
    shot(name, "4-voice-pending")
    XCTAssertTrue(waitForPresence(answer, timeout: 30))
    waitForFinishedTurn(app)
    shot(name, "5-voice-answer")
  }

  /// The recording that keeps running: a tap on the microphone starts a take bound to the thread, it goes on without a finger, the
  /// send button ends it.
  @MainActor
  private func lockedRecording(appearance: XCUIDevice.Appearance, name: String) {
    let app = openThread(appearance: appearance, name: name)

    let mic = app.descendants(matching: .any)["thread.reply.voice"]
    XCTAssertTrue(waitForPresence(mic, timeout: 10))
    mic.tap()
    let send = app.buttons["thread.reply.lock.send"]
    XCTAssertTrue(waitForPresence(send, timeout: 5))
    XCTAssertTrue(waitForPresence(app.buttons["thread.reply.lock.cancel"], timeout: 2))
    // Long enough to pass the minimum take (0.8 s), with no finger on the screen.
    sleep(1)
    shot(name, "6-locked-recording")

    send.tap()
    // The fake answers fast and a hosted runner is slow: the pending turn may be gone before it is queried, so the answer is what counts.
    let answer = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS %@", "fake answer to your voice memo")).firstMatch
    XCTAssertTrue(waitForPresence(answer, timeout: 30))
    XCTAssertTrue(waitForPresence(app.descendants(matching: .any)["thread.reply.voice"], timeout: 5))
  }

  /// Waits for the pending turn, which the slowed fake keeps up for several seconds, or for the answer when it replaced it
  /// already. `true` only when the pending turn was seen; the caller fails the test on `false`, so a missing pending picture
  /// cannot pass as a green run.
  @MainActor
  private func awaitPending(_ pending: XCUIElement, orAnswer answer: XCUIElement) -> Bool {
    let deadline = Date().addingTimeInterval(15)
    while Date() < deadline {
      if presence(of: pending, within: 1) == true { return true }
      if presence(of: answer, within: 1) == true { return false }
    }
    return false
  }

  /// The answer's text is there while it still streams in under the list of tools; the picture is of the finished turn.
  @MainActor
  private func waitForFinishedTurn(_ app: XCUIApplication, timeout: TimeInterval = 10) {
    for running in ["thread.turn.pending", "thread.turn.activity", "thread.turn.streaming"] {
      XCTAssertTrue(waitForAbsence(app.descendants(matching: .any)[running], timeout: timeout), running)
    }
  }

  @MainActor
  private func shot(_ appearance: String, _ step: String) {
    // An element is in the tree before its transition has ended.
    sleep(1)
    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    attachment.name = "reply-flow-\(step)-\(appearance)"
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
