import XCTest

/// The Agents tab of the real iPhone app against a real iris-server, walked for the demo page (`make demo-apple`,
/// `scripts/demo-apps.ts`, `docs/validate.md`): read a question, answer it by tap, see it fold and the outcome arrive, look at the
/// pins, open the report a question carries, and the empty state. The script starts the server and seeds it, answers for the sender (it posts the outcome),
/// runs one configuration per launch and exports the screenshots attached here (`demo-<step>-<config>`).
///
/// Without `IRIS_DEMO_SERVER` (every other run of the suite) the tests skip. The configuration is `IRIS_DEMO_CONFIG`: `de-light`,
/// `de-dark` or `de-large` (light, at an accessibility text size). The elements are found by identifier, so German does not matter.
final class AgentsDemoUITests: IrisUITestCase {
  private let environment = ProcessInfo.processInfo.environment

  private var config: String { environment["IRIS_DEMO_CONFIG"] ?? "de-light" }

  override var appLanguage: (language: String, region: String) { ("de", "de_DE") }

  /// A failed test leaves one picture of where it stopped, named `demo-FAILED-<config>`; the appearance outlives the test on the
  /// simulator, so it is put back for the classes that run after this one.
  override func tearDown() {
    // XCTest ends a test by calling tearDown once, on the main thread, and nothing else holds the test then: the closure below
    // is the only reader of it, so the unchecked capture is safe. A capture of self is otherwise a region-isolation error.
    nonisolated(unsafe) let test = self
    MainActor.assumeIsolated {
      // hasSucceeded is false while the run is still open, which it is in tearDown: every passing test left a "FAILED" picture.
      if (test.testRun?.totalFailureCount ?? 0) > 0 { test.shot("FAILED") }
    }
    super.tearDown()
    MainActor.assumeIsolated { XCUIDevice.shared.appearance = .light }
  }

  @MainActor
  func testWalk() throws {
    let app = try launch()
    // The flow the owner walks: the Agents tab (tap 1), the option (tap 2). Timed from the app up to the answer in the log.
    var flowSeconds = 0.0
    var legStart = Date()
    openAgents(app)
    let card = element("ask.card", in: app)
    XCTAssertTrue(waitForPresence(card, timeout: 30), "the open question is on the Agents tab")
    flowSeconds += Date().timeIntervalSince(legStart)
    settleWeb(app)
    shot("agents-open")

    // Down to the pins and back. The list builds its rows as they scroll in: at an accessibility text size the pins are far below
    // the first screen and do not exist for the test until they have been scrolled to.
    let list = element("agents.view", in: app)
    let pin = element("pin.header.usage", in: app)
    XCTAssertTrue(reveal(pin, in: list), "the pin is there")
    pin.scrollIntoClearBand(of: list, app: app)
    settleWeb(app, word: "digest")
    shot("pins")
    scrollToTop(list)

    // The answer by tap: the card folds into Done, the next question stands in its place.
    let count = element("agents.openCount", in: app)
    XCTAssertEqual(count.label, "2")
    legStart = Date()
    element("ask.option.deploy", in: app).tap()
    // The tab's badge, not the section header: after the tap the list keeps its scroll offset, the header leaves the lazy list
    // (at an accessibility text size the first card is taller than the screen) and its label cannot be read, while the badge stays.
    let badge = app.tabBars.buttons.element(boundBy: 1)
    XCTAssertTrue(
      waitFor(badge, where: "value CONTAINS %@", "1", timeout: 60), "one question is left after the answer")
    flowSeconds += Date().timeIntervalSince(legStart)
    let flow = String(format: "%.1f", flowSeconds)
    // The tabs' own taps only: the walk's looks at the pins and its waits for the web pages are not the owner's flow.
    XCTContext.runActivity(named: "DEMO-FLOW: 2 taps (Agents tab, option), app up to answered: \(flow) s") { _ in }
    // The answered card stays where it is until the tab is left: coming back folds it into Done, and the next question takes its place.
    app.tabBars.buttons.element(boundBy: 0).tap()
    openAgents(app)
    settleWeb(app, word: "digest")
    shot("answered")

    // The sender reports what came of it; the answered card shows it under Done.
    let done = element("agents.done", in: app)
    XCTAssertTrue(reveal(done, in: list), "the answered question has its Done section")
    done.scrollIntoClearBand(of: list, app: app)
    done.tap()
    let outcome = element("ask.outcome", in: app)
    XCTAssertTrue(waitForPresence(outcome, timeout: 30), "the sender's outcome arrives on the answered card")
    outcome.scrollIntoClearBand(of: list, app: app)
    settleWeb(app, word: "Wochenbericht")
    shot("outcome")

    // The next question carries a report: its document card opens the viewer.
    let open = element("artifact.card.doc", in: app)
    var scrolls = 0
    while scrolls < 8, presence(of: open, within: 2) == false {
      list.swipeDown()
      scrolls += 1
    }
    XCTAssertTrue(waitForPresence(open, timeout: 30), "the second question carries a report")
    open.scrollIntoClearBand(of: list, app: app)
    open.tap()
    XCTAssertTrue(waitForPresence(element("artifact.viewer.close", in: app), timeout: 30), "the report opens")
    // The document renders in a web view that loads after the viewer is up; on a loaded runner that takes longer than a few seconds.
    settleWeb(app)
    shot("report")
  }

  /// A conversation whose first turn was sent with three pictures: History's row opens it and the pictures sit above the text.
  @MainActor
  func testPictures() throws {
    let app = try launch()
    app.tabBars.buttons.element(boundBy: 0).tap()
    let row = element("history.row", in: app)
    XCTAssertTrue(waitForPresence(row, timeout: 30), "the memo is in History")
    // Verlauf as the owner opens it: the conversation's row with what Hermes made of it.
    sleep(2)
    shot("verlauf")
    row.tap()
    let pictures = element("thread.turn.pictures", in: app)
    XCTAssertTrue(waitForPresence(pictures, timeout: 30), "the turn shows its pictures")
    // The thread opens at its end, and a picture cell is built only once it scrolls in. The pictures' container exists at once,
    // so it is scrolled into the clear band, and its first picture is waited for (no probe loop of whole-screen swipes).
    pictures.scrollIntoClearBand(of: app, app: app)
    let picture = element("thread.turn.picture", in: app)
    XCTAssertTrue(waitForPresence(picture, timeout: 30), "the first picture is there")
    // A picture still downloading is a spinner under its label; a loaded one is a button under the same label. All three wait.
    for position in 1...3 {
      let loaded = app.buttons.matching(NSPredicate(format: "label == %@", "Bild \(position) von 3")).firstMatch
      XCTAssertTrue(waitForPresence(loaded, timeout: 30), "picture \(position) of 3 has loaded")
    }
    shot("pictures")

    // The memo's details (the model and the steps, which the sheet opens unfolded): the toolbar's info button.
    element("thread.details", in: app).tap()
    let steps = element("detail.steps.toggle", in: app)
    XCTAssertTrue(waitForPresence(steps, timeout: 30), "the details list the steps")
    sleep(1)
    shot("details")
  }

  /// A conversation of posts, each a reply shape the previews treat differently: the table of twelve rows (cut under a fade), three
  /// artifacts side by side (one row of cards) and a short board (whole); then the artifact list as a grid.
  @MainActor
  func testPreviews() throws {
    let app = try launch()
    app.tabBars.buttons.element(boundBy: 0).tap()
    let row = element("history.row", in: app)
    XCTAssertTrue(waitForPresence(row, timeout: 30), "the conversation is in History")
    row.tap()
    let thread = element("thread.view", in: app)
    XCTAssertTrue(waitForPresence(thread, timeout: 30), "the conversation opens")
    // The thread opens at its end and builds its cells as they scroll in: the short board sits last.
    let cards = element("artifact.row", in: app)
    XCTAssertTrue(waitForPresence(cards, timeout: 30), "the reply with three artifacts is one row")
    settlePreviews()
    shot("previews-thread")

    scrollUp(to: cards, in: app)
    cards.scrollIntoClearBand(of: thread, app: app)
    settlePreviews()
    shot("previews-row")

    // The table of twelve rows is cut: its fade says so.
    let fade = element("artifact.fade", in: app)
    scrollUp(to: fade, in: app)
    XCTAssertTrue(waitForPresence(fade, timeout: 30), "the table of twelve rows is cut under a fade")
    fade.scrollIntoClearBand(of: thread, app: app)
    settlePreviews()
    shot("previews-clipped")

    // The artifact list: previews in a grid, the conversation's title under each. The thread hides the tab bar, so the way there
    // is back to the list first.
    gesture { app.navigationBars.buttons.element(boundBy: 0).tap() }
    XCTAssertTrue(waitForPresence(app.tabBars.buttons.element(boundBy: 1), timeout: 30), "the tab bar is back")
    app.tabBars.buttons.element(boundBy: 1).tap()
    let list = element("agents.view", in: app)
    XCTAssertTrue(waitForPresence(list, timeout: 30))
    let all = element("agents.artifacts", in: app)
    XCTAssertTrue(reveal(all, in: list), "the artifact list is on the Agents tab")
    all.scrollIntoClearBand(of: list, app: app)
    all.tap()
    XCTAssertTrue(waitForPresence(element("artifacts.item", in: app), timeout: 30), "the list holds previews")
    settlePreviews()
    shot("previews-gallery")
  }

  /// A conversation an agent started: its row is unread above the read one and the tab carries the badge; opened, it holds two posts
  /// (the first with a table) and the answer.
  @MainActor
  func testPosts() throws {
    let app = try launch()
    app.tabBars.buttons.element(boundBy: 0).tap()
    let row = element("history.row", in: app)
    XCTAssertTrue(waitForPresence(row, timeout: 30), "the conversation is in Verlauf")
    // The list holds the posted conversation and the read one under it.
    sleep(3)
    shot("posts-chats")
    row.tap()
    let thread = element("thread.view", in: app)
    XCTAssertTrue(waitForPresence(thread, timeout: 30), "the conversation opens")
    XCTAssertTrue(waitForPresence(element("thread.turn.sender", in: app), timeout: 30), "a post names its sender")
    settlePreviews()
    shot("posts-thread")
  }

  /// Verlauf with topics: the chip row under the switch, then a topic opened with the chats filed in it.
  @MainActor
  func testTopics() throws {
    let app = try launch()
    app.tabBars.buttons.element(boundBy: 0).tap()
    let chips = element("history.topics", in: app)
    XCTAssertTrue(waitForPresence(chips, timeout: 30), "the topics are under the switch")
    XCTAssertTrue(
      waitForPresence(element("history.row", in: app), timeout: 30), "the chats are listed under the chips")
    shot("topics-chips")

    let japan = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Japan'")).firstMatch
    XCTAssertTrue(waitForPresence(japan, timeout: 30), "the Japan chip is there")
    japan.tap()
    XCTAssertTrue(waitForPresence(element("topic.title", in: app), timeout: 30), "the topic opens")
    XCTAssertTrue(waitForPresence(element("history.row", in: app), timeout: 30), "its chats are listed")
    shot("topic-open")
  }

  /// Speaking to Hermes ends in the conversation: right after the take, while the reply streams, and done. This scene runs on the
  /// app's own fakes, not on the demo server, because a hosted simulator records no speech; its transcript and reply are the fake's.
  @MainActor
  func testTake() throws {
    // Skips like the other scenes without the walk; its server stays unused.
    try XCTSkipIf((environment["IRIS_DEMO_SERVER"] ?? "").isEmpty, "this class runs under make demo-apple")
    XCUIDevice.shared.appearance = config.hasSuffix("dark") ? .dark : .light
    let app = XCUIApplication()
    // Slow enough that each of the three moments stays on screen while its picture is taken.
    app.launchArguments = SampleClock.arguments + ["-IrisFakeStepMs", "20000"]
    start(app)
    let record = element("record.start", in: app)
    XCTAssertTrue(waitForPresence(record, timeout: 30), "the app is up")
    record.tap()
    let stop = element("take.stop", in: app)
    XCTAssertTrue(waitForPresence(stop, timeout: 30))
    sleep(3)
    stop.tap()

    XCTAssertTrue(waitForPresence(element("thread.view", in: app), timeout: 30), "the take ends in its conversation")
    sleep(2)
    shot("take-sent")
    XCTAssertTrue(waitForPresence(element("thread.turn.streaming", in: app), timeout: 90), "the reply streams in")
    shot("take-streaming")
    let done = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "fake answer"))
      .firstMatch
    XCTAssertTrue(waitForAbsence(element("thread.turn.streaming", in: app), timeout: 90))
    XCTAssertTrue(waitForPresence(done, timeout: 30), "the reply is there")
    sleep(2)
    shot("take-done")
  }

  /// A call with Hermes: its screen before anything is said, while Hermes works (the line of what it does, the last sentence) and
  /// as the bar over a conversation. Like `testTake` on the app's own fakes: a hosted simulator has no microphone, no voice provider
  /// and no system call screen. The script holds back for 12 s, so the first picture is of a call nobody has spoken in.
  @MainActor
  func testCall() throws {
    try XCTSkipIf((environment["IRIS_DEMO_SERVER"] ?? "").isEmpty, "this class runs under make demo-apple")
    XCUIDevice.shared.appearance = config.hasSuffix("dark") ? .dark : .light
    let app = XCUIApplication()
    // A server that takes no calls: the row with three buttons.
    app.launchArguments = SampleClock.arguments + ["-IrisFakeNoCalls"]
    start(app)
    XCTAssertTrue(waitForPresence(element("record.start", in: app), timeout: 30), "the app is up")
    sleep(3)
    shot("call-row-off")
    app.terminate()
    app.launchArguments = SampleClock.arguments + ["-IrisFakeCallScript", "-IrisFakeCallDelay", "12"]
    start(app)
    let call = element("record.call", in: app)
    XCTAssertTrue(waitForPresence(call, timeout: 30), "the app is up")
    sleep(2)
    shot("call-row-on")
    call.tap()
    XCTAssertTrue(waitForPresence(element("call.screen", in: app), timeout: 30))
    sleep(3)
    shot("call-idle")
    XCTAssertTrue(waitForPresence(element("call.activity", in: app), timeout: 60), "what Hermes does shows")
    sleep(2)
    shot("call-working")

    element("call.minimize", in: app).tap()
    XCTAssertTrue(waitForPresence(element("call.bar", in: app), timeout: 30))
    let row = revealRow(containing: "How the step runner retries a failed step", in: app)
    row.tap()
    XCTAssertTrue(waitForPresence(element("thread.view", in: app), timeout: 30))
    XCTAssertTrue(waitForPresence(element("call.bar", in: app), timeout: 30), "the bar follows into the conversation")
    sleep(2)
    shot("call-minimized")
    element("call.bar.end", in: app).tap()
    XCTAssertTrue(waitForAbsence(element("call.bar", in: app), timeout: 30))
  }

  @MainActor
  func testEmpty() throws {
    let app = try launch()
    openAgents(app)
    let empty = element("agents.empty", in: app)
    XCTAssertTrue(waitForPresence(empty, timeout: 30), "an empty server shows the empty state")
    shot("empty")
  }

  // MARK: Steps

  /// Scrolls `list` down until `element` exists (a lazily built row is not in the hierarchy before that); `false` when it never does.
  @MainActor
  private func reveal(_ element: XCUIElement, in list: XCUIElement) -> Bool {
    for _ in 0..<12 {
      if presence(of: element, within: 4) == true { return true }
      list.swipeUp()
    }
    return presence(of: element, within: 10) == true
  }

  /// Artifacts render in a web view of their own after it loads: a picture taken at once shows an empty card, and on a loaded runner
  /// a page can fail to load (the card then shows its source with a retry). Waits for `word` (or any text) in a web view, taps a
  /// retry that shows, and gives the chart under the text a moment.
  @MainActor
  private func settleWeb(_ app: XCUIApplication, word: String? = nil) {
    let content = word.map { app.webViews.staticTexts[$0].firstMatch } ?? app.webViews.staticTexts.firstMatch
    for _ in 0..<3 {
      if presence(of: content, within: 20) == true { break }
      let retries = app.descendants(matching: .any).matching(identifier: "artifact.retry").allElementsBoundByIndex
      for retry in retries where retry.isHittable { retry.tap() }
    }
    sleep(4)
  }

  /// The previews' pages load in web views of their own, behind the cards that take the touch: nothing of them is in the accessibility
  /// tree to wait for, so the picture waits a fixed time for the charts.
  @MainActor
  private func settlePreviews() {
    sleep(6)
  }

  /// Swipes the conversation down (toward its start) until `element` exists; bounded.
  @MainActor
  private func scrollUp(to element: XCUIElement, in app: XCUIApplication) {
    var scrolls = 0
    while scrolls < 10, presence(of: element, within: 2) != true {
      app.swipeDown()
      scrolls += 1
    }
  }

  @MainActor
  private func scrollToTop(_ list: XCUIElement) {
    for _ in 0..<4 { list.swipeDown() }
  }

  @MainActor
  private func launch() throws -> XCUIApplication {
    // Every other run of the suite has no demo server: the walk is not its test.
    let server = environment["IRIS_DEMO_SERVER"] ?? ""
    try XCTSkipIf(server.isEmpty, "IRIS_DEMO_SERVER is not set: this class runs under make demo-apple")
    let token = try XCTUnwrap(environment["IRIS_DEMO_TOKEN"], "no demo token")
    XCUIDevice.shared.appearance = config.hasSuffix("dark") ? .dark : .light
    let app = XCUIApplication()
    app.launchArguments = [
      "-IrisDemoServer", server, "-IrisDemoToken", token,
      "-IrisDemoAppearance", config.hasSuffix("dark") ? "dark" : "light",
    ]
    if config.hasSuffix("large") {
      app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"]
    }
    start(app)
    XCTAssertTrue(waitForPresence(app.tabBars.buttons.element(boundBy: 1), timeout: 30), "the app is up")
    return app
  }

  /// The second tab, whatever the language calls it.
  @MainActor
  private func openAgents(_ app: XCUIApplication) {
    app.tabBars.buttons.element(boundBy: 1).tap()
    XCTAssertTrue(waitForPresence(element("agents.view", in: app), timeout: 30))
  }

  @MainActor
  private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any)[identifier].firstMatch
  }

  @MainActor
  private func shot(_ step: String) {
    // An element is in the tree before its transition has ended, as in ReplyFlowReviewUITests: the picture is of the settled screen.
    sleep(1)
    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    attachment.name = "demo-\(step)-\(config)"
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
