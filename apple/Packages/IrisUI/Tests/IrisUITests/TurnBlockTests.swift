import Testing

@testable import IrisUI

@Suite struct TurnBlockTests {
  @Test("own words stay, a quoted run loses its marks and the blank lines around it")
  func ownWordsAndQuote() {
    let text = "When do I leave?\n\n> File plan.pdf, 1 page\n>\n> \n> Departure 9:14\n\nThanks"
    #expect(
      TurnBlock.blocks(of: text) == [
        TurnBlock(isQuote: false, text: "When do I leave?"),
        TurnBlock(isQuote: true, text: "File plan.pdf, 1 page\n\n\nDeparture 9:14"),
        TurnBlock(isQuote: false, text: "Thanks"),
      ])
  }

  @Test("only a line that begins with the mark and a space, or is the mark, is material")
  func withoutQuote() {
    let text = ">= 3 is enough\n\n  > indented\n"
    #expect(TurnBlock.blocks(of: text) == [TurnBlock(isQuote: false, text: text)])
  }
}
