import AVFAudio
import Foundation
@preconcurrency import WebRTC

/// The peer connection's callbacks arrive on WebRTC's own threads: this object holds no state and tells the media path's events
/// to a Sendable closure, so nothing of the main actor is touched from there.
nonisolated final class PeerObserver: NSObject, RTCPeerConnectionDelegate {
  private let report: @Sendable (CallMediaEvent) -> Void

  init(report: @escaping @Sendable (CallMediaEvent) -> Void) {
    self.report = report
  }

  func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
  func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
  func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
  func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
  func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {}
  func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
  func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {}
  func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
  func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}

  func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
    switch newState {
    case .connected: report(.connected)
    case .failed: report(.lost("failed"))
    case .closed: report(.lost("closed"))
    default: break
    }
  }
}

/// The call's audio over WebRTC (the stasel/WebRTC package, Google's libwebrtc): one audio track to the voice provider and its
/// voice back, media flowing between the phone and the provider with the server only passing the SDP. CallKit owns the audio
/// session's lifetime, so the audio unit starts and stops with its activation (`RTCAudioSession.useManualAudio`).
///
/// Verified on a device only: a call needs a microphone, the network and the voice provider.
@MainActor
final class WebRTCCallMedia: CallMedia {
  let events: AsyncStream<CallMediaEvent>
  private let continuation: AsyncStream<CallMediaEvent>.Continuation
  private let factory = RTCPeerConnectionFactory()
  private var connection: RTCPeerConnection?
  private var track: RTCAudioTrack?
  private var channel: RTCDataChannel?
  private var observer: PeerObserver?
  /// Played beside WebRTC on the same session, so no tone is part of the outgoing track.
  private let tones = CallTonePlayer()
  /// How long the offer waits for its candidates; what was gathered by then goes out.
  private let gatheringLimit: Duration = .seconds(4)

  init() {
    (events, continuation) = AsyncStream.makeStream(of: CallMediaEvent.self)
  }

  /// The Mac has no audio session: libwebrtc takes the system's default microphone and output, and its own processing module
  /// cancels the echo.
  func configureAudioSession() throws {
    #if os(iOS)
      let session = RTCAudioSession.sharedInstance()
      session.useManualAudio = true
      session.isAudioEnabled = false
      session.lockForConfiguration()
      defer { session.unlockForConfiguration() }
      do {
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP, .allowBluetoothA2DP])
      } catch {
        throw CallMediaError.audioSession(String(describing: error))
      }
    #endif
  }

  private static var microphoneConstraints: RTCMediaConstraints {
    #if os(macOS)
      // No voice-processing unit on the Mac: WebRTC's own module has to cancel what the speakers play, so ask for it by name.
      let processing = ["googEchoCancellation": "true", "googNoiseSuppression": "true", "googAutoGainControl": "true"]
    #else
      let processing: [String: String]? = nil
    #endif
    return RTCMediaConstraints(mandatoryConstraints: processing, optionalConstraints: nil)
  }

  func makeOffer() async throws -> String {
    let configuration = RTCConfiguration()
    configuration.sdpSemantics = .unifiedPlan
    configuration.continualGatheringPolicy = .gatherOnce
    let constraints = RTCMediaConstraints(
      mandatoryConstraints: nil, optionalConstraints: ["DtlsSrtpKeyAgreement": "true"])
    let observer = PeerObserver { [continuation] event in continuation.yield(event) }
    guard
      let connection = factory.peerConnection(with: configuration, constraints: constraints, delegate: observer)
    else { throw CallMediaError.offer("no peer connection") }
    self.observer = observer
    self.connection = connection

    let source = factory.audioSource(with: Self.microphoneConstraints)
    let track = factory.audioTrack(with: source, trackId: "iris-audio")
    self.track = track
    connection.add(track, streamIds: ["iris"])
    // The provider's events travel on a data channel in its own clients; the server reads them through its sideband, so this
    // one only keeps the offer the shape the provider answers.
    channel = connection.dataChannel(forLabel: "oai-events", configuration: RTCDataChannelConfiguration())

    do {
      let offer = try await connection.offer(
        for: RTCMediaConstraints(
          mandatoryConstraints: ["OfferToReceiveAudio": "true", "OfferToReceiveVideo": "false"],
          optionalConstraints: nil))
      try await connection.setLocalDescription(offer)
    } catch {
      throw CallMediaError.offer(String(describing: error))
    }
    let deadline = ContinuousClock.now.advanced(by: gatheringLimit)
    while connection.iceGatheringState != .complete, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(50))
    }
    guard let sdp = connection.localDescription?.sdp else { throw CallMediaError.offer("no local description") }
    return sdp
  }

  func apply(answer: String) async throws {
    guard let connection else { throw CallMediaError.answer("no peer connection") }
    do {
      try await connection.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: answer))
    } catch {
      throw CallMediaError.answer(String(describing: error))
    }
  }

  func setMuted(_ muted: Bool) {
    track?.isEnabled = !muted
  }

  func setSpeaker(_ on: Bool) {
    #if os(iOS)
      let session = RTCAudioSession.sharedInstance()
      session.lockForConfiguration()
      defer { session.unlockForConfiguration() }
      try? session.overrideOutputAudioPort(on ? .speaker : .none)
    #endif
  }

  func setAudioEnabled(_ enabled: Bool) {
    #if os(iOS)
      let session = RTCAudioSession.sharedInstance()
      if enabled {
        session.audioSessionDidActivate(AVAudioSession.sharedInstance())
        session.isAudioEnabled = true
      } else {
        session.isAudioEnabled = false
        session.audioSessionDidDeactivate(AVAudioSession.sharedInstance())
      }
    #endif
  }

  /// The loudness of the microphone (`media-source`) and of the voice coming in (`inbound-rtp`), from the connection's statistics.
  func sampleLevels() async -> CallLevels {
    guard let connection else { return CallLevels() }
    let report = await connection.statistics()
    var levels = CallLevels()
    for entry in report.statistics.values {
      guard let level = (entry.values["audioLevel"] as? NSNumber)?.floatValue else { continue }
      let scaled = min(level * 3, 1)
      if entry.type == "media-source" {
        levels.you = max(levels.you, scaled)
      } else {
        levels.hermes = max(levels.hermes, scaled)
      }
    }
    return levels
  }

  func play(_ tone: CallTone) -> Bool {
    tones.play(tone)
  }

  func stopTone() {
    tones.stop()
  }

  func close() {
    tones.stop()
    track?.isEnabled = false
    channel?.close()
    connection?.close()
    connection = nil
    track = nil
    channel = nil
    #if os(iOS)
      RTCAudioSession.sharedInstance().isAudioEnabled = false
    #endif
    continuation.finish()
  }
}
