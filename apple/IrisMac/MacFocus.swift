import AppKit
import Observation

/// The two places of the main window that take the keyboard on request.
enum MacFocusTarget { case list, composer }

/// Who gets the main window's keyboard next. A request can come before its view exists (New memo, a banner that opens the window), so
/// it waits here until that view takes it, once. Selecting a chat makes none: the list keeps the keyboard while the arrows move.
@MainActor
@Observable
final class MacFocus {
  /// Bumped by every request; the views look for theirs when it changes and when they appear.
  private(set) var revision = 0
  /// `memoID` is the memo whose reply field is meant (nil: the New memo page), so no other conversation takes the request.
  @ObservationIgnored private(set) var pending: (target: MacFocusTarget, memoID: String?)?
  /// The main window, to see whether anything in it holds the keyboard.
  @ObservationIgnored weak var window: NSWindow?

  func ask(_ target: MacFocusTarget, memoID: String? = nil) {
    pending = (target, target == .composer ? memoID : nil)
    revision += 1
  }

  /// True once for the view the pending request means.
  func take(_ target: MacFocusTarget, memoID: String? = nil) -> Bool {
    guard let pending, pending.target == target, pending.memoID == memoID else { return false }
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
