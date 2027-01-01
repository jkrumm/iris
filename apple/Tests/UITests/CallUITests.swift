import XCTest

/// A voice call with Hermes on fakes (no microphone, no network, no system call screen): the row's round button and a
/// conversation's phone glyph start it, the screen and the bar show it, End opens the conversation with what was said.
final class CallUITests: IrisUITestCase {
  @MainActor
  private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
    app.descendants(matching: .any)[identifier]
  }

  @MainActor
  private func launch(_ extra: [String] = []) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = SampleClock.arguments + ["-IrisFakeCallScript", "-IrisFakeCallSpeaker", "hermes"] + extra
    start(app)
    XCTAssertTrue(waitForPresence(element(app, "history.list"), timeout: 10))
    return app
  }

  @MainActor
  func testCallFromTheRowShowsTheScreenMinimizesAndEndsInItsConversation() {
    let app = launch()

    // The round button at the end of the record row starts a call and opens its screen.
    let call = element(app, "record.call")
    XCTAssertTrue(waitForPresence(call, timeout: 10))
    gesture { call.tap() }
    XCTAssertTrue(waitForPresence(element(app, "call.screen"), timeout: 10))
    XCTAssertTrue(waitForPresence(element(app, "call.end"), timeout: 5))
    // Hermes speaks (the fake meter), what it does shows as a line, the last sentence as text.
    XCTAssertTrue(waitFor(element(app, "call.status"), where: "label == %@", "Hermes", timeout: 15))
    XCTAssertTrue(waitForPresence(element(app, "call.activity"), timeout: 15))
    XCTAssertTrue(waitFor(element(app, "call.sentence"), where: "label CONTAINS %@", "zwei Termine", timeout: 15))

    // A swipe down keeps the call running as the bar, on every screen.
    gesture { element(app, "call.minimize").tap() }
    XCTAssertTrue(waitForPresence(element(app, "call.bar"), timeout: 10))
    XCTAssertTrue(waitForAbsence(element(app, "call.screen"), timeout: 5))
    app.tabBars.buttons["Agents"].tap()
    XCTAssertTrue(waitForPresence(element(app, "call.bar"), timeout: 10), "the bar stays on every screen")
    app.tabBars.buttons["History"].tap()
    gesture { element(app, "call.bar.open").tap() }
    XCTAssertTrue(waitForPresence(element(app, "call.screen"), timeout: 10))

    // End: the screen and the bar go, and the app shows the conversation with the call's messages.
    gesture { element(app, "call.end").tap() }
    XCTAssertTrue(waitForAbsence(element(app, "call.screen"), timeout: 15))
    XCTAssertTrue(waitForAbsence(element(app, "call.bar"), timeout: 5))
    XCTAssertTrue(waitForPresence(element(app, "thread.view"), timeout: 15))
    XCTAssertTrue(waitForPresence(app.staticTexts["Wie sieht mein Tag aus?"].firstMatch, timeout: 10))
    XCTAssertTrue(
      waitForPresence(
        app.staticTexts["Du hast heute zwei Termine, die Übersicht steht im Gespräch."].firstMatch, timeout: 10))

    // The call's Details say what it cost. The way there is a long press on its bubble: the toolbar's Details opens the newest
    // entry, which is a turn's once Hermes was asked something.
    let spoken = app.staticTexts["Du hast heute zwei Termine, die Übersicht steht im Gespräch."].firstMatch
    gesture { spoken.press(forDuration: 1.2) }
    let menuItem = NSPredicate(format: "label == 'Details' AND identifier != 'thread.details'")
    let details = app.buttons.matching(menuItem).firstMatch
    XCTAssertTrue(waitForPresence(details, timeout: 10))
    gesture { details.tap() }
    XCTAssertTrue(waitForPresence(element(app, "detail.cost.total"), timeout: 10))
    XCTAssertTrue(element(app, "detail.cost.voice").exists)
    XCTAssertTrue(element(app, "detail.cost.hermes").exists)
  }

  @MainActor
  func testCallFromAConversationContinuesIt() {
    let app = launch()
    revealRow(containing: "How the step runner retries a failed step", in: app).tap()
    XCTAssertTrue(waitForPresence(element(app, "thread.view"), timeout: 10))

    let call = element(app, "thread.call")
    XCTAssertTrue(waitForPresence(call, timeout: 10))
    gesture { call.tap() }
    XCTAssertTrue(waitForPresence(element(app, "call.screen"), timeout: 10))
    XCTAssertTrue(waitForPresence(element(app, "call.activity"), timeout: 15))

    gesture { element(app, "call.end").tap() }
    XCTAssertTrue(waitForAbsence(element(app, "call.screen"), timeout: 15))
    // The conversation it continued shows what was said on the call.
    XCTAssertTrue(waitForPresence(element(app, "thread.view"), timeout: 10))
    XCTAssertTrue(waitForPresence(app.staticTexts["Wie sieht mein Tag aus?"].firstMatch, timeout: 15))
  }

  @MainActor
  func testCallFromTheIntentStartsTheCall() {
    let app = launch(["-IrisStartCall"])
    XCTAssertTrue(waitForPresence(element(app, "call.screen"), timeout: 15), "the intent's path opens the call screen")
    gesture { element(app, "call.end").tap() }
    XCTAssertTrue(waitForAbsence(element(app, "call.screen"), timeout: 15))
  }

  @MainActor
  func testAServerWithoutCallsDrawsNoButtonAndTheIntentSaysSo() {
    let app = launch(["-IrisFakeNoCalls", "-IrisStartCall"])
    let alert = app.alerts.firstMatch
    XCTAssertTrue(waitForPresence(alert, timeout: 15))
    XCTAssertTrue(alert.staticTexts["Calls are not available yet."].exists)
    gesture { alert.buttons["OK"].tap() }
    XCTAssertTrue(waitForPresence(element(app, "record.start"), timeout: 10))
    XCTAssertTrue(waitForAbsence(element(app, "record.call"), timeout: 2))
    XCTAssertTrue(waitForAbsence(element(app, "call.screen"), timeout: 2), "no call started")

    revealRow(containing: "How the step runner retries a failed step", in: app).tap()
    XCTAssertTrue(waitForPresence(element(app, "thread.details"), timeout: 10))
    XCTAssertTrue(waitForAbsence(element(app, "thread.call"), timeout: 2))
  }

  @MainActor
  func testMuteSpeakerAndATakeRefusedDuringACall() {
    let app = launch()
    XCTAssertTrue(waitForPresence(element(app, "record.call"), timeout: 10))
    gesture { element(app, "record.call").tap() }
    XCTAssertTrue(waitForPresence(element(app, "call.screen"), timeout: 10))

    let mute = element(app, "call.mute")
    gesture { mute.tap() }
    XCTAssertTrue(waitFor(mute, where: "label == %@", "Unmute", timeout: 10), "Mute turns into Unmute")
    gesture { mute.tap() }
    XCTAssertTrue(waitFor(mute, where: "label == %@", "Mute", timeout: 10))
    let speaker = element(app, "call.speaker")
    gesture { speaker.tap() }
    XCTAssertTrue(waitFor(speaker, where: "label == %@", "Turn speaker off", timeout: 10))

    // A take and a call never run together: recording during the call is refused with one line.
    gesture { element(app, "call.minimize").tap() }
    XCTAssertTrue(waitForPresence(element(app, "call.bar"), timeout: 10))
    let record = element(app, "record.start")
    XCTAssertTrue(waitForPresence(record, timeout: 10))
    gesture { record.tap() }
    let alert = app.alerts.firstMatch
    XCTAssertTrue(waitForPresence(alert, timeout: 10))
    XCTAssertTrue(alert.staticTexts["You are on a call with Hermes. End it before you record."].exists)
    gesture { alert.buttons["OK"].tap() }
    XCTAssertTrue(waitForAbsence(element(app, "take.screen"), timeout: 2), "no take started")

    gesture { element(app, "call.bar.end").tap() }
    XCTAssertTrue(waitForAbsence(element(app, "call.bar"), timeout: 15))
  }

  @MainActor
  func testARefusedMicrophoneIsSaidInWords() {
    let app = launch(["-IrisFakeCallMicDenied"])
    XCTAssertTrue(waitForPresence(element(app, "record.call"), timeout: 10))
    gesture { element(app, "record.call").tap() }
    let alert = app.alerts.firstMatch
    XCTAssertTrue(waitForPresence(alert, timeout: 10))
    XCTAssertTrue(alert.staticTexts["Iris needs the microphone to call Hermes. Allow it in Settings."].exists)
    gesture { alert.buttons["OK"].tap() }
    XCTAssertTrue(waitForAbsence(element(app, "call.screen"), timeout: 5))
    XCTAssertTrue(waitForAbsence(element(app, "call.bar"), timeout: 2))
  }
}
