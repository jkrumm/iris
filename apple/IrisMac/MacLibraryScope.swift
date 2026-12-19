import IrisCore

/// What the main window's sidebar can select. Each scope maps onto ``HistoryFilters``, the same filters the iPhone's History
/// uses, so the list, paging and event handling are the shared model's. Chats, transcripts or everything is not a sidebar entry:
/// it is the switch above the list (``HistoryFilters/scope``), which every entry but a topic narrows by.
enum MacLibraryScope: Hashable {
  /// The Agents view: the window shows the questions and pins instead of the memo list, so no filter is touched.
  case agents
  /// The main list; choosing it turns the switch back to chats.
  case chats
  case favorites
  case archive
  /// A topic (its id): the chats and transcripts filed there, in the sidebar's Topics section.
  case topic(String)

  /// The scopes with no payload, in the sidebar's order (what `allCases` was before a topic carried an id).
  static let plain: [MacLibraryScope] = [.agents, .chats, .favorites, .archive]

  /// Narrows `filters` to the scope and drops the previous scope's narrowing; the search text, the switch, the kind and the state
  /// stay (they belong to the list, not to the sidebar entry).
  func apply(to filters: inout HistoryFilters) {
    guard self != .agents else { return }
    let search = filters.searchText
    let kind = filters.kind
    let state = filters.state
    let view = filters.scope
    filters.clear()
    filters.searchText = search
    filters.scope = view
    if let kind { filters.toggleKind(kind) }
    if let state { filters.toggleState(state) }
    switch self {
    case .agents, .chats: break
    case .favorites: filters.toggle(.favorites)
    case .archive: filters.toggle(.archived)
    case .topic(let id): filters.setTopic(id)
    }
  }
}

extension HistoryFilters {
  /// The list's filter is on: a kind or a state narrows the list.
  var hasKindOrState: Bool { kind != nil || state != nil }

  /// The filter's one-click clear: the kind and the state go, the scope and the search stay.
  mutating func clearKindAndState() {
    if let kind { toggleKind(kind) }
    if let state { toggleState(state) }
  }
}
