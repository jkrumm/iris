import Foundation
import UniformTypeIdentifiers

/// What one item of a share is, as far as Iris takes it: a picture's bytes (as the sender holds them, reduced later), the text of
/// a PDF or why it has none, a web link, or text.
public enum ShareInput: Sendable, Equatable {
  case image(Data)
  case pdf(Result<SharedDocument, SharedDocument.Refusal>)
  case audio(Result<SharedAudio, SharedAudio.Refusal>)
  case link(URL)
  case text(String)
  /// A text file that cannot be read.
  case unreadable
}

/// An item provider handed across one await. The system's provider is documented as safe to read from any thread; the box is the
/// promise that this code only reads it.
struct ProviderBox: @unchecked Sendable {
  let provider: NSItemProvider
}

/// Reads the items a share extension is given. For an item that offers several: the picture, then the PDF, then the recording,
/// then the web link, then the text. A file of another kind or a link that is no web address is skipped.
public enum ShareItemLoader {
  /// The most of a text file that is read: more than a memo carries, whatever the bytes per character, so a longer one is cut.
  static let maxTextBytes = CreateTextMemoRequest.maxTextCharacters * 4 + 4

  /// - Parameter audioDirectory: Where a recording is copied to.
  static func read(_ box: ProviderBox, audioDirectory: URL) async -> ShareInput? {
    let provider = box.provider
    if let type = type(of: provider, conformingTo: .image) {
      guard let data = await bytes(of: provider, type: type), !data.isEmpty else { return nil }
      return .image(data)
    }
    if let type = type(of: provider, conformingTo: .pdf) {
      let suggested = await name(of: provider)
      let read = await file(of: provider, type: type) { url in
        SharedDocument.read(pdfAt: url, name: fileName(suggested: suggested, url: url))
      }
      return .pdf(read ?? .failure(.unreadable))
    }
    if let type = type(of: provider, conformingTo: .audio) {
      let suggested = await name(of: provider)
      let read = await file(of: provider, type: type) { url in
        SharedAudio.read(fileAt: url, name: fileName(suggested: suggested, url: url), into: audioDirectory)
      }
      return .audio(read ?? .failure(SharedAudio.Refusal(name: suggested ?? "", reason: .unreadable)))
    }
    if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
      let item = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier),
      let url = webURL(from: item)
    {
      return .link(url)
    }
    guard let type = type(of: provider, conformingTo: .plainText) else { return nil }
    guard let text = await file(of: provider, type: type, read: { text(at: $0) }) ?? nil else { return .unreadable }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    // A text that is only a web address is a link.
    if !trimmed.contains(where: \.isWhitespace), let url = webURL(from: trimmed as NSString) { return .link(url) }
    return .text(trimmed)
  }

  private static func type(of provider: NSItemProvider, conformingTo kind: UTType) -> String? {
    provider.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: kind) == true }
  }

  /// The bytes of one representation. The system's call returns a progress object, so it has no async form of its own.
  private static func bytes(of provider: NSItemProvider, type: String) async -> Data? {
    await withCheckedContinuation { continuation in
      _ = provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in continuation.resume(returning: data) }
    }
  }

  /// One representation as a file, which the system removes when `read` returns, so it is read inside the callback.
  private static func file<Value: Sendable>(
    of provider: NSItemProvider, type: String, read: @escaping @Sendable (URL) -> Value
  ) async -> Value? {
    await withCheckedContinuation { continuation in
      _ = provider.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
        continuation.resume(returning: url.map(read))
      }
    }
  }

  /// The name the sender suggests, else the one of the file it points to: without either, the system names its copy after the type.
  private static func name(of provider: NSItemProvider) async -> String? {
    if let suggested = provider.suggestedName { return suggested }
    guard provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
      let item = try? await provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier)
    else { return nil }
    let url = (item as? URL) ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
    return url?.lastPathComponent
  }

  /// The name the sender suggests, with the extension of the file it handed over.
  private static func fileName(suggested: String?, url: URL) -> String {
    guard let suggested, !suggested.isEmpty else { return url.lastPathComponent }
    let type = url.pathExtension
    guard !type.isEmpty, (suggested as NSString).pathExtension.lowercased() != type.lowercased() else {
      return suggested
    }
    return "\(suggested).\(type)"
  }

  /// The text of a file: UTF-8, or UTF-16 with its byte order mark.
  private static func text(at url: URL) -> String? {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? handle.close() }
    guard var data = try? handle.read(upToCount: maxTextBytes) ?? Data() else { return nil }
    if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
      return String(data: data, encoding: .utf16)
    }
    if let text = String(data: data, encoding: .utf8) { return text }
    // A file longer than the read may end inside a character.
    guard data.count == maxTextBytes else { return nil }
    for _ in 0..<3 {
      data.removeLast()
      if let text = String(data: data, encoding: .utf8) { return text }
    }
    return nil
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
