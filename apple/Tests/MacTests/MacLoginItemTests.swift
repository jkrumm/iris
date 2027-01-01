import AppKit
import BasaltApp
import SwiftUI
import Testing

@testable import IrisMac

/// "Launch at login" in Settings, General, on the package's fake: what the drawn form says, read from its accessibility tree.
@MainActor
@Suite("Launch at login in Settings", .serialized, .timeLimit(.minutes(2)))
struct MacLoginItemTests {
  private static let note = "Allow this app in System Settings > General > Login Items."
  private static let button = "Open Login Items…"

  private struct Refusal: LocalizedError {
    var errorDescription: String? { "Operation not permitted" }
  }

  /// The General tab in a borderless window that is never key.
  @MainActor private final class Rig {
    let window: NSWindow

    init(_ item: any LoginItem) {
      // SwiftUI builds its accessibility tree only once a client asks for the enhanced interface.
      NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
      window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 520, height: 700), styleMask: [.borderless], backing: .buffered,
        defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = NSHostingView(rootView: MacGeneralForm(updater: nil, presence: nil, loginItem: item))
      window.orderFrontRegardless()
    }

    var texts: [String] {
      func below(_ element: Any) -> [String] {
        guard let object = element as? NSObject else { return [] }
        func read(_ name: String) -> Any? {
          object.responds(to: Selector(name)) ? object.value(forKey: name) : nil
        }
        let own = ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"].compactMap { read($0) as? String }
        return own + ((read("accessibilityChildren") as? [Any]) ?? []).flatMap(below)
      }
      return window.contentView.map(below) ?? []
    }

    /// The first switch of the form: launch at login.
    var loginSwitch: NSSwitch? {
      func below(_ view: NSView) -> [NSSwitch] { (view as? NSSwitch).map { [$0] } ?? view.subviews.flatMap(below) }
      let all = window.contentView.map(below) ?? []
      return all.min { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
    }

    func shows(_ text: String) async -> Bool {
      await eventually { self.texts.contains { $0.contains(text) } }
    }

    func isSwitch(_ state: NSControl.StateValue) async -> Bool {
      await eventually { self.loginSwitch?.state == state }
    }
  }

  @Test("waiting for approval is on, with the note and the button")
  func requiresApproval() async {
    let rig = Rig(InMemoryLoginItem(.requiresApproval))
    #expect(await rig.shows(Self.note))
    #expect(await rig.shows(Self.button))
    #expect(await rig.isSwitch(.on))
  }

  @Test("allowed shows neither the note nor the button")
  func enabled() async {
    let rig = Rig(InMemoryLoginItem(.enabled))
    #expect(await rig.isSwitch(.on))
    #expect(await rig.shows("Launch at login"))
    #expect(!rig.texts.contains(Self.note))
    #expect(!rig.texts.contains(Self.button))
  }

  @Test("a change made in System Settings shows once the app is active again")
  func changedOutside() async throws {
    let item = InMemoryLoginItem(.notRegistered, registered: .requiresApproval)
    let rig = Rig(item)
    #expect(await rig.isSwitch(.off))
    _ = try item.setEnabled(true)
    NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
    #expect(await rig.isSwitch(.on))
    #expect(await rig.shows(Self.note))
  }

  @Test("a failed change leaves the switch as the system has it, with the reason")
  func failedChange() async throws {
    let rig = Rig(InMemoryLoginItem(.enabled, failure: Refusal()))
    #expect(await rig.isSwitch(.on))
    try #require(rig.loginSwitch).performClick(nil)
    #expect(await rig.shows("Operation not permitted"))
    #expect(await rig.isSwitch(.on))
  }

  @Test("a fake run never gets the system's login item")
  func fakeRoot() {
    let root = MacCompositionRoot(
      arguments: [MacCompositionRoot.fakeDataArgument], poster: RecordingNotificationPoster())
    #expect(root.loginItem is InMemoryLoginItem)
  }
}
