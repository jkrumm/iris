import XCTest

/// History's switch: Chats on the first start, Transcripts one tap away, All for both. The sample data holds a transcript-only
/// memo and conversations; the launch argument pins the first start (the other UI tests start on All).
final class HistoryScopeUITests: IrisUITestCase {
  private let chat = "Wochenplan abgestimmt"
  private let transcript = "Nur ein Gedanke"

  @MainActor
  private func launch() -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = SampleClock.arguments + ["-IrisHistoryScope", "chats"]
    start(app)
    XCTAssertTrue(waitForPresence(app.descendants(matching: .any)["history.list"], timeout: 10))
    return app
  }

  @MainActor
  private func tapScope(_ title: String, in app: XCUIApplication) {
    let segment = app.segmentedControls["history.scope"].buttons[title]
    XCTAssertTrue(waitForPresence(segment, timeout: 10), "no \(title) segment")
    segment.tap()
  }

  /// The row's label contains the headline; a lazy list holds a row only near the screen, so the check scrolls to it.
  @MainActor
  private func presentRow(_ text: String, in app: XCUIApplication) -> XCUIElement {
    revealRow(containing: text, in: app)
  }

  @MainActor
  func testChatsFirstThenTranscriptsThenAll() {
    let app = launch()

    XCTAssertTrue(waitForPresence(historyRow(containing: chat, in: app), timeout: 10), "Chats lists the conversation")
    XCTAssertTrue(
      staysAbsent(historyRow(containing: transcript, in: app), for: 2), "Chats does not list the transcript")

    tapScope("Transcripts", in: app)
    let note = presentRow(transcript, in: app)
    XCTAssertTrue(waitForPresence(note, timeout: 10), "Transcripts lists the transcript")
    XCTAssertTrue(
      waitForAbsence(historyRow(containing: chat, in: app), timeout: 10), "and not the conversation")
    XCTAssertTrue(
      waitForPresence(app.buttons["history.row.copy"].firstMatch, timeout: 10), "a transcript row carries Copy")

    tapScope("All", in: app)
    XCTAssertTrue(waitForPresence(historyRow(containing: chat, in: app), timeout: 10))
    _ = presentRow(transcript, in: app)
  }

  /// The row's Copy copies and stays on the list: it does not open the transcript.
  @MainActor
  func testCopyOnATranscriptRowStaysOnTheList() {
    let app = launch()
    tapScope("Transcripts", in: app)
    _ = presentRow(transcript, in: app)

    let copy = app.buttons["history.row.copy"].firstMatch
    XCTAssertTrue(waitForPresence(copy, timeout: 10))
    copy.tap()
    XCTAssertTrue(
      waitForPresence(app.descendants(matching: .any)["history.toast"], timeout: 10), "Copy confirms with a toast")
    XCTAssertTrue(
      staysAbsent(app.descendants(matching: .any)["memo.detail"], for: 2), "and does not push the transcript")
  }
}
