import AppKit
import Foundation
import IrisCore

// The call on the Mac: the iPhone's `CallModel` with the Mac's call system, the same server and the same conversation.
//
// A take and a call never run together. Sleep ends a running call; a locked or sleeping screen keeps it, as a telephone does.

extension MacCompositionRoot {
  var call: CallModel {
    if let madeCall { return madeCall }
    let made = makeCall()
    madeCall = made
    recording.isCallRunning = { [weak made] in made?.isActive ?? false }
    callPanel = CallPanelController(model: made)
    return made
  }

  private func makeCall() -> CallModel {
    let fake = mode == .fake
    let connection = connection
    let permission = recordingPermission
    let log = log
    let api: any CallAPI
    let serverKey: () -> String?
    let makeMedia: @MainActor () -> any CallMedia
    if let fakeAPI {
      api = fakeAPI
      serverKey = { "fake" }
      makeMedia = { FakeCallMedia() }
    } else {
      let client = ReconfigurableAPIClient(credentials: connection.credentials)
      madeCallClient = client
      api = client
      serverKey = { client.serverKey }
      makeMedia = { WebRTCCallMedia() }
    }
    return CallModel(
      api: api, system: MacCallSystem(), makeMedia: makeMedia,
      isConfigured: { fake || connection.credentials != nil }, isUnreadable: { connection.isUnreadable },
      requestPermission: { await permission.request() },
      isRecording: { [weak self] in self?.recording.holdsMicrophone ?? false },
      claimAudio: { [weak self] in
        // A spoken reply would talk into the call.
        self?.windowPlayer.stop()
        return 0
      },
      openConversation: { [weak self] id, isCurrent in await self?.showCall(conversationID: id, isCurrent) },
      log: { log.event($0, $1) }, serverKey: serverKey,
      offers: fake ? InMemoryCallOfferStore() : UserDefaultsCallOfferStore())
  }

  /// The call is one entry of its conversation: the newest memo of the thread is what the window opens.
  private func showCall(conversationID: String, _ isCurrent: @MainActor () -> Bool) async {
    guard let detail = try? await api.thread(id: conversationID), let memo = detail.memos.last, isCurrent() else {
      return
    }
    show(memo.id, source: "call")
  }

  /// The connection changed: a call of another server ends there first, then the call routes follow the saved connection.
  func moveCall(to saved: ConnectionCredentials?, serverChanged: Bool) {
    let call = call
    let client = madeCallClient
    Task {
      if serverChanged { await call.end() }
      client?.reconfigure(saved)
      await call.refreshOffer()
    }
  }

  /// A new call, or one that continues `conversationID`.
  func startCall(conversationID: String? = nil) {
    let call = call
    Task { await call.start(conversationID: conversationID) }
  }

  /// The menu's and the popover's one control: a running call ends, else a new one starts.
  func toggleCall() {
    let call = call
    guard call.isActive else { return startCall() }
    Task { await call.end() }
  }

  /// A sleeping Mac has no microphone and no network, so its call ends before it does.
  func installCallTriggers(center: NotificationCenter = NSWorkspace.shared.notificationCenter) {
    // swiftlint:disable:next discarded_notification_center_observer - observes as long as the app runs, never removed
    center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let call = self?.madeCall else { return }
        Task { await call.end() }
      }
    }
  }
}
