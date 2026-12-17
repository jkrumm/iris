import Foundation

/// The answer of `POST /v1/uploads`: the reference a memo, an ask or a document names the picture by, and the size of the
/// copy the server kept (at most 1600 px on the long side). The same bytes answer the same reference, and an upload nothing
/// refers to is deleted after 24 hours.
public struct UploadedImage: Codable, Hashable, Sendable {
  public var ref: String
  public var width: Int
  public var height: Int

  public init(ref: String, width: Int, height: Int) {
    self.ref = ref
    self.width = width
    self.height = height
  }
}
