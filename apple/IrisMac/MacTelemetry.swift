import Foundation
import IrisCapture
import IrisTelemetry
import IrisUI

/// The Mac app's device log: the iPhone's `DeviceLog` (compiled in as it is) built for `service.name=iris-macos`.
///
/// `TelemetryBootstrap.makeDeviceLog` is the iPhone's recipe and says `iris-ios`; this is the same recipe with the Mac's
/// resource. Records are buffered through the crash file in the app container and relayed to `POST /v1/telemetry` over the saved
/// connection (`CredentialedTelemetryTransport`: a record is bound to the server it was recorded for, a switch drops the others).
/// Under `-IrisFakeData` nothing leaves the process: the records stay in memory, and `dump` (tests) appends every batch to a file.
nonisolated enum MacTelemetry {
  static func makeDeviceLog(
    fake: Bool, credentials: any CredentialStore, server: URL? = nil, bundle: Bundle = .main, dump: URL? = nil,
    directory: URL? = nil
  ) -> DeviceLog {
    let store: any TelemetryStore =
      fake
      ? InMemoryTelemetryStore()
      : FileTelemetryStore(
        fileURL: (directory ?? URL.applicationSupportDirectory.appending(path: "Iris", directoryHint: .isDirectory))
          .appending(path: "telemetry.jsonl", directoryHint: .notDirectory))
    let transport: any TelemetryTransport =
      fake ? DumpTelemetryTransport(fileURL: dump) : CredentialedTelemetryTransport(credentials: credentials)
    let buffer = TelemetryBuffer(capacity: TelemetryBootstrap.capacity, store: store)
    let resource = TelemetryResource(
      serviceName: .macos, deviceName: fake ? "Mac" : deviceName(), appVersion: TelemetryBootstrap.buildSHA(bundle))
    let exporter = RelayExporter(buffer: buffer, transport: transport, resource: resource)
    let events = DeviceEventLog(buffer: buffer, console: DeviceConsole.write)
    if !fake, let server {
      events.setAmbient("server.id", .string(TelemetryBootstrap.serverID(server)))
    }
    // A fake run must not read or write the real install's last-phase marker.
    return DeviceLog(events: events, exporter: exporter, suiteName: fake ? "com.jkrumm.iris.telemetry.fake.mac" : nil)
  }

  private static func deviceName() -> String {
    ProcessInfo.processInfo.hostName.replacing(".local", with: "")
  }
}

/// The Mac-only records, all through ``DeviceLog``. Names are `area.thing`; attributes are enums and counts, never a transcript,
/// reply, park reason, token, URL or device uid. The trace id is the memo id without dashes (`DeviceLog.event(memoWireID:)`).
@MainActor
struct MacEvents {
  let log: DeviceLog

  /// `mac.panel`: the recording panel moved to a phase (`idle`, `starting`, `recording`, `stopping`, `failed`) — and, for
  /// `failed`, which kind of failure (the enum's name, not its sentence).
  func panel(phase: String, failure: String? = nil) {
    var attributes: [String: AttributeValue] = ["phase": .string(phase)]
    if let failure { attributes["failure"] = .string(failure) }
    log.event(
      "mac.panel", memoWireID: log.currentTake?.uuidString.lowercased(), severity: failure == nil ? .info : .warn,
      attributes)
  }

  /// `ui.route`: a link or a clicked banner, and what became of it. Never the link itself.
  func route(source: String, result: String) {
    log.event("ui.route", ["source": .string(source), "result": .string(result)])
  }

  /// `app.first_rows`: ms from the process start to the first rows of the window's list (`LaunchTiming`).
  func firstRows(_ attributes: [String: AttributeValue]) {
    log.event("app.first_rows", attributes)
  }

  /// `mac.hotkey`: the global key was pressed.
  func hotkey() {
    log.event("mac.hotkey", memoWireID: log.currentTake?.uuidString.lowercased(), [:])
  }

  /// `notify.mac`: a banner for a memo, by what happened to it (`posted`, `withdrawn`, `catchup`) and the kind it announced.
  func notification(_ action: String, memoID: String?, kind: String?, count: Int? = nil, seen: Int? = nil) {
    var attributes: [String: AttributeValue] = ["action": .string(action)]
    if let kind { attributes["kind"] = .string(kind) }
    if let count { attributes["count"] = .int(count) }
    if let seen { attributes["seen"] = .int(seen) }
    log.event("notify.mac", memoWireID: memoID, attributes)
  }

  /// `outbox.user_action`: Retry now or Discard pressed in the panel, for a queued item (its id is the memo id).
  func outboxAction(_ action: String, memoID: String, kind: String, ok: Bool = true) {
    log.event(
      "outbox.user_action", memoWireID: memoID, severity: ok ? .info : .warn,
      ["action": .string(action), "kind": .string(kind), "ok": .bool(ok)])
  }

  /// `mac.presence`: this Mac told the server it is in use (`report`) or took that back (`clear`), and whether the server took it. No time,
  /// no activity. A failure carries the error's type or code.
  func presence(_ action: String, ok: Bool, error: String? = nil) {
    var attributes: [String: AttributeValue] = ["action": .string(action), "ok": .bool(ok)]
    if let error { attributes["error"] = .string(error) }
    log.event("mac.presence", severity: ok ? .info : .warn, attributes)
  }

  /// `mac.window`: a window or scene of the desktop app opened or closed (`main`, `settings`, `onboarding`) and what asked for it
  /// (`menu`, `notification`, `launch`, `shortcut`). Names only: never the memo that is shown.
  func window(_ name: String, action: String, source: String? = nil) {
    var attributes: [String: AttributeValue] = ["window": .string(name), "action": .string(action)]
    if let source { attributes["source"] = .string(source) }
    log.event("mac.window", attributes)
  }

  /// `mac.artifact`: an island (a pin's or a reply's chart, table or document) was not working 12 s after it was made: what is wrong
  /// (`no_height_report`, `height_zero`, `not_ready`, `not_rendered`, `failed`) and the numbers that tell them apart. No content,
  /// no id of the island.
  func artifactIsland(_ status: ArtifactIslandStatus, problem: ArtifactIslandStatus.Problem) {
    log.event(
      "mac.artifact", severity: .warn,
      [
        "problem": .string(problem.rawValue), "height": .int(Int(status.height)),
        "height_reports": .int(status.heightReports),
        "ready": .bool(status.isReady), "renders": .int(status.renderCount), "refused": .bool(status.isRefused),
      ])
  }

  /// `app.lifecycle`: launch and quit of the menu-bar app (it has no scene phases).
  func lifecycle(_ phase: MacLifecyclePhase) {
    // A quit is durable: the process is going, and the crash file is what the next launch sends.
    if phase == .quit {
      log.durableEvent("app.lifecycle", ["phase": .string(phase.telemetryName), "reason": "process"])
    } else {
      log.event("app.lifecycle", ["phase": .string(phase.telemetryName), "reason": "process"])
    }
  }
}

/// The process phases of the menu-bar app that `app.lifecycle` records.
nonisolated enum MacLifecyclePhase: Equatable, Sendable {
  case launch
  case quit

  /// The attribute value: written out, so renaming a case never renames a record.
  var telemetryName: String {
    switch self {
    case .launch: "launch"
    case .quit: "quit"
    }
  }
}

extension Announcement {
  /// For the device log (`notify.mac` `kind`).
  var telemetryName: String {
    switch self {
    case .done: "done"
    case .failed: "failed"
    }
  }
}

extension QueuedItem.Kind {
  /// For the device log (`outbox.user_action` `kind`).
  var telemetryName: String {
    switch self {
    case .voiceMemo: "voiceMemo"
    case .voiceReply: "voiceReply"
    case .typedMemo: "typedMemo"
    case .textReply: "textReply"
    case .removal: "removal"
    }
  }
}

extension RecordingPanelModel.Failure {
  /// For the device log (`mac.panel` `failure`).
  var telemetryName: String {
    switch self {
    case .notConfigured: "notConfigured"
    case .keychainUnreadable: "keychainUnreadable"
    case .microphoneDenied: "microphoneDenied"
    case .couldNotStart: "couldNotStart"
    case .nothingRecorded: "nothingRecorded"
    case .stoppedEarly: "stoppedEarly"
    case .lost: "lost"
    case .callRunning: "callRunning"
    }
  }
}
