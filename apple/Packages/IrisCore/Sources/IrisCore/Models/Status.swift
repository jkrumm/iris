import Foundation

public struct Whoami: Codable, Hashable, Sendable {
  public var device: String

  public init(device: String) {
    self.device = device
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
