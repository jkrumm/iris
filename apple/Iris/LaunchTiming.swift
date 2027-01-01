import Foundation
import IrisTelemetry

/// How long this process took to get where it is: `launch_ms` on `app.launch` and the one `app.first_rows` of a process.
/// Counted from the process start the kernel recorded, not from when the device log was made, so the launch itself is in it.
///
/// A figure that would not measure a launch is not sent: after a background launch nobody was waiting, and rows that show only
/// after the app left the screen or the owner went elsewhere time the owner, not the app.
final class LaunchTiming {
  static let shared = LaunchTiming()

  /// Nil where the kernel did not say: no figure is sent then, never a 0.
  private let processStart: Date?
  /// iOS may run a process ahead of the tap (prewarming); its figures count the wait too, so they say so.
  private let prewarmed: Bool
  private let now: () -> Date
  private var launchedInBackground = false
  /// The first rows have been reported, or no longer measure the launch.
  private var firstRowsSettled = false

  init(
    processStart: Date? = LaunchTiming.kernelStartTime(),
    prewarmed: Bool = ProcessInfo.processInfo.environment["ActivePrewarm"] == "1",
    now: @escaping () -> Date = { Date() }
  ) {
    self.processStart = processStart
    self.prewarmed = prewarmed
    self.now = now
  }

  /// The system started the app with nothing on screen.
  func backgroundLaunch() {
    launchedInBackground = true
  }

  /// The launch did not lead straight to the list: the first rows, whenever they show, say nothing about it.
  func skipFirstRows() {
    firstRowsSettled = true
  }

  /// What `app.launch` carries.
  var launchAttributes: [String: AttributeValue] {
    guard !launchedInBackground, let ms = milliseconds else { return [:] }
    return ["launch_ms": .int(ms), "prewarmed": .bool(prewarmed)]
  }

  /// The attributes of `app.first_rows`, once per process; nil for every later row and after a background launch.
  func firstRows(fromDisk: Bool) -> [String: AttributeValue]? {
    guard !firstRowsSettled else { return nil }
    firstRowsSettled = true
    guard !launchedInBackground, let ms = milliseconds else { return nil }
    return ["ms": .int(ms), "source": .string(fromDisk ? "disk" : "server"), "prewarmed": .bool(prewarmed)]
  }

  private var milliseconds: Int? {
    processStart.map { Int((now().timeIntervalSince($0) * 1000).rounded()) }
  }

  nonisolated static func kernelStartTime() -> Date? {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
    guard sysctl(&name, u_int(name.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
    let start = info.kp_proc.p_un.__p_starttime
    return Date(timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000)
  }
}
