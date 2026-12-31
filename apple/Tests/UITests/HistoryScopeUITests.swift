import XCTest
import notify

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

  /// The magnifier right of the switch turns the row into the search field with Cancel; Cancel brings the switch back.
  @MainActor
  func testTheMagnifierOpensTheSearchFieldAndCancelClosesIt() {
    let app = launch()
    let open = app.buttons["history.search.open"]
    XCTAssertTrue(waitForPresence(open, timeout: 10))
    XCTAssertTrue(waitForPresence(app.buttons["history.filter"], timeout: 2), "the filter button sits beside it")
    open.tap()

    let field = app.textFields["history.search"]
    XCTAssertTrue(waitForPresence(field, timeout: 10), "the row is the search field now")
    XCTAssertTrue(waitForAbsence(app.segmentedControls["history.scope"], timeout: 5), "and the switch is out of it")
    field.typeText("Wochenplan")
    XCTAssertTrue(waitForPresence(field, timeout: 2), "a search text keeps the field")

    app.buttons["history.search.cancel"].tap()
    XCTAssertTrue(waitForPresence(app.segmentedControls["history.scope"], timeout: 10), "Cancel brings the switch back")
    XCTAssertTrue(waitForAbsence(app.textFields["history.search"], timeout: 5))
  }

  /// The filter button of the top row opens the filter sheet.
  @MainActor
  func testTheFilterButtonOpensTheFilterSheet() {
    let app = launch()
    let filter = app.buttons["history.filter"]
    XCTAssertTrue(waitForPresence(filter, timeout: 10))
    filter.tap()
    XCTAssertTrue(
      waitForPresence(app.descendants(matching: .any)["history.filter.sheet"], timeout: 10), "the sheet opens")
  }

  /// A list that cannot be read says so with Retry; the server is back when the test says so, and Retry fills the list.
  @MainActor
  func testRetryFillsAListThatCouldNotLoad() {
    let app = XCUIApplication()
    app.launchArguments = SampleClock.arguments + ["-IrisFakeListDown"]
    start(app)
    let retry = app.buttons["history.retry"]
    XCTAssertTrue(waitForPresence(retry, timeout: 20), "the error has a Retry")

    XCTAssertEqual(notify_post("com.jkrumm.iris.fake.list-back"), 0)
    // The fake hears the signal on its own time: a Retry that came first fails again and is tapped again.
    let row = historyRow(containing: chat, in: app)
    for _ in 0..<3 where !waitForPresence(row, timeout: 5) {
      gesture { retry.tap() }
    }
    XCTAssertTrue(waitForPresence(row, timeout: 10), "Retry fills the list")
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
