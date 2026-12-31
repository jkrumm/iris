import Foundation
import Observation
import os

/// The editable server URL and device token behind Settings' connection section. Saving writes the credential store
/// and tells the composition, which points the shared client at the new server.
@Observable
final class ConnectionModel {
  var urlText: String
  var tokenText: String
  private(set) var failure: Failure?

  enum Failure: Equatable {
    case invalid
    case insecure
    case notStored

    var message: String {
      switch self {
      case .invalid:
        String(localized: "Enter an https address and a token.", comment: "Settings connection error")
      case .insecure:
        String(
          localized: "Use an https address. Plain http is only allowed for localhost.",
          comment: "Settings connection error: the token would travel unencrypted")
      case .notStored:
        String(localized: "Could not store the token in the Keychain.", comment: "Settings connection error")
      }
    }
  }

  private let connection: ConnectionState
  private let onChange: @MainActor () -> Void
  private let logger = Logger(subsystem: "com.jkrumm.iris", category: "connection")

  convenience init(store: any CredentialStore, onChange: @escaping @MainActor () -> Void) {
    self.init(connection: ConnectionState(store: store), onChange: onChange)
  }

  init(connection: ConnectionState, onChange: @escaping @MainActor () -> Void) {
    self.connection = connection
    self.onChange = onChange
    urlText = connection.credentials?.serverURL.absoluteString ?? ""
    tokenText = connection.credentials?.token ?? ""
  }

  /// Reads an unreadable Keychain again. A read that works fills the fields, unless something was typed meanwhile, and tells
  /// the composition once.
  func retry() {
    guard connection.isUnreadable else { return }
    connection.retry()
    guard !connection.isUnreadable else { return }
    if urlText.isEmpty, tokenText.isEmpty, let saved = connection.credentials {
      urlText = saved.serverURL.absoluteString
      tokenText = saved.token
    }
    onChange()
  }

  var canSave: Bool { !urlText.isEmpty && !tokenText.isEmpty }

  func save() {
    let credentials: ConnectionCredentials
    switch ConnectionCredentials.validate(urlText: urlText, token: tokenText) {
    case .success(let valid): credentials = valid
    case .failure(.invalid):
      failure = .invalid
      return
    case .failure(.insecure):
      failure = .insecure
      return
    }
    do {
      try connection.save(credentials)
    } catch {
      logger.error("credentials not stored: \(String(describing: error), privacy: .public)")
      failure = .notStored
      return
    }
    failure = nil
    urlText = credentials.serverURL.absoluteString
    tokenText = credentials.token
    onChange()
  }
}
