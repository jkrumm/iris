import AppKit

/// The app's entry in the system's Services menu ("Ask Iris", `NSServices` in `project.yml`): the text marked in any app goes into
/// the ask panel, quoted. It never sends.
@MainActor
final class MacServices: NSObject {
  private unowned let root: MacCompositionRoot

  init(root: MacCompositionRoot) {
    self.root = root
  }

  /// `NSMessage` `askIris`: AppKit calls it on the main thread, and shows `error` to the caller's user.
  @objc func askIris(
    _ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>
  ) {
    guard let text = pasteboard.string(forType: .string), root.askPanel.open(adding: text) else {
      let reason = String(
        localized: "Iris got no text.", comment: "Services menu: the marked text is empty or unreadable")
      error.pointee = reason as NSString
      return
    }
  }
}
