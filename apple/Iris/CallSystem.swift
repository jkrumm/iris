import AVFAudio
import CallKit
import Foundation

/// What the phone's call system asks of the app: the Lock Screen, the Dynamic Island, a car or headset button, a telephone call
/// that comes in.
@MainActor
protocol CallSystemHandler: AnyObject {
  /// The system activated or deactivated the audio session of the call.
  func systemAudioChanged(isActive: Bool)
  /// The owner ended the call from the system's side (Lock Screen, headset button, car).
  func systemEnded()
  func systemMuted(_ muted: Bool)
  /// A telephone call took the line, or gave it back.
  func systemHeld(_ held: Bool)
  /// The system dropped every call (a media services reset): the call is over.
  func systemReset()
}

enum CallSystemError: Error, Equatable {
  /// The system refused the call: another call holds the line, or calls are restricted.
  case refused
}

/// How the system is told of the call (CallKit). A port: UI tests and the simulator run `FakeCallSystem`, which acts at once.
@MainActor
protocol CallSystem: AnyObject {
  var handler: (any CallSystemHandler)? { get set }
  /// Reports an outgoing call named `name` and asks the system to start it. Throws `CallSystemError.refused`.
  func start(id: UUID, name: String) async throws
  /// The media is connected: the system's call screen starts its timer.
  func reportConnected(id: UUID)
  /// The call ended on the app's side (the server's cap, the provider, a lost connection), not through the system.
  func reportEnded(id: UUID, failed: Bool)
  /// The owner ends the call in the app: the system ends it and tells `systemEnded()`.
  func requestEnd(id: UUID) async throws
  func requestMute(id: UUID, muted: Bool) async throws
}

/// The call system of the simulator and the tests: every request is granted and answered at once, as the real one does.
@MainActor
final class FakeCallSystem: CallSystem {
  weak var handler: (any CallSystemHandler)?
  /// `start` throws `refused`, as with a telephone call running.
  var refusesStart = false
  /// What reached the system, in order, for a test to read.
  private(set) var log: [String] = []
  /// `start` waits for `releaseStart()`, as the system does while its call screen opens.
  var holdsStart = false
  private var startGate: CheckedContinuation<Void, Never>?

  func releaseStart() {
    startGate?.resume()
    startGate = nil
  }

  func start(id: UUID, name: String) async throws {
    log.append("start")
    if holdsStart { await withCheckedContinuation { startGate = $0 } }
    if refusesStart { throw CallSystemError.refused }
    handler?.systemAudioChanged(isActive: true)
  }

  func reportConnected(id: UUID) { log.append("connected") }

  func reportEnded(id: UUID, failed: Bool) {
    log.append(failed ? "ended.failed" : "ended")
    handler?.systemAudioChanged(isActive: false)
  }

  func requestEnd(id: UUID) async throws {
    log.append("end")
    handler?.systemAudioChanged(isActive: false)
    handler?.systemEnded()
  }

  func requestMute(id: UUID, muted: Bool) async throws {
    log.append(muted ? "mute" : "unmute")
    handler?.systemMuted(muted)
  }

  /// A telephone call arrives and is answered with the line held, or hands the line back.
  func hold(_ held: Bool) {
    handler?.systemAudioChanged(isActive: !held)
    handler?.systemHeld(held)
  }
}

/// The provider's callbacks arrive on CallKit's queue: they are told to the main actor as plain values, and the action is fulfilled
/// at once (the audio session is the app's job once the system activates it).
nonisolated final class CallKitProviderDelegate: NSObject, CXProviderDelegate {
  enum Event: Sendable {
    case audio(isActive: Bool)
    case ended
    case muted(Bool)
    case held(Bool)
    case reset
  }

  private let forward: @Sendable (Event) -> Void

  init(forward: @escaping @Sendable (Event) -> Void) {
    self.forward = forward
  }

  func providerDidReset(_ provider: CXProvider) {
    forward(.reset)
  }

  func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
    action.fulfill()
  }

  func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
    forward(.ended)
    action.fulfill()
  }

  func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
    forward(.muted(action.isMuted))
    action.fulfill()
  }

  func provider(_ provider: CXProvider, perform action: CXSetHeldCallAction) {
    forward(.held(action.isOnHold))
    action.fulfill()
  }

  func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
    forward(.audio(isActive: true))
  }

  func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
    forward(.audio(isActive: false))
  }
}

/// CallKit: Iris reports an outgoing call named Hermes, so the Lock Screen, the Dynamic Island, a car's Bluetooth and the headset's
/// buttons control it and a telephone call interrupts it the system's way. The call stays out of the Phone app's Recents.
@MainActor
final class CallKitSystem: CallSystem {
  weak var handler: (any CallSystemHandler)?
  private let provider: CXProvider
  private let controller = CXCallController()
  // swiftlint:disable:next weak_delegate - `CXProvider` holds its delegate weakly, this is the owner
  private var delegate: CallKitProviderDelegate?

  init() {
    let configuration = CXProviderConfiguration()
    configuration.supportsVideo = false
    configuration.maximumCallGroups = 1
    configuration.maximumCallsPerCallGroup = 1
    configuration.supportedHandleTypes = [.generic]
    configuration.includesCallsInRecents = false
    provider = CXProvider(configuration: configuration)
    let delegate = CallKitProviderDelegate { [weak self] event in
      Task { @MainActor in self?.receive(event) }
    }
    self.delegate = delegate
    provider.setDelegate(delegate, queue: nil)
  }

  private func receive(_ event: CallKitProviderDelegate.Event) {
    switch event {
    case .audio(let isActive): handler?.systemAudioChanged(isActive: isActive)
    case .ended: handler?.systemEnded()
    case .muted(let muted): handler?.systemMuted(muted)
    case .held(let held): handler?.systemHeld(held)
    case .reset: handler?.systemReset()
    }
  }

  func start(id: UUID, name: String) async throws {
    let handle = CXHandle(type: .generic, value: name)
    let action = CXStartCallAction(call: id, handle: handle)
    do {
      try await controller.request(CXTransaction(action: action))
    } catch {
      throw CallSystemError.refused
    }
    let update = CXCallUpdate()
    update.remoteHandle = handle
    update.localizedCallerName = name
    update.hasVideo = false
    update.supportsHolding = true
    update.supportsGrouping = false
    update.supportsUngrouping = false
    update.supportsDTMF = false
    provider.reportCall(with: id, updated: update)
    provider.reportOutgoingCall(with: id, startedConnectingAt: nil)
  }

  func reportConnected(id: UUID) {
    provider.reportOutgoingCall(with: id, connectedAt: nil)
  }

  func reportEnded(id: UUID, failed: Bool) {
    provider.reportCall(with: id, endedAt: nil, reason: failed ? .failed : .remoteEnded)
  }

  func requestEnd(id: UUID) async throws {
    try await controller.request(CXTransaction(action: CXEndCallAction(call: id)))
  }

  func requestMute(id: UUID, muted: Bool) async throws {
    try await controller.request(CXTransaction(action: CXSetMutedCallAction(call: id, muted: muted)))
  }
}
