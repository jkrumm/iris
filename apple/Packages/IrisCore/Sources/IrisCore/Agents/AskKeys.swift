import Foundation

extension Ask {
  /// The options a number key can pick: the first five, in the order the card shows them.
  public static let keyedOptionLimit = 5

  /// The option the digit `key` ("1" to "5") picks, by its position on the card; `nil` for another key or a position past the
  /// card's options.
  public func option(forKey key: Character) -> AskOption? {
    guard let number = key.wholeNumberValue, (1...Self.keyedOptionLimit).contains(number),
      options.indices.contains(number - 1)
    else { return nil }
    return options[number - 1]
  }
}
