import AppIntentsTesting
import XCTest

/// The App Intents behind the Siri phrases, found by identifier in the app's own definitions and run by the system in the
/// running app, on the fake capture. That Siri hears a phrase, and what a locked phone does, are proven on a device only.
@available(iOS 27.0, *)
final class IntentsUITests: IrisUITestCase {
  @MainActor
  func testRecordStartsAHermesTake() async throws {
    try await run("StartMemoIntent", records: "Hermes")
  }

  @MainActor
  func testTranscribeStartsATranscribeTake() async throws {
    try await run("StartTranscribeIntent", records: "Transcribe")
  }

  @MainActor
  func testAskReturnsTheAnswer() async throws {
    launch()
    let ask = definitions.intents["AskIrisIntent"].makeIntent(text: "Anything new?")
    let answer: String = try await ask.run().value
    XCTAssertEqual(answer, "This is the fake answer to your message.")
  }

  @MainActor
  func testOpenShowsTheChosenConversation() async throws {
    let app = launch()
    let found = try await definitions.entities["ConversationEntity"].entities(matching: "step runner")
    let conversation = try XCTUnwrap(found.first, "no conversation has that title")

    try await definitions.intents["OpenConversationIntent"].makeIntent(target: conversation).run()

    XCTAssertTrue(waitForPresence(element(app, "thread.view"), timeout: 15), "no conversation opened")
    XCTAssertTrue(waitForPresence(app.staticTexts["And a hang guard, is that retried too?"], timeout: 10))
  }

  private var definitions: IntentDefinitions { IntentDefinitions(bundleIdentifier: "com.jkrumm.iris") }

  @MainActor
  @discardableResult
  private func launch() -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = SampleClock.arguments
    start(app)
    XCTAssertTrue(waitForPresence(element(app, "history.list"), timeout: 10))
    return app
  }

  @MainActor
  private func run(_ identifier: String, records mode: String) async throws {
    let app = launch()
    try await definitions.intents[identifier].makeIntent().run()

    XCTAssertTrue(waitForPresence(element(app, "take.screen"), timeout: 15), "\(identifier) opened no take")
    XCTAssertTrue(waitForPresence(app.staticTexts[mode], timeout: 5), "\(identifier) records a \(mode) take")

    // A take left recording at the end unsettles the simulator for the next launch.
    gesture { element(app, "take.discard").tap() }
    let confirm = app.buttons["take.discard.confirm"].firstMatch
    XCTAssertTrue(waitForPresence(confirm, timeout: 10))
    gesture { confirm.tap() }
    XCTAssertTrue(waitForAbsence(element(app, "take.screen"), timeout: 15))
  }

  @MainActor
  private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
    app.descendants(matching: .any)[identifier]
  }
}
