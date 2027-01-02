import SwiftUI

/// Who has the floor on a call.
public enum CallParty: Sendable, Equatable {
  case nobody
  case you
  case hermes
}

/// The last sentence of the call as text, and who said it.
public struct CallSentence: Sendable, Equatable {
  public var speaker: CallParty
  public var text: String

  public init(speaker: CallParty, text: String) {
    self.speaker = speaker
    self.text = text
  }
}

/// What the call screen and the bar show of a call. The call itself lives with the caller.
public struct CallScreenState: Sendable, Equatable {
  public enum Phase: Sendable, Equatable {
    /// The line is being opened: the system call, the offer and the answer.
    case connecting
    case live
    /// The system put the call on hold (a telephone call came in); nothing is heard or said.
    case held
    case ending
  }

  public var phase: Phase
  /// When the call went live; `nil` while it connects.
  public var start: Date?
  /// Stops the timer at this instant (the snapshot tests, a held call).
  public var frozenAt: Date?
  public var speaking: CallParty
  /// The meter of whoever is louder, newest on the right, 0...1.
  public var levels: [Float]
  /// The line of what Hermes does now ("Ich schaue in den Kalender").
  public var activity: String?
  public var sentence: CallSentence?
  /// A failure or a refusal in words.
  public var notice: String?
  public var isMuted: Bool
  public var isSpeaker: Bool

  public init(
    phase: Phase = .live, start: Date? = nil, frozenAt: Date? = nil, speaking: CallParty = .nobody,
    levels: [Float] = [], activity: String? = nil, sentence: CallSentence? = nil, notice: String? = nil,
    isMuted: Bool = false, isSpeaker: Bool = false
  ) {
    self.phase = phase
    self.start = start
    self.frozenAt = frozenAt
    self.speaking = speaking
    self.levels = levels
    self.activity = activity
    self.sentence = sentence
    self.notice = notice
    self.isMuted = isMuted
    self.isSpeaker = isSpeaker
  }
}

/// The words of the call screen and the bar, localized by the caller.
public struct CallScreenLabels: Sendable {
  public var title: String
  public var connecting: String
  public var listening: String
  public var held: String
  public var ending: String
  public var you: String
  public var hermes: String
  public var mute: String
  public var unmute: String
  public var speaker: String
  public var speakerOff: String
  public var end: String
  public var minimize: String
  public var openHint: String

  public init(
    title: String, connecting: String, listening: String, held: String, ending: String, you: String, hermes: String,
    mute: String, unmute: String, speaker: String, speakerOff: String, end: String, minimize: String, openHint: String
  ) {
    self.title = title
    self.connecting = connecting
    self.listening = listening
    self.held = held
    self.ending = ending
    self.you = you
    self.hermes = hermes
    self.mute = mute
    self.unmute = unmute
    self.speaker = speaker
    self.speakerOff = speakerOff
    self.end = end
    self.minimize = minimize
    self.openHint = openHint
  }

  /// The line under the title: who speaks, or what the line is doing.
  public func status(_ state: CallScreenState) -> String {
    switch state.phase {
    case .connecting: connecting
    case .held: held
    case .ending: ending
    case .live:
      switch state.speaking {
      case .nobody: listening
      case .you: you
      case .hermes: hermes
      }
    }
  }
}

/// The full-screen call: who speaks as a level meter, the line of what Hermes does, the last sentence as text, and Mute, Speaker
/// and End. A swipe down or the chevron keeps the call running over the app (`CallBar`).
public struct CallScreen: View {
  private let state: CallScreenState
  private let labels: CallScreenLabels
  private let onMinimize: () -> Void
  private let onToggleMute: () -> Void
  private let onToggleSpeaker: () -> Void
  private let onEnd: () -> Void

  public init(
    state: CallScreenState, labels: CallScreenLabels, onMinimize: @escaping () -> Void,
    onToggleMute: @escaping () -> Void, onToggleSpeaker: @escaping () -> Void, onEnd: @escaping () -> Void
  ) {
    self.state = state
    self.labels = labels
    self.onMinimize = onMinimize
    self.onToggleMute = onToggleMute
    self.onToggleSpeaker = onToggleSpeaker
    self.onEnd = onEnd
  }

  public var body: some View {
    VStack(spacing: 0) {
      topBar
      Spacer(minLength: Theme.Spacing.xl)
      VStack(spacing: Theme.Spacing.xl) {
        VStack(spacing: Theme.Spacing.sm) {
          Text(verbatim: labels.title)
            .themeFont(.title, weight: .semibold)
            .foregroundStyle(Theme.Ink.primary)
          timer
        }
        LevelWaveform(levels: state.levels, isActive: state.phase == .live && state.speaking != .nobody)
          .frame(height: 96)
        Text(verbatim: labels.status(state))
          .themeFont(.subheadline, weight: .medium)
          .foregroundStyle(state.speaking == .nobody ? Theme.Ink.muted : Theme.Accent.tint)
          .accessibilityIdentifier("call.status")
        details
      }
      Spacer(minLength: Theme.Spacing.xl)
      controls
        .padding(.bottom, Theme.Spacing.lg)
    }
    .padding(.horizontal, Theme.Spacing.screenMargin)
    .padding(.vertical, Theme.Spacing.hair)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Theme.Surface.background)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("call.screen")
  }

  @ViewBuilder private var timer: some View {
    if let start = state.start {
      ElapsedTimerText(start: start, frozenAt: state.frozenAt)
        .font(.system(size: 44, weight: .light))
        .foregroundStyle(Theme.Ink.secondary)
        .accessibilityIdentifier("call.timer")
    } else {
      Text(verbatim: "0:00")
        .font(.system(size: 44, weight: .light))
        .monospacedDigit()
        .foregroundStyle(Theme.Ink.faint)
        .accessibilityIdentifier("call.timer")
    }
  }

  private var topBar: some View {
    HStack {
      Button(action: onMinimize) {
        Image(systemName: "chevron.down")
          .font(.system(size: 17, weight: .semibold))
          .foregroundStyle(Theme.Ink.primary)
          .frame(width: 44, height: 44)
          .glassEffect(.regular, in: .circle)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(labels.minimize)
      .accessibilityIdentifier("call.minimize")
      Spacer()
    }
  }

  /// What Hermes does, the last sentence and a failure: three quiet lines that never move the controls.
  private var details: some View {
    VStack(spacing: Theme.Spacing.md) {
      if let activity = state.activity {
        HStack(spacing: Theme.Spacing.sm) {
          Image(systemName: "sparkles")
            .accessibilityHidden(true)
          Text(verbatim: activity)
            .lineLimit(2)
        }
        .themeFont(.footnote, weight: .medium)
        .foregroundStyle(Theme.Accent.tint)
        .multilineTextAlignment(.center)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("call.activity")
      }
      if let sentence = state.sentence {
        VStack(alignment: .leading, spacing: Theme.Spacing.hair) {
          Text(verbatim: sentence.speaker == .you ? labels.you : labels.hermes)
            .themeFont(.caption, weight: .semibold)
            .textCase(.uppercase)
            .foregroundStyle(Theme.Ink.muted)
          Text(verbatim: sentence.text)
            .themeFont(.body)
            .foregroundStyle(Theme.Ink.primary)
            .lineLimit(6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Theme.Spacing.inset)
        .background(Theme.Surface.panel, in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("call.sentence")
      }
      if let notice = state.notice {
        Text(verbatim: notice)
          .themeFont(.footnote)
          .foregroundStyle(Theme.Status.bad)
          .multilineTextAlignment(.center)
          .accessibilityIdentifier("call.notice")
      }
    }
  }

  private var controls: some View {
    HStack(spacing: Theme.Spacing.xl) {
      toggle(
        isOn: state.isMuted, onImage: "mic.slash.fill", offImage: "mic.fill",
        label: state.isMuted ? labels.unmute : labels.mute, identifier: "call.mute", action: onToggleMute)
      Button(action: onEnd) {
        Image(systemName: "phone.down.fill")
          .font(.system(size: 30, weight: .bold))
          // As the take's Stop: the status red is light in dark mode, so the glyph takes the screen colour on an opaque fill.
          .foregroundStyle(Theme.Surface.background)
          .frame(width: 76, height: 76)
          .background(Theme.Status.bad, in: .circle)
      }
      .buttonStyle(.plain)
      .disabled(state.phase == .ending)
      .accessibilityLabel(labels.end)
      .accessibilityIdentifier("call.end")
      toggle(
        isOn: state.isSpeaker, onImage: "speaker.wave.3.fill", offImage: "speaker.wave.2.fill",
        label: state.isSpeaker ? labels.speakerOff : labels.speaker, identifier: "call.speaker",
        action: onToggleSpeaker)
    }
  }

  private func toggle(
    // swiftlint:disable:previous function_parameter_count - each argument is a separate collaborator
    isOn: Bool, onImage: String, offImage: String, label: String, identifier: String, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: isOn ? onImage : offImage)
        .font(.system(size: 22, weight: .semibold))
        .foregroundStyle(isOn ? Theme.Accent.onFill : Theme.Ink.primary)
        .frame(width: 56, height: 56)
        .background {
          if isOn {
            Circle().fill(Theme.Accent.fill)
          } else {
            Circle().fill(.clear).glassEffect(.regular, in: .circle)
          }
        }
    }
    .buttonStyle(.plain)
    .accessibilityLabel(label)
    .accessibilityAddTraits(isOn ? .isSelected : [])
    .accessibilityIdentifier(identifier)
  }
}

/// The compact bar a running call continues as while the owner browses: a phone glyph, the running time, what Hermes does and an
/// End. The whole bar opens the call screen.
public struct CallBar: View {
  private let state: CallScreenState
  private let labels: CallScreenLabels
  private let onOpen: () -> Void
  private let onEnd: () -> Void

  public init(
    state: CallScreenState, labels: CallScreenLabels, onOpen: @escaping () -> Void, onEnd: @escaping () -> Void
  ) {
    self.state = state
    self.labels = labels
    self.onOpen = onOpen
    self.onEnd = onEnd
  }

  public var body: some View {
    HStack(spacing: Theme.Spacing.sm) {
      Button(action: onOpen) {
        HStack(spacing: Theme.Spacing.sm) {
          Image(systemName: state.isMuted ? "mic.slash.fill" : "phone.fill")
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(Theme.Status.good)
            .frame(width: 14)
            .accessibilityHidden(true)
          timer
            .themeFont(.subheadline, weight: .semibold)
            .foregroundStyle(Theme.Ink.primary)
          VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: labels.title)
              .themeFont(.footnote, weight: .medium)
              .foregroundStyle(Theme.Ink.secondary)
              .lineLimit(1)
            Text(verbatim: state.activity ?? labels.status(state))
              .themeFont(.caption)
              .foregroundStyle(Theme.Ink.muted)
              .lineLimit(1)
          }
          Spacer(minLength: Theme.Spacing.sm)
        }
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityHint(labels.openHint)
      .accessibilityIdentifier("call.bar.open")

      Button(action: onEnd) {
        Image(systemName: "phone.down.fill")
          .font(.system(size: 13, weight: .bold))
          .foregroundStyle(Theme.Surface.background)
          .frame(width: 34, height: 34)
          .background(Theme.Status.bad, in: .circle)
      }
      .buttonStyle(.plain)
      .disabled(state.phase == .ending)
      .accessibilityLabel(labels.end)
      .accessibilityIdentifier("call.bar.end")
    }
    .padding(.leading, Theme.Spacing.inset)
    .padding(.trailing, Theme.Spacing.sm)
    .padding(.vertical, Theme.Spacing.sm)
    .glassEffect(.regular, in: .capsule)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("call.bar")
  }

  @ViewBuilder private var timer: some View {
    if let start = state.start {
      ElapsedTimerText(start: start, frozenAt: state.frozenAt)
    } else {
      Text(verbatim: "0:00").monospacedDigit()
    }
  }
}
