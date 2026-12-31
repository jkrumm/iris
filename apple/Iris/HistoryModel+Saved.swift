import Foundation

/// What a list has to show, beside its rows.
enum HistoryListState: Equatable {
  /// Nothing yet: the first page is on its way.
  case loading
  /// Rows from disk; the server has not answered this run.
  case saved(at: Date)
  /// The first page failed and there is no row.
  case failed
  case ready
}

/// The rows of the last run: shown until the server's first page replaces them, and kept up to date for the next start.
extension HistoryModel {
  var listState: HistoryListState {
    guard memos.isEmpty else { return savedAt.map { .saved(at: $0) } ?? .ready }
    if isLoading || !(hasLoaded || loadFailed) { return .loading }
    return loadFailed ? .failed : .ready
  }

  /// When the rows were said, while they are saved ones and a request for newer ones failed: what the offline line shows.
  var offlineSince: Date? {
    guard loadFailed, case .saved(let at) = listState else { return nil }
    return at
  }

  /// "Offline. As of 09:21", with the day when that was not today.
  static func offlineText(since date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
    let time = date.formatted(date: .omitted, time: .shortened)
    let moment =
      calendar.isDate(date, inSameDayAs: now)
      ? time : "\(HistoryDaySection.title(of: date, now: now, calendar: calendar)), \(time)"
    return String(
      localized: "Offline. As of \(moment)", comment: "Line over saved rows while the server is not reached")
  }

  /// The saved rows for `filters`, while the server has not answered and the list holds no page: a search or a filter has none.
  func savedRows(for filters: HistoryFilters, server: String?) async -> HistorySnapshot? {
    guard !hasLoaded, loadedServer == nil, let server, let scope = filters.plainScope else { return nil }
    return await snapshots.load(scope, server: server)
  }

  /// Shows saved rows as the list of `filters`. No cursor comes with them, so nothing pages before the server's first page.
  func show(saved: HistorySnapshot, for filters: HistoryFilters) {
    guard !hasLoaded else { return }
    let rows = saved.rows.filter { !hidden.contains($0.id) }
    guard !rows.isEmpty else { return }
    // A memo created while the file was read stays.
    let arrived = items
    items = rows
    for memo in arrived { place(memo, force: true) }
    savedAt = saved.at
    countsAreSaved = true
    loadedFilters = filters
    loadedServer = saved.server
  }

  /// Hands the newest rows to the store. Runs after every change of the list; rows of a search, of a filter or of a server the
  /// connection has left are not kept.
  func keepRows() {
    guard let server = loadedServer, server == serverKey(), let loaded = loadedFilters, loaded == filters,
      let scope = loaded.plainScope
    else { return }
    let snapshot = HistorySnapshot(
      rows: Array(items.prefix(HistoryFilters.pageSize)), server: server, at: savedAt ?? loadedAt ?? Date())
    Task { [snapshots] in await snapshots.save(snapshot, scope: scope) }
  }
}
