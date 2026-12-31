import IrisCore

/// Whether a take started now continues the conversation on screen. A Hermes take started while a conversation with a known
/// thread is on top is its reply; everywhere else (History, Stats, Settings, a conversation whose thread is not known yet,
/// Transcribe, which only a transcript's own Continue recording binds, through `TakeModel.start(mode:threadID:)`, a
/// conversation the app restored at its start and nobody has touched) it is a new memo.
nonisolated enum TakeThreadBinding {
  static func threadID(for mode: MemoMode, presence: ConversationPresence.Current?) -> String? {
    guard mode == .hermes, let presence, !presence.isUntouched else { return nil }
    return presence.threadID
  }
}
