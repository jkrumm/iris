import IrisCore
import SwiftUI

/// The model of a memo's turn: every preset the server offers by model and effort, the one in use checked. On the iPhone a chip
/// (take screen, composer, reply bar) that a preset above the default tints; on the Mac the system's pop-up button.
/// The caller decides when to show it (not for a Transcribe take, not for a server without presets).
public struct PresetChip: View {
  /// Where the chip sits: the take screen's glass capsule, a quiet capsule in a bar or sheet, or the Mac's pop-up button.
  public enum Style: Sendable {
    case glass, quiet, mac
  }

  private let current: ModelPreset
  private let options: [PresetOption]
  private let isAboveDefault: Bool
  private let style: Style
  private let identifier: String
  private let onSelect: (_ id: String) -> Void

  /// - Parameters:
  ///   - current: The preset in use; its model and effort are the chip's text.
  ///   - isAboveDefault: A preset after the default in the server's order: the chip takes the accent.
  ///   - identifier: The accessibility identifier of the chip; the menu's items add `.option`.
  public init(
    current: ModelPreset, options: [PresetOption], isAboveDefault: Bool, style: Style = .quiet,
    identifier: String = "preset.chip", onSelect: @escaping (_ id: String) -> Void
  ) {
    self.current = current
    self.options = options
    self.isAboveDefault = isAboveDefault
    self.style = style
    self.identifier = identifier
    self.onSelect = onSelect
  }

  public var body: some View {
    #if os(macOS)
      // The native pop-up button: it looks and behaves like every other one on the Mac, and VoiceOver reads it as one.
      Picker(selection: Binding(get: { current.id }, set: { onSelect($0) })) {
        ForEach(options) { Text(verbatim: $0.preset.title).tag($0.preset.id) }
      } label: {
        Text("Model", bundle: #bundle, comment: "VoiceOver label of the chip that picks the model of a memo")
      }
      .pickerStyle(.menu)
      .labelsHidden()
      .controlSize(.small)
      .fixedSize()
      .frame(minHeight: Theme.Spacing.macHitTarget)
      .accessibilityIdentifier(identifier)
    #else
      chip
    #endif
  }

  #if !os(macOS)
    private var chip: some View {
      Menu {
        ForEach(options) { option in
          Button {
            onSelect(option.preset.id)
          } label: {
            // The image is the item's leading icon, here the check of the one in use.
            if option.isSelected {
              Image(systemName: "checkmark")
                .accessibilityLabel(
                  Text("Selected", bundle: #bundle, comment: "VoiceOver label of the check on the chosen model"))
            }
            Text(verbatim: option.preset.title)
          }
          .accessibilityIdentifier("\(identifier).option")
        }
      } label: {
        label
      }
      .menuStyle(.button)
      .buttonStyle(.plain)
      .menuOrder(.fixed)
      .fixedSize()
      .accessibilityLabel(
        Text("Model", bundle: #bundle, comment: "VoiceOver label of the chip that picks the model of a memo")
      )
      .accessibilityValue(Text(verbatim: current.title))
      .accessibilityIdentifier(identifier)
    }

    private var foreground: Color {
      isAboveDefault ? Theme.Accent.tint : style == .glass ? Theme.Ink.primary : Theme.Ink.secondary
    }

    @ViewBuilder private var label: some View {
      switch style {
      case .glass:
        content
          .themeFont(.subheadline, weight: .medium)
          .foregroundStyle(foreground)
          .padding(.horizontal, Theme.Spacing.lg)
          .frame(height: 40)
          .glassEffect(.regular, in: .capsule)
          // Not `Glass.tint`: a tinted glass makes the snapshot renderer drop the rest of the screen.
          .overlay {
            if isAboveDefault {
              Capsule().fill(Theme.Accent.tint.opacity(0.18)).allowsHitTesting(false)
            }
          }
      case .quiet:
        content
          .themeFont(.footnote, weight: .medium)
          .foregroundStyle(foreground)
          .padding(.horizontal, Theme.Spacing.chipInsetHorizontal)
          .frame(minHeight: Theme.Spacing.chipHeight)
          .background(isAboveDefault ? Theme.Accent.tint.opacity(0.14) : Theme.Surface.subtle, in: .capsule)
          .overlay { Capsule().strokeBorder(Theme.Surface.border, lineWidth: isAboveDefault ? 0 : 0.5) }
          .frame(minHeight: Theme.Spacing.tapTarget)
          .contentShape(.rect)
      case .mac:
        content
      }
    }

    private var content: some View {
      HStack(spacing: Theme.Spacing.xs) {
        Image(systemName: "sparkles")
          .accessibilityHidden(true)
        Text(verbatim: current.title)
          .lineLimit(1)
        Image(systemName: "chevron.up.chevron.down")
          .font(.system(size: 9, weight: .semibold))
          .accessibilityHidden(true)
      }
    }
  #endif
}
