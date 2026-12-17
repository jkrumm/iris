import Foundation
import IrisCore
import IrisUI

/// Fetches a reply's images through the same authenticated, disk-cached media path as the audio: the request comes
/// from the media source for the connection saved right now, and an asset id never changes content, so the file is kept.
nonisolated struct MediaAssetLoader: ReplyAssetLoader {
  enum LoadError: Error {
    case unavailable
  }

  let source: @MainActor @Sendable () -> any MemoMediaSource
  let downloader: MediaDownloader

  /// `@concurrent`: with approachable concurrency a plain `nonisolated async` function runs on its caller's actor, which is
  /// the main actor here, and the file read would stay on it.
  @concurrent
  func data(for ref: ReplyAssetRef) async throws -> Data {
    let request =
      if let index = ref.memoImageIndex {
        await source().memoImage(memoID: ref.memoID, index: index)
      } else {
        await source().asset(memoID: ref.memoID, assetID: ref.assetID)
      }
    guard let request else { throw LoadError.unavailable }
    let file = try await downloader.localURL(for: request)
    return try Data(contentsOf: file)
  }
}
