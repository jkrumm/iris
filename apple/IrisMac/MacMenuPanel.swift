import IrisUI
import SwiftUI

/// The menu-bar popover (`mac.html`, variant `menu`): the quick-access surface: a status line with a gear, the takes, the open question,
/// the newest memos and one row of commands. History and Settings are the main window and the Settings scene. It is ``Theme/Spacing/menuWidth`` wide and as
/// tall as its content.
struct MacMenuPanel: View {
  @Bindable var root: MacCompositionRoot
  /// Pictures and tests open the popover in a state of their own.
  var initialSelection = MacPanelSelection()
  var quit: @MainActor () -> Void = { NSApplication.shared.terminate(nil) }
  @Environment(\.openWindow) private var openWindow

  var body: some View {
    MacHomePage(root: root, initialSelection: initialSelection, quit: quit)
      .frame(width: Theme.Spacing.menuWidth)
      .environment(\.replyImageStore, root.replyImages)
      .environment(\.artifactStore, root.artifacts)
      .environment(\.factoryConsole, root.factory.base)
      .environment(\.openArtifact, OpenArtifactAction { openWindow(id: MacWindowID.artifact, value: $0) })
      .background(Theme.Surface.background)
      // A delete from a row's context menu has its undo here.
      .macToast(root: root, model: root.history)
      .macDeleteConfirmation(root: root, inWindow: false)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("mac.panel")
      .replyLinks()
  }
}

/// The popover's divider line (`.menu hr`).
struct MacMenuDivider: View {
  var body: some View {
    Theme.divider
      .frame(height: 0.5)
      .padding(Theme.Spacing.menuDivider)
  }
}

/// The connection line at the foot of the popover (`.menu .st`): a status dot and what the link says.
struct MacConnectionLine: View {
  let root: MacCompositionRoot

  var body: some View {
    // An unreadable Keychain says so above, where the memos would be (`MacHomePage`).
    let status = MacConnectionStatus(isConfigured: root.isConfigured, link: root.history.link)
    if status.isShown, !root.isKeychainUnreadable { line(status) }
  }

  private func line(_ status: MacConnectionStatus) -> some View {
    HStack(spacing: Theme.Spacing.snug) {
      Circle()
        .fill(status.tone.color)
        .frame(width: 8, height: 8)
        .accessibilityHidden(true)
      Text(verbatim: status.title)
        .themeFont(.caption)
        .foregroundStyle(Theme.Ink.faint)
        .macTooltip(status.hint.map { MacTooltip(status.title, $0) })
        .accessibilityIdentifier("mac.status")
    }
    .padding(.horizontal, Theme.Spacing.menuRowHorizontal)
    .padding(.top, Theme.Spacing.menuFooterTop)
    .padding(.bottom, Theme.Spacing.menuFooterBottom)
  }
}
