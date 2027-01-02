import AppKit
import IrisUI
import SwiftUI

/// The floating call panel, in the recording panel's card: the running time, who speaks, what Hermes does, Mute and End. A
/// call that did not start or ended on its own says why until it is closed.
struct CallPanelView: View {
  let model: CallModel
  /// Told the content's size whenever it changes, so the panel follows it.
  var onResize: (CGSize) -> Void = { _ in }

  private var labels: CallScreenLabels { .app }

  var body: some View {
    let state = model.screenState
    VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
      if model.isActive {
        controls(state)
        LevelWaveform(levels: state.levels, isActive: state.phase == .live && state.speaking != .nobody)
          .frame(height: Theme.Spacing.panelLevelHeight)
          .accessibilityIdentifier("mac.call.level")
        if let activity = state.activity { working(activity) }
      } else if let failure = model.failure {
        message(failure)
      }
    }
    .padding(.horizontal, Theme.Spacing.panelHorizontal)
    .padding(.vertical, Theme.Spacing.panelVertical)
    .frame(width: Theme.Spacing.panelWidth, alignment: .leading)
    .background(Theme.Surface.elevated, in: .rect(cornerRadius: Theme.Spacing.panelRadius))
    .overlay { RoundedRectangle(cornerRadius: Theme.Spacing.panelRadius).stroke(Theme.Surface.hairline) }
    .onGeometryChange(for: CGSize.self) {
      $0.size
    } action: {
      onResize($0)
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("mac.call.panel")
  }

  private func controls(_ state: CallScreenState) -> some View {
    HStack(spacing: Theme.Spacing.panelGap) {
      VStack(alignment: .leading, spacing: 0) {
        Text(verbatim: labels.title)
          .themeFont(.subheadline, weight: .semibold)
          .foregroundStyle(Theme.Ink.primary)
        Text(verbatim: labels.status(state))
          .themeFont(.footnote)
          .foregroundStyle(state.speaking == .nobody ? Theme.Ink.muted : Theme.Accent.tint)
          .accessibilityIdentifier("mac.call.status")
      }
      .lineLimit(1)
      Spacer(minLength: 0)
      timer(state)
        .themeFont(.subheadline, weight: .medium)
        .foregroundStyle(Theme.Ink.primary)
        .fixedSize()
        .accessibilityIdentifier("mac.call.time")
      muteButton(isMuted: state.isMuted)
      endButton(isEnding: state.phase == .ending)
    }
  }

  @ViewBuilder private func timer(_ state: CallScreenState) -> some View {
    if let start = state.start {
      ElapsedTimerText(start: start, frozenAt: state.frozenAt)
    } else {
      Text(verbatim: "0:00").monospacedDigit()
    }
  }

  private func muteButton(isMuted: Bool) -> some View {
    let title = isMuted ? labels.unmute : labels.mute
    return Button {
      Task { await model.toggleMute() }
    } label: {
      Image(systemName: isMuted ? "mic.slash.fill" : "mic.fill")
        .themeFont(.footnote, weight: .semibold)
        .foregroundStyle(isMuted ? Theme.Accent.onFill : Theme.Ink.secondary)
        .frame(width: Theme.Spacing.panelButtonHeight, height: Theme.Spacing.panelButtonHeight)
        .background(isMuted ? Theme.Accent.fill : Theme.Surface.subtle, in: .circle)
        .contentShape(.circle)
    }
    .buttonStyle(.plain)
    .macTooltip(
      MacTooltip(
        title,
        isMuted
          ? String(localized: "Let Hermes hear you again", comment: "Tooltip of Unmute on the call panel")
          : String(localized: "Hermes does not hear you", comment: "Tooltip of Mute on the call panel"))
    )
    .accessibilityLabel(title)
    .accessibilityAddTraits(isMuted ? .isSelected : [])
    .accessibilityIdentifier("mac.call.mute")
  }

  private func endButton(isEnding: Bool) -> some View {
    Button {
      Task { await model.end() }
    } label: {
      Image(systemName: "phone.down.fill")
        .themeFont(.footnote)
        .foregroundStyle(Theme.Accent.onFill)
        .frame(width: Theme.Spacing.panelStopSize, height: Theme.Spacing.panelStopSize)
        .background(Theme.Status.bad, in: .circle)
        .contentShape(.circle)
    }
    .buttonStyle(.plain)
    .disabled(isEnding)
    .macTooltip(
      MacTooltip(
        labels.end, String(localized: "Hang up", comment: "Tooltip of End call on the call panel"),
        shortcut: MacCommand.callHermes.key?.symbol)
    )
    .accessibilityLabel(labels.end)
    .accessibilityIdentifier("mac.call.end")
  }

  private func working(_ activity: String) -> some View {
    HStack(spacing: Theme.Spacing.sm) {
      Image(systemName: "sparkles").accessibilityHidden(true)
      Text(verbatim: activity).lineLimit(2)
    }
    .themeFont(.footnote, weight: .medium)
    .foregroundStyle(Theme.Accent.tint)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("mac.call.activity")
  }

  private func message(_ failure: String) -> some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.md) {
      Text(verbatim: failure)
        .themeFont(.subheadline)
        .foregroundStyle(Theme.Ink.primary)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("mac.call.message")
      HStack {
        Spacer()
        if failure == CallWords.microphone {
          Button(String(localized: "Open Settings", comment: "Opens the Microphone privacy settings")) {
            RecordingPanelView.openMicrophoneSettings()
          }
          .macTooltip(
            MacTooltip(
              String(localized: "Open Settings", comment: "Opens the Microphone privacy settings"),
              String(
                localized: "Open the Microphone privacy settings in System Settings",
                comment: "Tooltip of Open Settings in the recording panel"))
          )
          .accessibilityIdentifier("mac.call.open-settings")
        }
        Button(String(localized: "Close", comment: "Closes the recording panel's message")) { model.failure = nil }
          .macTooltip(
            MacTooltip(
              String(localized: "Close", comment: "Closes the recording panel's message"),
              String(localized: "Close this message", comment: "Tooltip of Close on a recording panel message"))
          )
          .accessibilityIdentifier("mac.call.close")
      }
    }
  }
}
