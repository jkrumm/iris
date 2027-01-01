import AppKit
import Observation
import SwiftUI

/// The places of the main window that take the keyboard on request.
enum MacFocusTarget { case list, composer, search }

/// Who gets the main window's keyboard next. A request can come before its view exists (New memo, a banner that opens the window), so
/// it waits here until that view has the keyboard, and is then done. Selecting a chat makes none: the list keeps the keyboard while the arrows move.
@MainActor
@Observable
final class MacFocus {
  /// Bumped by every request; the views look for theirs when it changes and when they appear.
  private(set) var revision = 0
  /// `memoID` is the memo whose reply field is meant (nil: the New memo page), so no other conversation takes the request.
  @ObservationIgnored private(set) var pending: (target: MacFocusTarget, memoID: String?)?
  /// The main window, to see whether anything in it holds the keyboard.
  @ObservationIgnored weak var window: NSWindow?
  /// The key window's keyboard is in an editable text: the menu's Command-Delete leaves the key to it.
  private(set) var isEditingText = false
  /// The field of the detail column has the keyboard.
  @ObservationIgnored var isComposing = false
  @ObservationIgnored private var textWatch: (any NSObjectProtocol)?

  /// Follows the key window's keyboard. A window posts an update after each event, the one moment AppKit offers for it.
  func watchTextFocus() {
    guard textWatch == nil else { return }
    textWatch = NotificationCenter.default.addObserver(
      forName: NSWindow.didUpdateNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.keyboardMoved(to: NSApp.keyWindow?.firstResponder) }
    }
  }

  func keyboardMoved(to responder: NSResponder?) {
    let editing = (responder as? NSText)?.isEditable == true
    if editing != isEditingText { isEditingText = editing }
  }

  func ask(_ target: MacFocusTarget, memoID: String? = nil) {
    pending = (target, target == .composer ? memoID : nil)
    revision += 1
  }

  /// The pending request means this view.
  func isAsked(_ target: MacFocusTarget, memoID: String? = nil) -> Bool {
    guard let pending else { return false }
    return pending.target == target && pending.memoID == memoID
  }

  /// Ends the request that means this view; false when there is none.
  @discardableResult
  func take(_ target: MacFocusTarget, memoID: String? = nil) -> Bool {
    guard isAsked(target, memoID: memoID) else { return false }
    self.pending = nil
    return true
  }

  /// Another memo is selected: a request for the field of the one before is void.
  func selectionChanged(to memoID: String?) {
    if let pending, pending.target == .composer, pending.memoID != memoID { self.pending = nil }
  }

  /// A popover, a dialog or the search closed: the list takes the keyboard unless a text field or a list has it, or it is promised.
  /// Looks one turn later, when the closed view has let go.
  @discardableResult
  func returnToList() -> Task<Void, Never> {
    Task {
      guard pending == nil, !isHeld else { return }
      ask(.list)
    }
  }

  private var isHeld: Bool {
    guard let responder = window?.firstResponder, !(responder is NSWindow) else { return false }
    return !MacTextSelection.shouldResign(responder)
  }
}

extension View {
  /// Gives this view the keyboard when a request means it. The request ends only when the view has the keyboard: SwiftUI can mount a
  /// new detail pane twice and drop the first one, which must not use the request up.
  func takesKeyboard(
    _ target: MacFocusTarget, memoID: String? = nil, from focus: MacFocus, focused: FocusState<Bool>.Binding
  ) -> some View {
    task(id: focus.revision) {
      guard focus.isAsked(target, memoID: memoID) else { return }
      if focused.wrappedValue { focus.take(target, memoID: memoID) } else { focused.wrappedValue = true }
    }
    .onChange(of: focused.wrappedValue) { if focused.wrappedValue { focus.take(target, memoID: memoID) } }
  }
}
