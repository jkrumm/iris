import Foundation

/// One release's notes as `scripts/release-notes.ts --history` bundles them into the app (`Resources/ReleaseNotes.json`): the
/// version, its day (`yyyy-MM-dd`), an optional title and the changes by kind. The text is English; the interface around it is localized.
public struct ReleaseNotesEntry: Codable, Sendable, Equatable, Identifiable {
  public struct Group: Codable, Sendable, Equatable {
    public let kind: String
    public let items: [String]

    public init(kind: String, items: [String]) {
      self.kind = kind
      self.items = items
    }
  }

  public let version: String
  public let date: String
  public let title: String?
  public let groups: [Group]

  public var id: String { version }

  public init(version: String, date: String, title: String? = nil, groups: [Group]) {
    self.version = version
    self.date = date
    self.title = title
    self.groups = groups
  }

  /// The release day as a date (UTC midnight, so format it with a UTC time zone); nil for a malformed day.
  public var day: Date? {
    try? Date(date, strategy: Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day())
  }
}

public enum ReleaseNotesCatalog {
  /// The bundled file; the release scripts overwrite its placeholder before the archive.
  static var bundledURL: URL? { Bundle.module.url(forResource: "ReleaseNotes", withExtension: "json") }

  public static func decode(_ data: Data) throws -> [ReleaseNotesEntry] {
    try JSONDecoder().decode([ReleaseNotesEntry].self, from: data)
  }

  /// The history the build bundled, newest first. A development build bundles an empty list; an unreadable file is the same, because notes
  /// are never worth a launch that fails (the release scripts write the file with the same code that their tests cover).
  public static func bundled() -> [ReleaseNotesEntry] {
    guard let url = bundledURL, let data = try? Data(contentsOf: url) else { return [] }
    return (try? decode(data)) ?? []
  }
}

/// A dotted version, `0.24.12`, compared number by number (`0.10.0` is above `0.9.0`). nil for anything that is not dotted numbers: a
/// development build says `?` when its Info.plist has no version.
public struct ReleaseVersion: Comparable, Hashable, Sendable {
  private let parts: [Int]

  public init?(_ text: String) {
    let numbers = text.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
    guard !numbers.isEmpty, numbers.allSatisfy({ $0 != nil }) else { return nil }
    parts = numbers.compactMap { $0 }
  }

  public static func < (lhs: Self, rhs: Self) -> Bool {
    let width = max(lhs.parts.count, rhs.parts.count)
    for index in 0..<width {
      let left = index < lhs.parts.count ? lhs.parts[index] : 0
      let right = index < rhs.parts.count ? rhs.parts[index] : 0
      if left != right { return left < right }
    }
    return false
  }
}

/// The kinds changie writes, in the order the sheet shows them.
public enum ChangeKind: String, CaseIterable, Sendable {
  case added = "Added"
  case changed = "Changed"
  case fixed = "Fixed"
  case removed = "Removed"
  case security = "Security"

  /// A kind this build does not know reads as a change rather than vanishing.
  public init(label: String) {
    self = Self(rawValue: label) ?? .changed
  }
}

/// What the app shows after an update: every release newer than the last one shown, merged by kind, newest release first, each item
/// carrying the version it came from.
public struct WhatsNewSheet: Equatable, Sendable, Identifiable {
  public struct Item: Equatable, Sendable, Identifiable {
    public let text: String
    public let version: String

    public var id: String { "\(version) \(text)" }
  }

  public struct Section: Equatable, Sendable, Identifiable {
    public let kind: ChangeKind
    public let items: [Item]

    public var id: ChangeKind { kind }
  }

  public let sections: [Section]
  /// The versions the sheet covers that had notes, newest first.
  public let versions: [String]

  public var id: String { versions.joined(separator: ",") }

  /// The releases above `after` up to and including `upTo`, merged; nil when none of them has a note to tell.
  public static func merging(_ releases: [ReleaseNotesEntry], after: ReleaseVersion, upTo: ReleaseVersion) -> Self? {
    let covered =
      releases
      .compactMap { entry in ReleaseVersion(entry.version).map { (entry, $0) } }
      .filter { $0.1 > after && $0.1 <= upTo }
      .sorted { $0.1 > $1.1 }
      .map(\.0)
    var byKind: [ChangeKind: [Item]] = [:]
    for entry in covered {
      for group in entry.groups {
        byKind[ChangeKind(label: group.kind), default: []] += group.items.map { Item(text: $0, version: entry.version) }
      }
    }
    let sections = ChangeKind.allCases.compactMap { kind in
      byKind[kind].map { Section(kind: kind, items: $0) }
    }
    guard !sections.isEmpty else { return nil }
    return Self(sections: sections, versions: covered.filter { !$0.groups.isEmpty }.map(\.version))
  }
}

/// Where the app keeps the highest version whose notes it has shown (or skipped as empty).
@MainActor
public protocol WhatsNewStore: AnyObject {
  var lastShownVersion: String? { get set }
}

@MainActor
public final class UserDefaultsWhatsNewStore: WhatsNewStore {
  private let defaults: UserDefaults
  private let key: String

  public init(defaults: UserDefaults = .standard, key: String = "whatsNew.lastShownVersion") {
    self.defaults = defaults
    self.key = key
  }

  public var lastShownVersion: String? {
    get { defaults.string(forKey: key) }
    set { defaults.set(newValue, forKey: key) }
  }
}

@MainActor
public final class InMemoryWhatsNewStore: WhatsNewStore {
  public var lastShownVersion: String?

  public init(lastShownVersion: String? = nil) {
    self.lastShownVersion = lastShownVersion
  }
}

/// Decides, once per launch, whether the What's new sheet shows.
///
/// - A fresh install (nothing stored) shows nothing and remembers the running version.
/// - The same version, or a lower one (a downgrade), shows nothing and keeps the stored marker, so coming back up shows only what is newer
///   than the highest version already shown.
/// - A newer version with nothing to tell (maintenance releases) moves the marker without a sheet.
/// - A newer version with notes shows one sheet that covers every skipped release, unless the launch is not calm (a take is running, a
///   notification or link opened a conversation): then nothing is stored and the next calm launch shows it.
@MainActor
public struct WhatsNewGate {
  private let store: any WhatsNewStore
  private let releases: [ReleaseNotesEntry]

  public init(store: any WhatsNewStore, releases: [ReleaseNotesEntry]) {
    self.store = store
    self.releases = releases
  }

  public func launchSheet(current: String, isCalm: Bool) -> WhatsNewSheet? {
    guard let now = ReleaseVersion(current) else { return nil }
    guard let stored = store.lastShownVersion, let last = ReleaseVersion(stored) else {
      store.lastShownVersion = current
      return nil
    }
    guard now > last else { return nil }
    guard let sheet = WhatsNewSheet.merging(releases, after: last, upTo: now) else {
      store.lastShownVersion = current
      return nil
    }
    guard isCalm else { return nil }
    store.lastShownVersion = current
    return sheet
  }
}
