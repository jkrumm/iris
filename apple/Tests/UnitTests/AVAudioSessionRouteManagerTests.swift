import AVFAudio
import Foundation
import IrisCapture
import Testing

// Nonisolated: the app's unit tests default to the main actor, and the manager's `init` and `first(where:)` run off it.
nonisolated struct AVAudioSessionRouteManagerTests {
  @Test func theProductionManagerYieldsRouteChangesRightAfterConstruction() async {
    let center = NotificationCenter()
    let routes = AVAudioSessionRouteManager(notificationCenter: center)
    let first = Task { () -> RouteChange? in
      for await change in routes.routeChanges { return change }
      return nil
    }
    // The observer starts asynchronously: post until the stream has it.
    let poster = Task {
      while !Task.isCancelled {
        center.post(
          name: AVAudioSession.routeChangeNotification, object: nil,
          userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue])
        try? await Task.sleep(for: .milliseconds(20))
      }
    }
    // A stream that stays silent ends as `nil` and fails the test instead of hanging the run.
    let deadline = Task {
      try await Task.sleep(for: .seconds(30))
      first.cancel()
    }
    let change = await first.value
    poster.cancel()
    deadline.cancel()
    #expect(change?.reason == .deviceAppeared)
  }
}
