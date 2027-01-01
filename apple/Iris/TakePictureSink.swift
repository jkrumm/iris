import Foundation
import IrisCapture
import IrisCore

/// Hands the pictures of the take on screen to the outbox as they are added, and takes one back when the user removes it.
@MainActor
final class TakePictureSink: AttachmentSink {
  private let controller: TakeController
  private var keys: [UUID: SegmentKey] = [:]
  /// Told of a picture the take did not take.
  var onRefused: () -> Void = {}

  init(controller: TakeController) {
    self.controller = controller
  }

  func attach(_ picture: PreparedPicture) async -> Bool {
    guard let key = await controller.attachPicture(picture) else {
      onRefused()
      return false
    }
    keys[picture.id] = key
    return true
  }

  func detach(_ picture: PreparedPicture) async {
    guard let key = keys.removeValue(forKey: picture.id) else { return }
    await controller.detachPicture(key)
  }

  /// A new take starts with none.
  func reset() {
    keys = [:]
  }
}
