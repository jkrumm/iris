import AppKit
import IrisCore
import IrisUI
import SwiftUI

/// The freshness line and the refresh button (Command-R) of the main window's toolbar and the popover's foot. The button
/// turns while a visible load runs.
struct MacRefreshControl: View {
  let root: MacCompositionRoot

  var body: some View {
    HStack(spacing: Theme.Spacing.snug) {
      TimelineView(.periodic(from: .now, by: 1)) { context in
        let freshness = MacFreshness(
          downSince: root.history.feed.downSince, link: root.history.link, freshAsOf: root.history.freshAsOf,
          now: context.date)
        if let label = freshness.label {
          Text(verbatim: label)
            .macFont(.caption)
            .foregroundStyle(Theme.Ink.faint)
            .monospacedDigit()
            .accessibilityIdentifier("mac.freshness")
        }
      }
      Button {
        Task { await root.refresh() }
      } label: {
        Image(systemName: "arrow.clockwise")
          .symbolEffect(.rotate, options: .repeat(.continuous), isActive: isLoading)
      }
      .keyboardShortcut("r")
      .help(
        String(localized: "Reload the list and the open conversation", comment: "Tooltip of the refresh button")
      )
      .accessibilityLabel(Text("Refresh", comment: "The refresh button"))
      .accessibilityIdentifier("mac.refresh")
    }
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
