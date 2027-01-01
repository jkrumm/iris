#if os(iOS)
  import SnapshotTesting
  import SwiftUI
  import Testing

  @testable import IrisUI

  @MainActor
  @Suite(.snapshots(record: SnapshotSupport.record))
  struct StatsSnapshotTests {
    static let answer = VolumeSeries.kind("answer", slot: 0)
    static let task = VolumeSeries.kind("task", slot: 1)
    static let note = VolumeSeries.kind("note", slot: 2)
    static let issue = VolumeSeries.kind("github issue", slot: 3)
    static let series: [VolumeSeries] = [answer, task, note, issue, .other, .transcript]
    static let names: [VolumeSeries: String] = [
      answer: "Answer", task: "Task", note: "Note", issue: "Github issue", .other: "Other", .transcript: "Transcript",
    ]

    static let week: [VolumeBar] = {
      let days: [(String, String, String, [Int])] = [
        // swiftlint:disable:previous large_tuple - a test rig handed out in one piece
        ("2026-10-21", "W", "Wed 21", [3, 2, 1, 0, 1, 0]), ("2026-10-22", "T", "Thu 22", [2, 3, 2, 1, 0, 0]),
        ("2026-10-23", "F", "Fri 23", [1, 1, 0, 0, 0, 1]), ("2026-10-24", "S", "Sat 24", [0, 2, 0, 1, 0, 0]),
        ("2026-10-25", "S", "Sun 25", [1, 0, 0, 1, 1, 0]), ("2026-10-26", "M", "Mon 26", [4, 2, 1, 1, 0, 1]),
        ("2026-10-27", "T", "Tue 27", [3, 1, 1, 0, 1, 0]),
      ]
      return days.map { id, axis, name, counts in
        VolumeBar(
          id: id, axisLabel: axis, name: name,
          counts: Dictionary(uniqueKeysWithValues: zip(Self.series, counts)))
      }
    }()

    @Test("the stacked volume chart with its readout and legend", .tags(.snapshot))
    func chart() {
      let chart = VolumeChart(
        bars: Self.week, series: Self.series, names: Self.names, summary: "Memos per kind, last 7 days"
      )
      .padding(Theme.Spacing.lg)
      SnapshotSupport.assertLightAndDark(chart, width: 390, height: 300)
    }

    @Test("trend rows with a rise, a fall and no change", .tags(.snapshot))
    func trends() {
      let rows = VStack(spacing: 0) {
        TrendRow(
          series: Self.answer, name: "Answer", points: [3, 2, 1, 0, 1, 4, 3], total: 14, changeText: "▲ +4",
          direction: .up)
        TrendRow(
          series: Self.task, name: "Task", points: [2, 3, 1, 2, 0, 2, 1], total: 11, changeText: "▼ −2",
          direction: .down)
        TrendRow(
          series: Self.note, name: "Note", points: [1, 2, 0, 0, 0, 1, 1], total: 5, changeText: "▬ 0", direction: .flat)
      }
      .detailCard(.flush)
      .padding(Theme.Spacing.lg)
      SnapshotSupport.assertLightAndDark(rows, width: 390, height: 190)
    }
  }
#endif
