import Foundation
import Testing

@testable import IrisCore

private func jsonValue(_ data: Data) throws -> JSONValue {
  try JSONDecoder().decode(JSONValue.self, from: data)
}

@Suite("Voice calls")
struct CallsTests {
  private let callID = "7f3a1c2e-5b8d-4e61-9a0f-2c4d6e8a1b3c"

  @Test("call.updated decodes to the call, its state and the line of what Hermes does")
  func decodesEvent() throws {
    let data = try #require(String(bytes: try Contracts.fixtureData("events.call-updated.activity"), encoding: .utf8))
    let event = try ServerEvent.decode(SSEEvent(event: "call.updated", data: data))
    #expect(
      event == .callUpdated(CallEvent(id: callID, state: .live, activity: "Ich schaue in den Kalender", tasks: 1)))
  }

  @Test("an ended call event carries the reason")
  func decodesEnded() throws {
    let data = try #require(String(bytes: try Contracts.fixtureData("events.call-updated.ended"), encoding: .utf8))
    let event = try ServerEvent.decode(SSEEvent(event: "call.updated", data: data))
    #expect(event == .callUpdated(CallEvent(id: callID, state: .ended, reason: .client, tasks: 0)))
  }

  @Test("capabilities: GET /v1/capabilities says whether a call is offered")
  func capabilities() async throws {
    let server = StubServer { _ in try .json(200, fixture: "capabilities.response.on") }

    #expect(try await server.makeClient().capabilities() == Capabilities(calls: true))

    let request = try #require(server.request)
    #expect(request.method == "GET" && request.url.path == "/v1/capabilities")
  }

  @Test("capabilities: the factory's address comes along when the server has one")
  func capabilitiesFactory() async throws {
    let server = StubServer { _ in try .json(200, fixture: "capabilities.response.factory") }

    #expect(
      try await server.makeClient().capabilities()
        == Capabilities(calls: false, factory: "https://factory.example.com"))
  }

  @Test("startCall: POST /v1/calls with the offer and the language, the answer comes back")
  func startCall() async throws {
    let server = StubServer { _ in try .json(201, fixture: "calls.start.response") }
    let fixture = try Contracts.fixtureData("calls.start.request")
    let body = try IrisJSON.makeDecoder().decode(StartCallRequest.self, from: fixture)

    let started = try await server.makeClient().startCall(body)

    #expect(started.call.id == callID && started.call.state == .live)
    #expect(started.answer?.hasPrefix("v=0") == true)
    #expect(started.limits == CallLimits(maxSeconds: 1800, idleSeconds: 180))
    let request = try #require(server.request)
    #expect(request.method == "POST" && request.url.path == "/v1/calls")
    #expect(try jsonValue(request.body) == jsonValue(fixture))
  }

  @Test("startCall: a running call is a 409 conflict")
  func startCallConflict() async throws {
    let server = StubServer { _ in try .json(409, fixture: "error.conflict") }
    do {
      _ = try await server.makeClient().startCall(StartCallRequest(offer: "v=0"))
      Issue.record("expected a conflict")
    } catch APIError.server(let status, let body) {
      #expect(status == 409 && body.error == .conflict)
    }
  }

  @Test("endCall: POST /v1/calls/:id/end answers the ended call")
  func endCall() async throws {
    let server = StubServer { _ in try .json(fixture: "calls.end.response") }
    let call = try await server.makeClient().endCall(id: callID)

    #expect(call.state == .ended && call.reason == .client && call.seconds == 135)
    let request = try #require(server.request)
    #expect(request.method == "POST" && request.url.path == "/v1/calls/\(callID)/end")
  }

  @Test("call: GET /v1/calls/:id answers the speech in order")
  func callDetail() async throws {
    let server = StubServer { _ in try .json(fixture: "calls.detail.response.ended") }
    let detail = try await server.makeClient().call(id: callID)

    #expect(detail.messages.map(\.role) == [.owner, .voice, .voice])
    let request = try #require(server.request)
    #expect(request.method == "GET" && request.url.path == "/v1/calls/\(callID)")
  }

  @Test("the fake runs one call at a time and says when it ends")
  func fakeOneCall() async throws {
    let fake = FakeAPIClient()
    var events = fake.events().makeAsyncIterator()

    let first = try await fake.startCall(StartCallRequest(transport: CallTransport()))
    #expect(first.call.conversationId == first.call.id && first.answer == nil)
    #expect(try await events.next() == .callUpdated(CallEvent(id: first.call.id, state: .live)))

    do {
      _ = try await fake.startCall(StartCallRequest(transport: CallTransport()))
      Issue.record("expected a conflict")
    } catch APIError.server(let status, _) {
      #expect(status == 409)
    }

    let ended = try await fake.endCall(id: first.call.id)
    #expect(ended.state == .ended && ended.reason == .client)
    #expect(try await events.next() == .callUpdated(CallEvent(id: first.call.id, state: .ended, reason: .client)))
    _ = try await fake.startCall(StartCallRequest(transport: CallTransport()))
  }
}
