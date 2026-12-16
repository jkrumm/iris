// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "IrisUI",
  defaultLocalization: "en",
  platforms: [.iOS(.v26), .macOS(.v26)],
  products: [
    .library(name: "IrisUI", targets: ["IrisUI"])
  ],
  dependencies: [
    .package(path: "../IrisCore"),
    .package(url: "https://github.com/pointfreeco/swift-snapshot-testing", exact: "1.19.7"),
    .package(url: "https://github.com/gonzalezreal/textual", exact: "0.5.0"),
  ],
  targets: [
    .target(
      name: "IrisUI",
      dependencies: [.product(name: "Textual", package: "textual"), "IrisCore"],
      resources: [.process("Resources")]
    ),
    .testTarget(
      name: "IrisUITests",
      dependencies: [
        "IrisUI",
        "IrisCore",
        .product(name: "SnapshotTesting", package: "swift-snapshot-testing"),
      ],
      exclude: ["__Snapshots__"]
    ),
  ],
  swiftLanguageModes: [.v6]
)
