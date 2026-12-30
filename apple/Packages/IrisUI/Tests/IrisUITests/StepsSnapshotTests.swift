#if os(iOS)
  import Foundation
  import IrisCore
  import SwiftUI
  import Testing

  @testable import IrisUI

  /// What the agent is doing, in the thread: a running turn (header, the last three steps, the rest as one line), a finished
  /// reply with its quiet line, that line opened, and a step that failed. On both styles, light and dark.
  @MainActor
  @Suite(.snapshots(record: SnapshotSupport.record))
  struct StepsSnapshotTests {
    private static let start = Date(timeIntervalSince1970: 1_767_225_600)

    private static func tool(
      _ id: Int, _ title: String, _ kind: ToolKind, _ state: ActivityStep.State = .done, detail: String? = nil,
      seconds: Double? = nil
    ) -> ActivityStep {
      ActivityStep(id: id, kind: kind, state: state, title: title, detail: detail, seconds: seconds)
    }

    /// Seven steps: the first three make two rows (the first title came twice), so one line says "3 more steps".
    private static func steps(last: ActivityStep.State, failedAt: Int? = nil) -> [ActivityStep] {
      func state(_ id: Int) -> ActivityStep.State { id == failedAt ? .failed : .done }
      return [
        tool(1, "builder read flow", .terminal, state(1), detail: "no changes pending", seconds: 1.3),
        tool(2, "builder read flow", .terminal, state(2), detail: "no changes pending", seconds: 0.9),
        tool(3, "Searching the web", .web, state(3), detail: "release notes format", seconds: 2.1),
        tool(4, "reports list", .terminal, state(4), detail: "last seven days", seconds: 0.8),
        ActivityStep(id: 5, kind: .commentary, title: "Two entries on Thursday, checking the second."),
        tool(6, "Searching the web", .web, state(6), detail: "release fragments", seconds: 1.6),
        tool(7, "reports show", .terminal, last, detail: "weekly", seconds: last == .running ? nil : 0.7),
      ]
    }

    private static let reply = "The release notes take one fragment per change. Run **changie new** to add yours."

    private static func list(
      _ turns: [ConversationTurn], style: ConversationTurnList.Style, onStop: ((String) -> Void)? = nil,
      stopping: Set<String> = []
    ) -> some View {
      VStack(alignment: .leading, spacing: style.rowSpacing) {
        ConversationTurnList(
          turns: turns, style: style, dayTitle: { _ in "Today" }, onStop: onStop, stopping: stopping)
      }
      .padding(Theme.Spacing.lg)
      .environment(\.locale, Locale(identifier: "en"))
    }

    private static func question() -> ConversationTurn {
      ConversationTurn(id: "a.user", memoID: "a", date: nil, content: .user("How do I add a release note?"))
    }

    private static func running(failedAt: Int? = nil) -> [ConversationTurn] {
      let live = ActivityLive(
        steps: steps(last: .running, failedAt: failedAt), startedAt: start, timerFrozenAt: start.addingTimeInterval(42))
      return [question(), ConversationTurn(id: "a.pending", memoID: "a", date: nil, content: .working(live))]
    }

    private static func finished(open: Bool, failedAt: Int? = nil) -> [ConversationTurn] {
      let recap = ActivityRecap(steps: steps(last: .done, failedAt: failedAt), startsOpen: open)
      return [
        question(),
        ConversationTurn(
          id: "a.reply", memoID: "a", date: nil, content: .assistant(reply, mermaid: [:], recap: recap)),
      ]
    }

    @Test(
      "running: the header, the last three steps with the lines between them, the rest as one line", .tags(.snapshot))
    func runningPhone() {
      SnapshotSupport.assertFitting(Self.list(Self.running(), style: .phone), width: 390)
    }

    @Test("running, on the Mac's style", .tags(.snapshot))
    func runningMac() {
      SnapshotSupport.assertFitting(Self.list(Self.running(), style: .mac), width: 560)
    }

    private static func streamingTurn() -> [ConversationTurn] {
      [
        question(),
        ConversationTurn(
          id: "a.reply", memoID: "a", date: nil, content: .streaming(markdown: "The release notes take", live: nil)),
      ]
    }

    private static func stopped(_ text: String) -> [ConversationTurn] {
      [
        question(),
        ConversationTurn(
          id: "a.reply", memoID: "a", date: nil, content: .assistant(text, mermaid: [:]), isStopped: true),
      ]
    }

    private static func stopCases(style: ConversationTurnList.Style) -> some View {
      VStack(alignment: .leading, spacing: 0) {
        list(running(), style: style, onStop: { _ in })
        list(streamingTurn(), style: style, onStop: { _ in })
        list(streamingTurn(), style: style, onStop: { _ in }, stopping: ["a"])
      }
    }

    @Test("running and streaming turns carry Stop, disabled once tapped", .tags(.snapshot))
    func stopPhone() {
      SnapshotSupport.assertFitting(Self.stopCases(style: .phone), width: 390)
    }

    @Test("Stop, on the Mac's style", .tags(.snapshot))
    func stopMac() {
      SnapshotSupport.assertFitting(Self.stopCases(style: .mac), width: 560)
    }

    @Test("stopped: the line above the text so far, and alone when there is none", .tags(.snapshot))
    func stoppedPhone() {
      let both = VStack(alignment: .leading, spacing: 0) {
        Self.list(Self.stopped("The release notes take"), style: .phone)
        Self.list(Self.stopped(""), style: .phone)
      }
      SnapshotSupport.assertFitting(both, width: 390)
    }

    @Test("done: one quiet line above the answer", .tags(.snapshot))
    func donePhone() {
      SnapshotSupport.assertFitting(Self.list(Self.finished(open: false), style: .phone), width: 390)
    }

    @Test("done, on the Mac's style", .tags(.snapshot))
    func doneMac() {
      SnapshotSupport.assertFitting(Self.list(Self.finished(open: false), style: .mac), width: 560)
    }

    @Test("opened: the quiet line lists every step, grouped", .tags(.snapshot))
    func openedPhone() {
      SnapshotSupport.assertFitting(Self.list(Self.finished(open: true), style: .phone), width: 390)
    }

    @Test("opened, on the Mac's style", .tags(.snapshot))
    func openedMac() {
      SnapshotSupport.assertFitting(Self.list(Self.finished(open: true), style: .mac), width: 560)
    }

    @Test(
      "failed: a step that did not work says so, quietly, in the running list and in the opened one", .tags(.snapshot))
    func failedPhone() {
      let both = VStack(alignment: .leading, spacing: 0) {
        Self.list(Self.running(failedAt: 4), style: .phone)
        Self.list(Self.finished(open: true, failedAt: 4), style: .phone)
      }
      SnapshotSupport.assertFitting(both, width: 390)
    }

    @Test("failed, on the Mac's style", .tags(.snapshot))
    func failedMac() {
      let both = VStack(alignment: .leading, spacing: 0) {
        Self.list(Self.running(failedAt: 4), style: .mac)
        Self.list(Self.finished(open: true, failedAt: 4), style: .mac)
      }
      SnapshotSupport.assertFitting(both, width: 560)
    }

    @Test(
      "an old reply keeps its tool names in the same line; a streaming one has the steps above its text",
      .tags(.snapshot))
    func oldAndStreaming() {
      let live = ActivityLive(
        steps: Array(Self.steps(last: .running).suffix(3)), startedAt: Self.start,
        timerFrozenAt: Self.start.addingTimeInterval(7))
      let turns = [
        Self.question(),
        ConversationTurn(
          id: "a.reply", memoID: "a", date: nil,
          content: .assistant(
            Self.reply, mermaid: [:], recap: ActivityRecap(toolNames: ["terminal", "web"]))),
        ConversationTurn(
          id: "b.reply", memoID: "b", date: nil, content: .streaming(markdown: "The release notes take", live: live)),
      ]
      SnapshotSupport.assertFitting(Self.list(turns, style: .phone), width: 390)
    }
  }
#endif
