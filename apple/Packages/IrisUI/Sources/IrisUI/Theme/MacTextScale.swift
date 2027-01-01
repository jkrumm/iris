import BasaltUI
import SwiftUI

#if os(macOS)
  import AppKit
#endif

/// The text sizes the Mac app offers (View, Bigger and Smaller): macOS has no system text size for an app like this one. A root
/// that follows the choice sets `\.macTextScale`; everywhere else it is 1, and on the iPhone it is never set.
public enum MacTextScale {
  public static let steps: [CGFloat] = [0.9, 1, 1.1, 1.25, 1.4]
  /// The step that draws the sizes as the system gives them.
  public static let standardStep = 1
}

extension EnvironmentValues {
  /// What `irisMacFont` and `irisThemeFont` multiply their point size by.
  @Entry public var macTextScale: CGFloat = 1
}

extension View {
  /// basalt's `macFont`, times `\.macTextScale`.
  public func irisMacFont(_ role: Theme.MacTextRole, weight: Font.Weight = .regular) -> some View {
    modifier(ScaledMacFont(role: role, weight: weight))
  }

  /// basalt's `themeFont`, times `\.macTextScale`: for the views the Mac shares with the iPhone.
  public func irisThemeFont(_ role: Theme.TextRole, weight: Font.Weight = .regular) -> some View {
    modifier(ScaledThemeFont(role: role, weight: weight))
  }
}

private struct ScaledMacFont: ViewModifier {
  let role: Theme.MacTextRole
  let weight: Font.Weight
  @Environment(\.macTextScale) private var scale

  // One view type at every step, so a field keeps its focus when the size changes. At 1 it is the system's text style itself.
  func body(content: Content) -> some View {
    content.font(font)
  }

  private var font: Font {
    #if os(macOS)
      if scale != 1 {
        let points = NSFont.preferredFont(forTextStyle: role.appKitTextStyle).pointSize
        return .system(size: points * scale, weight: weight)
      }
    #endif
    return .system(role.textStyle, weight: weight)
  }
}

#if os(macOS)
  extension Theme.MacTextRole {
    fileprivate var appKitTextStyle: NSFont.TextStyle {
      switch self {
      case .caption: .subheadline
      case .body: .body
      case .lead: .title3
      case .title: .title2
      }
    }
  }
#endif

private struct ScaledThemeFont: ViewModifier {
  let weight: Font.Weight
  @ScaledMetric private var size: CGFloat
  @Environment(\.macTextScale) private var scale

  init(role: Theme.TextRole, weight: Font.Weight) {
    self.weight = weight
    _size = ScaledMetric(wrappedValue: role.baseSize, relativeTo: role.textStyle)
  }

  func body(content: Content) -> some View {
    content.font(.system(size: size * scale, weight: weight))
  }
}
