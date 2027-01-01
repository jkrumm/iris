import Foundation
import IrisCore
import Testing

@testable import Iris

@Suite("Call tones")
struct CallToneScheduleTests {
  private let start = Date(timeIntervalSince1970: 1_000)

  /// A schedule that heard the last word at `start`.
  private func schedule(tasks: Int) -> CallToneSchedule {
    var schedule = CallToneSchedule()
    schedule.heard(at: start)
    _ = schedule.setTasks(tasks)
    return schedule
  }

  /// The tones due in the quiet after `start`, sampled ten times a second.
  private func tones(_ schedule: inout CallToneSchedule, from: Double = 0, until: Double) -> [(Double, CallTone)] {
    stride(from: Int(from * 10), through: Int(until * 10), by: 1).compactMap { tenth in
      let second = Double(tenth) / 10
      return schedule.due(at: start.addingTimeInterval(second)).map { (second, $0) }
    }
  }

  @Test("the confirming tone after 2 s of quiet, then the quiet one from 5 s, every 4 s")
  func afterTheQuietTime() {
    var schedule = schedule(tasks: 1)
    let heard = tones(&schedule, until: 14)
    #expect(heard.map(\.0) == [2, 6, 10, 14])
    #expect(heard.map(\.1) == [.taken, .working, .working, .working])
  }

  @Test("nothing without an open request")
  func withoutARequest() {
    var schedule = schedule(tasks: 0)
    #expect(tones(&schedule, until: 30).isEmpty)
  }

  @Test("a request taken in a pause sounds only once he has been quiet, and speech starts the quiet over")
  func speechStartsOver() {
    var schedule = schedule(tasks: 1)
    #expect(tones(&schedule, until: 1.9).isEmpty)
    schedule.heard(at: start.addingTimeInterval(1.9))
    #expect(tones(&schedule, from: 2, until: 3.8).isEmpty)
    #expect(tones(&schedule, from: 3.9, until: 3.9).map(\.1) == [.taken])
    schedule.heard(at: start.addingTimeInterval(7))
    #expect(tones(&schedule, from: 7, until: 11.9).isEmpty)
    #expect(tones(&schedule, from: 12, until: 12).map(\.1) == [.working])
  }

  @Test("the result stops them and drops a confirming tone not yet due")
  func result() {
    var schedule = schedule(tasks: 1)
    let stops = schedule.setTasks(0)
    #expect(stops)
    #expect(tones(&schedule, until: 30).isEmpty)
  }

  @Test("a second request is confirmed too, a request answered beside another is not")
  func secondRequest() {
    var schedule = schedule(tasks: 1)
    _ = tones(&schedule, until: 3)
    let stopsOnSecond = schedule.setTasks(2)
    #expect(!stopsOnSecond)
    #expect(tones(&schedule, from: 3.1, until: 3.1).map(\.1) == [.taken])
    let stopsOnOne = schedule.setTasks(1)
    #expect(!stopsOnOne)
    #expect(tones(&schedule, from: 3.2, until: 6).isEmpty)
  }

  @Test("two requests taken in the same quiet are confirmed one after the other")
  func twoAtOnce() {
    var schedule = schedule(tasks: 1)
    _ = schedule.setTasks(2)
    let heard = tones(&schedule, until: 8)
    #expect(heard.map(\.0) == [2, 3, 7])
    #expect(heard.map(\.1) == [.taken, .taken, .working])
  }

  @Test("both sounds are playable WAV data, the repeat quieter")
  func waves() {
    func peak(_ tone: CallTone) -> Int16 {
      let samples = CallTonePlayer.wave(of: tone).dropFirst(44)
      let bytes = [UInt8](samples)
      return stride(from: 0, to: bytes.count - 1, by: 2)
        .map { Int16(bitPattern: UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8) }
        .max() ?? 0
    }
    #expect(peak(.working) > 0)
    #expect(peak(.working) < peak(.taken))
  }
}
