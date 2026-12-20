import IrisCore
import IrisUI
import SwiftUI

/// The words of the call screen and the bar.
extension CallScreenLabels {
  static var app: CallScreenLabels {
    CallScreenLabels(
      title: String(localized: "Hermes", comment: "The name of the call"),
      connecting: String(localized: "Connecting…", comment: "Call status while the line opens"),
      listening: String(localized: "Listening", comment: "Call status while nobody speaks"),
      held: String(localized: "On hold", comment: "Call status while a telephone call holds the line"),
      ending: String(localized: "Ending…", comment: "Call status while the call is being ended"),
      you: String(localized: "You", comment: "Call: the label of what the owner said last"),
      hermes: String(localized: "Hermes", comment: "Call: the label of what the voice said last"),
      mute: String(localized: "Mute", comment: "Call control"),
      unmute: String(localized: "Unmute", comment: "Call control"),
      speaker: String(localized: "Speaker", comment: "Call control: plays the voice on the loudspeaker"),
      speakerOff: String(localized: "Turn speaker off", comment: "Call control: back to the earpiece or the headset"),
      end: String(localized: "End call", comment: "Call control"),
      minimize: String(localized: "Back to the app", comment: "Call control: keeps the call running over the app"),
      openHint: String(localized: "Opens the call", comment: "Call bar hint"))
  }
}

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
