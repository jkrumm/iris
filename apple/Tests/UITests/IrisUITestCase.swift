import XCTest

/// The base of every UI test. It owns how the app is started and ended.
///
/// "Failed to terminate com.jkrumm.iris" is a failure of the harness, not of a test's own steps. The hosted-runner log
/// that was captured (run 40829501216, `ReplyFlowReviewUITests`) shows it inside `XCUIApplication.launch()`: the
/// `Terminate com.jkrumm.iris:<pid>` line for the instance the previous test left running, ~55 s of silence on a loaded
/// VM, then the failure, charged to whichever test came next. The earlier flakes on `StatsSettingsUITests` and
/// `MemoDetailUITests` have the same shape (first launch of a class after another), but their logs were not kept, so
/// that part is an inference. No app-side hang was found: the app's own work is idle at that point.
///
/// So each test ends its own app at teardown, and a terminate that stalls is retried and reported as an expected failure
/// instead of failing a test that did nothing wrong. A real failure to start still fails (the third attempt is strict).
/// TDD §4 "UI tests on the hosted runner".
///
/// "Failed to get matching snapshots: Timed out while evaluating UI query" is the same kind of harness failure: a query for
/// an element's attributes is a snapshot of the whole accessibility tree, and on a loaded VM (an animating History list, a
/// thread with a rendered answer) the app does not answer in time. It hit `ReplyFlowReviewUITests` and
/// `CaptureUITests` at a bare `row.exists` (run 41017094962). Every wait and every probe of a test therefore goes through
/// ``waitForPresence(_:timeout:)``, ``waitForAbsence(_:timeout:)`` and ``revealRow(containing:in:)`` below: they ask again when a
/// query times out (until the deadline once a query has answered, at most 90 s past it while none has), instead of failing at the first one. A bare `exists`/`frame` read of an element that
/// may not be there yet, in a loop, is what to avoid in a test.
class IrisUITestCase: XCTestCase {
  private var started: [XCUIApplication] = []

  /// The language and region the app starts in. The tests read English labels; a class that takes pictures overrides it.
  var appLanguage: (language: String, region: String) { ("en", "en_US") }

  override func setUp() {
    continueAfterFailure = false
  }

  override func tearDown() {
    let apps = started
    started = []
    MainActor.assumeIsolated {
      for app in apps { Self.tolerateStalledTerminate { app.terminate() } }
    }
    super.tearDown()
  }

  /// Launches `app` and makes sure it ended with the test. Two tolerant attempts, then a strict one.
  @MainActor
  func start(_ app: XCUIApplication) {
    started.append(app)
    // The tests read English labels. The app ships a de catalog, and a simulator whose language is German would otherwise
    // run the app in German.
    app.launchArguments += ["-AppleLanguages", "(\(appLanguage.language))", "-AppleLocale", appLanguage.region]
    // History starts on Chats; the tests read every memo (a transcript row too) unless one asks for a scope itself.
    if !app.launchArguments.contains("-IrisHistoryScope") { app.launchArguments += ["-IrisHistoryScope", "all"] }
    for _ in 0..<2 {
      Self.tolerateStalledTerminate { app.launch() }
      if app.state == .runningForeground { return }
      Self.tolerateStalledTerminate { app.terminate() }
    }
    app.launch()
  }

  // MARK: Queries on a busy hierarchy

  /// Looks for `element` for up to `timeout`: `true` when it is there, `false` when a full wait ended without it (a confirmed
  /// absence), `nil` when every query timed out and nothing is known. A query that times out is asked again until the deadline, and past it (at most 90 s) while no query has answered.
  /// It asks once before it waits: `waitForExistence` looks for the first time only after about a second, and most elements are there already.
  @MainActor
  func presence(of element: XCUIElement, within timeout: TimeInterval) -> Bool? {
    if QueryRetry.attempt({ element.exists }) == true { return true }
    return polledPresence(of: element, within: timeout)
  }

  @MainActor
  private func polledPresence(of element: XCUIElement, within timeout: TimeInterval) -> Bool? {
    let deadline = Date().addingTimeInterval(timeout)
    var confirmedAbsent = false
    repeat {
      let slice = min(5, max(deadline.timeIntervalSinceNow, 0.5))
      switch QueryRetry.attempt({ element.waitForExistence(timeout: slice) }) {
      case .some(true): return true
      case .some(false): confirmedAbsent = true
      case nil: break
      }
    } while Date() < deadline || (!confirmedAbsent && Date() < hardCap(after: deadline))
    return confirmedAbsent ? false : nil
  }

  /// How far past its own deadline a wait keeps asking when no query has answered yet: on a loaded runner one timed-out
  /// query can eat the whole window of a short wait (run 43842704767: a 2 s absence check spent 30 s in two timed-out
  /// queries and failed without ever having looked). A wait ends with an answer, or after this long without one.
  private func hardCap(after deadline: Date) -> Date { deadline.addingTimeInterval(90) }

  /// Waits for `element` to exist. A query that times out on a loaded runner is asked again until `timeout` is over (past it, at most 90 s, while no query has answered), so the
  /// only way to fail is an element that is really not there.
  @MainActor
  func waitForPresence(_ element: XCUIElement, timeout: TimeInterval = 10) -> Bool {
    presence(of: element, within: timeout) == true
  }

  /// `true` when `element` does not show up during the whole of `duration`: a row that vanishes and comes back fails, which
  /// `waitForAbsence` (it returns the moment the element is gone) does not catch.
  @MainActor
  func staysAbsent(_ element: XCUIElement, for duration: TimeInterval = 1) -> Bool {
    polledPresence(of: element, within: duration) == false
  }

  /// Waits until `element` satisfies the predicate `format` (`label == %@`, `value CONTAINS %@`): the wait for an attribute that
  /// changes. Reading `label` or `value` is a snapshot of the whole accessibility tree, so on a loaded runner one read can take
  /// 14 s of a 15 s window (run 50511149715: XCTNSPredicateExpectation failed a badge check that way). A read that times out is
  /// asked again until `timeout` is over (past it, at most 90 s, while no read has answered); a raw `expectation(for:)` or
  /// `XCTNSPredicateExpectation` never does, so no test uses one.
  @MainActor
  func waitFor(_ element: XCUIElement, where format: String, _ arguments: CVarArg..., timeout: TimeInterval = 10)
    -> Bool
  {
    let predicate = NSPredicate(format: format, argumentArray: arguments)
    let deadline = Date().addingTimeInterval(timeout)
    var answered = false
    repeat {
      switch QueryRetry.attempt({ predicate.evaluate(with: element) }) {
      case .some(true): return true
      case .some(false): answered = true
      case nil: break
      }
      RunLoop.current.run(until: Date().addingTimeInterval(0.25))
    } while Date() < deadline || (!answered && Date() < hardCap(after: deadline))
    return false
  }

  /// Makes a gesture (`tap()`, `press(forDuration:)`) on an element that is there, and makes it again when resolving the element
  /// timed out before the gesture was made ("Timed out while evaluating UI query" ends a test at a bare `tap()` too). The query
  /// resolves before the event is synthesized, so a retry never acts twice. Three timeouts in a row fail the test.
  @MainActor
  func gesture(_ action: () -> Void) {
    for _ in 0..<3 {
      let made: Bool? = QueryRetry.attempt {
        action()
        return true
      }
      if made != nil { return }
    }
    XCTFail("the element query timed out three times in a row")
  }

  /// Waits for `element` to be gone, asking again when a query times out.
  @MainActor
  func waitForAbsence(_ element: XCUIElement, timeout: TimeInterval = 10) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    var answered = false
    repeat {
      let slice = min(5, max(deadline.timeIntervalSinceNow, 0.5))
      switch QueryRetry.attempt({ element.waitForNonExistence(timeout: slice) }) {
      case .some(true): return true
      case .some(false): answered = true
      case nil: break
      }
    } while Date() < deadline || (!answered && Date() < hardCap(after: deadline))
    return false
  }

  /// The History row whose label contains `text`.
  @MainActor
  func historyRow(containing text: String, in app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier == 'history.row' AND label CONTAINS %@", text)).firstMatch
  }

  /// Scrolls History until the row whose label contains `text` is in the tree (the list is lazy: a row below the fold is not
  /// there until it is scrolled to) and then into the clear band, ready to tap.
  @MainActor
  func revealRow(containing text: String, in app: XCUIApplication) -> XCUIElement {
    let row = historyRow(containing: text, in: app)
    let list = app.descendants(matching: .any)["history.list"]
    // Bounded by swipes, never by the clock: a swipe on a loaded runner can leave the list where it was, and the timed-out
    // queries before it must not use up the chance to swipe again (run 47798510187: 80 s without an answer, then one swipe
    // that moved nothing). Swipe only on a confirmed absence; a probe that never got an answer (nil) ends the loop.
    var scrolls = 0
    while scrolls < 8, presence(of: row, within: 2) == false {
      list.swipeUp()
      scrolls += 1
    }
    XCTAssertTrue(waitForPresence(row, timeout: 10), "no History row containing \(text)")
    row.scrollIntoClearBand(of: list, app: app)
    return row
  }

  /// Runs `work`; a "Failed to terminate" it reports is recorded as an expected failure, any other issue still fails.
  @MainActor
  private static func tolerateStalledTerminate(_ work: () -> Void) {
    XCTExpectFailure(
      "The simulator can stall while ending the app on a loaded runner", strict: false, failingBlock: work,
      issueMatcher: { $0.compactDescription.contains("Failed to terminate") })
  }
}

/// Asks a UI query again instead of failing the test when the app did not answer it in time.
enum QueryRetry {
  /// The result of `body`, or `nil` when a query inside it timed out (any other failure still fails the test).
  @MainActor
  static func attempt<T>(_ body: () -> T) -> T? {
    var result: T?
    XCTExpectFailure(
      "A query can time out while a loaded runner animates the app", strict: false,
      failingBlock: { result = body() },
      issueMatcher: { $0.compactDescription.contains("Timed out while evaluating UI query") })
    return result
  }
}
