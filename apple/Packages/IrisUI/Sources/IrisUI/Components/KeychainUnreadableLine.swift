import SwiftUI

/// The words of a Keychain that could not be read, for the extensions: never shown as a connection that was not set up.
public struct KeychainUnreadableLine: View {
  public init() {}

  public var body: some View {
    Text("The Keychain cannot be read.", bundle: #bundle, comment: "Connection: the saved token could not be read")
      .irisThemeFont(.footnote)
      .foregroundStyle(Theme.Status.bad)
      .accessibilityIdentifier("keychain.unreadable")
  }
}
