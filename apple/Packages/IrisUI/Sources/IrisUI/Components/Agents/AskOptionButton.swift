import IrisCore
import SwiftUI

/// One answer of an ask: a full-width row of at least `Theme.Spacing.optionRowMinHeight`, its label in semibold with the detail
/// under it. The recommended option is filled and marked; a destructive one is in the bad color and, once tapped, asks again in
/// place; the others are plain.
public struct AskOptionButton: View {
  public enum Presentation: Hashable, Sendable {
    case idle
    /// A destructive option tapped once: it asks "Really delete?" and the next tap sends.
    case confirming
    /// The answer is on its way.
    case sending
    /// The answer is kept and goes out when the server is reachable.
    case queued
    /// Another option was chosen.
    case dimmed
  }

  private let option: AskOption
  private let presentation: Presentation
  private let keyHint: Int?
  private let action: () -> Void

  /// `keyHint` is the number key that picks this option (the Mac window); it shows at the row's end.
  public init(
    option: AskOption, presentation: Presentation = .idle, keyHint: Int? = nil, action: @escaping () -> Void
  ) {
    self.option = option
    self.presentation = presentation
    self.keyHint = keyHint
    self.action = action
  }

  private var isConfirming: Bool { presentation == .confirming }
  /// The recommended option is the one solid fill; a confirmation is tinted instead, so it reads in light and dark alike.
  private var isFilled: Bool { option.recommended && !isConfirming }
  private var isTappable: Bool { presentation == .idle || presentation == .confirming }
  private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Theme.Radius.control) }

  private var foreground: Color {
    if isFilled { return Theme.Accent.onFill }
    return option.destructive || isConfirming ? Theme.Status.bad : Theme.Ink.primary
  }

  private var fill: Color {
    if isConfirming { return Theme.Status.bad.opacity(0.14) }
    return option.recommended ? Theme.Accent.fill : Theme.Surface.elevated
  }

  public var body: some View {
    Button(action: action) {
      HStack(spacing: Theme.Spacing.md) {
        labels
        Spacer(minLength: 0)
        trailing
        if let keyHint { keyCap(keyHint) }
      }
      .padding(.horizontal, Theme.Spacing.inset)
      .padding(.vertical, Theme.Spacing.cozy)
      .frame(maxWidth: .infinity, minHeight: Theme.Spacing.optionRowMinHeight, alignment: .leading)
      .background(fill, in: shape)
      .overlay {
        if !isFilled {
          shape.strokeBorder(
            isConfirming ? Theme.Status.bad : option.destructive ? Theme.Status.bad.opacity(0.5) : Theme.Surface.border,
            lineWidth: isConfirming ? 1 : 0.5)
        }
      }
      .opacity(presentation == .dimmed ? 0.45 : 1)
      .contentShape(shape)
    }
    .buttonStyle(.plain)
    // Not `disabled`: a disabled button is dimmed, and the chosen row must stay legible while it sends.
    .allowsHitTesting(isTappable)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(accessibilityLabel)
    .accessibilityValue(accessibilityValue)
    .accessibilityHint(option.recommended ? recommendedWord : Text(verbatim: ""))
    .accessibilityAddTraits(isTappable ? [] : .isStaticText)
    .accessibilityIdentifier("ask.option.\(option.id)")
  }

  private var labels: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.rowLineGap) {
      if presentation == .confirming {
        Text(
          "Really delete?", bundle: #bundle,
          comment: "A destructive answer of a question, tapped once: asks again before it sends"
        )
        .themeFont(.callout, weight: .semibold)
        Text(verbatim: option.label)
          .themeFont(.footnote)
          .foregroundStyle(foreground.opacity(0.85))
      } else {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.sm) {
          Text(verbatim: option.label)
            .themeFont(.callout, weight: .semibold)
          if option.recommended { recommendedChip }
        }
        if let detail = option.detail {
          Text(verbatim: detail)
            .themeFont(.footnote)
            .foregroundStyle(isFilled ? foreground : Theme.Ink.secondary)
        }
      }
    }
    .foregroundStyle(foreground)
    .multilineTextAlignment(.leading)
    .fixedSize(horizontal: false, vertical: true)
  }

  @ViewBuilder private var trailing: some View {
    switch presentation {
    case .sending:
      ProgressView()
        .tint(foreground)
        .accessibilityHidden(true)
    case .queued:
      Label {
        Text("Sending", bundle: #bundle, comment: "An answer kept until the server is reachable, or on its way")
      } icon: {
        Image(systemName: "clock")
      }
      .themeFont(.caption, weight: .semibold)
      .foregroundStyle(foreground.opacity(0.85))
    case .idle, .confirming, .dimmed:
      EmptyView()
    }
  }

  /// The key that picks the option, as a small outlined cap.
  private func keyCap(_ number: Int) -> some View {
    Text(verbatim: "\(number)")
      .themeFont(.footnote, weight: .semibold)
      .monospacedDigit()
      .foregroundStyle(foreground.opacity(0.85))
      .frame(minWidth: Theme.Spacing.lg)
      .padding(.vertical, Theme.Spacing.xs)
      .overlay {
        RoundedRectangle(cornerRadius: Theme.Radius.control / 2).strokeBorder(foreground.opacity(0.5), lineWidth: 1)
      }
      .accessibilityHidden(true)
      .accessibilityIdentifier("ask.option.\(option.id).key")
  }

  /// "Empfohlen" as a chip right of the title (plan exhibits A and E): a capsule in the row's ink at low strength.
  private var recommendedChip: some View {
    recommendedWord
      .themeFont(.caption, weight: .semibold)
      .foregroundStyle(foreground)
      .padding(.horizontal, Theme.Spacing.sm)
      .padding(.vertical, Theme.Spacing.xs)
      // On the filled row the chip is darker than the fill, never lighter: white on a lightened fill is under 4.5:1.
      .background(isFilled ? Color.black.opacity(0.18) : foreground.opacity(0.12), in: .capsule)
      .fixedSize()
      .accessibilityHidden(true)
  }

  private var recommendedWord: Text {
    Text("Recommended", bundle: #bundle, comment: "Marks the option the sender recommends")
  }

  private var accessibilityLabel: Text {
    presentation == .confirming
      ? Text(
        "Really delete?", bundle: #bundle,
        comment: "A destructive answer of a question, tapped once: asks again before it sends")
      : Text(verbatim: option.label)
  }

  private var accessibilityValue: Text {
    switch presentation {
    case .confirming: Text(verbatim: option.label)
    case .sending, .queued:
      Text("Sending", bundle: #bundle, comment: "An answer kept until the server is reachable, or on its way")
    case .idle, .dimmed: Text(verbatim: option.detail ?? "")
    }
  }
}
