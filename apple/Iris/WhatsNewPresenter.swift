import Foundation
import IrisCore
import IrisUI
import Observation

/// The What's new sheet's state, shared by the iPhone and the Mac: it asks the gate once per launch and holds the sheet until it is dismissed.
@MainActor
@Observable
final class WhatsNewPresenter {
  /// The sheet being shown; the host binds its sheet (iPhone) or reads it in a window (Mac).
  var sheet: WhatsNewSheet?
  /// Bumped when a sheet is ready, so the Mac's always-present menu-bar label can open its window.
  private(set) var request = 0
  @ObservationIgnored private let gate: WhatsNewGate
  @ObservationIgnored private let currentVersion: String
  @ObservationIgnored private var asked = false

  init(gate: WhatsNewGate, currentVersion: String) {
    self.gate = gate
    self.currentVersion = currentVersion
  }

  /// The running build's own history, last-shown marker in `UserDefaults`.
  static func production(bundle: Bundle = .main) -> WhatsNewPresenter {
    let version = bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    return WhatsNewPresenter(
      gate: WhatsNewGate(store: UserDefaultsWhatsNewStore(), releases: ReleaseNotesCatalog.bundled()),
      currentVersion: version)
  }

  /// Fake runs, snapshots and tests: no history and no stored marker, so nothing ever shows.
  static var inactive: WhatsNewPresenter {
    WhatsNewPresenter(gate: WhatsNewGate(store: InMemoryWhatsNewStore(), releases: []), currentVersion: "?")
  }

  /// Asks the gate, once per launch. `isCalm` is false while a take runs or a notification or link opened a conversation: the sheet then
  /// waits for the next calm launch.
  func evaluate(isCalm: Bool) {
    guard !asked else { return }
    asked = true
    sheet = gate.launchSheet(current: currentVersion, isCalm: isCalm)
    if sheet != nil { request += 1 }
  }

  func dismiss() {
    sheet = nil
  }
}

extension WhatsNewSheet {
  /// The rows IrisUI draws: one section per kind, each change with the version it shipped in.
  var listSections: [WhatsNewSection] {
    sections.map { section in
      WhatsNewSection(
        kind: section.kind.rawValue,
        rows: section.items.map { WhatsNewRow(text: $0.text, version: $0.version) })
    }
  }
}

extension ReleaseNotesEntry {
  /// One release of the Settings history: its day in the user's format, grouped by kind without a per-row version.
  var release: WhatsNewRelease {
    WhatsNewRelease(
      version: version,
      dateText: day?.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: .gmt)),
      title: title,
      sections: ChangeKind.allCases.compactMap { kind in
        let items = groups.filter { ChangeKind(label: $0.kind) == kind }.flatMap(\.items)
        return items.isEmpty ? nil : WhatsNewSection(kind: kind.rawValue, rows: items.map { WhatsNewRow(text: $0) })
      })
  }
}
