import Foundation
import IrisTelemetry
import MetricKit

/// One day's performance figures of the app on this phone, read out of an `MXMetricPayload`: the `metrickit.daily` event. A
/// figure the payload does not carry stays nil or empty and is left off the record, never sent as 0.
nonisolated struct MetricKitDailyFigures: Equatable, Sendable {
  var appVersion: String
  var windowEnd: String
  /// Milliseconds.
  var launch: [MetricKitBucket] = []
  /// Milliseconds.
  var resume: [MetricKitBucket] = []
  /// Seconds.
  var hang: [MetricKitBucket] = []
  var scrollHitchMsPerSecond: Double?
  var peakMemoryMB: Double?
  var suspendedMemoryMB: Double?
  /// Exits while off screen, by reason.
  var backgroundExits: [String: Int] = [:]
}

/// One bucket of a MetricKit histogram.
nonisolated struct MetricKitBucket: Equatable, Sendable {
  var start: Double
  var end: Double
  var count: Int

  /// The value below which `fraction` of the samples lie, taking them as evenly spread inside their bucket; nil without a sample.
  static func percentile(_ fraction: Double, of buckets: [MetricKitBucket]) -> Double? {
    let filled = buckets.filter { $0.count > 0 }.sorted { $0.start < $1.start }
    let total = filled.reduce(0) { $0 + $1.count }
    guard total > 0 else { return nil }
    let rank = fraction * Double(total)
    var below = 0.0
    for bucket in filled {
      let count = Double(bucket.count)
      if below + count >= rank { return bucket.start + (bucket.end - bucket.start) * (rank - below) / count }
      below += count
    }
    return filled.last?.end
  }

  /// The samples added up, each at the middle of its bucket; nil without a sample.
  static func total(of buckets: [MetricKitBucket]) -> Double? {
    guard buckets.contains(where: { $0.count > 0 }) else { return nil }
    return buckets.reduce(0) { $0 + ($1.start + $1.end) / 2 * Double($1.count) }
  }
}

nonisolated extension MetricKitRecords {
  static func daily(_ figures: MetricKitDailyFigures) -> [String: AttributeValue] {
    var attributes: [String: AttributeValue] = [
      "app.version": .string(figures.appVersion), "window.end": .string(figures.windowEnd),
    ]
    let numbers: [String: Double?] = [
      "launch.median_ms": MetricKitBucket.percentile(0.5, of: figures.launch),
      "launch.p95_ms": MetricKitBucket.percentile(0.95, of: figures.launch),
      "resume.median_ms": MetricKitBucket.percentile(0.5, of: figures.resume),
      "hang.seconds": MetricKitBucket.total(of: figures.hang),
      "scroll.hitch_ms_per_s": figures.scrollHitchMsPerSecond,
      "memory.peak_mb": figures.peakMemoryMB,
      "memory.suspended_avg_mb": figures.suspendedMemoryMB,
    ]
    for (key, value) in numbers {
      guard let value else { continue }
      attributes[key] = .double((value * 100).rounded() / 100)
    }
    for (reason, count) in figures.backgroundExits { attributes["exit.background.\(reason)"] = .int(count) }
    return attributes
  }
}

nonisolated extension MetricKitDailyFigures {
  init(_ payload: MXMetricPayload) {
    self.init(
      appVersion: payload.latestApplicationVersion,
      windowEnd: ISO8601DateFormatter().string(from: payload.timeStampEnd))
    if let metrics = payload.applicationLaunchMetrics {
      launch = Self.buckets(metrics.histogrammedTimeToFirstDraw, in: .milliseconds)
      resume = Self.buckets(metrics.histogrammedApplicationResumeTime, in: .milliseconds)
    }
    if let metrics = payload.applicationResponsivenessMetrics {
      hang = Self.buckets(metrics.histogrammedApplicationHangTime, in: .seconds)
    }
    // MetricKit gives the ratio as milliseconds of hitching per second of scrolling.
    scrollHitchMsPerSecond = payload.animationMetrics?.scrollHitchTimeRatio.value
    if let memory = payload.memoryMetrics {
      peakMemoryMB = memory.peakMemoryUsage.converted(to: .megabytes).value
      if memory.averageSuspendedMemory.sampleCount > 0 {
        suspendedMemoryMB = memory.averageSuspendedMemory.averageMeasurement.converted(to: .megabytes).value
      }
    }
    if let exits = payload.applicationExitMetrics?.backgroundExitData {
      backgroundExits = [
        "normal": exits.cumulativeNormalAppExitCount,
        "memory_limit": exits.cumulativeMemoryResourceLimitExitCount,
        "cpu_limit": exits.cumulativeCPUResourceLimitExitCount,
        "memory_pressure": exits.cumulativeMemoryPressureExitCount,
        "bad_access": exits.cumulativeBadAccessExitCount,
        "abnormal": exits.cumulativeAbnormalExitCount,
        "illegal_instruction": exits.cumulativeIllegalInstructionExitCount,
        "watchdog": exits.cumulativeAppWatchdogExitCount,
        "locked_file": exits.cumulativeSuspendedWithLockedFileExitCount,
        "task_timeout": exits.cumulativeBackgroundTaskAssertionTimeoutExitCount,
      ].mapValues { Int($0) }
    }
  }

  private static func buckets(
    _ histogram: MXHistogram<UnitDuration>, in unit: UnitDuration
  ) -> [MetricKitBucket] {
    histogram.bucketEnumerator.compactMap { $0 as? MXHistogramBucket<UnitDuration> }.map {
      MetricKitBucket(
        start: $0.bucketStart.converted(to: unit).value, end: $0.bucketEnd.converted(to: unit).value,
        count: Int($0.bucketCount))
    }
  }
}
