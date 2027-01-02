import AppKit
import IrisCore
import IrisUI
import SwiftUI

/// The freshness line and the refresh button (Command-R) of the main window's toolbar and the popover's foot. The button
/// turns while a visible load runs.
struct MacRefreshControl: View {
  let root: MacCompositionRoot
  /// The popover binds Command-R itself; in the main window the menu bar has it.
  var bindsKey = true

  var body: some View {
    HStack(spacing: Theme.Spacing.snug) {
      // Only while the stream is down: connected there is no line, and nothing to redraw every second.
      if let downSince = root.history.feed.downSince {
        TimelineView(.periodic(from: .now, by: 1)) { context in
          let freshness = MacFreshness(
            downSince: downSince, link: root.history.link, freshAsOf: root.history.freshAsOf, now: context.date)
          if let label = freshness.label {
            Text(verbatim: label)
              .macFont(.caption)
              .foregroundStyle(Theme.Ink.faint)
              .monospacedDigit()
              .accessibilityIdentifier("mac.freshness")
          }
        }
      }
      Button {
        Task { await root.refresh() }
      } label: {
        Image(systemName: "arrow.clockwise")
          .symbolEffect(.rotate, options: .repeat(.continuous), isActive: isLoading)
          // The Mac's smallest hit target.
          .frame(minWidth: 24, minHeight: 24)
          .contentShape(.rect)
      }
      .keyboardShortcut(bindsKey ? MacCommand.refresh.key?.shortcut : nil)
      .macTooltip(
        MacTooltip(
          String(localized: "Refresh", comment: "The refresh button"), sentence,
          shortcut: MacCommand.refresh.key?.symbol)
      )
      .accessibilityLabel(Text("Refresh", comment: "The refresh button"))
      .accessibilityIdentifier("mac.refresh")
    }
  }

  /// What the button does, and when the list last heard from the server.
  private var sentence: String {
    guard let heardAt = root.history.freshAsOf else {
      return String(localized: "Reload the list and the open conversation", comment: "Tooltip of the refresh button")
    }
    return String(
      localized:
        "Reload the list and the open conversation (last update \(heardAt.formatted(date: .omitted, time: .shortened)))",
      comment: "Tooltip of the refresh button; the argument is the time of the last update")
  }

  private var isLoading: Bool {
    root.isRefreshing || root.history.isLoading || (root.isWindowOpen && root.windowHistory.isLoading)
  }
}

/// Whether anything of the app is on screen. The menu bar item's own window never takes the keyboard, so it does not count.
enum MacVisibility {
  static func isShowingUI() -> Bool {
    NSApp?.windows.contains { $0.isVisible && $0.canBecomeKey && $0.occlusionState.contains(.visible) } ?? false
  }
}
