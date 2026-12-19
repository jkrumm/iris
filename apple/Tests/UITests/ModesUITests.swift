import XCTest

/// The two modes on the fake stack: the record row's Hermes button starts a Hermes take, its Transcribe button a Transcribe
/// take and its Text button opens the composer, which sends to Hermes or as a transcript; a memo's detail shows what Hermes made of it; play a reply, and the Settings that go with them.
final class ModesUITests: IrisUITestCase {
  @MainActor
  private func launch() -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = SampleClock.arguments
    start(app)
    XCTAssertTrue(waitForPresence(element(app, "history.list"), timeout: 10))
    return app
  }

  @MainActor
  private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
    app.descendants(matching: .any)[identifier]
  }

  @MainActor
  private func waitUntilGone(_ element: XCUIElement, timeout: TimeInterval = 15) {
    expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: element)
    waitForExpectations(timeout: timeout)
  }

  @MainActor
  private func waitForLabel(_ element: XCUIElement, _ label: String, timeout: TimeInterval = 15) {
    expectation(for: NSPredicate(format: "label == %@", label), evaluatedWith: element)
    waitForExpectations(timeout: timeout)
  }

  /// Taps `target` until `result` shows up. A tap on a loaded simulator now and then lands while the list is still settling
  /// under the glass bars and does nothing; the retry is only made while the result is absent, so it never acts twice.
  @MainActor
  private func tap(_ target: XCUIElement, until result: XCUIElement) {
    for _ in 0..<3 {
      target.tap()
      if waitForPresence(result, timeout: 5) { return }
    }
    XCTAssertTrue(
      waitForPresence(result, timeout: 10), "tapping \(target.identifier) did not open \(result.identifier)")
  }

  /// Opens the History row of a transcript memo, which keeps the document detail (the list is lazy: scrolled to until the row is
  /// in the tree).
  @MainActor
  private func openRow(containing text: String, in app: XCUIApplication) {
    let row = revealRow(containing: text, in: app)
    tap(row, until: element(app, "memo.detail"))
  }

  /// Opens the History row of a Hermes memo, which is a conversation, and from its toolbar the memo's Details sheet.
  @MainActor
  private func openDetails(containing text: String, in app: XCUIApplication) {
    let row = revealRow(containing: text, in: app)
    tap(row, until: element(app, "thread.view"))
    let details = app.buttons["thread.details"]
    tap(details, until: element(app, "memo.details"))
  }

  /// Settings is a lazy list: swipes up until `target` is on screen.
  @MainActor
  private func scrollSettings(to target: XCUIElement, in app: XCUIApplication) {
    var swipes = 0
    while !target.isHittable, swipes < 6 {
      element(app, "settings.view").swipeUp()
      swipes += 1
    }
    XCTAssertTrue(waitForPresence(target, timeout: 5))
  }

  /// Ends the take that is running by discarding it. A test that leaves a take recording when the app is terminated leaves the
  /// simulator unsettled for the next launch (the next test then misses its taps).
  @MainActor
  private func discardTake(in app: XCUIApplication) {
    element(app, "take.discard").tap()
    let confirm = app.buttons["take.discard.confirm"].firstMatch
    XCTAssertTrue(waitForPresence(confirm, timeout: 10))
    confirm.tap()
    waitUntilGone(element(app, "take.screen"))
  }

  // MARK: Play and the record row

  @MainActor
  func testPlayTheReplyFromTheDetailsSheet() {
    let app = launch()
    openDetails(containing: "Wochenplan abgestimmt", in: app)

    // A Menu answers to its identifier twice (the menu and its button): the first match is the control.
    let play = app.buttons["detail.action.play"].firstMatch
    XCTAssertTrue(waitForPresence(play, timeout: 10))
    XCTAssertEqual(play.label, "Play reply")
    play.tap()
    let summary = app.buttons["detail.action.play.summary"].firstMatch
    XCTAssertTrue(waitForPresence(summary, timeout: 5), "the menu offers the summary first")
    XCTAssertTrue(app.buttons["detail.action.play.full"].firstMatch.exists, "and the full reply")
    summary.tap()
    waitForLabel(app.buttons["detail.action.play"].firstMatch, "Stop reply")
    app.buttons["detail.action.play"].firstMatch.tap()
    waitForLabel(app.buttons["detail.action.play"].firstMatch, "Play reply")
  }

  @MainActor
  func testHermesButtonStartsAHermesTake() {
    let app = launch()
    let record = element(app, "record.start")
    XCTAssertTrue(waitForPresence(record, timeout: 10))
    record.tap()

    XCTAssertTrue(waitForPresence(element(app, "take.screen"), timeout: 10))
    XCTAssertTrue(waitForPresence(app.staticTexts["Hermes"], timeout: 2), "the big button records for Hermes")
    discardTake(in: app)
  }

  @MainActor
  func testTranscribeButtonStartsATranscribeTake() {
    let app = launch()
    let record = element(app, "record.transcribe")
    XCTAssertTrue(waitForPresence(record, timeout: 10))
    record.tap()

    XCTAssertTrue(waitForPresence(element(app, "take.screen"), timeout: 10))
    XCTAssertTrue(waitForPresence(app.staticTexts["Transcribe"], timeout: 2), "the second button records a transcript")
    discardTake(in: app)
  }

  @MainActor
  func testTextButtonOpensTheComposerWithTwoSendTargets() {
    let app = launch()
    let text = element(app, "record.text")
    XCTAssertTrue(waitForPresence(text, timeout: 10))
    text.tap()

    let hermes = app.buttons["composer.send"]
    XCTAssertTrue(waitForPresence(hermes, timeout: 10))
    XCTAssertEqual(hermes.label, "Send to Hermes")
    XCTAssertTrue(waitForPresence(app.buttons["composer.send.transcribe"], timeout: 2))
    XCTAssertFalse(hermes.isEnabled, "nothing typed yet")
    // The retired modes are no target any more.
    for gone in ["Auto", "Journal", "Tab"] {
      XCTAssertTrue(waitForAbsence(app.buttons[gone], timeout: 1), "\(gone) is no mode any more")
    }
  }

  /// The capsules are drawn 36 pt high inside a 44 pt tap area: a tap at the top and at the bottom edge of that area counts.
  @MainActor
  func testTheRecordButtonsAnswerAtTheTopAndBottomEdgeOfTheirTapArea() {
    let app = launch()
    let targets = [
      ("record.start", "take.screen"), ("record.transcribe", "take.screen"), ("record.text", "composer.send"),
    ]
    for (identifier, opened) in targets {
      for edge in [0.03, 0.97] {
        let button = element(app, identifier)
        XCTAssertTrue(waitForPresence(button, timeout: 10))
        XCTAssertGreaterThanOrEqual(button.frame.height, 44, "\(identifier) tap area")
        button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: edge)).tap()
        XCTAssertTrue(waitForPresence(element(app, opened), timeout: 10), "\(identifier) at \(edge)")
        if opened == "take.screen" {
          discardTake(in: app)
        } else {
          app.buttons["composer.cancel"].tap()
          XCTAssertTrue(waitForAbsence(element(app, opened), timeout: 10))
        }
      }
    }
  }

  // MARK: Detail

  @MainActor
  func testTheDetailShowsTheKindChipAndWhatHermesUsed() {
    let app = launch()
    openDetails(containing: "Mach ein GitHub-Issue", in: app)

    let chip = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label == %@", "Kind: GitHub issue")).firstMatch
    XCTAssertTrue(waitForPresence(chip, timeout: 10), "the free-form kind is the chip, capitalised")
    let actions = element(app, "detail.actions")
    XCTAssertTrue(waitForPresence(actions, timeout: 2))
    XCTAssertEqual(actions.label, "Hermes used: terminal, github")
  }

  @MainActor
  func testAnswerWithoutToolsHasNoActionsLine() {
    let app = launch()
    openDetails(containing: "Wie viele Segmente", in: app)
    XCTAssertTrue(
      waitForPresence(
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Kind: Answer")).firstMatch,
        timeout: 10))
    XCTAssertTrue(waitForAbsence(element(app, "detail.actions"), timeout: 1))
  }

  @MainActor
  func testATranscriptMemoReadsAsTranscript() {
    let app = launch()
    openRow(containing: "Nur ein Gedanke", in: app)
    // The one quiet line under the title says what it is; the cost is in Details.
    let line = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Transcript ·"))
      .firstMatch
    XCTAssertTrue(waitForPresence(line, timeout: 10))
    // Details are a sheet from the toolbar, not a section of the screen; a transcript memo used no tool.
    XCTAssertTrue(waitForAbsence(element(app, "detail.ids"), timeout: 1), "the screen carries no inline Details")
    tap(app.buttons["memo.details.open"], until: element(app, "memo.details"))
    XCTAssertTrue(waitForPresence(element(app, "detail.ids"), timeout: 5))
    XCTAssertTrue(waitForAbsence(element(app, "detail.actions"), timeout: 1))
  }

  // MARK: Settings

  @MainActor
  func testAMicRuleForTheRouteIsAppliedWhenATakeStarts() {
    let app = launch()
    app.tabBars.buttons["Settings"].tap()
    let headset = app.buttons.matching(identifier: "settings.mic.choice").matching(
      NSPredicate(format: "label CONTAINS %@", "Fake Headset")
    ).firstMatch
    XCTAssertTrue(waitForPresence(headset, timeout: 10))
    scrollSettings(to: headset, in: app)
    // The pick is stored asynchronously and the trait follows it. A loaded simulator now and then drops a tap or answers a query
    // late (run 49992332577: the trait stayed off for the whole wait). Tapped again only while a query has confirmed the row is
    // still unchecked; picking the same input twice changes nothing.
    let checked = app.buttons.matching(identifier: "settings.mic.choice").matching(
      NSPredicate(format: "label CONTAINS %@ AND selected == true", "Fake Headset")
    ).firstMatch
    var taps = 0
    repeat {
      headset.tap()
      taps += 1
    } while taps < 3 && presence(of: checked, within: 8) == false
    XCTAssertTrue(waitForPresence(checked, timeout: 10), "the chosen input is checked")

    app.tabBars.buttons["History"].tap()
    element(app, "record.start").tap()
    XCTAssertTrue(waitForPresence(element(app, "take.screen"), timeout: 10))
    XCTAssertEqual(element(app, "take.microphone").value as? String, "Fake Headset", "the rule picked the input")
    discardTake(in: app)
  }

  @MainActor
  func testSpokenRepliesIsAToggleInSettings() {
    let app = launch()
    app.tabBars.buttons["Settings"].tap()
    let toggle = app.switches["settings.spokenReplies"]
    XCTAssertTrue(waitForPresence(toggle, timeout: 10))
    scrollSettings(to: toggle, in: app)
    XCTAssertEqual(toggle.value as? String, "0")
    // The switch sits at the row's trailing edge; a tap in the middle of the row would hit its label.
    let on = app.switches.matching(NSPredicate(format: "identifier == 'settings.spokenReplies' AND value == '1'"))
      .firstMatch
    // A loaded simulator now and then drops a tap (run 49347875108: on the switch, on a still screen, and it never moved).
    // Tapped again only while a query has confirmed it is still off, so a tap that was only slow is never flipped back.
    var taps = 0
    repeat {
      toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
      taps += 1
    } while taps < 3 && presence(of: on, within: 5) == false
    XCTAssertTrue(waitForPresence(on, timeout: 10), "tapping settings.spokenReplies did not turn it on")
  }
}
