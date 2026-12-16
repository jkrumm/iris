import Foundation

/// A document or show spec carried inline in a request or response: an ask's attachment and a pin's content
/// (`asks.*` and `pins.*` contracts). A document has `format`; a show spec has `type` (see `ShowSpec`).
public enum InlineArtifact: Hashable, Sendable {
  public enum DocumentFormat: String, Codable, Hashable, Sendable {
    case markdown
    case html
  }

  case document(format: DocumentFormat, title: String?, content: String)
  case show(ShowSpec)

  /// The title the artifact carries, if any.
  public var title: String? {
    switch self {
    case .document(_, let title, _): title
    case .show(let spec): spec.title
    }
  }
}

extension InlineArtifact: Codable {
  private enum CodingKeys: String, CodingKey {
    case format, title, content
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    if container.contains(.format) {
      self = .document(
        format: try container.decode(DocumentFormat.self, forKey: .format),
        title: try container.decodeIfPresent(String.self, forKey: .title),
        content: try container.decode(String.self, forKey: .content))
    } else {
      self = .show(try ShowSpec(from: decoder))
    }
  }

  public func encode(to encoder: any Encoder) throws {
    switch self {
    case .document(let format, let title, let content):
      var container = encoder.container(keyedBy: CodingKeys.self)
      try container.encode(format, forKey: .format)
      try container.encodeIfPresent(title, forKey: .title)
      try container.encode(content, forKey: .content)
    case .show(let spec):
      try spec.encode(to: encoder)
    }
  }
}
