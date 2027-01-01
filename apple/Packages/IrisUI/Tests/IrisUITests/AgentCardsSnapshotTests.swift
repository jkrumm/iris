#if os(iOS)
  import IrisCore
  import SnapshotTesting
  import SwiftUI
  import Testing

  @testable import IrisUI

  /// The ask card and the pin card, light and dark, at the default text size and at an accessibility size. Fixed clock and zone,
  /// so the ages and the fallback time never move; German where the label is German, English elsewhere.
  @MainActor
  @Suite(.snapshots(record: SnapshotSupport.record))
  struct AgentCardsSnapshotTests {
    private static let width: CGFloat = 390
    private static let english = Locale(identifier: "en")
    private static let german = Locale(identifier: "de")

    private static func ask(
      _ ask: Ask, _ phase: AskCardPhase = .open, lostRace: Bool = false, wasRefused: Bool = false,
      locale: Locale = english
    ) -> some View {
      AskCardContent(
        ask: ask, phase: phase, lostRace: lostRace, wasRefused: wasRefused, now: AskSamples.now.addingTimeInterval(240),
        onDictate: {}
      )
      .padding(Theme.Spacing.screenMargin)
      .environment(\.locale, locale)
      .environment(\.timeZone, .gmt)
      .environment(\.artifactPagePool, .viewless)
    }

    private static func pin(_ pin: Pin, collapsed: Bool = false) -> some View {
      PinCard(pin: pin, isCollapsed: .constant(collapsed), now: AskSamples.now)
        .padding(Theme.Spacing.screenMargin)
        .environment(\.locale, english)
        .environment(\.timeZone, .gmt)
        .environment(\.artifactPagePool, .viewless)
    }

    /// Default size, then accessibility 3.
    private static func both<Content: View>(
      _ view: Content, fileID: StaticString = #fileID, file: StaticString = #filePath, testName: String = #function,
      line: UInt = #line, column: UInt = #column
    ) {
      SnapshotSupport.assertFitting(
        view, width: width, variant: "default", fileID: fileID, file: file, testName: testName, line: line,
        column: column)
      SnapshotSupport.assertFitting(
        view.dynamicTypeSize(.accessibility3), width: width, variant: "accessibility3", fileID: fileID, file: file,
        testName: testName, line: line, column: column)
    }

    // MARK: Ask

    @Test("an ask with two options: the recommended one filled and marked, the fallback line last", .tags(.snapshot))
    func twoOptions() {
      Self.both(Self.ask(AskSamples.twoOptions))
    }

    @Test("an ask with five options, an attachment and a context that folds to four lines", .tags(.snapshot))
    func fiveOptions() {
      Self.both(Self.ask(AskSamples.fiveOptions))
    }

    @Test("an ask without options takes a typed answer", .tags(.snapshot))
    func noOptions() {
      Self.both(Self.ask(AskSamples.noOptions))
    }

    @Test("long German labels and details wrap", .tags(.snapshot))
    func longGerman() {
      Self.both(Self.ask(AskSamples.longGerman, locale: Self.german))
    }

    @Test("a destructive option asks once more in place", .tags(.snapshot))
    func destructiveConfirmation() {
      Self.both(Self.ask(AskSamples.destructive, .confirming(option: "discard")))
    }

    @Test("the same ask in German: Wirklich löschen?", .tags(.snapshot))
    func destructiveConfirmationGerman() {
      Self.both(Self.ask(AskSamples.destructive, .confirming(option: "discard"), locale: Self.german))
    }

    @Test("answered: one line, and the outcome once the sender reports it", .tags(.snapshot))
    func answered() {
      Self.both(Self.ask(AskSamples.answered, .answered))
    }

    @Test("answered on another device first: the answer that stands", .tags(.snapshot))
    func answeredElsewhere() {
      var ask = AskSamples.answered
      ask.outcome = nil
      ask.answer = AskAnswer(option: "wait", device: "macbook", at: AskSamples.now)
      Self.both(Self.ask(ask, .answered, lostRace: true))
    }

    @Test("lapsed: the fallback ran", .tags(.snapshot))
    func lapsed() {
      Self.both(Self.ask(AskSamples.lapsed, .lapsed))
    }

    @Test("sending: the chosen option shows progress, the others wait", .tags(.snapshot))
    func sending() {
      Self.both(Self.ask(AskSamples.twoOptions, .sending(AskChoice(option: "deploy"))))
    }

    @Test("offline: the answer is kept and says Wird gesendet", .tags(.snapshot))
    func queued() {
      Self.both(Self.ask(AskSamples.twoOptions, .queued(AskChoice(option: "deploy")), locale: Self.german))
    }

    @Test("a refused answer reopens the card with a note", .tags(.snapshot))
    func refused() {
      SnapshotSupport.assertFitting(Self.ask(AskSamples.destructive, wasRefused: true), width: Self.width)
    }

    // MARK: Pin

    @Test("a fresh pin: title, age, the content at its height", .tags(.snapshot))
    func pinFresh() {
      Self.both(Self.pin(PinSamples.fresh))
    }

    @Test("a stale pin: the age in amber with veraltet", .tags(.snapshot))
    func pinStale() {
      Self.both(Self.pin(PinSamples.stale))
    }

    @Test("a collapsed pin is one line: tone, title, summary", .tags(.snapshot))
    func pinCollapsed() {
      Self.both(Self.pin(PinSamples.fresh, collapsed: true))
    }
  }
#endif
