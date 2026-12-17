import IrisCore

/// The number keys of the Agents view: 1 to 5 choose the option of the focused ask at that position on its card. A destructive
/// option asks again first, as a click does (`AskCardModel.choose`: the second press of the same key sends).
@MainActor
enum MacAskKeys {
  /// Chooses the option `key` stands for on `card`. `false` when the key means nothing there (not a digit, no option at that
  /// position, or the ask no longer takes an answer), so the key goes on to whoever else wants it.
  @discardableResult
  static func press(_ key: Character, on card: AskCardModel) async -> Bool {
    guard accepts(card.phase), let option = card.ask.option(forKey: key) else { return false }
    await card.choose(option.id)
    return true
  }

  /// Whether `key` would choose an option of `card` right now.
  static func isBound(_ key: Character, on card: AskCardModel) -> Bool {
    accepts(card.phase) && card.ask.option(forKey: key) != nil
  }

  private static func accepts(_ phase: AskCardPhase) -> Bool {
    switch phase {
    case .open, .confirming: true
    case .sending, .queued, .answered, .lapsed, .withdrawn: false
    }
  }
}
