import Foundation
import SwiftUI

/// The CSS custom properties an island page styles itself with, built from the Theme tokens for one color scheme. Pages use
/// `var(--iris-*)` only, so they follow light and dark without a media query.
enum ArtifactTheme {
  static let bodyFont = "-apple-system, system-ui, sans-serif"
  static let monoFont = "ui-monospace, SFMono-Regular, Menlo, monospace"

  static func variables(for scheme: ColorScheme) -> [String: String] {
    let dark = scheme == .dark
    func color(_ pair: ColorPair) -> String { css(dark ? pair.dark : pair.light) }
    func px(_ value: CGFloat) -> String { "\(format(Double(value)))px" }

    return [
      "color-scheme": dark ? "dark" : "light",
      "--iris-bg": color(BasaltTokens.Surface.canvas),
      "--iris-panel": color(BasaltTokens.Surface.card),
      "--iris-elevated": color(BasaltTokens.Surface.raised),
      "--iris-subtle": color(BasaltTokens.Surface.inset),
      "--iris-border": color(BasaltTokens.Line.hairline),
      "--iris-hairline": color(BasaltTokens.Line.hairline),
      "--iris-divider": color(BasaltTokens.Line.hairline),
      "--iris-ink": color(BasaltTokens.Ink.ink),
      "--iris-ink-2": color(BasaltTokens.Ink.inkMuted),
      "--iris-muted": color(BasaltTokens.Ink.inkMuted),
      "--iris-faint": color(BasaltTokens.Ink.inkFaint),
      "--iris-accent": color(BasaltTokens.Brand.brand),
      "--iris-accent-fill": color(BasaltTokens.Brand.brandFill),
      "--iris-on-accent": color(BasaltTokens.Brand.onBrand),
      "--iris-status-excellent": color(BasaltTokens.Status.good),
      "--iris-status-good": color(BasaltTokens.Status.good),
      "--iris-status-warn": color(BasaltTokens.Status.warn),
      "--iris-status-bad": color(BasaltTokens.Status.bad),
      "--iris-status-neutral": color(BasaltTokens.Ink.inkMuted),
      "--iris-radius-card": px(Theme.Radius.card),
      "--iris-radius-ctrl": px(Theme.Radius.control),
      "--iris-radius-tight": px(Theme.Radius.tight),
      "--iris-radius-fine": px(Theme.Radius.fine),
      "--iris-radius-floating": px(Theme.Radius.floating),
      "--iris-space-xs": px(Theme.Spacing.xs),
      "--iris-space-sm": px(Theme.Spacing.sm),
      "--iris-space-md": px(Theme.Spacing.md),
      "--iris-space-lg": px(Theme.Spacing.lg),
      "--iris-space-xl": px(Theme.Spacing.xl),
      "--iris-text-nano": px(Theme.TextRole.nano.baseSize),
      "--iris-text-micro": px(Theme.TextRole.micro.baseSize),
      "--iris-text-xs": px(Theme.TextRole.caption.baseSize),
      "--iris-text-sm": px(Theme.TextRole.footnote.baseSize),
      "--iris-text-md": px(Theme.TextRole.subheadline.baseSize),
      "--iris-text-lg": px(Theme.TextRole.callout.baseSize),
      "--iris-text-xl": px(Theme.TextRole.body.baseSize),
      "--iris-text-h2": px(Theme.TextRole.title3.baseSize),
      "--iris-text-kpi": px(Theme.TextRole.kpi.baseSize),
      "--iris-text-h1": px(Theme.TextRole.title.baseSize),
      "--iris-text-display": px(Theme.TextRole.display.baseSize),
      "--iris-font-body": bodyFont,
      "--iris-font-mono": monoFont,
    ]
  }

  /// The variables as a JSON object, for a script to apply.
  static func json(for scheme: ColorScheme) -> String {
    guard
      let data = try? JSONSerialization.data(withJSONObject: variables(for: scheme), options: [.sortedKeys]),
      let text = String(data: data, encoding: .utf8)
    else { return "{}" }
    return text
  }

  private static func css(_ color: RGBA) -> String {
    let (red, green, blue) = (byte(color.red), byte(color.green), byte(color.blue))
    guard color.alpha < 1 else { return "rgb(\(red), \(green), \(blue))" }
    return "rgba(\(red), \(green), \(blue), \(format(color.alpha)))"
  }

  private static func byte(_ component: Double) -> Int {
    Int((min(max(component, 0), 1) * 255).rounded())
  }

  /// A number without a trailing `.0`, at most three decimals.
  private static func format(_ value: Double) -> String {
    var text = Substring(String(format: "%.3f", value))
    while text.hasSuffix("0") { text.removeLast() }
    if text.hasSuffix(".") { text.removeLast() }
    return String(text)
  }
}
