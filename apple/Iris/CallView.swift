import IrisCore
import IrisUI
import SwiftUI

/// The full call screen over the app. A swipe down keeps the call running over the conversation.
struct CallView: View {
  let model: CallModel

  var body: some View {
    CallScreen(
      state: model.screenState, labels: .app, onMinimize: { model.showsFull = false },
      onToggleMute: { Task { await model.toggleMute() } }, onToggleSpeaker: { model.toggleSpeaker() },
      onEnd: { Task { await model.end() } }
    )
    .gesture(
      DragGesture(minimumDistance: 24).onEnded { value in
        if value.translation.height > 100, abs(value.translation.width) < value.translation.height {
          model.showsFull = false
        }
      }
    )
  }
}

/// The compact bar a running call continues as while the owner browses; tapping it brings the call screen back.
struct CallBarView: View {
  let model: CallModel

  var body: some View {
    CallBar(
      state: model.screenState, labels: .app, onOpen: { model.showsFull = true },
      onEnd: { Task { await model.end() } }
    )
    .padding(.horizontal, Theme.Spacing.barInset)
    .padding(.bottom, Theme.Spacing.barGap)
  }
}
