import Foundation
import IrisCore

nonisolated extension APIError {
  var isNotFound: Bool {
    if case .server(status: 404, _) = self { return true }
    return false
  }
}

/// What the root needs to keep the place and to open it at the next start.
struct PlaceKeeping {
  var store: any LastPlaceStore = InMemoryLastPlaceStore()
  /// The key of the server the app talks to; nil without a connection, and then nothing is kept or opened.
  var server: () -> String? = { nil }
  /// The memo among History's rows, the saved ones of the last run included.
  var local: (String) async -> Memo? = { _ in nil }
  var now: () -> Date = { Date() }

  /// The place to open at a start: this server's, and not older than a day.
  func recent() -> LastPlace? {
    guard let server = server(), let place = store.load(server: server), place.isRecent(now: now()) else { return nil }
    return place
  }

  func keep(section: String, conversationID: String?) {
    guard let server = server() else { return }
    store.save(LastPlace(section: section, conversationID: conversationID, savedAt: now()), server: server)
  }
}

/// Opening the conversation the app was left on. Anything that wants the screen by itself wins: `isOvertaken` is asked before
/// the work and again after every wait.
@MainActor
enum LastPlaceRestore {
  /// `isDiscarded` is this phone's own delete the server may not have yet: such a memo is neither shown nor fetched.
  static func conversation(
    _ id: String, local: (String) async -> Memo?, fetch: (String) async throws -> Memo, isOvertaken: () -> Bool,
    isDiscarded: (String) -> Bool = { _ in false }
  ) async -> Memo? {
    guard !isDiscarded(id), !isOvertaken() else { return nil }
    var memo = await local(id)
    if memo == nil, !isOvertaken() { memo = try? await fetch(id) }
    guard let memo, !memo.isDeleted, !isDiscarded(id), !isOvertaken() else { return nil }
    return memo
  }

  /// A row from disk may be older than a deletion elsewhere. Only the server's word counts: without an answer it stays.
  static func isGone(_ id: String, fetch: (String) async throws -> Memo) async -> Bool {
    do {
      return try await fetch(id).isDeleted
    } catch let error as APIError {
      return error.isNotFound
    } catch {
      return false
    }
  }
}
