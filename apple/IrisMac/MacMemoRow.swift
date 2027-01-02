import IrisCore
import IrisUI
import SwiftUI

/// One memo in the popover (`mac.html` `.menu .m`): the headline on one line with the time right, then a status dot and the
/// kind / state in muted text. A click opens the memo in the main window; the context menu has the list's actions.
struct MacMemoRow: View {
  let root: MacCompositionRoot
  let model: HistoryModel
  let memo: Memo
  /// The keyboard is on this row.
  var chosen = false
  @State private var hovering = false
  @State private var overCopy = false

  private var showsCopy: Bool { hovering && memo.macRowCopyText != nil }

  var body: some View {
    Button {
      root.show(memo.rowID)
    } label: {
      VStack(alignment: .leading, spacing: Theme.Spacing.menuRowLineGap) {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.cozy) {
          if memo.hasUnreadPosts {
            Circle()
              .fill(Theme.Accent.tint)
              .frame(width: Theme.Spacing.macDot, height: Theme.Spacing.macDot)
              .accessibilityHidden(true)
          }
          Text(verbatim: memo.listHeadline)
            .themeFont(.footnote, weight: memo.hasUnreadPosts ? .bold : .semibold)
            .foregroundStyle(Theme.Ink.primary)
            .lineLimit(1)
            .truncationMode(.tail)
          Spacer(minLength: 0)
          if !memo.images.isEmpty {
            Image(systemName: "photo").foregroundStyle(Theme.Ink.faint).accessibilityHidden(true)
          }
          if memo.favorite {
            Image(systemName: "star.fill").foregroundStyle(Theme.Status.warn).accessibilityHidden(true)
          }
          if memo.done {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.Status.good).accessibilityHidden(true)
          }
          Text(verbatim: memo.timeText)
            .monospacedDigit()
            .foregroundStyle(Theme.Ink.faint)
            .opacity(showsCopy ? 0 : 1)
        }
        .themeFont(.caption)
        HStack(spacing: Theme.Spacing.snug) {
          MacRowStatusMark(memo: memo)
          Text(verbatim: memo.macRowMeta.text).lineLimit(1).truncationMode(.tail)
        }
        .themeFont(.caption)
        .foregroundStyle(Theme.Ink.muted)
      }
      .opacity(memo.done ? 0.55 : 1)
      .padding(.horizontal, Theme.Spacing.menuRowHorizontal)
      .padding(.vertical, Theme.Spacing.menuRowVertical)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        hovering || chosen ? Theme.Surface.subtle : .clear,
        in: .rect(cornerRadius: Theme.Spacing.menuRowRadius)
      )
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    // Not over the Copy button: its own tooltip speaks there.
    .help(
      overCopy
        ? "" : String(localized: "Open this memo in the main window", comment: "Tooltip of a memo row in the popover")
    )
    // A transcript row copies without opening the memo: the button takes the time's place while the pointer is over the row.
    .overlay(alignment: .topTrailing) {
      if showsCopy {
        MacRowCopyButton(root: root, memo: memo, onHover: { overCopy = $0 })
          .foregroundStyle(Theme.Ink.muted)
          .padding(.horizontal, Theme.Spacing.menuRowHorizontal)
          .padding(.vertical, Theme.Spacing.menuRowVertical)
      }
    }
    .onHover {
      hovering = $0
      if !$0 { overCopy = false }
    }
    .accessibilityAddTraits(chosen ? .isSelected : [])
    .accessibilityIdentifier("mac.history.row")
    .contextMenu { MacMemoContextMenu(actions: MacMemoActions(root: root, model: model), memo: memo) }
  }
}
