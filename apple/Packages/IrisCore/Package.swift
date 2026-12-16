// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "IrisCore",
  platforms: [.iOS(.v26), .macOS(.v26)],
  products: [
    .library(name: "IrisCore", targets: ["IrisCore"])
  ],
  targets: [
    // ReleaseNotes.json is a placeholder the release scripts overwrite with the history (scripts/release-notes.ts).
    .target(name: "IrisCore", resources: [.copy("Resources/ReleaseNotes.json")]),
    .testTarget(name: "IrisCoreTests", dependencies: ["IrisCore"]),
  ],
  swiftLanguageModes: [.v6]
)
