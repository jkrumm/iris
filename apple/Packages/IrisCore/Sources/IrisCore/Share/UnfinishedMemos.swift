import Foundation

/// The memos of recordings that were given up before they were complete, one empty file per id beside the parts, until the
/// server has deleted them.
struct UnfinishedMemos {
  private let folder: URL

  init(directory: URL) {
    folder = directory.appending(path: "unfinished")
  }

  var ids: [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
  }

  /// Best effort: a note that cannot be written leaves a memo that waits for parts, nothing of the user's is lost.
  func add(_ id: String) {
    // swiftlint:disable:next silent_write - best effort: the memo then waits for parts, nothing of the user's is lost
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: folder.appending(path: id).path, contents: nil)
  }

  func remove(_ id: String) {
    try? FileManager.default.removeItem(at: folder.appending(path: id))
  }
}
