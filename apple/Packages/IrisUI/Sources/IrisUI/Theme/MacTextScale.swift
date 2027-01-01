import CoreGraphics

/// The text sizes the Mac app offers (View, Bigger and Smaller): macOS has no system text size for an app like this one. A root
/// that follows the choice sets basalt-swift's `\.macTextScale`, which its `macFont` and `themeFont` apply.
public enum MacTextScale {
  public static let steps: [CGFloat] = [0.9, 1, 1.1, 1.25, 1.4]
  /// The step that draws the sizes as the system gives them.
  public static let standardStep = 1
}
