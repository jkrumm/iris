// swift-tools-version: 6.2
import PackageDescription

// A warning stops the build; a deprecation stays one, so a new Xcode stops no unrelated work.
let strict: [SwiftSetting] = [.treatAllWarnings(as: .error), .treatWarning("DeprecatedDeclaration", as: .warning)]

let package = Package(
  name: "IrisTelemetry",
  platforms: [.iOS(.v26), .macOS(.v26)],
  products: [
    .library(name: "IrisTelemetry", targets: ["IrisTelemetry"])
  ],
  targets: [
    .target(name: "IrisTelemetry", swiftSettings: strict),
    .testTarget(name: "IrisTelemetryTests", dependencies: ["IrisTelemetry"], swiftSettings: strict),
  ],
  swiftLanguageModes: [.v6]
)
