import IrisCore
import SwiftUI

/// The model of a memo's turn, as a chip that opens a menu: every preset the server offers with its label and detail, the one in use
/// checked. It is the same chip on the take screen, in both composers and in the reply bar; a preset above the default tints it.
/// The caller decides when to show it (not for a Transcribe take, not for a server without presets).
public struct PresetChip: View {
  /// Where the chip sits: the take screen's glass capsule, a quiet capsule in a bar or sheet, or the Mac's smaller one.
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
  ///   - current: The preset in use; its label is the chip's text.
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
      // A titled menu stands in for the chip: on macOS 27 a label put on a menu with a drawn label does not reach VoiceOver.
      chip
        .accessibilityRepresentation {
          Menu(
            String(
              localized: "Model", bundle: #bundle, comment: "VoiceOver label of the chip that picks the model of a memo"
            )
          ) {
            menuItems
          }
          .accessibilityValue(Text(verbatim: current.label))
        }
        .accessibilityIdentifier(identifier)
    #else
      chip
    #endif
  }

  @ViewBuilder private var menuItems: some View {
    ForEach(options) { option in
      Button {
        onSelect(option.preset.id)
      } label: {
        // A second Text is the item's subtitle; the image is its leading icon, here the check of the one in use.
        if option.isSelected {
          Image(systemName: "checkmark")
            .accessibilityLabel(
              Text("Selected", bundle: #bundle, comment: "VoiceOver label of the check on the chosen model"))
        }
        Text(verbatim: option.preset.label)
        Text(verbatim: option.preset.detail)
      }
      .accessibilityIdentifier("\(identifier).option")
    }
  }

  private var chip: some View {
    Menu {
      menuItems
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
    .accessibilityValue(Text(verbatim: current.label))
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
        .macFont(.caption, weight: .medium)
        .foregroundStyle(foreground)
        .padding(.horizontal, Theme.Spacing.chipInsetHorizontal)
        .padding(.vertical, Theme.Spacing.xs)
        .background(isAboveDefault ? Theme.Accent.tint.opacity(0.14) : Theme.Surface.subtle, in: .capsule)
        .overlay { Capsule().strokeBorder(Theme.Surface.border, lineWidth: isAboveDefault ? 0 : 0.5) }
        .frame(minHeight: Theme.Spacing.macHitTarget)
        .contentShape(.rect)
    }
  }

  private var content: some View {
    HStack(spacing: Theme.Spacing.xs) {
      Image(systemName: "sparkles")
        .accessibilityHidden(true)
      Text(verbatim: current.label)
        .lineLimit(1)
      Image(systemName: "chevron.up.chevron.down")
        .font(.system(size: 9, weight: .semibold))
        .accessibilityHidden(true)
    }
  }
}
