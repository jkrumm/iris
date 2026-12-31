import SwiftUI

/// One change in a What's new list; `version` is the quiet label of the release it came from (nil where the list is already grouped by version).
public struct WhatsNewRow: Identifiable, Equatable, Sendable {
  public let text: String
  public let version: String?

  public var id: String { "\(version ?? "") \(text)" }

  public init(text: String, version: String? = nil) {
    self.text = text
    self.version = version
  }
}

/// The changes of one kind (`Added`, `Changed`, `Fixed`, `Removed`, `Security`, as changie names them); the heading is localized, the rows are not.
public struct WhatsNewSection: Identifiable, Equatable, Sendable {
  public let kind: String
  public let rows: [WhatsNewRow]

  public var id: String { kind }

  public init(kind: String, rows: [WhatsNewRow]) {
    self.kind = kind
    self.rows = rows
  }
}

/// One release in the full history.
public struct WhatsNewRelease: Identifiable, Equatable, Sendable {
  public let version: String
  public let dateText: String?
  public let title: String?
  public let sections: [WhatsNewSection]

  public var id: String { version }

  public init(version: String, dateText: String?, title: String?, sections: [WhatsNewSection]) {
    self.version = version
    self.dateText = dateText
    self.title = title
    self.sections = sections
  }
}

/// The sheet (a window on the Mac) shown once after an update: everything newer than the version the app had, merged by kind, long
/// lists scrolling under a fixed header and a Done button. Shared by the iPhone and the Mac.
public struct WhatsNewView: View {
  private let sections: [WhatsNewSection]
  private let onDone: () -> Void

  public init(sections: [WhatsNewSection], onDone: @escaping () -> Void) {
    self.sections = sections
    self.onDone = onDone
  }

  public var body: some View {
    VStack(spacing: 0) {
      VStack(alignment: .leading, spacing: Theme.Spacing.hair) {
        Text("What's new", bundle: #bundle, comment: "Title of the sheet shown after an update")
          .themeFont(.title3, weight: .bold)
          .foregroundStyle(Theme.Ink.primary)
          .accessibilityAddTraits(.isHeader)
        Text(
          "Everything since your last update", bundle: #bundle,
          comment: "Subtitle of the What's new sheet: it covers every skipped version"
        )
        .themeFont(.footnote)
        .foregroundStyle(Theme.Ink.muted)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, Theme.Spacing.sheetInset)
      .padding(.top, Theme.Spacing.sheetInset)
      .padding(.bottom, Theme.Spacing.md)
      ScrollView {
        VStack(alignment: .leading, spacing: Theme.Spacing.gutter) {
          ForEach(sections) { section in
            WhatsNewSectionView(section: section)
          }
        }
        .padding(.horizontal, Theme.Spacing.sheetInset)
        .padding(.bottom, Theme.Spacing.md)
      }
      .accessibilityIdentifier("whatsnew.list")
      Button(action: onDone) {
        Text("Done", bundle: #bundle, comment: "Closes the What's new sheet")
          .frame(maxWidth: .infinity)
      }
      .buttonStyle(.irisPrimary)
      .controlSize(.large)
      .keyboardShortcut(.defaultAction)
      .padding(Theme.Spacing.sheetInset)
      .accessibilityIdentifier("whatsnew.done")
    }
    .background(Theme.Surface.background)
    .accessibilityIdentifier("whatsnew.sheet")
  }
}

/// The full history by version: one card per release, newest first (Settings > What's new).
public struct WhatsNewHistoryView: View {
  private let releases: [WhatsNewRelease]

  public init(releases: [WhatsNewRelease]) {
    self.releases = releases
  }

  public var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: Theme.Spacing.gutter) {
        if releases.isEmpty {
          Text(
            "No release notes in this build.", bundle: #bundle,
            comment: "What's new history when the build bundles no notes (a development build)"
          )
          .themeFont(.subheadline)
          .foregroundStyle(Theme.Ink.muted)
          .accessibilityIdentifier("whatsnew.history.empty")
        }
        ForEach(releases) { release in
          VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            VStack(alignment: .leading, spacing: Theme.Spacing.hair) {
              HStack(alignment: .firstTextBaseline) {
                Text(verbatim: release.version)
                  .themeFont(.callout, weight: .semibold)
                  .foregroundStyle(Theme.Ink.primary)
                Spacer(minLength: Theme.Spacing.sm)
                if let dateText = release.dateText {
                  Text(verbatim: dateText)
                    .themeFont(.footnote)
                    .foregroundStyle(Theme.Ink.faint)
                }
              }
              if let title = release.title {
                Text(verbatim: title)
                  .themeFont(.footnote)
                  .foregroundStyle(Theme.Ink.muted)
              }
            }
            ForEach(release.sections) { section in
              WhatsNewSectionView(section: section)
            }
          }
          .irisDetailCard()
          .accessibilityElement(children: .contain)
          .accessibilityIdentifier("whatsnew.release.\(release.version)")
        }
      }
      .padding(.horizontal, Theme.Spacing.screenMargin)
      .padding(.vertical, Theme.Spacing.md)
    }
    .background(Theme.Surface.background)
    .accessibilityIdentifier("whatsnew.history")
  }
}

/// One kind's heading and its rows.
private struct WhatsNewSectionView: View {
  let section: WhatsNewSection

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.snug) {
      heading
        .themeFont(.caption, weight: .semibold)
        .textCase(.uppercase)
        .foregroundStyle(Theme.Ink.muted)
        .accessibilityAddTraits(.isHeader)
      ForEach(section.rows) { row in
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.rowColumnGap) {
          Text(verbatim: row.text)
            .themeFont(.subheadline)
            .foregroundStyle(Theme.Ink.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
          if let version = row.version {
            Text(verbatim: version)
              .themeFont(.caption)
              .monospacedDigit()
              .foregroundStyle(Theme.Ink.faint)
              .fixedSize()
          }
        }
        .accessibilityElement(children: .combine)
      }
    }
  }

  private var heading: Text {
    switch section.kind {
    case "Added": Text("Added", bundle: #bundle, comment: "What's new heading: new things")
    case "Changed": Text("Changed", bundle: #bundle, comment: "What's new heading: things that work differently")
    case "Fixed": Text("Fixed", bundle: #bundle, comment: "What's new heading: bugs that are gone")
    case "Removed": Text("Removed", bundle: #bundle, comment: "What's new heading: things that no longer exist")
    case "Security": Text("Security", bundle: #bundle, comment: "What's new heading: security fixes")
    default: Text(verbatim: section.kind)
    }
  }
}
