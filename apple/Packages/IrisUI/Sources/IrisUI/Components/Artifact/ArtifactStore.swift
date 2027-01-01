import Foundation
import Observation
import SwiftUI

/// The files of a conversation's artifacts (a show spec's JSON, a document): each one fetched once through the app's
/// ``ReplyAssetLoader`` (the authenticated, disk-cached media path; the web view never loads anything itself), in flight at most
/// once, and kept for the life of the store. A failure is remembered: ``load(_:)`` leaves it, only ``retry(_:)`` fetches again.
@MainActor
@Observable
public final class ArtifactStore {
  public enum Phase: Equatable {
    case loading
    case loaded(Data)
    case failed
  }

  private var files: [ReplyAssetRef: Data] = [:]
  private var failed: Set<ReplyAssetRef> = []
  @ObservationIgnored private var inFlight: [ReplyAssetRef: Task<Void, Never>] = [:]
  @ObservationIgnored private let loader: any ReplyAssetLoader

  public init(loader: any ReplyAssetLoader) {
    self.loader = loader
  }

  public func phase(for ref: ReplyAssetRef) -> Phase {
    if let data = files[ref] { return .loaded(data) }
    return failed.contains(ref) ? .failed : .loading
  }

  /// A file the store already holds (snapshot runs, previews).
  public func seed(_ data: Data, for ref: ReplyAssetRef) {
    files[ref] = data
    failed.remove(ref)
  }

  /// Loads `ref` unless it is loaded, loading or failed. A load is shared: a caller that goes away does not cancel it for others.
  public func load(_ ref: ReplyAssetRef) async {
    guard files[ref] == nil, !failed.contains(ref) else { return }
    let task = inFlight[ref] ?? start(ref)
    await task.value
  }

  /// Fetches `ref` again, also when a file is held (a page that refused it asks again). A held file stays while the fetch runs and
  /// when it fails: a retry never drops the only copy.
  public func retry(_ ref: ReplyAssetRef) async {
    failed.remove(ref)
    let task = inFlight[ref] ?? start(ref)
    await task.value
  }

  private func start(_ ref: ReplyAssetRef) -> Task<Void, Never> {
    let loader = loader
    let task = Task { [weak self] in
      let data = try? await loader.data(for: ref)
      self?.finish(ref, data: data)
    }
    inFlight[ref] = task
    return task
  }

  private func finish(_ ref: ReplyAssetRef, data: Data?) {
    inFlight[ref] = nil
    if let data { files[ref] = data } else if files[ref] == nil { failed.insert(ref) }
  }
}

extension EnvironmentValues {
  /// The artifact files of the conversation being shown; `nil` shows every artifact fence as code.
  @Entry public var artifactStore: ArtifactStore?
  /// Opens an artifact's viewer (the Mac opens a window); `nil` presents it over the screen.
  @Entry public var openArtifact: OpenArtifactAction?
}

/// What `\.openArtifact` holds: called like a function, `openArtifact(request)`.
public struct OpenArtifactAction {
  private let handler: @MainActor (ArtifactViewerRequest) -> Void

  public init(_ handler: @escaping @MainActor (ArtifactViewerRequest) -> Void) {
    self.handler = handler
  }

  @MainActor public func callAsFunction(_ request: ArtifactViewerRequest) {
    handler(request)
  }
}
