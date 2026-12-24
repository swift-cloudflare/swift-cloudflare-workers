import JavaScriptEventLoop
import JavaScriptKit
import Testing

@testable import CloudflareWorkers

@Suite struct SmallBindings {
  @Test func readsVariablesThatAreNotText() throws {
    let env = Env(object: evaluate(#"{ LIST: [1, "二"], NO: false, NULL: null, TEXT: "a" }"#))
    #expect(try env.json("LIST") == #"[1,"二"]"#)
    #expect(try env.json("NO") == "false")
    #expect(try env.json("NULL") == "null")
    #expect(try env.json("TEXT") == #""a""#)
    #expect(throws: WorkersError.missingBinding("NONE")) { _ = try env.json("NONE") }
    let binding = Env(object: evaluate("{ DB: new (class { password = 's3'; })() }"))
    #expect(throws: WorkersError.missingBinding("DB")) { _ = try binding.json("DB") }
  }

  @Test func readsAStoredSecret() async throws {
    let env = Env(object: evaluate("{ KEY: { async get() { return 's3'; } }, BROKEN: { async get() { throw new Error('Secret not found'); } }, TEXT: 'a' }"))
    #expect(try await env.storedSecret("KEY") == "s3")
    await #expect(throws: WorkersError.javaScript(name: "Error", message: "Secret not found")) { _ = try await env.storedSecret("BROKEN") }
    await #expect(throws: WorkersError.missingBinding("TEXT")) { _ = try await env.storedSecret("TEXT") }
  }

  @Test func writesDataPoints() throws {
    let env = Env(object: evaluate("{ log: [], REQUESTS: { writeDataPoint(p) { this.sent = JSON.stringify(p); } } }"))
    let dataset = try env.analytics("REQUESTS")
    try dataset.write(index: "a", blobs: ["/", "値"], doubles: [0.5, 2])
    #expect(dataset.object.sent.string == #"{"indexes":["a"],"blobs":["/","値"],"doubles":[0.5,2]}"#)
    try dataset.write()
    #expect(dataset.object.sent.string == #"{"blobs":[],"doubles":[]}"#)
  }

  @Test func sendsRecords() async throws {
    let env = Env(object: evaluate("{ EVENTS: { async send(r) { this.sent = JSON.stringify(r); } } }"))
    let pipeline = try env.pipeline("EVENTS")
    try await pipeline.send([#"{"a":1}"#, #"{"b":[]}"#])
    #expect(pipeline.object.sent.string == #"[{"a":1},{"b":[]}]"#)
    // ランタイムの文言には入力の一部が入るので、秘密情報がログに残りうる。
    await #expect(throws: WorkersError.javaScript(name: "SyntaxError", message: "Invalid JSON")) {
      try await pipeline.send([#"{"password":"s3" x"#])
    }
  }

  @Test func callsTheWorkerOfACustomer() async throws {
    let env = Env(object: evaluate("{ CUSTOMERS: { get(...a) { this.sent = JSON.stringify(a); return { async fetch(r) { return new Response(a[0] + r.url); } }; } } }"))
    let customers = try env.dispatchNamespace("CUSTOMERS")
    #expect(try await customers.worker("shop", cpuMilliseconds: 5).fetch(Request(url: "https://a.test/")).text == "shophttps://a.test/")
    #expect(customers.object.sent.string == #"["shop",{},{"limits":{"cpuMs":5}}]"#)
  }

  @Test func readsTheConnectionOfHyperdrive() throws {
    let env = Env(object: evaluate("{ DB: { connectionString: 'postgres://u:p@h:5432/d', host: 'h', port: 5432, user: 'u', password: 'p', database: 'd' }, KV: { get() {} } }"))
    let database = try env.hyperdrive("DB")
    #expect(database.connectionString == "postgres://u:p@h:5432/d")
    #expect((database.host, database.port) == ("h", 5432))
    #expect(throws: WorkersError.missingBinding("KV")) { _ = try env.hyperdrive("KV") }
  }

  @Test func readsTheVersion() throws {
    let env = Env(object: evaluate("{ VERSION: { id: 'v1', tag: 't', timestamp: '2026-12-24T00:00:00.000Z' }, LOCAL: { id: 'v2' }, KV: {} }"))
    #expect(try env.version("VERSION") == WorkerVersion(id: "v1", tag: "t", timestamp: "2026-12-24T00:00:00.000Z"))
    #expect(try env.version("LOCAL") == WorkerVersion(id: "v2", tag: "", timestamp: ""))
    #expect(throws: WorkersError.missingBinding("KV")) { _ = try env.version("KV") }
  }
}
