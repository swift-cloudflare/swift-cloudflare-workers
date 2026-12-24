import HTTPTypes
import JavaScriptEventLoop
import JavaScriptKit
import Testing

@testable import CloudflareWorkers

let memoryStorage = """
  (() => {
    let data = new Map(), alarm = null;
    return {
      kv: { get: (k) => structuredClone(data.get(k)), put: (k, v) => { data.set(k, structuredClone(v)); }, delete: (k) => data.delete(k), list: ({ limit = 1e9 }) => [...data].slice(0, limit) },
      transactionSync(body) { const before = new Map(data); try { return body(); } catch (e) { data = before; throw e; } },
      async setAlarm(t) { alarm = t; }, async getAlarm() { return alarm; }, async deleteAlarm() { alarm = null; },
    };
  })()
  """

func makeStorage() -> DurableObjectStorage {
  let transact = evaluate("{ run: (storage, body) => storage.transactionSync(() => { const error = body(); if (error) throw error; }) }")
  return DurableObjectStorage(object: evaluate(memoryStorage), transact: transact["run"].function!)
}

final class Counter: DurableObject {
  let storage: DurableObjectStorage
  let id: DurableObjectID?
  var requests = 0

  init(state: DurableObjectState, env: Env) {
    storage = state.storage
    id = try? state.id
  }

  func prepare() async throws {
    if try storage.json("broken") != nil { throw Failure() }
    try storage.putJSON("prepared", "\"\(id?.string ?? "")\"")
  }

  func fetch(_ request: Request) async throws -> Response {
    requests += 1
    if request.path == "/fail" { throw Failure() }
    return Response("\(requests)")
  }

  func alarm(_ event: AlarmEvent) async throws {
    try storage.putJSON("alarmed", "[\(event.retryCount ?? -1),\(event.scheduledTimeMilliseconds ?? -1)]")
  }
}

/// Has only the methods of 0.8.0.
final class Plain: DurableObject {
  let state: DurableObjectState

  init(state: DurableObjectState, env: Env) { self.state = state }

  func fetch(_ request: Request) async throws -> Response {
    try await state.blockConcurrency { throw Failure() }
    return Response("")
  }

  func alarm() async throws { try state.storage.putJSON("alarmed", "true") }
}

struct Counting: Worker {
  static var durableObjects: [String: any DurableObject.Type] { ["Counter": Counter.self, "Plain": Plain.self] }

  func maximumBodySize(for request: HTTPRequest) -> Int? { request.path == "/long" ? 8 : 4 }

  func responseToOversizedBody(for request: HTTPRequest) -> Response { Response(request.path ?? "", status: .contentTooLarge) }

  func fetch(_ request: Request, env: Env, context: ExecutionContext) async throws -> Response { Response(request.text) }
}

@Suite struct DurableObjects {
  @Test func storesJSONAsAJavaScriptValue() throws {
    let storage = makeStorage()
    #expect(try storage.json("a") == nil)
    try storage.putJSON("a", #"{"b":[1,null]}"#)
    #expect(try storage.json("a") == #"{"b":[1,null]}"#)
    #expect(storage.object["kv"].object!.get!("a").object!["b"].object![0].number == 1)
    try storage.delete("a")
    #expect(try storage.json("a") == nil)
    #expect(throws: WorkersError.self) { try storage.putJSON("a", "{") }
  }

  @Test func undoesAFailedTransaction() throws {
    let storage = makeStorage()
    try storage.putJSON("a", "1")
    #expect(throws: Failure.self) {
      try storage.transaction {
        try storage.putJSON("a", "2")
        throw Failure()
      }
    }
    #expect(try storage.json("a") == "1")
    let value = try storage.transaction {
      try storage.putJSON("a", "3")
      return "done"
    }
    #expect(value == "done")
    #expect(try storage.json("a") == "3")
  }

  // Int にしないのは、Wasm の Int が 32 ビットで、今の時刻のミリ秒が入らないため。
  @Test func keepsTheTimeOfTheAlarm() async throws {
    let storage = makeStorage()
    #expect(try await storage.alarmMilliseconds() == nil)
    try await storage.setAlarm(atMilliseconds: 1_800_000_000_001)
    #expect(try await storage.alarmMilliseconds() == 1_800_000_000_001)
    try await storage.deleteAlarm()
    #expect(try await storage.alarmMilliseconds() == nil)
  }

  @Test func keepsOneInstanceBetweenRequests() async throws {
    let storage = makeStorage()
    let state = evaluate("{ id: { toString: () => 'f00' }, blockConcurrencyWhile: (body) => body() }")
    state["storage"] = .object(storage.object)
    let create = Counting.handlers(for: Counting())["durableObject"].function!
    let counter = try await JSPromise(from: create("Counter", state, JSObject(), storage.transact))!.value().object!
    #expect(try storage.json("prepared") == #""f00""#)
    let namespace = JSObject()
    namespace["getByName"] = .object(JSClosure { _ in .object(counter) })
    let env = JSObject()
    env["COUNTERS"] = .object(namespace)
    let stub = try Env(object: env).durableObjects("COUNTERS").object(named: "a")
    #expect(try await stub.fetch(Request(url: "https://counter/")).text == "1")
    #expect(try await stub.fetch(Request(url: "https://counter/")).text == "2")
    await #expect(throws: WorkersError.self) { try await stub.fetch(Request(url: "https://counter/fail")) }
    _ = try await JSPromise(from: counter.alarm!())!.value()
    #expect(try storage.json("alarmed") == "[-1,-1]")
    _ = try await JSPromise(from: counter.alarm!(evaluate("{ retryCount: 2, isRetry: true, scheduledTime: 1800000000001 }")))!.value()
    #expect(try storage.json("alarmed") == "[2,1800000000001]")
    #expect(create("Unknown", state, JSObject(), storage.transact).isUndefined)

    // 準備に失敗したオブジェクトには、リクエストを渡さない。
    try storage.putJSON("broken", "true")
    await #expect(throws: JSException.self) {
      _ = try await JSPromise(from: create("Counter", state, JSObject(), storage.transact))!.value()
    }
  }

  @Test func runsAnAlarmWithoutItsEvent() async throws {
    let storage = makeStorage()
    let state = evaluate("{ blockConcurrencyWhile: (body) => body() }")
    state["storage"] = .object(storage.object)
    let create = Counting.handlers(for: Counting())["durableObject"].function!
    let plain = try await JSPromise(from: create("Plain", state, JSObject(), storage.transact))!.value().object!
    _ = try await JSPromise(from: plain.alarm!(evaluate("{ retryCount: 1 }")))!.value()
    #expect(try storage.json("alarmed") == "true")
    await #expect(throws: JSException.self) { _ = try await JSPromise(from: plain.fetch!(evaluate("new Request('https://a.test/')")))!.value() }
  }

  // SQLite を使わないクラスでは、プロパティを読むだけで例外が出る。素の読み方では、例外が Swift を素通りして
  // Worker が固まる。
  @Test func reportsAPropertyThatTheRuntimeRefuses() throws {
    let refused = "get() { throw new Error('SQL is not enabled') }"
    let error = WorkersError.javaScript(name: "Error", message: "SQL is not enabled")
    let storage = DurableObjectStorage(object: evaluate("Object.defineProperties({}, { sql: { \(refused) }, kv: { \(refused) } })"), transact: JSObject())
    #expect(throws: error) { try storage.run("SELECT 1") }
    #expect(throws: error) { _ = try storage.databaseSize }
    #expect(throws: error) { _ = try storage.json("a") }
    let size = DurableObjectStorage(object: evaluate("{ sql: Object.defineProperty({}, 'databaseSize', { \(refused) }) }"), transact: JSObject())
    #expect(throws: error) { _ = try size.databaseSize }
  }

  @Test func limitsObjectsToAJurisdiction() throws {
    let namespace = DurableObjectNamespace(object: evaluate("{ jurisdiction(j) { return { idFromName: (n) => ({ toString: () => j + n, name: n }) }; } }"))
    let id = try namespace.jurisdiction("eu").id(named: "a")
    #expect(id.string == "eua")
    #expect(id.name == "a")
  }

  @Test func listsValuesAsJSON() throws {
    let storage = makeStorage()
    try storage.putJSON("a", "[1]")
    try storage.putJSON("b", "null")
    #expect(try storage.list() == [.init(key: "a", json: "[1]"), .init(key: "b", json: "null")])
    #expect(try storage.list(limit: 1).count == 1)
  }

  // 同じ名前の列も、位置で読めば両方残る。
  @Test func readsTheRowsOfACursor() throws {
    let cursor = "{ columnNames: ['a', 'a'], rowsRead: 2 ** 40, rowsWritten: 1, raw: () => ({ toArray: () => [[1, 'x'], [null, new Uint8Array([1]).buffer]] }) }"
    let object = evaluate("{ log: [], sql: { exec(...values) { this.sent = values; return \(cursor); } } }")
    let result = try DurableObjectStorage(object: object, transact: JSObject()).run("SELECT \(1), \("b")")
    #expect(result.rows.map(\.values) == [[1, "x"], [nil, .blob([1])]])
    // D1 の行と同じく、名前で読むと最後の列になる。
    #expect(result.rows[0]["a"] == "x")
    #expect(result.rowsRead == 1 << 40)
    #expect(object.sql.object!.sent.object![0].string == "SELECT ?, ?")
    #expect(object.sql.object!.sent.object![2].string == "b")
    #expect(throws: WorkersError.unexpectedValue("storage.sql")) {
      try DurableObjectStorage(object: JSObject(), transact: JSObject()).run("SELECT 1")
    }
  }

  @Test func refusesAnIDThatIsNotAsDocumented() {
    let namespace = DurableObjectNamespace(object: evaluate("{ idFromName: () => null, newUniqueId: () => ({ toString: () => 1 }) }"))
    #expect(throws: WorkersError.unexpectedValue("idFromName")) { _ = try namespace.id(named: "a") }
    #expect(throws: WorkersError.unexpectedValue("DurableObjectId")) { _ = try namespace.newUniqueID() }
  }
}

@Suite struct Limits {
  // Content-Length だけで判断しないのは、付いていないことも、実際の長さと違うこともあるため。
  @Test func stopsReadingAtTheLimit() async throws {
    let stream = """
      new Response(new ReadableStream({ pull(c) { this.n = (this.n ?? 0) + 1; c.enqueue(new Uint8Array([1, 2, 3])); if (this.n === 3) c.close(); } }))
      """
    #expect(try await Response(evaluate(stream), maximumBodySize: 9).body.count == 9)
    await #expect(throws: WorkersError.bodyTooLarge(limit: 8)) { try await Response(evaluate(stream), maximumBodySize: 8) }
    let declared = #"new Response("abc", { headers: { "Content-Length": "100" } })"#
    await #expect(throws: WorkersError.bodyTooLarge(limit: 50)) { try await Response(evaluate(declared), maximumBodySize: 50) }
    #expect(try await Response(evaluate("new Response(null)"), maximumBodySize: 1).body == [])
  }

  @Test func limitsTheBodyOfEachRequest() async throws {
    let fetch = Counting.handlers(for: Counting())["fetch"].function!
    let cases = [("/", "1234", 200, "1234"), ("/", "12345", 413, "/"), ("/long", "12345", 200, "12345"), ("/long", "123456789", 413, "/long")]
    for (path, body, status, answer) in cases {
      let request = evaluate(#"new Request("https://w.test\#(path)", { method: "POST", body: "\#(body)" })"#)
      let response = try await JSPromise(from: fetch(request, JSObject(), JSObject()))!.value().object!
      #expect(response.status.number == Double(status))
      #expect(try await Response(response).text == answer)
    }
  }

  // 偽の fetch に setTimeout を置くのは、Node の AbortSignal.timeout だけではプロセスが
  // 起きたままにならず、時間切れの前にテストが終わってしまうため。
  @Test func givesUpAfterTheTimeout() async throws {
    let env = Env(object: evaluate("""
      { API: { fetch: (_, { signal }) => new Promise((_, reject) => { setTimeout(() => {}, 1000); signal.addEventListener("abort", () => reject(signal.reason)); }) } }
      """))
    let error = await #expect(throws: WorkersError.self) {
      try await env.service(.api).fetch(Request(url: "https://api.test/"), timeout: .milliseconds(20))
    }
    guard case .javaScript(name: "TimeoutError", _) = error else { return #expect(Bool(false), "\(String(describing: error))") }
  }

  @Test func asksTheRateLimiter() async throws {
    let env = Env(object: evaluate(#"{ LOGIN: { async limit({ key }) { return { success: key === "a" }; } }, BAD: { async limit() { return {}; } } }"#))
    #expect(try await env.rateLimiter("LOGIN").allows("a"))
    #expect(try await !env.rateLimiter("LOGIN").allows("b"))
    await #expect(throws: WorkersError.self) { try await env.rateLimiter("BAD").allows("a") }
  }

  @Test func readsTheBacklogOfAQueue() async throws {
    let queue = Queue(object: evaluate("{ async metrics() { return { backlogCount: 3, backlogBytes: 5e9, oldestMessageTimestamp: new Date(1700000000000) }; } }"))
    #expect(try await queue.metrics() == QueueMetrics(backlogCount: 3, backlogBytes: 5_000_000_000, oldestMessageTimestampMilliseconds: 1_700_000_000_000))
    let empty = Queue(object: evaluate("{ async metrics() { return { backlogCount: 0, backlogBytes: 0 }; } }"))
    #expect(try await empty.metrics().oldestMessageTimestampMilliseconds == nil)
  }
}
