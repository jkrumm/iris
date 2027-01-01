import Foundation
import IrisUI
import Observation

/// The text size the owner chose for the main window and the ask panel, one of `MacTextScale.steps`.
@MainActor
@Observable
final class MacTextSize {
  static let key = "macTextStep"

  private(set) var step: Int
  /// Where the step is kept; nil under the fakes.
  @ObservationIgnored private let defaults: UserDefaults?

  init(defaults: UserDefaults?) {
    self.defaults = defaults
    let saved = defaults?.object(forKey: Self.key) as? Int ?? MacTextScale.standardStep
    step = Self.clamped(saved)
  }

  var scale: CGFloat { MacTextScale.steps[step] }

  func set(_ new: Int) {
    step = Self.clamped(new)
    defaults?.set(step, forKey: Self.key)
  }

  private static func clamped(_ step: Int) -> Int { min(max(step, 0), MacTextScale.steps.count - 1) }
}
