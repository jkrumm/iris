import SwiftUI

/// A capsule toggle for the quick filters and the filter sheet. The title arrives localized; `dot` is the optional
/// colour dot of a route or state chip.
public struct FilterChip: View {
  private let title: String
  private let systemImage: String?
  private let dot: Color?
  private let isOn: Bool
  private let size: Size
  private let action: () -> Void

  /// `compact` is History's quick-filter row (30 pt, footnote) and `regular` the filter sheet's (36 pt, subheadline); both
  /// draw that height but answer taps over ``Theme/Spacing/tapTarget``.
  public enum Size {
    case compact, regular

    fileprivate var height: CGFloat {
      switch self {
      case .compact: Theme.Spacing.chipHeight
      case .regular: Theme.Spacing.chipHeightLarge
      }
    }
    fileprivate var font: Theme.TextRole { self == .regular ? .subheadline : .footnote }
  }

  public init(
    title: String, systemImage: String? = nil, dot: Color? = nil, isOn: Bool, size: Size,
    action: @escaping () -> Void
  ) {
    self.size = size
    self.title = title
    self.systemImage = systemImage
    self.dot = dot
    self.isOn = isOn
    self.action = action
  }

  public var body: some View {
    Button(action: action) {
      HStack(spacing: Theme.Spacing.xs) {
        if let systemImage {
          Image(systemName: systemImage)
            .accessibilityHidden(true)
        }
        if let dot {
          // The state or route colour; on the filled chip it is the label colour, which the fill always contrasts with.
          Circle()
            .fill(isOn ? Theme.Accent.onFill : dot)
            .frame(width: 8, height: 8)
            .accessibilityHidden(true)
        }
        Text(verbatim: title)
          .lineLimit(1)
      }
      .themeFont(size.font, weight: .medium)
      .foregroundStyle(isOn ? Theme.Accent.onFill : Theme.Ink.secondary)
      .padding(.horizontal, Theme.Spacing.chipInsetHorizontal)
      .frame(minHeight: size.height)
      .background(isOn ? Theme.Accent.fill : Theme.Surface.subtle, in: .capsule)
      .overlay { Capsule().strokeBorder(Theme.Surface.border, lineWidth: isOn ? 0 : 0.5) }
      .frame(minHeight: Theme.Spacing.tapTarget)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(isOn ? .isSelected : [])
  }
}
