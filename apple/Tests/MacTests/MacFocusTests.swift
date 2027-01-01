import AppKit
import SwiftUI
import Testing

@testable import IrisMac

/// Who has the main window's keyboard. The tests ask for the first responder, never for the key window: a headless session has none.
@MainActor
@Suite("Mac keyboard focus", .serialized, .timeLimit(.minutes(2)))
struct MacFocusTests {
  private enum Key {
    case down, escape, returnKey

    var code: UInt16 {
      switch self {
      case .down: 125
      case .escape: 53
      case .returnKey: 36
      }
    }

    var characters: String {
      switch self {
      case .down: "\u{F701}"
      case .escape: "\u{1B}"
      case .returnKey: "\r"
      }
    }
  }

  /// The main window on the sample memos, in a borderless window that is never key.
  @MainActor private final class Rig {
    let root: MacCompositionRoot
    let window: NSWindow

    init() async {
      let root = MacCompositionRoot(
        arguments: [MacCompositionRoot.fakeDataArgument], credentials: InMemoryCredentialStore(),
        poster: RecordingNotificationPoster())
      root.begin()
      // The window loads its list when it opens: the samples have to be on the fake server by then.
      _ = await eventually { !root.history.memos.isEmpty }
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800), styleMask: .borderless, backing: .buffered,
        defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = NSHostingView(rootView: MacMainWindow(root: root))
      window.orderFrontRegardless()
      self.root = root
      self.window = window
      _ = await eventually { root.windowHistory.memos.count >= 3 }
    }

    var rows: [String] { root.windowHistory.sections.flatMap(\.memos).map(\.rowID) }
    var tableHasKeyboard: Bool { window.firstResponder is NSTableView }
    var fieldHasKeyboard: Bool { (window.firstResponder as? NSTextView)?.isEditable == true }

    func press(_ key: Key) throws {
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        let event = NSEvent.keyEvent(
          with: type, location: .zero, modifierFlags: key == .down ? [.function, .numericPad] : [], timestamp: 0,
          windowNumber: window.windowNumber, context: nil, characters: key.characters,
          charactersIgnoringModifiers: key.characters, isARepeat: false, keyCode: key.code)
        window.sendEvent(try #require(event))
      }
    }

    /// From the New memo page, where the window opens, to the list.
    func enterList() async throws {
      try #require(rows.count >= 3, "the list has the sample chats")
      // Escape before the request for the field is done can leave the keyboard there.
      try #require(
        await eventually { self.fieldHasKeyboard && self.root.focus.pending == nil },
        "the window opens in the New memo page's field")
      try press(.escape)
      try #require(await eventually { self.tableHasKeyboard }, "Escape gives the keyboard to the list")
    }
  }

  @Test("three down keys select three rows and the list keeps the keyboard")
  func arrows() async throws {
    let rig = await Rig()
    defer { rig.window.close() }
    try await rig.enterList()
    for index in 0..<3 {
      try rig.press(.down)
      #expect(await eventually { rig.root.selectedMemoID == rig.rows[index] }, "row \(index)")
      // The chat's pane is up and its field had its chance.
      _ = await eventually { rig.root.detailModel(for: rig.rows[index]).detail != nil }
      #expect(rig.tableHasKeyboard, "row \(index)")
    }
  }

  @Test("Return goes to the reply field, Escape back to the list")
  func returnAndEscape() async throws {
    let rig = await Rig()
    defer { rig.window.close() }
    try await rig.enterList()
    rig.root.selectedMemoID = SampleData.hermesThreadID
    #expect(await eventually { rig.root.detailModel(for: SampleData.hermesThreadID).thread != nil })
    #expect(rig.tableHasKeyboard)
    try rig.press(.returnKey)
    #expect(await eventually { rig.fieldHasKeyboard && rig.root.focus.pending == nil })
    try rig.press(.escape)
    #expect(await eventually { rig.tableHasKeyboard })
  }

  @Test("a clicked banner and New memo go to the field")
  func requests() async throws {
    let rig = await Rig()
    defer { rig.window.close() }
    try await rig.enterList()
    rig.root.show(SampleData.hermesThreadID, source: "notification")
    #expect(await eventually { rig.fieldHasKeyboard && rig.root.focus.pending == nil })
    try rig.press(.escape)
    #expect(await eventually { rig.tableHasKeyboard })
    rig.root.newMemo()
    #expect(await eventually { rig.fieldHasKeyboard && rig.root.focus.pending == nil })
  }

  @Test("a transcript has no field: its banner leaves the keyboard in the list")
  func transcript() async throws {
    let rig = await Rig()
    defer { rig.window.close() }
    try #require(await eventually { rig.fieldHasKeyboard })
    rig.root.show(SampleData.transcriptThreadID, source: "notification")
    #expect(await eventually { rig.tableHasKeyboard })
  }

  @Test("a closed popover gives the keyboard to the list, unless the field has it")
  func closedPopover() async throws {
    let rig = await Rig()
    defer { rig.window.close() }
    try #require(await eventually { rig.fieldHasKeyboard && rig.root.focus.pending == nil })
    let before = rig.root.focus.revision
    await rig.root.focus.returnToList().value
    #expect(rig.root.focus.revision == before && rig.fieldHasKeyboard)
    rig.window.makeFirstResponder(nil)
    await rig.root.focus.returnToList().value
    #expect(await eventually { rig.tableHasKeyboard })
  }

  @Test("a request is taken once, by the field it means, and another selection voids it")
  func pending() {
    let focus = MacFocus()
    focus.ask(.composer, memoID: "one")
    #expect(!focus.take(.composer, memoID: "two") && !focus.take(.list))
    #expect(focus.take(.composer, memoID: "one") && !focus.take(.composer, memoID: "one"))
    focus.ask(.composer, memoID: "one")
    focus.selectionChanged(to: "two")
    #expect(focus.pending == nil)
  }
}
