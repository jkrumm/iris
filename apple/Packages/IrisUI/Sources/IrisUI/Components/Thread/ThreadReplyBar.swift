import IrisCore
import SwiftUI

/// The bottom bar of a conversation, one row. Idle: the plus, a text field for a typed reply that takes the width, and one
/// microphone. Hold it to talk (reply by voice): the control grows to the full width (the field leaves), releasing sends the
/// take, sliding up before releasing cancels it. Tap it for a recording that keeps running without a finger on the screen: it
/// ends with the send button, or the cross to discard it. Once the field holds text, a send button takes the microphone's place.
/// Both voice takes go through the same `onHoldBegan` / `onHoldEnded`: a touch starts the take at once, and a release within
/// `tapLimit` turns it into the running one. VoiceOver gets a plain toggle instead of a hold (the hint says so).
public struct ThreadReplyBar: View {
  @Binding private var text: String
  private let holdStartedAt: Date?
  private let countStartedAt: Date?
  private let isVoiceAvailable: Bool
  private let isTextEnabled: Bool
  private let onSend: () -> Void
  private let onHoldBegan: () -> Void
  private let onHoldEnded: (_ cancelled: Bool) -> Void
  private let focusRequest: Int
  private let presetChip: PresetChip?
  private let showsPresetAlways: Bool
  private let tray: AttachmentTray?
  private let onAttach: ((AttachmentSource) -> Void)?
  private let receiver: Receiver?

  @State private var began = false
  @State private var isCancelling = false
  @State private var pressStart: Date?
  @State private var lock = VoiceTakeLock()
  @FocusState private var fieldFocused: Bool
  @Environment(\.scenePhase) private var scenePhase
  /// A focus request the field could not take yet (the thread has not loaded, so the field is disabled).
  @State private var wantsFocus = false

  /// Who gets the words, on the bar's first line.
  public struct Receiver {
    /// The chat's title; `nil` for Hermes.
    public var chat: String?
    /// `nil` while there is nothing to switch to (pictures go only to Hermes).
    public var onSwitch: (() -> Void)?

    public init(chat: String?, onSwitch: (() -> Void)? = nil) {
      self.chat = chat
      self.onSwitch = onSwitch
    }
  }

  private static let cancelDistance: CGFloat = 70
  /// A touch shorter than this is a tap: the take it started keeps running, locked.
  private static let tapLimit: TimeInterval = 0.35
  private static let buttonSize: CGFloat = 56

  /// - Parameters:
  ///   - text: The draft of a typed reply. The app owns it, the bar edits it.
  ///   - holdStartedAt: When the hold began; `nil` when idle. The app owns it, the bar only shows it.
  ///   - countStartedAt: When the microphone began the take; the timer counts from here. `nil` shows the recording look without a count.
  ///   - isVoiceAvailable: `false` while the app has no capture to talk to; the voice buttons are then disabled.
  ///   - isTextEnabled: `false` while a typed reply cannot go out (the thread has not loaded); the field and send are disabled.
  ///   - focusRequest: Counts requests to focus the reply field (keyboard up); the bar focuses it as soon as it is enabled. 0 asks for nothing.
  ///   - onSend: The send button, or return in the field. The app takes the draft from its model.
  ///   - tray: The pictures of the next reply, shown as thumbnails above the bar; `nil` takes none. With `onAttach` the bar offers the
  ///     plus button; the screen presents what a source brings (`attachmentSources(tray:request:)`).
  ///   - presetChip: The model of the next reply; `nil` for a server without presets. It shows while the bar is in use (a draft, the
  ///     field in focus, a take) and always when `showsPresetAlways` is set: the conversation runs on something other than the default.
  public init(
    text: Binding<String>, holdStartedAt: Date?, countStartedAt: Date?, isVoiceAvailable: Bool,
    isTextEnabled: Bool = true,
    onSend: @escaping () -> Void, onHoldBegan: @escaping () -> Void,
    onHoldEnded: @escaping (_ cancelled: Bool) -> Void, focusRequest: Int = 0, presetChip: PresetChip? = nil,
    showsPresetAlways: Bool = false, tray: AttachmentTray? = nil, onAttach: ((AttachmentSource) -> Void)? = nil,
    receiver: Receiver? = nil
  ) {
    self.receiver = receiver
    self.tray = tray
    self.onAttach = onAttach
    _text = text
    self.holdStartedAt = holdStartedAt
    self.countStartedAt = countStartedAt
    self.isVoiceAvailable = isVoiceAvailable
    self.isTextEnabled = isTextEnabled
    self.onSend = onSend
    self.onHoldBegan = onHoldBegan
    self.onHoldEnded = onHoldEnded
    self.focusRequest = focusRequest
    self.presetChip = presetChip
    self.showsPresetAlways = showsPresetAlways
  }

  private var isRecording: Bool { holdStartedAt != nil }
  private var isLockedRecording: Bool { isRecording && lock.isLocked }
  private var hasText: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  private var hasPictures: Bool { (tray?.count ?? 0) > 0 }
  private var canAttach: Bool { tray != nil && onAttach != nil }
  /// Text takes the mic's place; a take in progress wins, so the hold control never changes its place mid-gesture.
  /// Pictures alone add the send button and keep the mic: they can go with a spoken reply too.
  private var showsSend: Bool { (hasText || hasPictures) && !isRecording }

  /// Whether the preset chip is on the bar: the conversation's preset is not the default, or the bar is in use.
  private var showsPresetChip: Bool {
    presetChip != nil && (showsPresetAlways || hasText || isRecording || fieldFocused)
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
      if let tray {
        AttachmentStrip(
          pictures: tray.pictures, preparing: tray.preparing, onRemove: { id in Task { await tray.remove(id) } }
        )
        .padding(.horizontal, Theme.Spacing.sm)
        if let notice = tray.notice {
          noticeText(notice)
            .themeFont(.footnote)
            .foregroundStyle(Theme.Status.bad)
            .padding(.horizontal, Theme.Spacing.sm)
            .accessibilityIdentifier("thread.reply.attachments.notice")
        }
      }
      if showsPresetChip, let presetChip {
        presetChip
          .padding(.horizontal, Theme.Spacing.sm)
          .transition(.opacity)
      }
      if let receiver { receiverLine(receiver) }
      GlassEffectContainer(spacing: Theme.Spacing.barGap) {
        HStack(spacing: Theme.Spacing.barGap) {
          if isLockedRecording {
            lockedBar
          } else {
            if !isRecording {
              if canAttach { attachButton }
              field
            }
            if showsSend { sendButton }
            if !(hasText && !isRecording) {
              // One view in idle and while recording (only its width changes), so the running DragGesture is never torn down.
              holdPill
            }
          }
        }
      }
    }
    .animation(.snappy, value: showsPresetChip)
    .padding(.horizontal, Theme.Spacing.barInset)
    .padding(.vertical, Theme.Spacing.sm)
    .animation(.snappy, value: isRecording)
    .animation(.snappy, value: showsSend)
    // The scene leaves the foreground (Home, the lock button, Control Center): the take goes on, a held one locked. `began` stays
    // set, so a late drag event cannot start a second take.
    .onChange(of: scenePhase) {
      guard scenePhase != .active, began || isRecording else { return }
      lock.detachHold(isRunning: isRecording)
      isCancelling = false
    }
    // A take the screen ended on its own (leaving the conversation) never reaches the gesture's `onEnded`.
    .onChange(of: focusRequest, initial: true) { if focusRequest > 0 { wantsFocus = true } }
    .task(id: wantsFocus && isTextEnabled) {
      guard wantsFocus, isTextEnabled else { return }
      // The screen is still being pushed: focus asked for during the transition is dropped by UIKit.
      try? await Task.sleep(for: .milliseconds(400))
      fieldFocused = true
      wantsFocus = false
    }
    .onChange(of: holdStartedAt) {
      lock.takeChanged(isRecording: holdStartedAt != nil)
      guard holdStartedAt == nil else { return }
      began = false
      isCancelling = false
    }
  }

  // MARK: Receiver

  /// "To <chat>" or "To Hermes"; a tap switches. Fixed while a take records: the take has its receiver already.
  private func receiverLine(_ receiver: Receiver) -> some View {
    Button {
      receiver.onSwitch?()
    } label: {
      HStack(spacing: Theme.Spacing.xs) {
        Group {
          if let chat = receiver.chat {
            Text("To \(chat)", bundle: #bundle, comment: "Who gets a reply; the argument is a chat's title")
          } else {
            Text("To Hermes", bundle: #bundle, comment: "Who gets a reply")
          }
        }
        .lineLimit(1)
        if receiver.onSwitch != nil {
          Image(systemName: "chevron.down").imageScale(.small).accessibilityHidden(true)
        }
      }
      .themeFont(.footnote, weight: .semibold)
      .foregroundStyle(Theme.Ink.secondary)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .disabled(receiver.onSwitch == nil || isRecording)
    .padding(.horizontal, Theme.Spacing.sm)
    .accessibilityIdentifier("thread.reply.receiver")
  }

  // MARK: Idle

  /// The typed reply: a glass capsule that grows to a rounded box with its lines.
  private var field: some View {
    TextField(text: $text, axis: .vertical) {
      Text("Reply", bundle: #bundle, comment: "Placeholder of the reply field in a conversation")
    }
    .lineLimit(1...5)
    .submitLabel(.send)
    .onSubmit { if hasText { onSend() } }
    .focused($fieldFocused)
    .disabled(!isTextEnabled)
    .themeFont(.callout)
    .foregroundStyle(Theme.Ink.primary)
    .padding(.horizontal, Theme.Spacing.inset)
    .padding(.vertical, Theme.Spacing.snug)
    .frame(maxWidth: .infinity, minHeight: Self.buttonSize, alignment: .leading)
    .glassEffect(.regular, in: .rect(cornerRadius: Self.buttonSize / 2))
    .accessibilityIdentifier("thread.reply.field")
  }

  private var attachButton: some View {
    AttachmentMenu(style: .glass, size: Self.buttonSize, isEnabled: isTextEnabled) { source in onAttach?(source) }
  }

  private func noticeText(_ notice: AttachmentTray.Notice) -> Text {
    switch notice {
    case .limitReached:
      Text(
        "A message carries at most 6 pictures.", bundle: #bundle,
        comment: "Notice under the reply bar when a seventh picture is added")
    case .unreadable:
      Text(
        "That picture could not be read.", bundle: #bundle,
        comment: "Notice under the reply bar when a picture cannot be decoded")
    case .notAdded:
      Text(
        "That picture could not be added.", bundle: #bundle,
        comment: "Notice under the reply bar when a picture was not taken")
    }
  }

  private var sendButton: some View {
    Button(action: onSend) {
      Image(systemName: "arrow.up")
        .font(.system(size: 20, weight: .bold))
        .frame(width: Self.buttonSize, height: Self.buttonSize)
    }
    .buttonStyle(.plain)
    .glassEffect(.regular.tint(Theme.Accent.fill).interactive(), in: .circle)
    .foregroundStyle(Theme.Accent.onFill)
    .disabled(!isTextEnabled)
    .accessibilityLabel(
      Text("Send", bundle: #bundle, comment: "VoiceOver label of the button that sends a typed reply")
    )
    .accessibilityIdentifier("thread.reply.send")
  }

  /// Hold to talk, tap to record on: the mic as an icon on a circle-sized capsule while idle; the full width with the timer and the release hint
  /// while the finger is down.
  private var holdPill: some View {
    HStack(spacing: Theme.Spacing.cozy) {
      Image(systemName: isCancelling ? "xmark" : "mic.fill")
        .font(.system(size: 22, weight: .semibold))
        .contentTransition(.symbolEffect(.replace))
      if isRecording {
        if let countStartedAt { elapsed(since: countStartedAt) }
        Text(
          isCancelling ? "Release to cancel" : "Release to send · slide up to cancel", bundle: #bundle,
          comment: "Hint while holding the talk button"
        )
        .themeFont(.footnote)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
      }
    }
    .themeFont(.callout, weight: .semibold)
    .foregroundStyle(isRecording ? Theme.Status.bad : Theme.Accent.tint)
    .frame(maxWidth: isRecording ? .infinity : Self.buttonSize, minHeight: Self.buttonSize)
    .glassEffect(
      .regular.tint(isRecording ? Theme.Status.bad.opacity(0.2) : Theme.Accent.tint.opacity(0.18)).interactive(),
      in: .capsule
    )
    .opacity(isVoiceAvailable ? 1 : 0.45)
    .contentShape(.capsule)
    .gesture(hold, isEnabled: isVoiceAvailable)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(
      isRecording
        ? Text("Stop and send", bundle: #bundle, comment: "VoiceOver label while a voice reply is recording")
        : Text("Reply by voice", bundle: #bundle, comment: "VoiceOver label of the hold-to-talk button")
    )
    // The VoiceOver action toggles (a hold is not possible with it), so the hint says what the next activation does.
    .accessibilityHint(
      isRecording
        ? Text("Double-tap to send", bundle: #bundle, comment: "VoiceOver hint of the talk button while recording")
        : Text(
          "Double-tap to start recording, double-tap again to send", bundle: #bundle,
          comment: "VoiceOver hint of the talk button while idle")
    )
    .accessibilityAddTraits(.isButton)
    .accessibilityAction {
      if !isRecording {
        lock.beginUnlocked()
        onHoldBegan()
      } else {
        onHoldEnded(false)
      }
    }
    .accessibilityIdentifier("thread.reply.voice")
  }

  // MARK: Locked recording

  /// Cross to discard, the running timer, and the send button.
  private var lockedBar: some View {
    HStack(spacing: Theme.Spacing.barGap) {
      Button {
        onHoldEnded(true)
      } label: {
        Image(systemName: "xmark")
          .font(.system(size: 20, weight: .semibold))
          .frame(width: Self.buttonSize, height: Self.buttonSize)
      }
      .buttonStyle(.plain)
      .glassEffect(.regular.interactive(), in: .circle)
      .foregroundStyle(Theme.Ink.primary)
      .accessibilityLabel(
        Text("Discard recording", bundle: #bundle, comment: "VoiceOver label of the cross of a locked recording")
      )
      .accessibilityIdentifier("thread.reply.lock.cancel")

      if canAttach { attachButton }

      HStack(spacing: Theme.Spacing.cozy) {
        Image(systemName: "mic.fill").symbolEffect(.pulse)
        if let countStartedAt { elapsed(since: countStartedAt) }
      }
      .themeFont(.callout, weight: .semibold)
      .foregroundStyle(Theme.Status.bad)
      .frame(maxWidth: .infinity, minHeight: Self.buttonSize)
      .glassEffect(.regular.tint(Theme.Status.bad.opacity(0.2)), in: .capsule)
      .accessibilityElement(children: .combine)
      .accessibilityLabel(Text("Recording", bundle: #bundle, comment: "VoiceOver label of a locked recording"))
      .accessibilityIdentifier("thread.reply.lock.timer")

      Button {
        onHoldEnded(false)
      } label: {
        Image(systemName: "arrow.up")
          .font(.system(size: 20, weight: .bold))
          .frame(width: Self.buttonSize, height: Self.buttonSize)
      }
      .buttonStyle(.plain)
      .glassEffect(.regular.tint(Theme.Accent.fill).interactive(), in: .circle)
      .foregroundStyle(Theme.Accent.onFill)
      .accessibilityLabel(
        Text("Stop and send", bundle: #bundle, comment: "VoiceOver label while a voice reply is recording")
      )
      .accessibilityIdentifier("thread.reply.lock.send")
    }
  }

  private func elapsed(since start: Date) -> some View {
    TimelineView(.periodic(from: start, by: 1)) { context in
      let seconds = max(context.date.timeIntervalSince(start), 0)
      Text(verbatim: PlayerTime.string(seconds)).monospacedDigit()
    }
  }

  private var hold: some Gesture {
    DragGesture(minimumDistance: 0)
      .onChanged { value in
        if !began {
          began = true
          pressStart = value.time
          lock.beginUnlocked()
          onHoldBegan()
        }
        isCancelling = value.translation.height < -Self.cancelDistance
      }
      .onEnded { value in
        let cancelled = value.translation.height < -Self.cancelDistance
        let isTap = !cancelled && value.time.timeIntervalSince(pressStart ?? value.time) < Self.tapLimit
        began = false
        isCancelling = false
        pressStart = nil
        // A tap: the take the touch started goes on, locked, until the send button or the cross ends it.
        guard lock.release(isTap: isTap, isRunning: isRecording) else { return }
        onHoldEnded(cancelled)
      }
  }
}
