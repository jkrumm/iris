import Foundation

public struct Whoami: Codable, Hashable, Sendable {
  public var device: String

  public init(device: String) {
    self.device = device
  }
}

/// `GET /v1/capabilities`: what an app may offer right now.
public struct Capabilities: Codable, Hashable, Sendable {
  /// A voice call is switched on at the server and can be opened.
  public var calls: Bool
  /// The address of the software factory's Console, where a memo's words can go; absent when the server knows none.
  public var factory: String?
  /// `true` when a memo may name a factory chat as its receiver (`to`); absent otherwise.
  public var chats: Bool?

  public init(calls: Bool, factory: String? = nil, chats: Bool? = nil) {
    self.calls = calls
    self.factory = factory
    self.chats = chats
  }
}

public struct Health: Codable, Hashable, Sendable {
  public var status: HealthStatus
  /// The commit the server runs; absent from a server before the lifecycle body.
  public var version: String?
  /// Why the status is `degraded`; absent like `version`.
  public var reasons: [String]?
  /// Names of the downstreams that are currently unhealthy.
  public var degraded: [String]
  public var inflight: Int

  public init(
    status: HealthStatus, degraded: [String], inflight: Int, version: String? = nil, reasons: [String]? = nil
  ) {
    self.status = status
    self.version = version
    self.reasons = reasons
    self.degraded = degraded
    self.inflight = inflight
  }
}
