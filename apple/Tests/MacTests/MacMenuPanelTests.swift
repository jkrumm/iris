import AppKit
import BasaltUITesting
import IrisCore
import IrisUI
import SwiftUI
import Testing

@testable import IrisMac

/// The popover: every line it had is still there, by mouse and by key, and at rest it shows three commands.
@MainActor
@Suite("Mac menu panel", .serialized, .timeLimit(.minutes(2)))
struct MacMenuPanelTests {
  @MainActor private final class Quits { var count = 0 }

  /// The popover on the sample data, with what its lines end in counted.
  @MainActor private final class Rig {
    let engine = ScriptedUpdateEngine(status: .upToDate)
    let root: MacCompositionRoot
    let hosted: HostedView
    private let quits = Quits()
    var quitCount: Int { quits.count }

    init(selection: MacPanelSelection = MacPanelSelection()) async {
      let root = MacCompositionRoot(
        arguments: [MacCompositionRoot.fakeDataArgument], credentials: InMemoryCredentialStore(),
        poster: RecordingNotificationPoster(), takeEngine: FakeTakeEngine(), permission: FakeMicrophonePermission(),
        hotkey: FakeTakeHotkey(), askHotkey: FakeTakeHotkey(), updateEngine: engine)
      root.begin()
      _ = await eventually { !root.history.memos.isEmpty }
      self.root = root
      let quits = quits
      hosted = HostedView(
        MacMenuPanel(root: root, initialSelection: selection, quit: { quits.count += 1 }),
        width: Theme.Spacing.menuWidth, height: 800)
    }

    func element(_ identifier: String) -> NSObject? {
      accessibilityTree(below: hosted.window.contentView)
        .first { accessibilityRead("accessibilityIdentifier", of: $0) as? String == identifier }
    }

    /// A click, as VoiceOver makes it.
    func click(_ identifier: String) async throws {
      try #require(await eventually { self.element(identifier) != nil }, "\(identifier) is there")
      _ = element(identifier)?.perform(#selector(NSAccessibilityProtocol.accessibilityPerformPress))
    }

    func command(_ character: String, code: UInt16) async throws {
      try await hosted.settle(for: .milliseconds(200))
      #expect(hosted.window.performKeyEquivalent(with: try event(character, code: code, flags: .command)))
    }

    /// A key without a modifier, as the popover's key monitor gets it.
    @discardableResult
    func press(_ code: UInt16, held: Bool = false) async throws -> Bool {
      try await hosted.settle(for: .milliseconds(100))
      let view = try #require(keyView(below: hosted.window.contentView))
      return view.takes(try event("", code: code, flags: [], held: held))
    }

    private func event(
      _ characters: String, code: UInt16, flags: NSEvent.ModifierFlags, held: Bool = false
    ) throws -> NSEvent {
      try #require(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: hosted.window.windowNumber,
          context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: held,
          keyCode: code))
    }

    private func keyView(below view: NSView?) -> MacPanelKeys.KeyView? {
      guard let view else { return nil }
      if let keys = view as? MacPanelKeys.KeyView { return keys }
      return view.subviews.lazy.compactMap { self.keyView(below: $0) }.first
    }
  }

  private static let up: UInt16 = 126
  private static let down: UInt16 = 125
  private static let enter: UInt16 = 36
  private static let escape: UInt16 = 53

  @Test("the arrows reach every item, and nothing is hidden from them")
  func arrowsReachEveryItem() {
    let content = MacPanelContent(isGearOpen: true, hasUpdater: true, memoIDs: ["a", "b"])
    var selection = MacPanelSelection()
    var seen: [MacPanelItem] = []
    for _ in content.items {
      selection.move(1, over: content.items)
      if let chosen = selection.chosen { seen.append(chosen) }
    }
    #expect(seen == content.items)
    for former: MacPanelItem in [.transcribe, .hermes, .ask, .newMemo, .openMain, .settings, .update, .quit] {
      #expect(seen.contains(former))
    }
    selection.move(1, over: content.items)
    #expect(selection.chosen == .gear, "the walk goes around")
  }

  @Test("the ring does not carry over to another question with the same answers")
  func anotherQuestion() {
    var selection = MacPanelSelection()
    let first = MacPanelContent(askID: "a", answers: ["yes"])
    selection.move(1, over: first.items)
    while selection.chosen != .answer(ask: "a", option: "yes") { selection.move(1, over: first.items) }
    selection.keep(MacPanelContent(askID: "b", answers: ["yes"]).items)
    #expect(selection.chosen == nil)
  }

  @Test("a held Return runs nothing again")
  func heldReturn() async throws {
    let rig = await Rig(selection: MacPanelSelection())
    defer { rig.hosted.close() }
    let windows = rig.root.windowRequest
    // Up from nothing is the foot's last command, Open Iris.
    try await rig.press(Self.up)
    #expect(try await rig.press(Self.enter, held: true))
    #expect(rig.root.windowRequest == windows)
    try await rig.press(Self.enter)
    #expect(await eventually { rig.root.windowRequest == windows + 1 })
  }

  @Test("the status line names the most pressing thing")
  func verdict() {
    #expect(MacPanelVerdict(isRecording: true, hasQuestion: true, unreadChats: 1) == .recording)
    #expect(MacPanelVerdict(isRecording: false, hasQuestion: true, unreadChats: 1) == .question)
    #expect(MacPanelVerdict(isRecording: false, hasQuestion: false, unreadChats: 1) == .answer)
    #expect(MacPanelVerdict(isRecording: false, hasQuestion: false, unreadChats: 0) == .idle)
  }

  @Test("at rest three commands show; the gear holds the other three")
  func mouse() async throws {
    let rig = await Rig()
    defer { rig.hosted.close() }
    for id in ["mac.menu.ask", "mac.menu.new", "mac.menu.open"] {
      #expect(await eventually { rig.element(id) != nil }, "\(id)")
    }
    for id in ["mac.menu.settings", "mac.menu.update", "mac.menu.quit"] { #expect(rig.element(id) == nil, "\(id)") }

    let windows = rig.root.windowRequest
    try await rig.click("mac.menu.new")
    try await rig.click("mac.menu.open")
    #expect(await eventually { rig.root.windowRequest == windows + 2 })

    try await rig.click("mac.menu.gear")
    try await rig.click("mac.menu.update")
    #expect(await eventually { rig.engine.checks == 1 })
    try await rig.click("mac.menu.quit")
    #expect(await eventually { rig.quitCount == 1 })
    let settings = rig.root.settingsRequest
    try await rig.click("mac.menu.settings")
    #expect(await eventually { rig.root.settingsRequest == settings + 1 })
  }

  @Test("the command keys work with the gear closed")
  func commandKeys() async throws {
    let rig = await Rig()
    defer { rig.hosted.close() }
    let windows = rig.root.windowRequest
    let settings = rig.root.settingsRequest
    try await rig.command("n", code: 45)
    try await rig.command("o", code: 31)
    try await rig.command(",", code: 43)
    try await rig.command("q", code: 12)
    #expect(await eventually { rig.root.windowRequest == windows + 2 })
    #expect(await eventually { rig.root.settingsRequest == settings + 1 })
    #expect(await eventually { rig.quitCount == 1 })
  }

  @Test("the arrows and Return work the gear, and Escape closes its options first")
  func arrowKeys() async throws {
    let rig = await Rig()
    defer { rig.hosted.close() }
    // Down to the gear, Return opens it; the next row down is Settings, then Check for Updates.
    try await rig.press(Self.down)
    try await rig.press(Self.enter)
    #expect(await eventually { rig.element("mac.menu.update") != nil })
    try await rig.press(Self.down)
    try await rig.press(Self.down)
    try await rig.press(Self.enter)
    #expect(await eventually { rig.engine.checks == 1 })
    try await rig.press(Self.escape)
    #expect(await eventually { rig.element("mac.menu.update") == nil }, "Escape closes the options")
    // Up from the gear is the foot's last command.
    let windows = rig.root.windowRequest
    try await rig.press(Self.up)
    try await rig.press(Self.enter)
    #expect(await eventually { rig.root.windowRequest == windows + 1 })
  }
}
