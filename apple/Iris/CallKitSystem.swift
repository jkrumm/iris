import AVFAudio
import CallKit
import Foundation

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
