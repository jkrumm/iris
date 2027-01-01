import AppKit
import Foundation
import KeyboardShortcuts
import SwiftUI

/// A global key, behind a port so the models test without registering a hotkey: one instance starts and stops a take, another
/// opens the ask panel.
/// Production: `KeyboardShortcutsHotkey`. Fake: `FakeTakeHotkey`.
@MainActor
protocol TakeHotkey {
  /// One value per press of the key, in any app. One consumer.
  var presses: AsyncStream<Void> { get }
  /// The key is registered with the system. False when the user cleared it or another app holds the combination (Carbon
  /// refuses a duplicate silently), so Settings can say so.
  var isRegistered: Bool { get }
  /// The recorded key as the system writes it ("⌃⌥M"); nil when none is set.
  var shortcutDescription: String? { get }
  /// The recorded key as a menu entry shows it; nil when none is set or a menu cannot draw it.
  var menuShortcut: KeyboardShortcut? { get }
}

/// Why a recorder refuses a combination: the two global keys must differ.
enum MacKeyConflict {
  case voiceKey, askKey

  /// Nil when `shortcut` may be recorded: `other` is what the other recorder holds, `self` names that holder.
  func refusal(of shortcut: KeyboardShortcuts.Shortcut, other: KeyboardShortcuts.Shortcut?) -> String? {
    guard shortcut == other else { return nil }
    return switch self {
    case .voiceKey:
      String(
        localized: "This key already starts a recording.",
        comment: "Settings: the ask key cannot be the recording key")
    case .askKey:
      String(
        localized: "This key already opens the Ask panel.",
        comment: "Settings: the recording key cannot be the ask key")
    }
  }

  func validate(
    _ shortcut: KeyboardShortcuts.Shortcut, other: KeyboardShortcuts.Shortcut?
  ) -> KeyboardShortcuts.ValidationResult {
    refusal(of: shortcut, other: other).map { .disallow(reason: $0) } ?? .allow
  }
}

extension KeyboardShortcuts.Name {
  /// Control-Option-M. Control-Option-Space is the system's "next input source", and no default is Fn, double-Fn or a
  /// Cmd-Shift-Space style key, which are the owner's dictation keys (docs/research/2026-10-31-mac-hotkey.md).
  static let toggleTake = Self("toggleTake", initial: KeyboardShortcutsHotkey.defaultShortcut)
  /// Control-Option-I opens and closes the ask panel (`AskPanelController`).
  static let askIris = Self("askIris", initial: .init(.i, modifiers: [.control, .option]))
}

/// `KeyboardShortcuts` (Carbon `RegisterEventHotKey`): no Accessibility or Input Monitoring prompt, works in the sandbox. The
/// shortcut the user records in Settings is stored by the package in `UserDefaults`.
@MainActor
struct KeyboardShortcutsHotkey: TakeHotkey {
  /// Control-Option-M.
  static let defaultShortcut = KeyboardShortcuts.Shortcut(.m, modifiers: [.control, .option])

  let name: KeyboardShortcuts.Name

  init(name: KeyboardShortcuts.Name = .toggleTake) {
    self.name = name
  }

  var presses: AsyncStream<Void> {
    let name = name
    return AsyncStream { continuation in
      // Owned by the stream; ending the sequence unregisters the listener.
      let listening = Task { @MainActor in
        for await _ in KeyboardShortcuts.events(.keyDown, for: name) { continuation.yield() }
        continuation.finish()
      }
      continuation.onTermination = { _ in listening.cancel() }
    }
  }

  var isRegistered: Bool { KeyboardShortcuts.isEnabled(for: name) }

  var shortcutDescription: String? { KeyboardShortcuts.getShortcut(for: name)?.description }

  var menuShortcut: KeyboardShortcut? { KeyboardShortcuts.getShortcut(for: name)?.toSwiftUI }
}

/// A key the test presses.
@MainActor
final class FakeTakeHotkey: TakeHotkey {
  let presses: AsyncStream<Void>
  private let sink: AsyncStream<Void>.Continuation
  var isRegistered = true
  var shortcutDescription: String?
  var menuShortcut: KeyboardShortcut?

  init(shortcut: String = "⌃⌥M") {
    shortcutDescription = shortcut
    (presses, sink) = AsyncStream.makeStream(of: Void.self)
  }

  func press() { sink.yield() }
}
