import XCTest

/// Xcode's accessibility audit over every main screen, in light and in dark: names, contrast, hit areas, traits and element
/// detection. Text sizes (`.dynamicType`, `.textClipped`) are out: the app keeps its own sizes.
///
/// A finding the app cannot fix goes into `exclusions`, by the element's accessibility identifier, with its reason. A whole
/// audit type is never excluded.
final class AccessibilityUITests: IrisUITestCase {
  private struct Exclusion {
    let identifier: String
    let audit: XCUIAccessibilityAuditType
    let reason: String
    /// Also what is drawn inside the element that has no identifier of its own (a web page's text).
    var coversContent = false
  }

  /// Every finding that stays, by element. The measured ratios are the WCAG ratio of the two colors the element is drawn in;
  /// the audit reads pixels and fails small or glass-backed text that is above the 4.5:1 it asks for.
  private static let exclusions: [Exclusion] = [
    Exclusion(
      identifier: "composer.cancel", audit: .contrast, reason: "A toolbar button drawn by iOS on its own glass."),
    Exclusion(
      identifier: "composer.send.transcribe", audit: .contrast,
      reason: "Disabled while the field is empty; disabled controls are exempt."),
    Exclusion(
      identifier: "take.microphone", audit: .contrast, reason: "Primary ink on glass, over 10:1 on the screen behind.",
      coversContent: true),
    Exclusion(
      identifier: "thread.day", audit: .contrast, reason: "Faint ink on the background: 5.1:1 light, 5.8:1 dark."),
    Exclusion(
      identifier: "history.status.separator", audit: .contrast,
      reason: "A middle dot between two words: muted ink on the background, 6.8:1 light."),
    Exclusion(
      identifier: "history.filter.reset", audit: .contrast,
      reason: "Disabled while no filter is set; disabled controls are exempt."),
    Exclusion(
      identifier: "history.filter.group", audit: .contrast, reason: "Muted ink on the sheet: 6.8:1 light."),
    Exclusion(
      identifier: "history.filter.sheet", audit: .elementDetection,
      reason: "The History rows iOS dims above the sheet: on screen, and rightly hidden from VoiceOver."),
    Exclusion(
      identifier: "agents.view", audit: .elementDetection,
      reason: "The audit names no element; on this screen only, where a pin is a web page that fills in late."),
    Exclusion(identifier: "ask.own", audit: .contrast, reason: "Accent ink on a card: 5.8:1 light, 7.1:1 dark."),
    Exclusion(
      identifier: "pin.card.usage", audit: .hitRegion,
      reason: "The stat is a web page: its labels and meters are text, with nothing to hit.", coversContent: true),
  ]

  private static let audited = XCUIAccessibilityAuditType.all.subtracting([.dynamicType, .textClipped])

  override func tearDown() {
    MainActor.assumeIsolated { XCUIDevice.shared.appearance = .light }
    super.tearDown()
  }

  // MARK: Screens

  @MainActor
  func testHistory() throws {
    try audit(launch())
  }

  @MainActor
  func testHistoryFilters() throws {
    let app = launch()
    gesture { element("history.filter", in: app).tap() }
    XCTAssertTrue(waitForPresence(element("history.filter.show", in: app), timeout: 10))
    try audit(app)
  }

  @MainActor
  func testConversation() throws {
    let app = launch()
    let row = revealRow(containing: "How the step runner retries a failed step", in: app)
    gesture { row.tap() }
    XCTAssertTrue(waitForPresence(element("thread.view", in: app), timeout: 10))
    XCTAssertTrue(waitForPresence(element("thread.reply.field", in: app), timeout: 10))
    try audit(app)
  }

  @MainActor
  func testComposer() throws {
    let app = launch()
    gesture { element("record.text", in: app).tap() }
    XCTAssertTrue(waitForPresence(element("composer.send", in: app), timeout: 10))
    try audit(app)
  }

  @MainActor
  func testTake() throws {
    let app = launch()
    gesture { element("record.start", in: app).tap() }
    XCTAssertTrue(waitForPresence(element("take.screen", in: app), timeout: 10))
    // The scripted words are on screen before the audit reads it.
    XCTAssertTrue(waitForPresence(element("take.preview", in: app), timeout: 15))
    try audit(app)
  }

  @MainActor
  func testAgentsWithAnOpenQuestion() throws {
    let app = launch()
    gesture { app.tabBars.buttons["Agents"].tap() }
    XCTAssertTrue(waitForPresence(element("ask.option.now", in: app), timeout: 10))
    try audit(app)
  }

  @MainActor
  func testSettings() throws {
    let app = launch()
    gesture { app.tabBars.buttons["Settings"].tap() }
    XCTAssertTrue(waitForPresence(element("settings.view", in: app), timeout: 10))
    try audit(app)
  }

  /// A question's card shown in full, as the tap on its notification opens it.
  @MainActor
  func testAQuestionCard() throws {
    let app = launch(["-IrisOpenAsk", "ask-report"])
    XCTAssertTrue(waitForPresence(element("ask.option.short", in: app), timeout: 15))
    try audit(app)
  }

  // MARK: Helpers

  @MainActor
  private func launch(_ arguments: [String] = []) -> XCUIApplication {
    XCUIDevice.shared.appearance = .light
    let app = XCUIApplication()
    // A toast or a take that ends by itself would change the screen between the two schemes.
    app.launchArguments = SampleClock.arguments + ["-IrisUndoSeconds", "600"] + arguments
    start(app)
    if arguments.isEmpty { XCTAssertTrue(waitForPresence(element("history.list", in: app), timeout: 10)) }
    return app
  }

  @MainActor
  private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any)[identifier].firstMatch
  }

  @MainActor
  private static func isExcluded(
    _ audit: XCUIAccessibilityAuditType, _ element: XCUIElement?, in app: XCUIApplication
  ) -> Bool {
    exclusions.contains { exclusion in
      guard exclusion.audit == audit else { return false }
      // A finding with no element at all is matched by the screen it is on.
      guard let element else { return app.descendants(matching: .any)[exclusion.identifier].firstMatch.exists }
      if element.identifier == exclusion.identifier { return true }
      guard exclusion.coversContent, element.identifier.isEmpty else { return false }
      let container = app.descendants(matching: .any)[exclusion.identifier].firstMatch
      return container.exists && container.frame.contains(element.frame)
    }
  }

  /// The height of the screen no bar covers. The 24 pt are the fade a bar draws past its own frame.
  @MainActor
  private func clearBand(of app: XCUIApplication) -> ClosedRange<CGFloat> {
    var top: CGFloat = 0
    var bottom = app.frame.maxY
    let navigation = app.navigationBars.firstMatch
    if navigation.exists { top = navigation.frame.maxY + 24 }
    for bar in [element("record.start", in: app), app.tabBars.firstMatch] where bar.exists && bar.isHittable {
      bottom = min(bottom, bar.frame.minY - 24)
    }
    return top...bottom
  }

  /// Audits the screen in both schemes and fails once, with every finding of both.
  @MainActor
  private func audit(_ app: XCUIApplication) throws {
    var findings: [String] = []
    for (scheme, appearance) in [("light", XCUIDevice.Appearance.light), ("dark", .dark)] {
      XCUIDevice.shared.appearance = appearance
      // The scheme change redraws the screen; contrast is read from its pixels.
      RunLoop.current.run(until: Date().addingTimeInterval(1))
      let clear = clearBand(of: app)
      try app.performAccessibilityAudit(for: Self.audited) { issue in
        let element = issue.element
        if Self.isExcluded(issue.auditType, element, in: app) { return true }
        // Content scrolled under a bar of iOS (navigation bar, record buttons, tab bar) is read through its glass and fade.
        // Only text: a control there still has to pass.
        if issue.auditType == .contrast, let element, element.elementType == .staticText,
          element.frame.minY < clear.lowerBound || element.frame.maxY > clear.upperBound
        {
          return true
        }
        let what = element.map {
          "type \($0.elementType.rawValue) id '\($0.identifier)' label '\($0.label)' \($0.frame)"
        }
        findings.append(
          "\(scheme): \(issue.compactDescription) | \(what ?? "no element") | \(issue.detailedDescription)")
        return true
      }
    }
    XCTAssertTrue(findings.isEmpty, "\n" + findings.joined(separator: "\n"))
  }
}
