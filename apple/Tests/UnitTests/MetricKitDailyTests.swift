import Testing

@testable import Iris

@Suite("MetricKit daily figures")
struct MetricKitDailyTests {
  @Test("a filled day gives every figure")
  func filled() {
    let figures = MetricKitDailyFigures(
      appVersion: "0.1.2", windowEnd: "2026-01-02T00:00:00Z",
      launch: [MetricKitBucket(start: 200, end: 300, count: 10), MetricKitBucket(start: 600, end: 700, count: 10)],
      resume: [MetricKitBucket(start: 100, end: 200, count: 4)],
      hang: [MetricKitBucket(start: 0.25, end: 0.75, count: 3)],
      scrollHitchMsPerSecond: 4.256, peakMemoryMB: 312.5, suspendedMemoryMB: 81,
      backgroundExits: ["normal": 7, "memory_pressure": 0])
    #expect(
      MetricKitRecords.daily(figures) == [
        "app.version": "0.1.2", "window.end": "2026-01-02T00:00:00Z",
        "launch.median_ms": .double(300), "launch.p95_ms": .double(690), "resume.median_ms": .double(150),
        "hang.seconds": .double(1.5), "scroll.hitch_ms_per_s": .double(4.26), "memory.peak_mb": .double(312.5),
        "memory.suspended_avg_mb": .double(81), "exit.background.normal": 7, "exit.background.memory_pressure": 0,
      ])
  }

  @Test("a day without figures names only the version and the window, and no 0")
  func empty() {
    let figures = MetricKitDailyFigures(appVersion: "0.1.2", windowEnd: "2026-01-02T00:00:00Z")
    #expect(MetricKitRecords.daily(figures) == ["app.version": "0.1.2", "window.end": "2026-01-02T00:00:00Z"])
  }

  @Test("a histogram with no sample has no median and no total")
  func emptyHistogram() {
    #expect(MetricKitBucket.percentile(0.5, of: []) == nil)
    #expect(MetricKitBucket.percentile(0.5, of: [MetricKitBucket(start: 0, end: 10, count: 0)]) == nil)
    #expect(MetricKitBucket.total(of: [MetricKitBucket(start: 0, end: 10, count: 0)]) == nil)
  }

  @Test("the median of one bucket is its middle")
  func oneBucket() {
    #expect(MetricKitBucket.percentile(0.5, of: [MetricKitBucket(start: 400, end: 500, count: 3)]) == 450)
  }
}
