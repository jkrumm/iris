import Foundation
import IrisCore

/// Topics (`docs/http-api.md` **Topics**): the topic list, the screens' lookups and the actions that file, take out, suggest and
/// manage. A filing changes the row first and rolls it back when the server refuses, like the flag actions.
extension HistoryModel {
  // MARK: Reading

  /// Reads the topics. A server without topics (503) or an unreachable one leaves the last list as it is: topics are an extra, never a reason to fail.
  func loadTopics() async {
    let server = serverKey()
    adoptTopics(of: server)
    do {
      let list = try await client.topics()
      guard server == serverKey() else { return }
      topics = TopicIndex(list.items)
    } catch is CancellationError {
      return
    } catch {
      logger.error("history topics failed: \(String(describing: error), privacy: .public)")
    }
  }

  /// The topic a row is filed in, if the list knows it.
  func topic(of memo: Memo) -> Topic? { topics.topic(of: memo) }

  /// The topic the server suggests for the row's conversation.
  func suggestion(for memo: Memo) -> Topic? { topics.suggestion(for: memo) }

  /// The topic whose screen (iPhone) or sidebar entry (Mac) is open.
  var openTopic: Topic? { topics.topic(id: filters.topic) }

  /// Opens a topic: the list holds only what is filed there. `nil` closes it.
  func open(topic id: String?) {
    guard filters.topic != id else { return }
    // The topic screen has no filter button: a quick filter, kind or state left from the sheet would narrow it where it cannot be seen.
    if id != nil { filters.resetFilters() }
    filters.setTopic(id)
  }

  // MARK: Filing

  /// Files the row's whole conversation in `topic`, replacing another one and answering a suggestion.
  func file(_ memo: Memo, in topic: Topic) async {
    guard let before = row(for: memo), before.topicId != topic.id else { return }
    var after = before
    after.topicId = topic.id
    after.suggestedTopic = nil
    place(after, force: true)
    do {
      try await client.fileMemo(id: before.id, inTopic: topic.id)
      await loadTopics()
    } catch is CancellationError {
      place(before, force: true)
    } catch {
      place(before, force: true)
      show(
        error: String(localized: "Could not file the chat", comment: "Toast when filing a chat in a topic failed"),
        cause: error)
    }
  }

  /// Takes the row's conversation out of its topic.
  func unfile(_ memo: Memo) async {
    guard let before = row(for: memo), let topicID = before.topicId else { return }
    var after = before
    after.topicId = nil
    place(after, force: true)
    do {
      try await client.unfileMemo(id: before.id, fromTopic: topicID)
      await loadTopics()
    } catch is CancellationError {
      place(before, force: true)
    } catch {
      place(before, force: true)
      show(
        error: String(
          localized: "Could not take the chat out", comment: "Toast when taking a chat out of a topic failed"),
        cause: error)
    }
  }

  /// "Zu <topic>?" answered with Yes: the conversation is filed in the suggested topic.
  func acceptSuggestion(for memo: Memo) async {
    guard let topic = suggestion(for: memo) else { return }
    await file(memo, in: topic)
  }

  /// The cross: the suggestion is turned down for good, and none comes back for this conversation.
  func dismissSuggestion(for memo: Memo) async {
    let before = row(for: memo) ?? memo
    guard let topicID = before.suggestedTopic else { return }
    var after = before
    after.suggestedTopic = nil
    place(after, force: true)
    do {
      try await client.unfileMemo(id: before.id, fromTopic: topicID)
    } catch is CancellationError {
      place(before, force: true)
    } catch {
      place(before, force: true)
      show(
        error: String(
          localized: "Could not turn the suggestion down", comment: "Toast when dismissing a topic suggestion failed"),
        cause: error)
    }
  }

  // MARK: Managing

  /// Why a name cannot be used for a new topic, or `nil`.
  func problem(creating name: String, excluding id: String? = nil) -> TopicNameProblem? {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return .empty }
    if trimmed.count > Topic.maxNameLength { return .tooLong }
    if let held = topics.topic(named: trimmed), held.id != id { return .taken }
    if id == nil, !topics.canCreate { return .full }
    return nil
  }

  /// Creates a topic; the emoji defaults to the one the name suggests. `nil` (and a toast) when the server refused.
  @discardableResult
  func createTopic(name: String, emoji: String? = nil) async -> Topic? {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    if let problem = problem(creating: trimmed) {
      showError(problem.message)
      return nil
    }
    let chosen = emoji.flatMap { TopicEmoji.isSingleEmoji($0) ? $0 : nil } ?? TopicEmoji.suggest(for: trimmed)
    do {
      let created = try await client.createTopic(CreateTopicRequest(name: trimmed, emoji: chosen))
      topics = TopicIndex(topics.topics + [created])
      return created
    } catch {
      if error is CancellationError { return nil }
      show(
        error: String(localized: "Could not create the topic", comment: "Toast when creating a topic failed"),
        cause: error)
      return nil
    }
  }

  /// Creates a topic from a chat's picker and files the chat in it. `false` when the topic could not be created.
  func createTopic(name: String, emoji: String?, filing memo: Memo) async -> Bool {
    guard let created = await createTopic(name: name, emoji: emoji) else { return false }
    await file(memo, in: created)
    return true
  }

  func rename(_ topic: Topic, to name: String) async {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed != topic.name else { return }
    if let problem = problem(creating: trimmed, excluding: topic.id) {
      showError(problem.message)
      return
    }
    await update(topic, UpdateTopicRequest(name: trimmed))
  }

  func setEmoji(_ emoji: String, of topic: Topic) async {
    guard TopicEmoji.isSingleEmoji(emoji), emoji != topic.emoji else { return }
    await update(topic, UpdateTopicRequest(emoji: emoji))
  }

  /// Puts the topics in `ids` order (the Mac sidebar's drag): each topic whose place changed gets its position as its `order`.
  func reorderTopics(_ ids: [String]) async {
    let before = topics
    let byID = Dictionary(uniqueKeysWithValues: topics.topics.map { ($0.id, $0) })
    var changed: [(Topic, Int)] = []
    var reordered: [Topic] = []
    for (position, id) in ids.enumerated() {
      guard var topic = byID[id] else { continue }
      if topic.order != position { changed.append((topic, position)) }
      topic.order = position
      reordered.append(topic)
    }
    guard !changed.isEmpty else { return }
    topics = TopicIndex(reordered)
    do {
      for (topic, position) in changed {
        _ = try await client.updateTopic(id: topic.id, request: UpdateTopicRequest(order: position))
      }
    } catch {
      topics = before
      if error is CancellationError { return }
      // Some of the moves may have landed: the server's order is the one to show.
      await loadTopics()
      show(
        error: String(localized: "Could not reorder the topics", comment: "Toast when moving a topic failed"),
        cause: error)
    }
  }

  /// Deletes a topic; its conversations are freed, none is deleted.
  func delete(_ topic: Topic) async {
    let before = topics
    if filters.topic == topic.id { open(topic: nil) }
    topics = TopicIndex(topics.topics.filter { $0.id != topic.id })
    do {
      try await client.deleteTopic(id: topic.id)
      await load()
    } catch {
      topics = before
      if error is CancellationError { return }
      show(
        error: String(localized: "Could not delete the topic", comment: "Toast when deleting a topic failed"),
        cause: error)
    }
  }

  private func update(_ topic: Topic, _ request: UpdateTopicRequest) async {
    let before = topics
    var changed = topic
    if let name = request.name { changed.name = name }
    if let emoji = request.emoji { changed.emoji = emoji }
    topics = TopicIndex(topics.topics.map { $0.id == topic.id ? changed : $0 })
    do {
      let saved = try await client.updateTopic(id: topic.id, request: request)
      topics = TopicIndex(topics.topics.map { $0.id == saved.id ? saved : $0 })
    } catch {
      topics = before
      if error is CancellationError { return }
      show(
        error: String(localized: "Could not change the topic", comment: "Toast when renaming a topic failed"),
        cause: error)
    }
  }
}

/// Why a topic name is not accepted: said in the sheet before anything is sent.
enum TopicNameProblem: Equatable {
  case empty
  case tooLong
  case taken
  case full

  var message: String {
    switch self {
    case .empty: String(localized: "Give the topic a name.", comment: "Topic name error")
    case .tooLong: String(localized: "That name is too long.", comment: "Topic name error")
    case .taken: String(localized: "A topic with this name already exists.", comment: "Topic name error")
    case .full: String(localized: "There are already 40 topics.", comment: "Topic name error")
    }
  }
}
