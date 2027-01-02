import AppKit
import SwiftUI

/// The keys the popover handles itself.
enum MacPanelKey: Equatable {
  case previous, next, choose, escape

  init?(keyCode: UInt16) {
    switch keyCode {
    case 126, 123: self = .previous  // up, left
    case 125, 124: self = .next  // down, right
    case 36, 76: self = .choose  // Return, keypad Enter
    case 53: self = .escape
    default: return nil
    }
  }
}

/// Reads the popover's own key presses, which SwiftUI hands to no view without focus, and says when the popover opens again.
struct MacPanelKeys: NSViewRepresentable {
  /// False lets the key go on to whoever else wants it.
  let press: @MainActor (MacPanelKey, NSWindow) -> Bool
  let opened: @MainActor () -> Void

  func makeNSView(context: Context) -> KeyView { KeyView() }

  func updateNSView(_ view: KeyView, context: Context) {
    view.press = press
    view.opened = opened
  }

  static func dismantleNSView(_ view: KeyView, coordinator: ()) { view.stop() }

  final class KeyView: NSView {
    var press: (@MainActor (MacPanelKey, NSWindow) -> Bool)?
    var opened: (@MainActor () -> Void)?
    private var monitor: Any?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      stop()
      guard let window else { return }
      monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
        guard let self, takes(event) else { return event }
        return nil
      }
      NotificationCenter.default.addObserver(
        self, selector: #selector(windowBecameKey), name: NSWindow.didBecomeKeyNotification, object: window)
    }

    func stop() {
      if let monitor { NSEvent.removeMonitor(monitor) }
      monitor = nil
      // swiftlint:disable:next notification_center_detachment - the observer follows the view's window, not its lifetime
      NotificationCenter.default.removeObserver(self)
    }

    /// Whether the press was the popover's: its own window, no Command, Option or Control held.
    func takes(_ event: NSEvent) -> Bool {
      guard let window, event.window === window, event.modifierFlags.isDisjoint(with: [.command, .option, .control]),
        let key = MacPanelKey(keyCode: event.keyCode)
      else { return false }
      // A held Return would confirm the answer it has just armed, or start and stop a take: only the arrows repeat.
      if event.isARepeat, key == .choose || key == .escape { return true }
      return press?(key, window) ?? false
    }

    @objc private func windowBecameKey() { opened?() }
  }
}
