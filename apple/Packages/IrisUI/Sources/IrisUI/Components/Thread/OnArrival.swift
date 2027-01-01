import SwiftUI

#if os(iOS)
  import UIKit
#endif

extension View {
  /// Runs `action` once the screen this view is on has arrived: at the end of a push or a presentation, or at once for a
  /// screen that appears without one. `onAppear` fires when the transition starts, too early to take the keyboard.
  func onArrival(_ action: @escaping () -> Void) -> some View {
    #if os(iOS)
      background { ArrivalProbe(action: action).accessibilityHidden(true) }
    #else
      onAppear(perform: action)
    #endif
  }
}

#if os(iOS)
  /// UIKit calls `viewDidAppear` when the transition is over; SwiftUI has no callback for that.
  private struct ArrivalProbe: UIViewControllerRepresentable {
    let action: () -> Void

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) { controller.action = action }

    final class Controller: UIViewController {
      var action: () -> Void = {}

      override func viewDidLoad() {
        super.viewDidLoad()
        view.isUserInteractionEnabled = false
      }

      override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        action()
      }
    }
  }
#endif
