import IrisCore

/// What the main window's sidebar can select. Each scope maps onto ``HistoryFilters``, the same filters the iPhone's History
/// uses, so the list, paging and event handling are the shared model's.
enum MacLibraryScope: Hashable {
  /// The Agents view: the window shows the questions and pins instead of the memo list, so no filter is touched.
  case agents
  case chats
  case transcripts
  case all
  case favorites
  case archive
  case threads
  /// A topic (its id): the chats and transcripts filed there, in the sidebar's Topics section.
  case topic(String)

  /// The scopes with no payload, in the sidebar's order (what `allCases` was before a topic carried an id).
  static let plain: [MacLibraryScope] = [.agents, .chats, .transcripts, .all, .favorites, .archive, .threads]

  /// Narrows `filters` to the scope and drops the previous scope's narrowing; the search text, the kind and the state stay (they
  /// are the sidebar's filter, not part of the scope).
  func apply(to filters: inout HistoryFilters) {
    guard self != .agents else { return }
    let search = filters.searchText
    let kind = filters.kind
    let state = filters.state
    filters.clear()
    filters.searchText = search
    if let kind { filters.toggleKind(kind) }
    if let state { filters.toggleState(state) }
    switch self {
    case .agents, .all: break
    case .chats: filters.scope = .chats
    case .transcripts: filters.scope = .transcripts
    case .favorites: filters.toggle(.favorites)
    case .archive: filters.toggle(.archived)
    case .threads: filters.setThread(true)
    case .topic(let id): filters.setTopic(id)
    }
  }
}

extension HistoryFilters {
  /// The sidebar's filter is on: a kind or a state narrows the list.
  var hasKindOrState: Bool { kind != nil || state != nil }

  /// The sidebar's one-click clear: the kind and the state go, the scope and the search stay.
  mutating func clearKindAndState() {
    if let kind { toggleKind(kind) }
    if let state { toggleState(state) }
  }
}
