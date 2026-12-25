import Foundation

/// The production `APIClient`: plain `URLSession` over the Iris HTTP API. The base URL and the device's
/// bearer token are injected; the token is only ever placed in the `Authorization` header.
public struct URLSessionAPIClient: APIClient {
  private static let maxErrorBodyBytes = 64 * 1024
  /// How long a read the server answers at once (memos, threads, topics, presets, asks, pins) may go without a byte. The session's
  /// own 60 s left a screen blank for that long when the connection was dead.
  static let readTimeout: TimeInterval = 15

  private let baseURL: URL
  private let bearerToken: String
  private let session: URLSession
  private let silenceLimit: Duration
  private let clock: any Clock<Duration>

  /// - Parameter silenceLimit: How long the event stream may say nothing before it is given up; the server sends a keepalive
  ///   every 15 s.
  public init(
    baseURL: URL, bearerToken: String, session: URLSession = URLSession(configuration: .ephemeral),
    silenceLimit: Duration = .seconds(25), clock: any Clock<Duration> = ContinuousClock()
  ) {
    self.baseURL = baseURL
    self.bearerToken = bearerToken
    self.session = session
    self.silenceLimit = silenceLimit
    self.clock = clock
  }

  // MARK: APIClient

  public func health() async throws -> Health {
    try await decode(Health.self, from: makeRequest("GET", ["health"], authorized: false))
  }

  public func whoami() async throws -> Whoami {
    try await decode(Whoami.self, from: makeRequest("GET", ["v1", "whoami"]))
  }

  public func createMemo(_ body: CreateMemoRequest) async throws -> Memo {
    try await decode(Memo.self, from: makeJSONRequest("POST", ["v1", "memos"], body: body))
  }

  public func createTextMemo(_ body: CreateTextMemoRequest) async throws -> Memo {
    try await decode(Memo.self, from: makeJSONRequest("POST", ["v1", "memos", "text"], body: body))
  }

  public func uploadSegment(memoID: String, index: Int, data: Data) async throws {
    var request = try makeRequest("PUT", ["v1", "memos", memoID, "segments", String(index)])
    request.setValue("audio/mp4", forHTTPHeaderField: "Content-Type")
    _ = try await perform { try await session.upload(for: request, from: data) }
  }

  public func uploadImage(data: Data, contentType: String) async throws -> UploadedImage {
    var request = try makeRequest("POST", ["v1", "uploads"])
    request.setValue(contentType, forHTTPHeaderField: "Content-Type")
    let (body, _) = try await perform { try await session.upload(for: request, from: data) }
    return try decode(UploadedImage.self, from: body)
  }

  public func completeMemo(id: String, request body: CompleteMemoRequest) async throws -> Memo {
    try await decode(Memo.self, from: makeJSONRequest("POST", ["v1", "memos", id, "complete"], body: body))
  }

  public func retryMemo(id: String, request body: RetryMemoRequest) async throws -> Memo {
    try await decode(Memo.self, from: makeJSONRequest("POST", ["v1", "memos", id, "retry"], body: body))
  }

  public func setFlags(id: String, done: Bool?, favorite: Bool?, archived: Bool?, scope: MemoScope) async throws -> Memo
  {
    let body = SetFlagsRequest(done: done, favorite: favorite, archived: archived)
    return try await decode(
      Memo.self, from: makeJSONRequest("PATCH", ["v1", "memos", id], query: scope.queryItems, body: body))
  }

  public func deleteMemo(id: String, scope: MemoScope) async throws -> Memo {
    try await decode(Memo.self, from: makeRequest("DELETE", ["v1", "memos", id], query: scope.queryItems))
  }

  public func restoreMemo(id: String, scope: MemoScope) async throws -> Memo {
    try await decode(
      Memo.self, from: makeRequest("POST", ["v1", "memos", id, "restore"], query: scope.queryItems))
  }

  public func listMemos(_ query: ListMemosQuery) async throws -> MemoPage {
    try await decode(MemoPage.self, from: makeRead(["v1", "memos"], query: query.queryItems))
  }

  public func memo(id: String) async throws -> MemoDetail {
    try await decode(MemoDetail.self, from: makeRead(["v1", "memos", id]))
  }

  public func listThreads(_ query: ListThreadsQuery) async throws -> ThreadPage {
    try await decode(ThreadPage.self, from: makeRead(["v1", "threads"], query: query.queryItems))
  }

  public func thread(id: String) async throws -> ThreadDetail {
    try await decode(ThreadDetail.self, from: makeRead(["v1", "threads", id]))
  }

  public func markThreadRead(id: String) async throws -> MemoThread {
    try await decode(MemoThread.self, from: makeRequest("POST", ["v1", "threads", id, "read"]))
  }

  public func result(id: String, query: MemoResultQuery) async throws -> MemoResult {
    var request = try makeRequest("GET", ["v1", "memos", id, "result"], query: query.queryItems)
    // The server holds the request for up to `wait` seconds; the idle timeout must outlast that.
    request.timeoutInterval = (query.wait ?? 0) + 30
    let (data, status) = try await perform { try await session.data(for: request) }
    let memo = try decode(Memo.self, from: data)
    return status == 202 ? .pending(memo) : .ready(memo)
  }

  public func registerDevice(_ body: RegisterDeviceRequest) async throws -> RegisterDeviceResponse {
    try await decode(
      RegisterDeviceResponse.self, from: makeJSONRequest("POST", ["v1", "devices", "register"], body: body))
  }

  public func setPresence(_ body: PresenceRequest) async throws {
    let request = try makeJSONRequest("PUT", ["v1", "devices", "presence"], body: body)
    _ = try await perform { try await session.data(for: request) }
  }

  public func setActivityToken(memoID: String, request body: ActivityTokenRequest) async throws {
    let request = try makeJSONRequest("PUT", ["v1", "memos", memoID, "activity-token"], body: body)
    _ = try await perform { try await session.data(for: request) }
  }

  public func stats(_ query: StatsQuery) async throws -> Stats {
    try await decode(Stats.self, from: makeRequest("GET", ["v1", "stats"], query: query.queryItems))
  }

  public func asks(_ query: ListAsksQuery) async throws -> AskList {
    try await decode(AskList.self, from: makeRead(["v1", "asks"], query: query.queryItems))
  }

  public func ask(id: String) async throws -> Ask {
    try await decode(Ask.self, from: makeRead(["v1", "asks", id]))
  }

  public func answerAsk(id: String, request body: AnswerAskRequest) async throws -> Ask {
    try await decode(Ask.self, from: makeJSONRequest("POST", ["v1", "asks", id, "answer"], body: body))
  }

  public func pins() async throws -> PinList {
    try await decode(PinList.self, from: makeRead(["v1", "pins"]))
  }

  public func presets() async throws -> PresetList {
    try await decode(PresetList.self, from: makeRead(["v1", "presets"]))
  }

  public func pin(key: String) async throws -> Pin {
    try await decode(Pin.self, from: makeRead(["v1", "pins", key]))
  }

  public func artifacts(_ query: ListArtifactsQuery) async throws -> ArtifactList {
    try await decode(ArtifactList.self, from: makeRequest("GET", ["v1", "artifacts"], query: query.queryItems))
  }

  public func topics() async throws -> TopicList {
    try await decode(TopicList.self, from: makeRead(["v1", "topics"]))
  }

  public func createTopic(_ body: CreateTopicRequest) async throws -> Topic {
    try await decode(Topic.self, from: makeJSONRequest("POST", ["v1", "topics"], body: body))
  }

  public func updateTopic(id: String, request body: UpdateTopicRequest) async throws -> Topic {
    try await decode(Topic.self, from: makeJSONRequest("PATCH", ["v1", "topics", id], body: body))
  }

  public func deleteTopic(id: String) async throws {
    let request = try makeRequest("DELETE", ["v1", "topics", id])
    _ = try await perform { try await session.data(for: request) }
  }

  public func fileMemo(id: String, inTopic topicID: String) async throws {
    let request = try makeRequest("PUT", ["v1", "topics", topicID, "items", id])
    _ = try await perform { try await session.data(for: request) }
  }

  public func unfileMemo(id: String, fromTopic topicID: String) async throws {
    let request = try makeRequest("DELETE", ["v1", "topics", topicID, "items", id])
    _ = try await perform { try await session.data(for: request) }
  }

  public func events() -> AsyncThrowingStream<ServerEvent, any Error> {
    let session = session
    let request: URLRequest
    do {
      request = try makeRequest("GET", ["v1", "events"], accept: "text/event-stream")
    } catch {
      return AsyncThrowingStream { $0.finish(throwing: error) }
    }
    let (limit, clock) = (silenceLimit, clock)
    return AsyncThrowingStream { continuation in
      let task = Task {
        do {
          try await withSilenceLimit(limit, clock: clock) { touch in
            try await Self.stream(request, on: session, into: continuation, touch: touch)
          }
          continuation.finish()
        } catch {
          continuation.finish(throwing: Self.isCancellation(error) ? nil : Self.mapped(error))
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  // MARK: Plumbing

  private func makeRequest(
    _ method: String,
    _ components: [String],
    query: [URLQueryItem] = [],
    authorized: Bool = true,
    accept: String = "application/json"
  ) throws -> URLRequest {
    var url = components.reduce(baseURL) { $0.appending(component: $1) }
    if !query.isEmpty { url.append(queryItems: query) }
    var request = URLRequest(url: url)
    request.httpMethod = method
    request.setValue(accept, forHTTPHeaderField: "Accept")
    if authorized { request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization") }
    return request
  }

  /// A GET that never waits on the server: it gives up after ``readTimeout``.
  private func makeRead(_ components: [String], query: [URLQueryItem] = []) throws -> URLRequest {
    var request = try makeRequest("GET", components, query: query)
    request.timeoutInterval = Self.readTimeout
    return request
  }

  private func makeJSONRequest(
    _ method: String, _ components: [String], query: [URLQueryItem] = [], body: some Encodable
  ) throws -> URLRequest {
    var request = try makeRequest(method, components, query: query)
    request.httpBody = try IrisJSON.makeEncoder().encode(body)
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    return request
  }

  private func decode<Response: Decodable>(_ type: Response.Type, from request: URLRequest) async throws -> Response {
    let (data, _) = try await perform { try await session.data(for: request) }
    return try decode(type, from: data)
  }

  private func decode<Response: Decodable>(_ type: Response.Type, from data: Data) throws -> Response {
    do {
      return try IrisJSON.makeDecoder().decode(type, from: data)
    } catch {
      throw APIError.decoding(String(describing: error))
    }
  }

  /// Runs one transfer and maps every failure to `APIError`. Returns the body and status of a 2xx answer.
  private func perform(_ transfer: () async throws -> (Data, URLResponse)) async throws -> (Data, Int) {
    let data: Data
    let response: URLResponse
    do {
      (data, response) = try await transfer()
    } catch {
      throw Self.isCancellation(error) ? CancellationError() : Self.mapped(error)
    }
    guard let http = response as? HTTPURLResponse else { throw APIError.transport(.badServerResponse) }
    guard (200..<300).contains(http.statusCode) else { throw APIError.from(status: http.statusCode, body: data) }
    return (data, http.statusCode)
  }

  private static func stream(
    _ request: URLRequest,
    on session: URLSession,
    into continuation: AsyncThrowingStream<ServerEvent, any Error>.Continuation,
    touch: @Sendable () -> Void
  ) async throws {
    let (bytes, response) = try await session.bytes(for: request)
    touch()
    guard let http = response as? HTTPURLResponse else { throw APIError.transport(.badServerResponse) }
    guard (200..<300).contains(http.statusCode) else {
      var body = Data()
      for try await byte in bytes {
        guard body.count < maxErrorBodyBytes else { break }
        body.append(byte)
      }
      throw APIError.from(status: http.statusCode, body: body)
    }
    var parser = SSEParser()
    for try await byte in bytes {
      touch()
      for sse in parser.feed(CollectionOfOne(byte)) {
        if let event = ServerEvent.decodeSkippingMalformed(sse) { continuation.yield(event) }
      }
    }
  }

  private static func isCancellation(_ error: any Error) -> Bool {
    error is CancellationError || (error as? URLError)?.code == .cancelled
  }

  private static func mapped(_ error: any Error) -> any Error {
    if let apiError = error as? APIError { return apiError }
    if let urlError = error as? URLError { return APIError.transport(urlError.code) }
    return APIError.transport(.unknown)
  }
}

// MARK: CallAPI

extension URLSessionAPIClient: CallAPI {
  public func capabilities() async throws -> Capabilities {
    try await decode(Capabilities.self, from: makeRequest("GET", ["v1", "capabilities"]))
  }

  public func startCall(_ request: StartCallRequest) async throws -> StartCallResponse {
    try await decode(StartCallResponse.self, from: makeJSONRequest("POST", ["v1", "calls"], body: request))
  }

  public func endCall(id: String) async throws -> VoiceCall {
    try await decode(VoiceCall.self, from: makeRequest("POST", ["v1", "calls", id, "end"]))
  }

  public func call(id: String) async throws -> CallDetail {
    try await decode(CallDetail.self, from: makeRequest("GET", ["v1", "calls", id]))
  }
}
