#if os(iOS)
  import Foundation
  import SnapshotTesting
  import SwiftUI
  import Testing
  import UIKit

  @testable import IrisUI

  extension Tag {
    @Tag static var snapshot: Self
  }

  /// Shared by the component snapshot suites. References come from one pinned simulator (iPhone 17, iOS 27.0);
  /// record with `RECORD=1` (via xcodebuild: `TEST_RUNNER_RECORD=1`).
  enum SnapshotSupport {
    static let record: SnapshotTestingConfiguration.Record? =
      ProcessInfo.processInfo.environment["RECORD"] == "1" ? .all : nil

    private static func traits(_ style: UIUserInterfaceStyle) -> UITraitCollection {
      UITraitCollection(traitsFrom: [
        UITraitCollection(userInterfaceStyle: style),
        UITraitCollection(displayScale: 3),
        UITraitCollection(preferredContentSizeCategory: .large),
      ])
    }

    /// Asserts `view` at `width` and the height it needs, in light and dark, as `<test>.<variant>-light` and `.<variant>-dark`: for a
    /// card whose height depends on its text and the text size. Pass the `variant` when a test asserts one view more than once.
    @MainActor
    static func assertFitting<Content: View>(
      _ view: Content, width: CGFloat, variant: String? = nil,
      fileID: StaticString = #fileID, file: StaticString = #filePath, testName: String = #function,
      line: UInt = #line, column: UInt = #column
    ) {
      for (scheme, style) in [(ColorScheme.light, UIUserInterfaceStyle.light), (.dark, .dark)] {
        let framed =
          view
          .frame(width: width)
          .fixedSize(horizontal: false, vertical: true)
          .background(Theme.Surface.background)
          .environment(\.colorScheme, scheme)
        let scheme = scheme == .dark ? "dark" : "light"
        assertSnapshot(
          of: framed, as: .image(layout: .sizeThatFits, traits: traits(style)),
          named: variant.map { "\($0)-\(scheme)" } ?? scheme,
          fileID: fileID, file: file, testName: testName, line: line, column: column)
      }
    }

    /// Asserts `view` on the app background in light and dark, as `<test>.light` and `<test>.dark`.
    @MainActor
    static func assertLightAndDark<Content: View>(
      _ view: Content, width: CGFloat, height: CGFloat,
      fileID: StaticString = #fileID, file: StaticString = #filePath, testName: String = #function,
      line: UInt = #line, column: UInt = #column
    ) {
      for (scheme, style) in [(ColorScheme.light, UIUserInterfaceStyle.light), (.dark, .dark)] {
        let framed =
          view
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(Theme.Surface.background)
          .environment(\.colorScheme, scheme)
        assertSnapshot(
          of: framed, as: .image(layout: .fixed(width: width, height: height), traits: traits(style)),
          named: scheme == .dark ? "dark" : "light",
          fileID: fileID, file: file, testName: testName, line: line, column: column)
      }
    }
  }
#endif
