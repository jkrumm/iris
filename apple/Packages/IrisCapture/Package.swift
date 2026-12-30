// swift-tools-version: 6.2
import PackageDescription

// A warning stops the build; a deprecation stays one, so a new Xcode stops no unrelated work.
let strict: [SwiftSetting] = [.treatAllWarnings(as: .error), .treatWarning("DeprecatedDeclaration", as: .warning)]

let package = Package(
  name: "IrisCapture",
  platforms: [.iOS(.v26), .macOS(.v26)],
  products: [
    .library(name: "IrisCapture", targets: ["IrisCapture"])
  ],
  targets: [
    // Turns the Objective-C exceptions AVAudioEngine raises (a tap format that disagrees with the hardware) into errors.
    .target(name: "IrisObjCGuard"),
    .target(name: "IrisCapture", dependencies: ["IrisObjCGuard"], swiftSettings: strict),
    .testTarget(name: "IrisCaptureTests", dependencies: ["IrisCapture", "IrisObjCGuard"], swiftSettings: strict),
  ],
  swiftLanguageModes: [.v6]
)
