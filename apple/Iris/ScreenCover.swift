import UIKit

/// Whether a full-screen cover (the picture viewer, the camera, an artifact, a call) sits over the app: a screen that disappears
/// then was not left.
enum ScreenCover {
  static var isPresented: Bool {
    let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
    var controller = windows.first(where: \.isKeyWindow)?.rootViewController
    while let presented = controller?.presentedViewController, !presented.isBeingDismissed {
      if [.fullScreen, .overFullScreen].contains(presented.modalPresentationStyle) { return true }
      controller = presented
    }
    return false
  }
}
