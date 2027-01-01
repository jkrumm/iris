import IrisCore
import IrisUI
import SwiftUI

/// The window "What's new", opened once after an update. Closing it, or Done, drops the sheet.
struct MacWhatsNewWindow: View {
  let presenter: WhatsNewPresenter
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    // Done closes the window; `onDisappear` drops the sheet, so the list stays while the window fades out.
    WhatsNewView(sections: presenter.sheet?.listSections ?? []) { dismiss() }
      .frame(width: Theme.Spacing.macWhatsNewWidth, height: Theme.Spacing.macWhatsNewHeight)
      .onDisappear { presenter.dismiss() }
      .accessibilityIdentifier("mac.whatsnew")
  }
}

/// Settings > General > What's new: the full history by version, in a sheet over the Settings window.
struct MacWhatsNewHistorySheet: View {
  @Environment(\.dismiss) private var dismiss
  private let releases = ReleaseNotesCatalog.bundled().map(\.release)

  var body: some View {
    VStack(spacing: 0) {
      WhatsNewHistoryView(releases: releases)
      HStack {
        Spacer()
        Button(String(localized: "Done", comment: "Closes the release history sheet")) { dismiss() }
          .keyboardShortcut(.defaultAction)
          .accessibilityIdentifier("mac.whatsnew.history.done")
      }
      .padding(Theme.Spacing.md)
    }
    .frame(width: Theme.Spacing.macWhatsNewWidth, height: Theme.Spacing.macWhatsNewHeight)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("mac.whatsnew.history")
  }
}
