// swift-tools-version: 6.2
import PackageDescription

// A warning stops the build; a deprecation stays one, so a new Xcode stops no unrelated work.
let strict: [SwiftSetting] = [.treatAllWarnings(as: .error), .treatWarning("DeprecatedDeclaration", as: .warning)]

let package = Package(
  name: "IrisCore",
  platforms: [.iOS(.v26), .macOS(.v26)],
  products: [
    .library(name: "IrisCore", targets: ["IrisCore"])
  ],
  targets: [
    // ReleaseNotes.json is a placeholder the release scripts overwrite with the history (scripts/release-notes.ts).
    .target(name: "IrisCore", resources: [.copy("Resources/ReleaseNotes.json")], swiftSettings: strict),
    .testTarget(
      name: "IrisCoreTests", dependencies: ["IrisCore"], resources: [.copy("Fixtures")], swiftSettings: strict),
  ],
  swiftLanguageModes: [.v6]
)
