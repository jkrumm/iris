import Foundation
import IrisCore
import Testing

@testable import IrisMac

@Suite("Mac registering client")
struct MacRegisteringClientTests {
  private let registration = RegisterDeviceRequest(name: "Mac", platform: .macos)
  private let request = AnswerAskRequest(option: "deploy")

  private func fake() async -> FakeAPIClient {
    let api = FakeAPIClient(deviceID: "mac", now: { AskSamples.now })
    await api.seed(AskSamples.twoOptions)
    return api
  }

  private func registers(_ api: FakeAPIClient) async -> Int {
    await api.calls.filter { if case .registerDevice = $0 { true } else { false } }.count
  }

  @Test("a forbidden answer registers the Mac as macOS and sends the answer once more")
  func forbiddenRegistersAndSendsAgain() async throws {
    let api = await fake()
    await api.enqueueFailure(.unexpectedStatus(403), for: .answerAsk)
    let ask = try await MacRegisteringClient(base: api).answerAsk(id: "ask-two", request: request)
    #expect(ask.answer?.option == "deploy")
    #expect(await api.calls.last == .answerAsk(id: "ask-two", request: request))
    #expect(await api.calls.contains(.registerDevice(registration)))
    #expect(await registers(api) == 1)
  }

  @Test("a server-coded 403 registers the same way")
  func serverForbiddenRegisters() async throws {
    let api = await fake()
    await api.enqueueFailure(
      .server(status: 403, body: ErrorBody(error: .badRequest, message: "no")), for: .answerAsk)
    let ask = try await MacRegisteringClient(base: api).answerAsk(id: "ask-two", request: request)
    #expect(ask.answer?.option == "deploy")
    #expect(await registers(api) == 1)
  }

  @Test("an answer that is not forbidden is forwarded without a registration")
  func otherErrorsPassThrough() async throws {
    let api = await fake()
    await api.enqueueFailure(.transport(.notConnectedToInternet), for: .answerAsk)
    await #expect(throws: APIError.self) {
      try await MacRegisteringClient(base: api).answerAsk(id: "ask-two", request: request)
    }
    #expect(await registers(api) == 0)
  }

  @Test("a second refusal ends the answer; it is not registered again")
  func secondRefusalThrows() async throws {
    let api = await fake()
    await api.enqueueFailure(.unexpectedStatus(403), for: .answerAsk)
    await api.enqueueFailure(.unexpectedStatus(403), for: .answerAsk)
    await #expect(throws: APIError.self) {
      try await MacRegisteringClient(base: api).answerAsk(id: "ask-two", request: request)
    }
    #expect(await registers(api) == 1)
  }

  @Test("a registration that cannot reach the server keeps the answer in the store")
  func unreachableRegistrationKeepsAnswer() async throws {
    let api = await fake()
    await api.enqueueFailure(.unexpectedStatus(403), for: .answerAsk)
    await api.enqueueFailure(.transport(.notConnectedToInternet), for: .registerDevice)
    let store = InMemoryPendingAskAnswerStore([
      PendingAskAnswer(askID: "ask-two", choice: AskChoice(option: "deploy"), createdAt: AskSamples.now)
    ])
    let pending = try #require(await store.all().first)
    let outcome = await AskAnswerDelivery.deliver(pending, api: MacRegisteringClient(base: api), store: store)
    #expect(outcome == .kept)
    #expect(await store.all().map(\.askID) == ["ask-two"])
  }

  @Test("the flush on ready sends a forbidden answer once more and settles the store")
  func flushRegistersAndSettles() async throws {
    let api = await fake()
    await api.enqueueFailure(.unexpectedStatus(403), for: .answerAsk)
    let store = InMemoryPendingAskAnswerStore([
      PendingAskAnswer(askID: "ask-two", choice: AskChoice(option: "deploy"), createdAt: AskSamples.now)
    ])
    _ = await AskAnswerDelivery.flush(api: MacRegisteringClient(base: api), store: store)
    #expect(await store.all().isEmpty)
    #expect(try await api.ask(id: "ask-two").answer?.option == "deploy")
  }
}
