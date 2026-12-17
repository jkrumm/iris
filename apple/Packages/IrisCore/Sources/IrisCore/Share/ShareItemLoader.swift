import Foundation
import UniformTypeIdentifiers

/// What one item of a share is, as far as Iris takes it: a picture's bytes (as the sender holds them, reduced later) or a web link.
public enum ShareInput: Sendable, Equatable {
  case image(Data)
  case link(URL)
}

/// An item provider handed across one await. The system's provider is documented as safe to read from any thread; the box is the
/// promise that this code only reads it.
struct ProviderBox: @unchecked Sendable {
  let provider: NSItemProvider
}

/// Reads the items a share extension is given. A picture wins over a link when an item offers both; anything else (text, a file of
/// another kind, a link that is no web address) is skipped.
public enum ShareItemLoader {
  static func read(_ box: ProviderBox) async -> ShareInput? {
    let provider = box.provider
    if let type = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true }) {
      guard let data = await bytes(of: provider, type: type), !data.isEmpty else { return nil }
      return .image(data)
    }
    guard provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
      let item = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier),
      let url = webURL(from: item)
    else { return nil }
    return .link(url)
  }

  /// The bytes of one representation. The system's call returns a progress object, so it has no async form of its own.
  private static func bytes(of provider: NSItemProvider, type: String) async -> Data? {
    await withCheckedContinuation { continuation in
      _ = provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in continuation.resume(returning: data) }
    }
  }

  /// The address of a loaded item when it is an http or https link: the system hands a URL, an NSURL or the address as text or bytes.
  static func webURL(from item: any NSSecureCoding) -> URL? {
    let url: URL?
    switch item {
    case let value as URL: url = value
    case let value as String: url = URL(string: value.trimmingCharacters(in: .whitespacesAndNewlines))
    case let value as Data: url = String(data: value, encoding: .utf8).flatMap { URL(string: $0) }
    default: url = nil
    }
    guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host() != nil
    else {
      return nil
    }
    return url
  }
}
