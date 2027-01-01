import IrisCapture
import IrisCore
import IrisUI
import SwiftUI

/// The full take screen over the app: `TakeScreen` fed by the model, plus the discard confirmation and the microphone list.
struct TakeView: View {
  @Bindable var model: TakeModel
  @State private var confirmsDiscard = false
  /// The source the plus button chose; `attachmentSources` takes it up.
  @State private var attachmentRequest: AttachmentSource?

  var body: some View {
    TakeScreen(
      isPaused: model.isPaused, start: model.timerStart ?? Date(), frozenAt: model.timerFrozenAt,
      modeLabel: model.modeTitle, inputName: model.inputName, levels: model.levels, notice: model.screenNotice,
      preview: preview, presetChip: presetChip, tray: model.offersPictures ? model.tray : nil,
      onAttach: { attachmentRequest = $0 },
      labels: Self.labels, onMinimize: { model.showsFull = false },
      onPickInput: { Task { await model.openInputPicker() } },
      onTogglePause: { Task { await model.togglePause() } },
      onStop: { Task { await model.stop() } },
      onDiscard: { confirmsDiscard = true }
    )
    .disabled(model.isEnding)
    .attachmentSources(tray: model.tray, request: $attachmentRequest)
    .confirmationDialog(
      String(localized: "Discard this recording?", comment: "Take discard confirmation title"),
      isPresented: $confirmsDiscard, titleVisibility: .visible
    ) {
      Button(String(localized: "Discard", comment: "Discards the take"), role: .destructive) {
        Task { await model.discard() }
      }
      .accessibilityIdentifier("take.discard.confirm")
    } message: {
      Text("Nothing is sent.", comment: "Take discard confirmation message")
    }
    .sheet(isPresented: $model.showsInputPicker) {
      InputPickerSheet(model: model)
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
  }

  /// The model of the take, beside the microphone: not for a Transcribe take and not for a server without presets.
  private var presetChip: PresetChip? {
    guard model.offersPreset, let current = model.shownPreset else { return nil }
    return PresetChip(
      current: current, options: model.presetOptions, isAboveDefault: model.isPresetAboveDefault, style: .glass,
      identifier: "take.preset", onSelect: { id in Task { await model.choosePreset(id) } })
  }

  /// The live transcript, once the on-device recognizer runs for this take; nothing otherwise (an unsupported language, a model
  /// that is not installed and a failed recognizer all look the same: no preview).
  private var preview: LiveTranscriptText? {
    guard model.preview.isRunning else { return nil }
    return LiveTranscriptText(finalized: model.preview.finalized, volatile: model.preview.volatile)
  }

  private static var labels: TakeScreenLabels {
    TakeScreenLabels(
      recording: String(localized: "Recording", comment: "Take screen status"),
      paused: String(localized: "Paused", comment: "Take screen status"),
      stop: String(localized: "Stop and send", comment: "Take screen control"),
      discard: String(localized: "Discard", comment: "Take screen control"),
      pause: String(localized: "Pause", comment: "Take screen control"),
      resume: String(localized: "Resume", comment: "Take screen control"),
      microphone: String(localized: "Microphone", comment: "Take screen control"),
      minimize: String(localized: "Back to the app", comment: "Take screen control"),
      hint: String(localized: "Stop sends the take · × discards it", comment: "Take screen hint under the controls"))
  }
}

/// The microphones the take can use; picking one rolls the segment over so a file never holds two inputs.
private struct InputPickerSheet: View {
  let model: TakeModel

  var body: some View {
    NavigationStack {
      List(model.inputs, id: \.uid) { port in
        Button {
          Task { await model.pickInput(port) }
        } label: {
          HStack {
            Text(verbatim: port.name)
              .foregroundStyle(Theme.Ink.primary)
            Spacer()
            if port.name == model.inputName {
              Image(systemName: "checkmark")
                .foregroundStyle(Theme.Accent.tint)
                .accessibilityHidden(true)
            }
          }
        }
        .accessibilityIdentifier("take.input.row")
      }
      .navigationTitle(String(localized: "Microphone", comment: "Microphone picker title"))
      .navigationBarTitleDisplayMode(.inline)
    }
    .accessibilityIdentifier("take.input.list")
  }
}

/// The compact banner a running take continues as while the user browses; tapping it brings the take screen back.
struct TakeBannerView: View {
  let model: TakeModel

  var body: some View {
    TakeBanner(
      isPaused: model.isPaused, start: model.timerStart ?? Date(), frozenAt: model.timerFrozenAt,
      title: [model.modeTitle, model.inputName].compactMap { $0 }.joined(separator: " · "),
      detail: model.sendingText, stopLabel: String(localized: "Stop and send", comment: "Take banner control"),
      openHint: String(localized: "Opens the recording", comment: "Take banner hint"),
      onOpen: { model.showsFull = true }, onStop: { Task { await model.stop() } }
    )
    .padding(.horizontal, Theme.Spacing.barInset)
    .padding(.bottom, Theme.Spacing.barGap)
    .accessibilityIdentifier("take.banner")
  }
}

/// Pins the take banner (or, while a call runs, the call bar) under the navigation bar of a screen while the full screen is down. Every
/// screen of the app applies it to its content, so the banner follows the user wherever they browse (a banner over the
/// whole `TabView` would sit on top of the navigation bar's buttons).
private struct TakeBannerInset: ViewModifier {
  @Environment(TakeModel.self) private var take: TakeModel?
  @Environment(CallModel.self) private var call: CallModel?
  @Environment(ConversationRouter.self) private var router: ConversationRouter?
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  /// How long the router's line stays; UI tests stretch it with the undo toast's (`-IrisUndoSeconds 600`).
  private var announcementSeconds: Double {
    let override = UserDefaults.standard.double(forKey: "IrisUndoSeconds")
    return override > 0 ? override : 5
  }

  func body(content: Content) -> some View {
    content
      .safeAreaBar(edge: .top, spacing: 0) {
        if let announcement = router?.announcement {
          ToastBanner(message: announcement.message)
            .padding(.horizontal, Theme.Spacing.barInset)
            .accessibilityIdentifier("announcement.toast")
            .task(id: announcement.id) {
              guard (try? await Task.sleep(for: .seconds(announcementSeconds))) != nil else { return }
              router?.dismissAnnouncement(id: announcement.id)
            }
        }
        // A take and a call never run together, so at most one of the two bars shows.
        if let call, call.isActive, !call.showsFull {
          CallBarView(model: call)
            .transition(.move(edge: .top).combined(with: .opacity))
        } else if let take, take.isActive, !take.showsFull {
          TakeBannerView(model: take)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
      }
      // Not while the app is off screen: a take that ends in the background (the Live Activity's Stop, a locked phone) swaps the
      // banner without an animation. The device's 10 s scene-update watchdog hit an animated navigation-bar layout of a
      // backgrounded scene (Wave 17 D2 crash report); whether this is the trigger is still to be shown on the phone.
      // swiftlint:disable:next raw_animation - also stands still in an inactive scene, `basaltAnimation` takes no `nil`
      .animation(
        scenePhase == .active && !reduceMotion ? .snappy : nil, value: take.map { $0.isActive && !$0.showsFull }
      )
      // swiftlint:disable:next raw_animation - also stands still in an inactive scene, `basaltAnimation` takes no `nil`
      .animation(
        scenePhase == .active && !reduceMotion ? .snappy : nil, value: call.map { $0.isActive && !$0.showsFull })
  }
}

extension View {
  /// The compact take banner under this screen's navigation bar.
  func takeBanner() -> some View {
    modifier(TakeBannerInset())
  }
}
