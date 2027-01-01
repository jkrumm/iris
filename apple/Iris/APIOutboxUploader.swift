import Foundation
import IrisCapture
import IrisCore

extension UUID {
  /// The memo id as the server spells it: lower-case.
  nonisolated var wireID: String { uuidString.lowercased() }
}

/// The outbox's network side over an `APIClient`: the memo is created by id, segments go up by index, `complete` closes the
/// take. Every call is idempotent on the server, so a retry after a lost answer is harmless. The server's own refusal, a
/// contract error body with a 4xx other than 408 and 429, is thrown as `PermanentTransferError`, which stalls the item for
/// the user to retry or discard. No network, a 5xx, a 408 or a 429 are `TransientTransferError`: retried with backoff for
/// as long as it takes, without using up the outbox's attempts. Anything else (a 4xx without that body, from a proxy, a
/// hotel login page or a server mid-deploy; an answer that does not decode; a segment file that cannot be read right now)
/// is retried with backoff too, and stalls after `OutboxPolicy.maxAttempts`, so a wrong server address shows itself; so does
/// a refused device token (`RefusedTokenError`), whose stall a saved connection tries again.
extension OutboxReceiver {
  /// The wire's `to`.
  nonisolated var wire: MemoReceiver {
    switch self {
    case .chat(let chat): .chat(chat)
    case .product(let product): .product(product)
    }
  }
}

extension MemoReceiver {
  /// The receiver as the outbox keeps it; `nil` for Hermes, which an item says by naming none.
  nonisolated var outbox: OutboxReceiver? {
    switch self {
    case .hermes: nil
    case .chat(let chat): .chat(chat)
    case .product(let product): .product(product)
    }
  }
}

nonisolated struct APIOutboxUploader: SegmentUploader {
  let client: any APIClient
  let created: CreatedMemoLog
  /// Where a segment goes when the server closed its memo without it (see `upload`); the capture directory's set-aside folder.
  var keeping: (any SegmentFileStore)?
  /// The app's language, which words the line Hermes gets for a memo of pictures alone. Sent only with pictures.
  var language: String? = Bundle.main.preferredLocalizations.first
  /// Where an answer this build cannot read for a memo the server has is recorded (`APIError.unreadableMemo`).
  var log: DeviceLog = .shared

  func create(_ item: OutboxItem) async throws {
    do {
      try await send(item)
    } catch APIError.unreadableMemo {
      // Delivered. No memo goes to the created log, only that it arrived: the conversation keeps its stand-in.
      await created.recordUnreadable(item.memoID.wireID)
      log.event("outbox.unreadable_memo", memoID: item.memoID)
    } catch let APIError.unknownImages(message, unknown) {
      throw UnknownImagesError(refs: unknown, message: message)
    } catch {
      throw Self.classified(error)
    }
  }

  /// One `create` call of the item; the memo goes to the created-memo log once the server has it.
  private func send(_ item: OutboxItem) async throws {
    let id = item.memoID.wireID
    let mode = MemoMode(rawValue: item.mode) ?? .hermes
    let memo =
      switch item.kind {
      case .voice:
        try await client.createMemo(
          CreateMemoRequest(
            id: id, mode: mode, startedAt: item.startedAt, threadId: item.threadID, preset: item.preset,
            to: item.to?.wire))
      case .text(let text):
        try await client.createTextMemo(
          CreateTextMemoRequest(
            id: id, mode: mode, startedAt: item.startedAt, text: text, threadId: item.threadID, preset: item.preset,
            images: item.imageRefs.isEmpty ? nil : item.imageRefs, language: item.imageRefs.isEmpty ? nil : language,
            to: item.to?.wire))
      }
    await created.record(memo, serverKey: item.serverKey)
  }

  func upload(_ segment: ClosedSegment) async throws {
    let data: Data
    do {
      data = try Data(contentsOf: segment.fileURL)
    } catch {
      // Only a file that is not there is gone for good. One that exists but cannot be read (data protection before the
      // first unlock, a busy volume) may be readable on the next try, and its own error is the message the queue shows.
      guard !FileManager.default.fileExists(atPath: segment.fileURL.path) else { throw error }
      throw PermanentTransferError("the recording file is gone")
    }
    do {
      try await client.uploadSegment(memoID: segment.memoID.wireID, index: segment.index, data: data)
    } catch let APIError.server(status, body) where status == 409 && body.error == .badState {
      // The memo has left `receiving`. When the server completed it with this segment, the segment is delivered and `complete`
      // then answers with the memo it has. When it completed it with fewer, this file is the only copy of that audio: it is
      // set aside where Settings shows it, never deleted with the rest of the take.
      try await settleClosedMemo(segment, answer: body.message)
    } catch {
      throw Self.classified(error)
    }
  }

  private func settleClosedMemo(_ segment: ClosedSegment, answer: String) async throws {
    let held: Int
    do {
      held = try await client.memo(id: segment.memoID.wireID).memo.segmentCount ?? 0
    } catch {
      throw Self.classified(error)  // not knowing what the server holds is not an answer: try again later
    }
    guard held <= segment.index else { return }
    guard let keeping, await keeping.setAside(segment.fileURL) != nil else {
      throw PermanentTransferError("the server closed this memo without this recording, which is kept: \(answer)")
    }
  }

  /// One picture of a memo: its file goes up as it is (the app prepared it) and the server answers the reference the memo names.
  func uploadImage(_ image: OutboxImage) async throws -> String {
    let data: Data
    do {
      data = try Data(contentsOf: image.fileURL)
    } catch {
      guard !FileManager.default.fileExists(atPath: image.fileURL.path) else { throw error }
      throw PermanentTransferError("the picture file is gone")
    }
    do {
      return try await client.uploadImage(data: data, contentType: image.contentType).ref
    } catch {
      throw Self.classified(error)
    }
  }

  func complete(memoID: MemoID, segmentCount: Int, preset: String?, images: [String]) async throws {
    do {
      _ = try await client.completeMemo(
        id: memoID.wireID,
        request: CompleteMemoRequest(segmentCount: segmentCount, preset: preset, images: images.isEmpty ? nil : images))
    } catch APIError.unreadableMemo {
      await created.recordUnreadable(memoID.wireID)
      log.event("outbox.unreadable_memo", memoID: memoID)
    } catch let APIError.missingSegments(message, missing) {
      // The server holds fewer segments than were sent: the outbox sends the listed ones again (the files are still here).
      throw MissingSegmentsError(indices: missing, message: message)
    } catch let APIError.unknownImages(message, unknown) {
      // An upload nothing named for 24 hours is gone: the outbox sends those pictures again.
      throw UnknownImagesError(refs: unknown, message: message)
    } catch {
      throw Self.classified(error)
    }
  }

  /// `DELETE` of a discarded take's memo. Done when the server deleted it, never had it (404) or will not delete it any more
  /// (409 `bad_state`: it left `receiving`, so it is a real memo now); History stops hiding it in every case (`settle`):
  /// the server's list decides from here, which keeps a deleted or purged memo out and shows a 409 one.
  func delete(memoID: MemoID) async throws {
    do {
      _ = try await client.deleteMemo(id: memoID.wireID)
    } catch let APIError.server(status, _) where status == 404 || status == 409 {
      // Final answers: nothing a retry could change.
    } catch {
      throw Self.classified(error)
    }
    await created.settle(memoID.wireID)
  }

  static func classified(_ error: any Error) -> any Error {
    guard let api = error as? APIError else { return error }
    switch api {
    case .unauthorized: return RefusedTokenError()
    case .decoding, .unreadableMemo: return api
    case .transport: return TransientTransferError(String(describing: api))
    case .server(let status, let body):
      let code = body.error.rawValue
      return isTransient(status)
        ? TransientTransferError(body.message, httpStatus: status, code: code)
        : PermanentTransferError(body.message, httpStatus: status, code: code)
    case .unexpectedStatus(let status):
      // No contract body, so not the server's own no.
      return isTransient(status) ? TransientTransferError("HTTP \(status)", httpStatus: status) : api
    // `complete` turns `missingSegments` into a retry itself; anywhere else it is a refusal.
    case .missingSegments(let message, _):
      return PermanentTransferError(message, httpStatus: 422, code: APIErrorCode.missingSegments.rawValue)
    case .unknownImages(let message, _):
      return PermanentTransferError(message, httpStatus: 422, code: APIErrorCode.unknownImage.rawValue)
    case .tooLarge(let message, _):
      return PermanentTransferError(message, httpStatus: 413, code: APIErrorCode.tooLarge.rawValue)
    // A closed ask is a final answer: no retry changes it.
    case .askClosed(let message, _): return PermanentTransferError(message)
    case .notScripted(let call): return PermanentTransferError("not scripted: \(call)")
    }
  }

  private static func isTransient(_ status: Int) -> Bool {
    status == 408 || status == 429 || status >= 500
  }
}
