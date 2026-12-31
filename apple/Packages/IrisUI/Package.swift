// swift-tools-version: 6.2
import PackageDescription

// A warning stops the build; a deprecation stays one, so a new Xcode stops no unrelated work.
let strict: [SwiftSetting] = [.treatAllWarnings(as: .error), .treatWarning("DeprecatedDeclaration", as: .warning)]

let package = Package(
  name: "IrisUI",
  defaultLocalization: "en",
  platforms: [.iOS(.v26), .macOS(.v26)],
  products: [
    .library(name: "IrisUI", targets: ["IrisUI"])
  ],
  dependencies: [
    .package(path: "../IrisCore"),
    .package(url: "https://github.com/jkrumm/basalt-swift", revision: "e1daf626326e8d9ebeec4bb47d1f5fe7fca5126d"),
    .package(url: "https://github.com/pointfreeco/swift-snapshot-testing", exact: "1.19.7"),
    .package(url: "https://github.com/gonzalezreal/textual", exact: "0.5.0"),
  ],
  targets: [
    .target(
      name: "IrisUI",
      dependencies: [
        .product(name: "BasaltUI", package: "basalt-swift"),
        .product(name: "Textual", package: "textual"),
        "IrisCore",
      ],
      resources: [.process("Resources")],
      swiftSettings: strict
    ),
    .testTarget(
      name: "IrisUITests",
      dependencies: [
        "IrisUI",
        "IrisCore",
        .product(name: "SnapshotTesting", package: "swift-snapshot-testing"),
      ],
      exclude: ["__Snapshots__"],
      swiftSettings: strict
    ),
  ],
  swiftLanguageModes: [.v6]
)
