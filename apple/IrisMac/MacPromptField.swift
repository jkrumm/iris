import IrisCore
import IrisUI
import SwiftUI

/// Where Shift-Return puts its new line: at the caret, not at the end of the text.
enum PromptCaret {
  /// `text` with a line break at the caret (replacing a selected range), and the caret after it. Without a caret, or one that no
  /// longer fits the text (it was set for an older string), the break goes at the end.
  static func insertingNewline(into text: String, selection: TextSelection?) -> (
    text: String, selection: TextSelection?
  ) {
    var edited = text
    guard let selection, case .selection(let range) = selection.indices, fits(range, in: text) else {
      edited.append("\n")
      return (edited, nil)
    }
    let offset = text.distance(from: text.startIndex, to: range.lowerBound)
    edited.replaceSubrange(range, with: "\n")
    let caret = edited.index(edited.startIndex, offsetBy: offset + 1)
    return (edited, TextSelection(insertionPoint: caret))
  }

  private static func fits(_ range: Range<String.Index>, in text: String) -> Bool {
    range.lowerBound >= text.startIndex && range.upperBound <= text.endIndex
  }
}

/// The text field of a conversation: a field that grows from one line to eight over a ``ComposerModel``. Return sends,
/// Shift-Return adds a line at the caret, and Escape hands the keyboard back through ``onLeave``. The composer bar,
/// the popover's quick-ask line and the ask panel are all this field.
struct MacPromptField: View {
  @Bindable var model: ComposerModel
  let placeholder: String
  let isEnabled: Bool
  let identifier: String
  /// Escape: the owner gives the keyboard to another view. Nil in the popover, where Escape closes the panel.
  let onLeave: (() -> Void)?
  /// Tab, where the owner has a use for it; nil leaves the key to the system.
  var onTab: (() -> Void)?
  var focus: FocusState<Bool>.Binding
  /// Return, with something to send.
  let onSend: () -> Void
  @State private var selection: TextSelection?

  var body: some View {
    TextField(placeholder, text: $model.text, selection: $selection, axis: .vertical)
      .textFieldStyle(.plain)
      .lineLimit(1...8)
      .macFont(.body)
      .focused(focus)
      .disabled(!isEnabled)
      .onKeyPress(keys: [.return]) { press in handleReturn(press) }
      .onKeyPress(.escape) {
        guard let onLeave else { return .ignored }
        onLeave()
        return .handled
      }
      .onKeyPress(keys: [.tab]) { press in
        guard let onTab, press.modifiers.isEmpty else { return .ignored }
        onTab()
        return .handled
      }
      // A send clears the text; a caret kept from the old text must not outlive it.
      .onChange(of: model.text.isEmpty) { selection = nil }
      .padding(.horizontal, Theme.Spacing.macComposerFieldHorizontal)
      .padding(.vertical, Theme.Spacing.macComposerFieldVertical)
      .background(Theme.Surface.panel, in: .rect(cornerRadius: Theme.Spacing.macComposerRadius))
      .overlay {
        RoundedRectangle(cornerRadius: Theme.Spacing.macComposerRadius)
          .strokeBorder(Theme.Surface.border, lineWidth: 0.5)
      }
      .accessibilityIdentifier(identifier)
  }

  private func handleReturn(_ press: KeyPress) -> KeyPress.Result {
    if press.modifiers.contains(.shift) {
      let edited = PromptCaret.insertingNewline(into: model.text, selection: selection)
      model.text = edited.text
      selection = edited.selection
      return .handled
    }
    if model.canSend { onSend() }
    return .handled
  }
}
