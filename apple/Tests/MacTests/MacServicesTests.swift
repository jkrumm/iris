import AppKit
import Foundation
import IrisCore
import Testing

@testable import IrisMac

/// The Services menu's provider on the fake composition, with a pasteboard of its own.
@MainActor
@Suite("Services menu")
struct MacServicesTests {
  private func loadedRoot() async -> MacCompositionRoot {
    let root = MacCompositionRoot(
      arguments: [MacCompositionRoot.fakeDataArgument], credentials: InMemoryCredentialStore(),
      poster: RecordingNotificationPoster(), hotkey: FakeTakeHotkey(), askHotkey: FakeTakeHotkey(),
      drafts: DraftStore())
    root.begin()
    #expect(await eventually { !root.history.memos.isEmpty })
    return root
  }

  /// Calls the provider as AppKit does; returns the error it wrote.
  private func call(_ services: MacServices, with text: String?) -> String? {
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    pasteboard.clearContents()
    if let text { pasteboard.setString(text, forType: .string) }
    var error: NSString?
    services.askIris(pasteboard, userData: nil, error: &error)
    return error as String?
  }

  @Test("marked text opens the panel, every line quoted, the caret on the unmarked line above, and nothing is sent")
  func quotesTheText() async throws {
    let root = await loadedRoot()
    let services = MacServices(root: root)
    #expect(call(services, with: "First line\r\n\r\nThird line\n") == nil)
    let ask = root.askPanel
    #expect(ask.isVisible)
    #expect(ask.model.composer.text == "\n> First line\n> \n> Third line")
    let caret = NSRange(location: 0, length: 0)
    #expect(await eventually { (ask.panel?.firstResponder as? NSTextView)?.selectedRange() == caret })
    let editor = try #require(ask.panel?.firstResponder as? NSTextView)
    editor.insertText("Why?", replacementRange: editor.selectedRange())
    #expect(await eventually { ask.model.composer.text == "Why?\n> First line\n> \n> Third line" })

    #expect(call(services, with: "Second text") == nil)
    let both = "Why?\n> First line\n> \n> Third line\n\n> Second text"
    #expect(ask.model.composer.text == both)
    let between = NSRange(location: "Why?\n> First line\n> \n> Third line\n".utf16.count, length: 0)
    #expect(await eventually { (ask.panel?.firstResponder as? NSTextView)?.selectedRange() == between })

    let sent = await root.fakeAPI?.calls.contains { if case .createTextMemo = $0 { true } else { false } }
    #expect(sent == false)
    ask.close()
  }

  @Test("a text over the limit is not cut, and Send is off")
  func overTheLimit() async {
    let root = await loadedRoot()
    let long = String(repeating: "a", count: CreateTextMemoRequest.maxTextCharacters)
    #expect(call(MacServices(root: root), with: long) == nil)
    let composer = root.askPanel.model.composer
    #expect(composer.text == "\n> " + long && composer.isOverLimit && !composer.canSend)
    root.askPanel.close()
  }

  @Test("an empty pasteboard returns the error and opens nothing")
  func emptyPasteboard() async {
    let root = await loadedRoot()
    let services = MacServices(root: root)
    // A chat chosen with an empty field: a blank text must not drop the choice.
    let model = root.askPanel.model
    model.switchChat()
    let chosen = model.continues
    #expect(chosen != nil)
    for text in [nil, "", " \n "] {
      #expect(call(services, with: text) == "Iris got no text.")
    }
    #expect(!root.askPanel.isVisible && model.composer.text.isEmpty && model.continues == chosen)
  }

  @Test("the bundle's service names a message the provider answers")
  func plistNamesTheProvider() throws {
    let services = try #require(Bundle.main.object(forInfoDictionaryKey: "NSServices") as? [[String: Any]])
    let message = try #require(services.first?["NSMessage"] as? String)
    #expect(MacServices.instancesRespond(to: NSSelectorFromString("\(message):userData:error:")))
    #expect(services.first?["NSSendTypes"] as? [String] == ["public.utf8-plain-text"])
    #expect(services.first?["NSReturnTypes"] == nil)
  }

  @Test("the menu title is there in both languages", arguments: [("en", "Ask Iris"), ("de", "Iris fragen")])
  func titles(language: String, title: String) throws {
    let path = try #require(
      Bundle.main.path(forResource: "ServicesMenu", ofType: "strings", inDirectory: nil, forLocalization: language))
    #expect(NSDictionary(contentsOfFile: path)?["Ask Iris"] as? String == title)
  }
}
