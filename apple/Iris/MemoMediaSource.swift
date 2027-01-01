import Foundation
import IrisCore

/// Where a memo's audio comes from: a URL plus the headers the server wants with it. A file URL is played as is; any
/// other is downloaded by ``MediaDownloader`` to `cacheName` and played from the file.
nonisolated struct MediaRequest: Equatable, Sendable {
  let url: URL
  let headers: [String: String]
  /// The file name (with the extension AVFoundation sniffs the format from) the download is kept under.
  var cacheName: String?
  /// A downloaded file that never changes (a recording) is kept and reused; anything else is fetched again each load.
  var isReusable = false
}

/// The port behind the detail screen's player and the reply's speech: the recording (`GET /v1/memos/:id/audio`) and
/// the spoken reply (`GET /v1/memos/:id/speech`). `nil` means there is nothing to play for that memo.
nonisolated protocol MemoMediaSource: Sendable {
  func audio(for memo: Memo) -> MediaRequest?
  /// `variant` `nil` is the server's default form (the auto-read, `PlayReplyIntent`); `summary` and `full` ask for one.
  func speech(for memo: Memo, variant: SpeechVariant?) -> MediaRequest?
  /// A file of a reply (`GET /v1/memos/:id/assets/:assetId`): the PNG of a Mermaid diagram or an artifact's file.
  func asset(memoID: String, assetID: String) -> MediaRequest?
  /// One picture a memo was sent with (`GET /v1/memos/:id/images/:index`); the stored copy never changes, so it is kept.
  func memoImage(memoID: String, index: Int) -> MediaRequest?
}

extension MemoMediaSource {
  /// A source with no pictures to offer (a test double) has none.
  nonisolated func memoImage(memoID: String, index: Int) -> MediaRequest? { nil }

  /// The server's default speech form.
  nonisolated func speech(for memo: Memo) -> MediaRequest? { speech(for: memo, variant: nil) }
}

/// The server's media routes with the device token in the `Authorization` header (``MediaDownloader`` sends it; the
/// player only ever sees the downloaded file). The speech route answers 409 when the memo has no reply, so it is only
/// offered for a speakable memo. The recording route answers 404 for a `notified` memo (the server deletes the audio once
/// the memo is transcribed and answered, TDD §Retention), so a finished memo has no recording to offer; a `failed` memo
/// keeps its audio for 7 days and still plays. The speech is derived per call and fetched fresh.
nonisolated struct AuthenticatedMediaSource: MemoMediaSource {
  let baseURL: URL
  let bearerToken: String

  func audio(for memo: Memo) -> MediaRequest? {
    guard !memo.isTyped, !memo.isCall, memo.state != .receiving, memo.state != .notified, !memo.isDeleted else {
      return nil
    }
    return request(memo, "audio", fileExtension: "m4a", isReusable: true)
  }

  func speech(for memo: Memo, variant: SpeechVariant?) -> MediaRequest? {
    guard memo.isSpeakable else { return nil }
    return request(
      memo, "speech", variant: variant, fileExtension: "mp3", isReusable: false)
  }

  func asset(memoID: String, assetID: String) -> MediaRequest? {
    MediaRequest(
      url: baseURL.appending(path: "v1/memos/\(memoID)/assets/\(assetID)"),
      headers: ["Authorization": "Bearer \(bearerToken)"],
      cacheName: "\(memoID).\(assetID).asset", isReusable: true)
  }

  func memoImage(memoID: String, index: Int) -> MediaRequest? {
    MediaRequest(
      url: baseURL.appending(path: "v1/memos/\(memoID)/images/\(index)"),
      headers: ["Authorization": "Bearer \(bearerToken)"],
      cacheName: "\(memoID).image-\(index).picture", isReusable: true)
  }

  /// A variant is a query item and part of the cache name, so the summary and the full reply never share a file.
  private func request(
    _ memo: Memo, _ route: String, variant: SpeechVariant? = nil, fileExtension: String, isReusable: Bool
  ) -> MediaRequest {
    var url = baseURL.appending(path: "v1/memos/\(memo.id)/\(route)")
    var name = "\(memo.id).\(route)"
    if let variant {
      url.append(queryItems: SpeechQuery(variant: variant).queryItems)
      name += ".\(variant.rawValue)"
    }
    return MediaRequest(
      url: url, headers: ["Authorization": "Bearer \(bearerToken)"], cacheName: "\(name).\(fileExtension)",
      isReusable: isReusable)
  }
}

/// Silent clips written to the temp directory, so the fake API client's memos play in the simulator (the player,
/// the scrubber and skip-back all work) without a server or an audio file in the bundle.
nonisolated struct FakeMediaSource: MemoMediaSource {
  let directory: URL

  init(directory: URL = FileManager.default.temporaryDirectory.appending(path: "iris-fake-media")) {
    self.directory = directory
  }

  func audio(for memo: Memo) -> MediaRequest? {
    guard !memo.isTyped, !memo.isCall, memo.state != .receiving else { return nil }
    return clip(named: "\(memo.id).audio", seconds: memo.audioSeconds ?? 10)
  }

  func speech(for memo: Memo, variant: SpeechVariant?) -> MediaRequest? {
    guard memo.isSpeakable else { return nil }
    return clip(named: "\(memo.id).speech.\(variant?.rawValue ?? "default")", seconds: variant == .full ? 8 : 4)
  }

  /// The sample artifact's file for its asset id, else a small diagram-like PNG (boxes and arrows) in the ink of the appearance
  /// the asset id names; written once per id.
  func asset(memoID: String, assetID: String) -> MediaRequest? {
    let url = directory.appending(path: "\(memoID).\(assetID).asset")
    if !FileManager.default.fileExists(atPath: url.path) {
      do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file =
          try SampleData.artifactFile(assetID: assetID) ?? FakeDiagramImage.png(dark: assetID.hasSuffix("dark"))
        try file.write(to: url)
      } catch {
        return nil
      }
    }
    return MediaRequest(url: url, headers: [:])
  }

  /// A plain gradient picture per index, written once.
  func memoImage(memoID: String, index: Int) -> MediaRequest? {
    let url = directory.appending(path: "\(memoID).image-\(index).png")
    if !FileManager.default.fileExists(atPath: url.path) {
      do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FakeDiagramImage.png(dark: index % 2 == 1).write(to: url)
      } catch {
        return nil
      }
    }
    return MediaRequest(url: url, headers: [:])
  }

  private func clip(named name: String, seconds: Double) -> MediaRequest? {
    let url = directory.appending(path: "\(name).wav")
    if !FileManager.default.fileExists(atPath: url.path) {
      do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Self.silentWAV(seconds: seconds).write(to: url)
      } catch {
        return nil
      }
    }
    return MediaRequest(url: url, headers: [:])
  }

  /// 8 kHz, 8-bit, mono PCM: `seconds` of silence (the 0x80 midpoint).
  static func silentWAV(seconds: Double) -> Data {
    let rate = 8_000
    let samples = max(Int(seconds * Double(rate)), 1)
    func le32(_ value: Int) -> [UInt8] { (0..<4).map { UInt8((value >> (8 * $0)) & 0xFF) } }
    func le16(_ value: Int) -> [UInt8] { (0..<2).map { UInt8((value >> (8 * $0)) & 0xFF) } }
    var bytes: [UInt8] = Array("RIFF".utf8) + le32(36 + samples) + Array("WAVEfmt ".utf8)
    bytes += le32(16) + le16(1) + le16(1) + le32(rate) + le32(rate) + le16(1) + le16(8)
    bytes += Array("data".utf8) + le32(samples)
    return Data(bytes) + Data(repeating: 0x80, count: samples)
  }
}

extension Memo {
  /// There is a reply to speak: the server's `/speech` is a 409 with neither the reply text nor a spoken summary.
  nonisolated var hasReply: Bool {
    replyText?.isEmpty == false || summary?.spoken.isEmpty == false
  }

  /// The one rule for speaking a reply, shared by the detail's Play, `PlayReplyIntent` and spoken replies: the memo is
  /// finished (a reply of a memo still in flight may change), has something to say and is not deleted.
  nonisolated var isSpeakable: Bool {
    state == .notified && hasReply && !isDeleted
  }
}

/// Nothing to play: the media source while the app has no connection.
nonisolated struct UnavailableMediaSource: MemoMediaSource {
  func audio(for memo: Memo) -> MediaRequest? { nil }
  func speech(for memo: Memo, variant: SpeechVariant?) -> MediaRequest? { nil }
  func asset(memoID: String, assetID: String) -> MediaRequest? { nil }
  func memoImage(memoID: String, index: Int) -> MediaRequest? { nil }
}
