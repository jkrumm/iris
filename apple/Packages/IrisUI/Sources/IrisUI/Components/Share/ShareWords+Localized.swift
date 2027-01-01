import Foundation
import IrisCore

extension ShareWords {
  /// The words in the app's language, as they stand in the memo.
  public static var localized: ShareWords {
    ShareWords(
      file: { name, pages in
        String(localized: "File \(name), \(pages) pages", bundle: #bundle, comment: "Memo line naming a shared PDF")
      },
      pagesCut: { last, all in
        String(
          localized: "Pages 1 to \(last) of \(all)", bundle: #bundle,
          comment: "Memo line saying which pages of a shared PDF fit")
      },
      textCut: String(
        localized: "Shared text cut to fit the memo's length limit.", bundle: #bundle,
        comment: "Memo line saying that a shared text was cut"))
  }
}
