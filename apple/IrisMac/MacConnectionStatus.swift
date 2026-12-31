import Foundation

/// The panel header's connection line: what History's own authenticated traffic says about the server (``ServerLink``), so
/// "Connected" is never shown for a server the app cannot reach.
struct MacConnectionStatus: Equatable {
  enum Tone: Equatable {
    case good, warn, bad, muted
  }

  let title: String
  /// What to check; nil when there is nothing to do.
  let hint: String?
  let tone: Tone

  /// Whether the line is worth showing: only while the link is not connected (connecting, unreachable, token rejected, not
  /// configured). A healthy link says nothing.
  var isShown: Bool { tone != .good }

  /// The line of a Keychain that could not be read: never shown as a connection that was not set up.
  static var unreadableTitle: String {
    String(localized: "The Keychain cannot be read.", comment: "Connection: the saved token could not be read")
  }

  init(isConfigured: Bool, link: ServerLink) {
    switch (isConfigured, link) {
    case (false, _):
      self.init(String(localized: "Not configured", comment: "Server connection"), tone: .warn)
    case (_, .rejected):
      self.init(
        String(localized: "Token rejected", comment: "Server connection"),
        hint: String(
          localized: "The server did not accept this device's token. Check it in Settings.",
          comment: "Connection hint: the token was refused"),
        tone: .bad)
    case (_, .unreachable):
      self.init(
        String(localized: "Unreachable", comment: "Server connection"),
        hint: String(
          localized: "Server not reachable — is Tailscale on?", comment: "Connection hint: the server cannot be reached"
        ),
        tone: .bad)
    case (_, .live):
      self.init(String(localized: "Connected", comment: "Server connection"), tone: .good)
    case (_, .unknown):
      self.init(String(localized: "Connecting…", comment: "Server connection"), tone: .muted)
    }
  }

  private init(_ title: String, hint: String? = nil, tone: Tone) {
    self.title = title
    self.hint = hint
    self.tone = tone
  }
}

/// The quiet line beside the refresh button: nothing while the event stream is live, how old the list is while it is polled,
/// "Offline" when the server cannot be reached. A rejected token is the connection line's to say.
struct MacFreshness: Equatable {
  /// A reconnect that takes a moment says nothing.
  private static let quietFor: TimeInterval = 2

  let label: String?

  init(downSince: Date?, link: ServerLink, freshAsOf: Date?, now: Date) {
    guard let downSince, link != .rejected else {
      label = nil
      return
    }
    if link == .unreachable {
      label = String(localized: "Offline", comment: "Beside the refresh button: the server cannot be reached")
      return
    }
    guard let freshAsOf, now.timeIntervalSince(downSince) >= Self.quietFor else {
      label = nil
      return
    }
    label = String(
      localized: "Updated \(Int(now.timeIntervalSince(freshAsOf))) s ago",
      comment: "Beside the refresh button while the list is polled; the argument is seconds")
  }
}
