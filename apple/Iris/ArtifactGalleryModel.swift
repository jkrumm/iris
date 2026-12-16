import IrisCore
import Observation
import os

/// Every reply artifact, newest first, searched on the server and loaded a page at a time (`GET /v1/artifacts`).
@MainActor
@Observable
final class ArtifactGalleryModel {
  private(set) var items: [ArtifactItem] = []
  private(set) var isLoaded = false
  private(set) var loadFailed = false
  private(set) var pageFailed = false
  var query = ""

  @ObservationIgnored private let client: any APIClient
  @ObservationIgnored private let logger = Logger(subsystem: "com.jkrumm.iris", category: "artifacts")
  private var nextCursor: String?
  /// Bumped by every first page; a later page of an older one is dropped.
  @ObservationIgnored private var generation = 0

  init(client: any APIClient) {
    self.client = client
  }

  var hasMore: Bool { nextCursor != nil }

  /// The first page for the current query.
  func load() async {
    generation += 1
    let current = generation
    do {
      let page = try await client.artifacts(ListArtifactsQuery(q: trimmedQuery))
      guard current == generation else { return }
      items = page.items
      nextCursor = page.nextCursor
      loadFailed = false
      pageFailed = false
      isLoaded = true
    } catch is CancellationError {
      return
    } catch {
      guard current == generation else { return }
      logger.error("artifacts load failed: \(String(describing: error), privacy: .public)")
      items = []
      nextCursor = nil
      loadFailed = true
      isLoaded = true
    }
  }

  func loadMore() async {
    guard let cursor = nextCursor else { return }
    let current = generation
    pageFailed = false
    do {
      let page = try await client.artifacts(ListArtifactsQuery(cursor: cursor, q: trimmedQuery))
      guard current == generation, nextCursor == cursor else { return }
      items += page.items
      nextCursor = page.nextCursor
    } catch is CancellationError {
      return
    } catch {
      logger.error("artifacts page failed: \(String(describing: error), privacy: .public)")
      pageFailed = current == generation
    }
  }

  private var trimmedQuery: String? {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : String(trimmed.prefix(200))
  }
}
