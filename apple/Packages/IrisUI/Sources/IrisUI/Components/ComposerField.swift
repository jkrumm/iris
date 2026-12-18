import SwiftUI

/// The text of the typed-memo composer: no frame, no counter, it fills the sheet down to the bar above the keyboard and
/// scrolls past that. Focused on appear.
public struct ComposerField: View {
  @Binding private var text: String
  @FocusState private var isFocused: Bool
  private let placeholder: String

  public init(text: Binding<String>, placeholder: String) {
    _text = text
    self.placeholder = placeholder
  }

  public var body: some View {
    TextEditor(text: $text)
      .focused($isFocused)
      .scrollContentBackground(.hidden)
      .themeFont(.body)
      .foregroundStyle(Theme.Ink.primary)
      .overlay(alignment: .topLeading) {
        if text.isEmpty {
          Text(verbatim: placeholder)
            .themeFont(.body)
            .foregroundStyle(Theme.Ink.faint)
            .padding(.top, Theme.Spacing.sm)
            .padding(.leading, 5)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
      }
      .accessibilityLabel(Text(verbatim: placeholder))
      .accessibilityIdentifier("composer.field")
      .task { isFocused = true }
  }
}
