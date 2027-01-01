import Foundation
import Testing

@testable import Iris

@MainActor
@Suite("Launch timing")
struct LaunchTimingTests {
  private let start = Date(timeIntervalSince1970: 1_000)

  private func timing(after seconds: Double = 0.42) -> LaunchTiming {
    let start = start
    return LaunchTiming(processStart: start, prewarmed: false, now: { start.addingTimeInterval(seconds) })
  }

  @Test("the first row reports once, counted from the process start")
  func once() {
    let timing = timing()
    #expect(timing.firstRows(fromDisk: true) == ["ms": 420, "source": "disk", "prewarmed": false])
    #expect(timing.firstRows(fromDisk: false) == nil)
    #expect(timing.launchAttributes == ["launch_ms": 420, "prewarmed": false])
  }

  @Test("nothing after a background launch")
  func background() {
    let timing = timing()
    timing.backgroundLaunch()
    #expect(timing.firstRows(fromDisk: false) == nil)
    #expect(timing.launchAttributes.isEmpty)
  }

  @Test("rows the owner reached later are not a launch figure, the launch itself still is")
  func skipped() {
    let timing = timing(after: 60)
    timing.skipFirstRows()
    #expect(timing.firstRows(fromDisk: false) == nil)
    #expect(timing.launchAttributes["launch_ms"] == 60_000)
  }

  @Test("without the process start there is no figure")
  func unreadable() {
    let timing = LaunchTiming(processStart: nil, prewarmed: false, now: { Date() })
    #expect(timing.firstRows(fromDisk: false) == nil)
    #expect(timing.launchAttributes.isEmpty)
  }

  /// The tests run inside the launched app: a launch on screen must not have been taken for a background one.
  @Test("the app under test has a launch figure")
  func hostLaunch() {
    #expect(LaunchTiming.shared.launchAttributes["launch_ms"] != nil)
  }

  @Test("the kernel's start time of this process is in the past")
  func kernel() throws {
    let started = try #require(LaunchTiming.kernelStartTime())
    #expect(started < Date())
  }
}
