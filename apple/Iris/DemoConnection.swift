import Foundation
import SwiftUI
import Synchronization

/// `-IrisDemoServer <url> -IrisDemoToken <token>` (Debug builds only): the app runs its production composition against the server
/// the demo started (`scripts/demo-apps.ts`), with the connection held in memory instead of the Keychain (an unsigned build gets
/// `-34018` from it). A Release build ignores both arguments, so no shipped app can be pointed at a server this way.
nonisolated enum DemoConnection {
  static let serverArgument = "-IrisDemoServer"
  static let tokenArgument = "-IrisDemoToken"
  /// The memo the Mac demo run opens (the one conversation the demo server holds).
  static let memoArgument = "-IrisDemoMemo"
  /// The post of the conversation of previews that holds three artifacts (the Mac demo run's pictures of the previews).
  static let previewsMemoArgument = "-IrisDemoPreviewsMemo"
  /// The first post of the conversation an agent started (two posts and an answer): the Mac demo run's picture of posts.
  static let postsMemoArgument = "-IrisDemoPostsMemo"

  static func credentials(arguments: [String] = ProcessInfo.processInfo.arguments) -> ConnectionCredentials? {
    #if DEBUG
      guard let url = value(of: serverArgument, in: arguments), let token = value(of: tokenArgument, in: arguments)
      else { return nil }
      return ConnectionCredentials(urlText: url, token: token)
    #else
      return nil
    #endif
  }

  /// `-IrisDemoAppearance light|dark` (Debug only): the colour scheme the app is drawn in, whatever the simulator's setting says (the
  /// device appearance a UI test sets did not hold on every hosted runner, so the "dark" pictures came out light).
  static func colorScheme(arguments: [String] = ProcessInfo.processInfo.arguments) -> ColorScheme? {
    #if DEBUG
      switch value(of: "-IrisDemoAppearance", in: arguments) {
      case "dark": .dark
      case "light": .light
      default: nil
      }
    #else
      return nil
    #endif
  }

  static func store(arguments: [String] = ProcessInfo.processInfo.arguments) -> (any CredentialStore)? {
    credentials(arguments: arguments).map { DemoCredentialStore($0) }
  }

  static func memoID(arguments: [String] = ProcessInfo.processInfo.arguments) -> String? {
    value(of: memoArgument, in: arguments)
  }

  static func previewsMemoID(arguments: [String] = ProcessInfo.processInfo.arguments) -> String? {
    value(of: previewsMemoArgument, in: arguments)
  }

  static func postsMemoID(arguments: [String] = ProcessInfo.processInfo.arguments) -> String? {
    value(of: postsMemoArgument, in: arguments)
  }

  private static func value(of argument: String, in arguments: [String]) -> String? {
    guard let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1) else { return nil }
    return arguments[index + 1]
  }
}

/// The connection of a demo run: held in memory, so nothing is saved and nothing reads another install's.
nonisolated final class DemoCredentialStore: CredentialStore {
  private let state: Mutex<ConnectionCredentials?>

  init(_ credentials: ConnectionCredentials) { state = Mutex(credentials) }

  func read() throws -> ConnectionCredentials? { state.withLock { $0 } }
  func save(_ credentials: ConnectionCredentials) throws { state.withLock { $0 = credentials } }
  func clear() { state.withLock { $0 = nil } }
}
