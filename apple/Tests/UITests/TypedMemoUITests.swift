import XCTest

final class TypedMemoUITests: IrisUITestCase {
  @MainActor
  func testCancelKeepsTheTypedText() {
    let app = XCUIApplication()
    app.launchArguments = SampleClock.arguments
    start(app)
    XCTAssertTrue(waitForPresence(app.descendants(matching: .any)["history.list"], timeout: 10))

    let open = app.descendants(matching: .any)["record.text"]
    gesture { open.tap() }
    let field = app.textViews["composer.field"]
    XCTAssertTrue(waitForPresence(field, timeout: 5))
    XCTAssertFalse(app.buttons["composer.clear"].exists, "nothing kept yet")
    gesture { field.tap() }
    field.typeText("Order a router")
    let cancel = app.buttons["composer.cancel"]
    gesture { cancel.tap() }
    XCTAssertTrue(waitForAbsence(field, timeout: 5))

    gesture { open.tap() }
    XCTAssertTrue(waitForPresence(field, timeout: 5))
    XCTAssertTrue(waitFor(field, where: "value == %@", "Order a router"))
    let clear = app.buttons["composer.clear"]
    XCTAssertTrue(waitForPresence(clear, timeout: 5))
    gesture { clear.tap() }
    XCTAssertTrue(waitForAbsence(clear, timeout: 5))
    XCTAssertFalse(app.buttons["composer.send"].isEnabled)
  }

  @MainActor
  func testSendingATypedMemoShowsItInHistory() {
    let app = XCUIApplication()
    app.launchArguments = SampleClock.arguments
    start(app)
    XCTAssertTrue(waitForPresence(app.descendants(matching: .any)["history.list"], timeout: 10))

    app.descendants(matching: .any)["record.text"].tap()
    let send = app.buttons["composer.send"]
    XCTAssertTrue(waitForPresence(send, timeout: 5))
    XCTAssertFalse(send.isEnabled, "nothing typed yet")

    let field = app.textViews["composer.field"]
    XCTAssertTrue(waitForPresence(field, timeout: 5))
    field.tap()
    field.typeText("Order a router and check the network plan")
    XCTAssertTrue(send.isEnabled)
    // The bar sits directly above the keyboard: both send buttons are on screen and clear of it, so they can be tapped.
    let keyboard = app.keyboards.firstMatch
    if waitForPresence(keyboard, timeout: 5) {
      XCTAssertLessThanOrEqual(send.frame.maxY, keyboard.frame.minY, "the send button is not under the keyboard")
      XCTAssertLessThanOrEqual(
        app.buttons["composer.send.transcribe"].frame.maxY, keyboard.frame.minY, "nor is Save text only")
    }
    XCTAssertTrue(send.isHittable)
    send.tap()

    // The sheet closes into the memo's conversation; Back is History, with the new memo as its top row.
    XCTAssertTrue(waitForPresence(app.descendants(matching: .any)["thread.view"], timeout: 10))
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(waitForPresence(app.descendants(matching: .any)["history.list"], timeout: 10))
    let row = historyRow(containing: "Order a router", in: app)
    XCTAssertTrue(waitForPresence(row, timeout: 10))
    XCTAssertTrue(waitForAbsence(app.buttons["composer.send"], timeout: 1))
  }
}
