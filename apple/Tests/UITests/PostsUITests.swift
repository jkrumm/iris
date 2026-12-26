import XCTest
import notify

/// A conversation an agent started (`-IrisFakePosts`: two posts, the first with a table, both unread): its unread row, the push's
/// link, and the read mark that every device shares.
final class PostsUITests: IrisUITestCase {
  private let title = "Weekly report"
  private let followUpID = "5d1c8a37-2b64-4e90-a7f3-9c0e4b6d2a19"

  @MainActor
  private func launch(_ extra: [String] = []) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = SampleClock.arguments + ["-IrisFakePosts"] + extra
    start(app)
    XCTAssertTrue(waitForPresence(app.descendants(matching: .any)["history.list"], timeout: 10))
    return app
  }

  @MainActor
  private func isUnread(_ row: XCUIElement) -> Bool {
    waitFor(row, where: "value CONTAINS %@ OR label CONTAINS %@", "Unread", "Unread", timeout: 5)
  }

  @MainActor
  func testThePushLinkOpensTheConversationWithItsPostsNamedBySender() {
    let app = XCUIApplication()
    app.launchArguments = SampleClock.arguments + ["-IrisFakePosts", "-IrisOpenURL", "iris://memo/\(followUpID)"]
    start(app)

    XCTAssertTrue(waitForPresence(app.descendants(matching: .any)["thread.view"], timeout: 15))
    XCTAssertTrue(waitForPresence(app.staticTexts["One more run finished."], timeout: 10), "the newest post")
    let sender = app.descendants(matching: .any).matching(identifier: "thread.turn.sender").firstMatch
    XCTAssertTrue(waitForPresence(sender, timeout: 10), "a post names its sender")
    XCTAssertTrue(waitFor(sender, where: "label CONTAINS %@", "Reports"))
  }

  @MainActor
  func testTheUnreadMarkGoesAfterTheConversationWasOpened() {
    let app = launch()
    let row = historyRow(containing: title, in: app)
    XCTAssertTrue(waitForPresence(row, timeout: 10))
    XCTAssertTrue(isUnread(row), "a posted conversation starts unread")

    gesture { row.tap() }
    XCTAssertTrue(waitForPresence(app.descendants(matching: .any)["thread.view"], timeout: 10))
    // One second on screen sets the read mark; the row behind has followed it by the time the list is back.
    XCTAssertTrue(waitForPresence(app.staticTexts["One more run finished."], timeout: 10))
    sleep(2)
    gesture { app.navigationBars.buttons.element(boundBy: 0).tap() }

    let back = historyRow(containing: title, in: app)
    XCTAssertTrue(waitForPresence(back, timeout: 10))
    XCTAssertTrue(
      waitFor(back, where: "NOT (value CONTAINS %@ OR label CONTAINS %@)", "Unread", "Unread", timeout: 10),
      "the dot is gone")
  }

  @MainActor
  func testAnotherDevicesReadMarkClearsTheUnreadRow() {
    let app = launch(["-IrisFakeReadElsewhereOnSignal"])
    let row = historyRow(containing: title, in: app)
    XCTAssertTrue(waitForPresence(row, timeout: 10))
    XCTAssertTrue(isUnread(row))

    // The other device reads now, not after a delay: a loaded runner can take longer than any delay to get here.
    notify_post("com.jkrumm.iris.fake.read-elsewhere")
    XCTAssertTrue(
      waitFor(row, where: "NOT (value CONTAINS %@ OR label CONTAINS %@)", "Unread", "Unread", timeout: 30),
      "the second device's mark reaches it")
  }
}
