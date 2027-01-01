import Foundation
import PDFKit

/// The text of a shared PDF, read page by page. A PDF goes to the server as text: it has no door for the file itself.
public struct SharedDocument: Sendable, Equatable {
  /// The file's name.
  public var name: String
  /// The text of the pages that were read: reading stops once a memo cannot carry more.
  public var pages: [String]
  /// The pages the file has.
  public var pageCount: Int

  public init(name: String, pages: [String], pageCount: Int) {
    self.name = name
    self.pages = pages
    self.pageCount = pageCount
  }

  /// Why a shared file gives no text.
  public enum Refusal: Error, Sendable, Equatable {
    /// A PDF without text: pictures of pages.
    case scan
    /// A PDF that needs a password.
    case locked
    /// The file cannot be read.
    case unreadable
  }

  /// Reads the PDF at `url`, which PDFKit loads as it goes, until the text passes `limit` code points.
  static func read(
    pdfAt url: URL, name: String, limit: Int = CreateTextMemoRequest.maxTextCharacters
  ) -> Result<SharedDocument, Refusal> {
    guard let document = PDFDocument(url: url) else { return .failure(.unreadable) }
    guard !document.isLocked else { return .failure(.locked) }
    var pages: [String] = []
    var length = 0
    var index = 0
    while index < document.pageCount, length <= limit {
      let text = autoreleasepool {
        (document.page(at: index)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      }
      pages.append(text)
      length += text.unicodeScalars.count
      index += 1
    }
    guard length > 0 else { return .failure(document.pageCount > 0 ? .scan : .unreadable) }
    return .success(SharedDocument(name: name, pages: pages, pageCount: document.pageCount))
  }
}
