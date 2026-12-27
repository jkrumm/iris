import AVFAudio
import Foundation
import IrisCapture
import Testing

struct AVAudioSessionRouteManagerTests {
  @Test func theProductionManagerYieldsRouteChangesRightAfterConstruction() async {
    let center = NotificationCenter()
    let routes = AVAudioSessionRouteManager(
      defaults: UserDefaults(suiteName: "iris.tests.\(UUID().uuidString)") ?? .standard, notificationCenter: center)
    let first = Task { await routes.routeChanges.first { _ in true } }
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
