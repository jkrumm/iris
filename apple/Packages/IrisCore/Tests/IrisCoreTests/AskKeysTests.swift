import Testing

@testable import IrisCore

@Suite("Ask number keys")
struct AskKeysTests {
  @Test("1 to 5 pick the option at that position; nothing else does")
  func keys() {
    let ask = AskSamples.fiveOptions
    #expect(ask.option(forKey: "1")?.id == "deploy")
    #expect(ask.option(forKey: "5")?.id == "discard")
    #expect(ask.option(forKey: "0") == nil && ask.option(forKey: "6") == nil && ask.option(forKey: "x") == nil)
    #expect(AskSamples.twoOptions.option(forKey: "3") == nil)
    #expect(AskSamples.noOptions.option(forKey: "1") == nil)
  }
}
