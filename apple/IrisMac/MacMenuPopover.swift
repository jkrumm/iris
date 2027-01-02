import AppKit

/// The popover of `MenuBarExtra(.window)` has no API to close it: a line that opens something of its own orders its window out.
@MainActor
enum MacMenuPopover {
  static func close(_ window: NSWindow) {
    window.orderOut(nil)
    // The status item keeps its pressed look after a close that did not come from its own click.
    for case let button? in NSApp.windows.map({ statusButton(in: $0.contentView) }) { button.highlight(false) }
  }

  /// Closes the popover as a click on the menu-bar item does, which leaves the item switched off (Escape). A window that is
  /// no popover (the proof's panel window) has no status button to click and stays.
  static func dismiss(_ window: NSWindow) {
    guard window is NSPanel else { return }
    NSApp.windows.lazy.compactMap { statusButton(in: $0.contentView) }.first?.performClick(nil)
  }

  private static func statusButton(in view: NSView?) -> NSStatusBarButton? {
    guard let view else { return nil }
    if let button = view as? NSStatusBarButton { return button }
    return view.subviews.lazy.compactMap { statusButton(in: $0) }.first
  }
}
