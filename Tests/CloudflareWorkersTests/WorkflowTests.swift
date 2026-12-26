import JavaScriptEventLoop
import JavaScriptKit
import Testing

@testable import CloudflareWorkers

struct Steps: Workflow {
  init(env: Env) {}

  func run(_ event: WorkflowEvent, step: WorkflowStep) async throws -> String? {
    if event.payload == "1" { try await step.run("end") { throw NonRetryableError("no") } }
    if event.payload == "2" { return nil }
    let text = try await step.run("a", retries: WorkflowRetries(limit: 1, delay: .seconds(2), backoff: .linear), timeout: .milliseconds(5)) { "値" }
    try await step.run("b") {}
    try await step.sleep("c", untilMilliseconds: 1_800_000_000_001)
    return "[\"\(text)\",\(try await step.waitForEvent("d", type: "t"))]"
  }
}

struct Working: Worker {
  static var workflows: [String: any Workflow.Type] { ["Steps": Steps.self] }

  func fetch(_ request: Request, env: Env, context: ExecutionContext) async throws -> Response { Response("") }
}

@Suite struct Workflows {
  let step = evaluate("""
    { log: [], async do(name, config, body) { this.log.push([name, config]); try { return await body(); } catch (e) { this.failure = e.name + ": " + e.message; throw e; } },
      async sleep() {}, async sleepUntil(name, time) { this.log.push([name, time]); }, async waitForEvent(name, options) { this.log.push([name, options]); return { payload: { p: 1 } }; } }
    """)

  func run(_ name: String = "Steps", payload: String) async throws -> JSValue {
    let event = evaluate("{ instanceId: 'i', timestamp: new Date(5), payload: \(payload) }")
    let workflow = Working.handlers(for: Working())["workflow"].function!
    return try await JSPromise(from: workflow(name, event, step, JSObject()))!.value()
  }

  @Test func runsTheSteps() async throws {
    let output = try await run(payload: "undefined")
    #expect(try stringifyJSON(output) == #"["値",{"p":1}]"#)
    #expect(
      try stringifyJSON(step["log"])
        == #"[["a",{"retries":{"limit":1,"delay":2000,"backoff":"linear"},"timeout":5}],["b",{}],["c",1800000000001],["d",{"type":"t"}]]"#)
    #expect(try await run(payload: "2").isUndefined)
  }

  // RPC で届く step は、Promise ではないが await できる値を返す。
  @Test func waitsForWhatIsNoPromise() async throws {
    let step = WorkflowStep(object: evaluate("{ do(name, config, body) { return { then: (done, fail) => body().then((text) => setTimeout(() => done(text), 1), fail) }; } }"))
    #expect(try await step.run("a") { "値" } == "値")
  }

  // ランタイムは、エラーの名前を見て再試行をやめる。
  @Test func namesAnErrorThatMustNotBeRetried() async throws {
    await #expect(throws: JSException.self) { _ = try await run(payload: "1") }
    #expect(step["failure"].string == "NonRetryableError: no")
    await #expect(throws: JSException.self) { _ = try await run("None", payload: "2") }
  }

  // エンジンは、一時停止を例外で伝え、同じ文言で戻ってきたときだけ失敗とみなさない。
  @Test func givesBackTheErrorOfTheRuntime() async throws {
    step["sleepUntil"] = evaluate("{ f: async () => { throw new Error('Aborting engine: User called pause'); } }")["f"]
    do {
      _ = try await run(payload: "undefined")
      Issue.record("no error")
    } catch let error as JSException {
      #expect(error.thrownValue.object?["message"].string == "Aborting engine: User called pause")
    }
  }

  // Swift のメモリーの大きさは GC に見えないので、終わったステップの値は GC を待たずに手放す。
  @Test func letsGoOfAFinishedStep() async throws {
    let step = evaluate("{ async do(name, config, body) { this.body = body; return body(); } }")
    weak var held: Held?
    func run() async throws -> String {
      let value = Held()
      held = value
      return try await WorkflowStep(object: step).run("a") { value.text }
    }
    #expect(try await run() == "値")
    #expect(held == nil)
    // 終わった後に呼ばれても、もう一度は動かさない。
    await #expect(throws: WorkersError.self) { _ = try await step.callAsync("body") }
  }

  @Test func controlsAnInstance() async throws {
    let instance = "{ id: 'i', async status() { return { status: 'errored', error: { name: 'E', message: 'm' }, output: null }; }, async sendEvent(e) { this.sent = JSON.stringify(e); }, async pause() { this.paused = true; } }"
    let env = Env(object: evaluate("{ FLOW: { async create(o) { this.sent = JSON.stringify(o); return \(instance); }, async get(id) { throw new Error('none'); } } }"))
    let flow = try env.workflow("FLOW")
    let created = try await flow.create(id: "i", payload: "[1]")
    #expect(flow.object.sent.string == #"{"id":"i","params":[1]}"#)
    #expect(try await created.status() == .init(name: "errored", output: nil, error: "E: m"))
    try await created.send(type: "t", payload: "true")
    #expect(created.object.sent.string == #"{"type":"t","payload":true}"#)
    try await created.pause()
    #expect(created.object.paused.boolean == true)
    await #expect(throws: WorkersError.javaScript(name: "Error", message: "none")) { _ = try await flow.instance("x") }
  }
}

private final class Held {
  let text = "値"
}
