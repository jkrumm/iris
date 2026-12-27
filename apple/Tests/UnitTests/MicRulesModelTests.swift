import IrisCapture
import Testing

@testable import Iris

/// Holds the next `currentRoute()` call until released, so a test can make one pick resume after a newer one.
private actor RouteGate {
  private var held: CheckedContinuation<Void, Never>?
  private var armed = false

  var isHeld: Bool { held != nil }

  func arm() { armed = true }

  func pass() async {
    guard armed else { return }
    armed = false
    await withCheckedContinuation { held = $0 }
  }

  func release() {
    held?.resume()
    held = nil
  }
}

/// Holds the next `currentRoute()` after it has read the route, so a released caller still answers with what it saw.
private struct LateRoutes: RouteManager {
  let inner: FakeRouteManager
  let gate: RouteGate

  var routeChanges: AsyncStream<RouteChange> { inner.routeChanges }
  func currentRoute() async -> RouteSnapshot {
    let route = await inner.currentRoute()
    await gate.pass()
    return route
  }
  func setPreferredInput(uid: String?) async throws { try await inner.setPreferredInput(uid: uid) }
  func rules() async -> [String: String] { await inner.rules() }
  func setRule(fingerprint: String, preferredPortUID: String?) async {
    await inner.setRule(fingerprint: fingerprint, preferredPortUID: preferredPortUID)
  }
}

private struct GatedRoutes: RouteManager {
  let inner: FakeRouteManager
  let gate: RouteGate

  var routeChanges: AsyncStream<RouteChange> { inner.routeChanges }
  func currentRoute() async -> RouteSnapshot {
    await gate.pass()
    return await inner.currentRoute()
  }
  func setPreferredInput(uid: String?) async throws { try await inner.setPreferredInput(uid: uid) }
  func rules() async -> [String: String] { await inner.rules() }
  func setRule(fingerprint: String, preferredPortUID: String?) async {
    await inner.setRule(fingerprint: fingerprint, preferredPortUID: preferredPortUID)
  }
}

@MainActor
@Suite("MicRulesModel")
struct MicRulesModelTests {
  private func makeModel(outputs: [String] = ["car"], names: [String] = ["Car"]) async -> (
    MicRulesModel, FakeRouteManager
  ) {
    let routes = FakeRouteManager(outputUIDs: outputs, outputNames: names)
    let model = MicRulesModel(routes: routes)
    await model.load()
    return (model, routes)
  }

  @Test("the choices are Automatic and every input of the active route")
  func choices() async {
    let (model, _) = await makeModel()
    #expect(model.choices.map(\.id) == [nil, FakeRouteManager.builtInMic.uid, FakeRouteManager.headsetMic.uid])
    #expect(model.choices.first?.title == "Automatic")
    #expect(model.routeTitle == "Car")
    #expect(model.selection == nil)
  }

  @Test("picking an input stores the rule for the route's fingerprint, and Automatic removes it")
  func pickAndClear() async {
    let (model, routes) = await makeModel(outputs: ["car", "speaker"], names: ["Car", "Speaker"])
    await model.pick(FakeRouteManager.builtInMic.uid)
    #expect(await routes.rules() == ["car+speaker": FakeRouteManager.builtInMic.uid])
    #expect(model.selection == FakeRouteManager.builtInMic.uid)
    #expect(model.routeTitle == "Car, Speaker")

    await model.pick(nil)
    #expect(await routes.rules()["car+speaker"] == nil)
    #expect(model.selection == nil)
  }

  @Test("a choice made on a route that is gone is not saved: the screen refreshes to the active route")
  func staleRoute() async {
    let (model, routes) = await makeModel(outputs: ["car"], names: ["Car"])
    await routes.setAvailable(
      inputs: [FakeRouteManager.builtInMic], outputUIDs: ["speaker"], outputNames: ["Speaker"], reason: .deviceAppeared)
    await model.pick(FakeRouteManager.headsetMic.uid)
    #expect(await routes.rules().isEmpty)
    #expect(model.routeTitle == "Speaker")
    #expect(model.choices.map(\.id) == [nil, FakeRouteManager.builtInMic.uid])

    await model.pick(FakeRouteManager.builtInMic.uid)
    #expect(await routes.rules() == ["speaker": FakeRouteManager.builtInMic.uid])
  }

  @Test("two overlapping picks: the older one resumes last and does not overwrite the newer rule")
  func overlappingPicks() async {
    let inner = FakeRouteManager(outputUIDs: ["car"], outputNames: ["Car"])
    let gate = RouteGate()
    let model = MicRulesModel(routes: GatedRoutes(inner: inner, gate: gate))
    await model.load()

    await gate.arm()
    let older = Task { await model.pick(FakeRouteManager.builtInMic.uid) }
    await waitForCondition { await gate.isHeld }
    await model.pick(FakeRouteManager.headsetMic.uid)
    await gate.release()
    await older.value

    #expect(await inner.rules() == ["car": FakeRouteManager.headsetMic.uid])
    #expect(model.selection == FakeRouteManager.headsetMic.uid)
  }

  @Test("a pick before any route was read saves nothing")
  func pickWithoutARoute() async {
    let routes = FakeRouteManager()
    let model = MicRulesModel(routes: routes)
    await model.pick(FakeRouteManager.builtInMic.uid)
    #expect(await routes.rules().isEmpty)
  }

  @Test("a load that finishes after a newer read does not overwrite it")
  func lateLoadIsDropped() async {
    let inner = FakeRouteManager(outputUIDs: ["car"], outputNames: ["Car"])
    let gate = RouteGate()
    let model = MicRulesModel(routes: LateRoutes(inner: inner, gate: gate))

    await gate.arm()
    let late = Task { await model.load() }  // reads the car, then stands still
    await waitForCondition { await gate.isHeld }
    await inner.setAvailable(
      inputs: [FakeRouteManager.builtInMic], outputUIDs: ["speaker"], outputNames: ["Speaker"], reason: .deviceAppeared)
    await model.load()
    await gate.release()
    await late.value

    #expect(model.routeTitle == "Speaker")
  }

  @Test("a load that starts while a pick is saving shows the saved choice")
  func loadOverlappingAPick() async {
    let inner = FakeRouteManager(outputUIDs: ["car"], outputNames: ["Car"])
    let gate = RouteGate()
    let model = MicRulesModel(routes: GatedRoutes(inner: inner, gate: gate))
    await model.load()

    await gate.arm()
    let pick = Task { await model.pick(FakeRouteManager.builtInMic.uid) }
    await waitForCondition { await gate.isHeld }
    await model.load()  // started after the pick, finishes before it saves
    #expect(model.selection == nil)
    await gate.release()
    await pick.value

    #expect(await inner.rules() == ["car": FakeRouteManager.builtInMic.uid])
    #expect(model.selection == FakeRouteManager.builtInMic.uid)
  }

  @Test("a route without named outputs still has a title")
  func unnamedRoute() async {
    let (model, _) = await makeModel(names: [])
    #expect(!model.routeTitle.isEmpty)
  }
}
