import IrisUI
import SwiftUI

/// Shows the What's new sheet once the launch has settled. The pause lets a link or a notification tap that started the app reach the
/// router first: a launch that opened a conversation is not calm, and the sheet waits for the next launch.
struct WhatsNewModifier: ViewModifier {
  let presenter: WhatsNewPresenter?
  let isCalm: () -> Bool

  @ViewBuilder
  func body(content: Content) -> some View {
    if let presenter {
      content.modifier(WhatsNewHost(presenter: presenter, isCalm: isCalm))
    } else {
      content
    }
  }
}

private struct WhatsNewHost: ViewModifier {
  @Bindable var presenter: WhatsNewPresenter
  let isCalm: () -> Bool

  func body(content: Content) -> some View {
    content
      .task {
        try? await Task.sleep(for: .milliseconds(1500))
        presenter.evaluate(isCalm: isCalm())
      }
      .sheet(item: $presenter.sheet) { sheet in
        WhatsNewView(sections: sheet.listSections) { presenter.dismiss() }
          .presentationDetents([.large])
      }
  }
}
