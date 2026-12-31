import AppIntentsTesting
import XCTest

/// The App Intents behind the Siri phrases, found by identifier in the app's own definitions and run by the system in the
/// running app, on the fake capture. That Siri hears a phrase, and a start on a locked phone, are proven on a device only.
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
  private func run(_ identifier: String, records mode: String) async throws {
    let app = XCUIApplication()
    app.launchArguments = SampleClock.arguments
    start(app)
    XCTAssertTrue(waitForPresence(element(app, "history.list"), timeout: 10))

    let intents = IntentDefinitions(bundleIdentifier: "com.jkrumm.iris").intents
    try await intents[identifier].makeIntent().run()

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
