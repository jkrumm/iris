import IrisUI
import SwiftUI

/// The top of the popover: one line that says what is going on, and the gear whose options open in place (a `Menu` would
/// close the popover). A waiting update marks the gear.
struct MacPanelHeader: View {
  let verdict: MacPanelVerdict
  let updater: Updater?
  let options: [MacPanelItem]
  let selection: MacPanelSelection
  let perform: (MacPanelItem) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.menuGap) {
      HStack(spacing: Theme.Spacing.sm) {
        Text(verbatim: verdict.title)
          .themeFont(.callout, weight: .semibold)
          .foregroundStyle(Theme.Ink.primary)
          .lineLimit(1)
          .accessibilityAddTraits(.isHeader)
          .accessibilityIdentifier("mac.menu.verdict")
        Spacer(minLength: 0)
        gear
      }
      .padding(.horizontal, Theme.Spacing.menuHeaderSide)
      if selection.isGearOpen {
        VStack(spacing: 0) {
          ForEach(options, id: \.self) { line($0) }
        }
        .padding(Theme.Spacing.xs)
        .background(Theme.Surface.panel, in: .rect(cornerRadius: Theme.Spacing.menuRowRadius))
      }
    }
    .padding(.top, Theme.Spacing.menuHeaderTop)
    .padding(.bottom, Theme.Spacing.menuHeaderBottom)
  }

  private var gear: some View {
    let waiting = updater?.availableVersion.map(Self.available)
    let title = String(localized: "More", comment: "The gear of the menu panel")
    return Button {
      perform(.gear)
    } label: {
      Image(systemName: "gearshape")
        .themeFont(.callout)
        .foregroundStyle(Theme.Ink.muted)
        .frame(width: Theme.Spacing.menuGearSize, height: Theme.Spacing.menuGearSize)
        .overlay(alignment: .topTrailing) {
          if waiting != nil {
            Circle()
              .fill(Theme.Accent.tint)
              .frame(width: Theme.Spacing.macDot, height: Theme.Spacing.macDot)
              .accessibilityHidden(true)
          }
        }
        .background(
          selection.isGearOpen || selection.chosen == .gear ? Theme.Surface.subtle : .clear,
          in: .rect(cornerRadius: Theme.Spacing.menuLineRadius)
        )
        .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .macTooltip(
      MacTooltip(
        title,
        waiting
          ?? String(localized: "Settings, updates and quit", comment: "Tooltip of the menu panel's gear"))
    )
    .accessibilityLabel(Text(verbatim: title))
    .accessibilityValue(Text(verbatim: waiting ?? ""))
    .accessibilityAddTraits(selection.chosen == .gear ? .isSelected : [])
    .accessibilityIdentifier("mac.menu.gear")
  }

  private static func available(_ version: String) -> String {
    String(localized: "Version \(version) available", comment: "Update badge; the argument is the version number")
  }

  @ViewBuilder private func line(_ item: MacPanelItem) -> some View {
    let chosen = selection.chosen == item
    switch item {
    case .settings:
      MacMenuLine(
        title: String(localized: "Settings…", comment: "Menu line: opens the settings window"),
        id: "mac.menu.settings",
        help: String(localized: "Open the Iris settings", comment: "Tooltip of the popover's Settings line"),
        hint: "⌘,",  // l10n:ignore key hint
        chosen: chosen
      ) { perform(item) }
    case .update:
      if let updater {
        MacMenuLine(
          title: String(localized: "Check for Updates…", comment: "Menu line: looks for a new version of Iris"),
          id: "mac.menu.update",
          help: String(localized: "Look for a newer version of Iris", comment: "Tooltip of Check for Updates"),
          hint: updater.availableVersion.map(Self.available) ?? "",
          chosen: chosen,
          emphasized: updater.availableVersion != nil,
          disabledBecause: updater.canCheckForUpdates
            ? nil
            : String(
              localized: "A check for updates is already running.",
              comment: "Tooltip of Check for Updates while it runs")
        ) { perform(item) }
        .disabled(!updater.canCheckForUpdates)
      }
    case .quit:
      MacMenuLine(
        title: String(localized: "Quit Iris", comment: "Quits the menu-bar app"),
        id: "mac.menu.quit",
        help: String(localized: "Quit the Iris menu-bar app", comment: "Tooltip of Quit Iris"),
        hint: "⌘Q",  // l10n:ignore key hint
        chosen: chosen
      ) { perform(item) }
    default: EmptyView()
    }
  }
}
