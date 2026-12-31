import Foundation

/// The Settings "Server" row: what the saved connection amounts to right now. The health probe (once, when Settings appears)
/// and the app's live traffic (``ServerLink``) are combined, so "Connected" is never shown for a server the app cannot reach.
/// A failed probe overrules older good traffic; a failure the traffic saw stays until the traffic itself recovers.
struct ConnectionStatusLine: Equatable {
  enum Tone: Equatable {
    case good, warn, bad, muted
  }

  let title: String
  /// A short line under the row that says what to check; nil when there is nothing to do.
  let hint: String?
  let tone: Tone

  init(
    connection: SettingsModel.Connection, link observed: ServerLink, probedAt: Date? = nil, linkObservedAt: Date? = nil
  ) {
    // A probe that failed after the last traffic got an answer is the fresher word. A probe that succeeded is not: it is
    // public, so it says nothing about the token or about the gateway the authenticated traffic goes through, and only
    // authenticated traffic that gets an answer clears a failure it saw.
    let probeIsNewer = (probedAt ?? .distantPast) > (linkObservedAt ?? .distantPast)
    let link = probeIsNewer && observed == .live ? ServerLink.unknown : observed
    switch (connection, link) {
    case (.unreadable, _):
      self.init(CallWords.keychainUnreadable, tone: .bad)
    case (.notConfigured, _):
      self.init(
        String(localized: "Not configured", comment: "Server connection"), tone: .warn)
    case (_, .rejected):
      self.init(
        String(localized: "Token rejected", comment: "Server connection"),
        hint: String(
          localized: "The server did not accept this device's token. Check it below.",
          comment: "Settings connection hint: the token was refused"),
        tone: .bad)
    case (_, .unreachable), (.unreachable, .unknown):
      self.init(
        String(localized: "Unreachable", comment: "Server connection"),
        hint: String(
          localized: "Server not reachable — is Tailscale on?",
          comment: "Settings connection hint: the server cannot be reached"),
        tone: .bad)
    case (.unreachable, .live), (.connected, _):
      self.init(String(localized: "Connected", comment: "Server connection"), tone: .good)
    case (.checking, _):
      self.init(String(localized: "Checking…", comment: "Server connection"), tone: .muted)
    case (.degraded(let names), _):
      self.init(
        names.isEmpty
          ? String(localized: "Degraded", comment: "Server connection")
          : String(localized: "Degraded · \(names.joined(separator: ", "))", comment: "Server connection"),
        tone: .warn)
    }
  }

  private init(_ title: String, hint: String? = nil, tone: Tone) {
    self.title = title
    self.hint = hint
    self.tone = tone
  }
}
