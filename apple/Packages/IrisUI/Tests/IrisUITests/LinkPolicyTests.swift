import Foundation
import Testing

@testable import IrisUI

struct LinkPolicyTests {
  @Test(
    "A reply link opens web, mail, phone and iris addresses",
    arguments: [
      "http://example.com/", "https://example.com/docs", "HTTPS://example.com/", "mailto:someone@example.com",
      "tel:+10000000000", "iris://memo/abc",
    ])
  func opens(text: String) throws {
    #expect(LinkPolicy.opensFromReply(try #require(URL(string: text))))
  }

  @Test(
    "A reply link opens nothing else",
    arguments: [
      "file:///etc/hosts", "smb://example.com/share", "someapp://open", "javascript:alert(1)", "data:text/html,hi",
      "x-apple.systempreferences:com.apple.preference.security", "example.com/docs", "#section",
    ])
  func drops(text: String) throws {
    #expect(!LinkPolicy.opensFromReply(try #require(URL(string: text))))
  }
}
