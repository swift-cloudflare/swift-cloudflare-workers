import HTTPTypes
import JavaScriptEventLoop
import JavaScriptKit
import Testing

@testable import CloudflareWorkers

private struct Calculator: Worker {
  static var durableObjects: [String: any DurableObject.Type] { [:] }

  func fetch(_ request: Request, env: Env, context: ExecutionContext) async throws -> Response { Response("") }

  func rpc(_ call: RPCCall, env: Env, context: ExecutionContext) async throws -> RPCValue {
    switch call.method {
    case "add": return .number((call[0].number ?? 0) + (call[1].number ?? 0))
    case "loop": return .object(["__proto__": 1])
    default: throw WorkersError.javaScript(name: "RangeError", message: call.entrypoint)
    }
  }
}

@Suite struct RemoteCalls {
  @Test func convertsValues() throws {
    let value: RPCValue = [
      "null": nil, "bool": false, "number": 1.5, "text": "値", "bytes": .bytes([0, 255]), "date": .date(milliseconds: 1_800_000_000_001),
      "array": [1, ["a": []]], "constructor": "c", "": 0,
    ]
    #expect(try RPCValue(value.javaScriptValue()) == value)
    #expect(value["date"] == .date(milliseconds: 1_800_000_000_001))
    #expect(value["number"]?.integer == nil)
    #expect(value["array"]?.array?.first?.integer == 1)
    #expect(value["none"] == nil)
    #expect(try RPCValue(.undefined) == nil)
    #expect(try RPCValue(.object(evaluate("Object.assign(Object.create(null), { a: new ArrayBuffer(2) })"))) == ["a": .bytes([0, 0])])
  }

  // 循環した値は RPC で届く。そのまま読むと、スタックがあふれて Worker が止まる。
  @Test(arguments: ["(() => { const a = {}; a.a = a; return a; })()", "{ f() {} }", "new Map()", "new (class {})()", "{ d: new Date(NaN) }", "[1n]", "{ 'é': 1, 'e\\u0301': 2 }", "[, () => 1]"])
  func refusesOtherValues(script: String) {
    #expect(throws: WorkersError.unexpectedValue("RPC")) { _ = try RPCValue(.object(evaluate(script))) }
  }

  // どれも数バイトで届くが、そのまま広げるとメモリーを使い切り、ほかのリクエストも止まる。
  @Test(arguments: ["new Array(2 ** 31 - 1)", "new Array(100_001)", "(() => { let a = [1]; for (let i = 0; i < 40; i++) a = [a, a]; return a; })()", "(() => { const b = new Uint8Array(1 << 20); return Array(65).fill(b); })()", "(() => { const s = 'a'.repeat(1 << 20); return Array(65).fill(s); })()"])
  func refusesSmallValuesThatGrow(script: String) {
    #expect(throws: WorkersError.self) { _ = try RPCValue(.object(evaluate(script))) }
    #expect(throws: WorkersError.self) { _ = try RPCCall(entrypoint: "a", method: "b", arguments: .object(evaluate("[\(script)]"))) }
  }

  // new Uint8Array(view) は、バイトの写しではなく要素ごとの変換になる。BigInt64Array では投げる。
  @Test func readsTheBytesOfAnyView() throws {
    let values = [
      ("new Uint16Array([513])", [1, 2]), ("new DataView(new Uint8Array([1, 2, 3, 4]).buffer, 1, 2)", [2, 3]), ("new BigInt64Array([1n])", [1, 0, 0, 0, 0, 0, 0, 0]),
      ("new Uint8Array([1, 2, 3]).subarray(1)", [2, 3]), ("new Uint8Array([4]).buffer", [4]),
    ] as [(String, [UInt8])]
    for (script, bytes) in values { #expect(try RPCValue(.object(evaluate(script))) == .bytes(bytes)) }
  }

  @Test func keepsTheValueOfAKeyThatIsNoText() throws {
    #expect(try RPCValue(.object(evaluate("{ '\\ud800': 1 }"))) == ["\u{fffd}": 1])
  }

  @Test func callsAMethod() async throws {
    let remote = Fetcher(object: evaluate("""
      { log: [], add(...a) { this.log.push(a); return { then: (done) => done({ sum: a[0] + a[1], [Symbol.dispose]: undefined }) }; },
        async owned() { const log = this.log; return Object.defineProperty([1], Symbol.dispose, { value() { log.push("disposed"); } }); },
        async fail() { const e = new Error("m"); e.name = "NotFound"; throw e; } }
      """))
    #expect(try await remote.call("add", 1, 2) == ["sum": 3])
    #expect(try await remote.call("owned") == [1])
    #expect(try stringifyJSON(remote.object["log"]) == #"[[1,2],"disposed"]"#)
    await #expect(throws: WorkersError.javaScript(name: "NotFound", message: "m")) { try await remote.call("fail") }
    await #expect(throws: WorkersError.self) { try await remote.call("none") }
    await #expect(throws: WorkersError.unexpectedValue("__proto__")) { try await remote.call("add", ["__proto__": 1]) }
  }

  @Test func answersCalls() async throws {
    let rpc = Calculator.handlers(for: Calculator())["rpc"].function!
    func call(_ method: String, _ arguments: String) async throws(JSException) -> Double? {
      try await JSPromise(from: rpc("Calc", method, evaluate(arguments), JSObject(), JSObject()))!.value().number
    }
    #expect(try await call("add", "[1, 2]") == 3)
    #expect(try await call("add", "[1]") == 1)
    do {
      _ = try await call("other", "[]")
      Issue.record("no error")
    } catch {
      #expect(error.thrownValue.object?["name"].string == "RangeError")
      #expect(error.thrownValue.object?["message"].string == "Calc")
    }
    await #expect(throws: JSException.self) { _ = try await call("loop", "[]") }
    await #expect(throws: JSException.self) { _ = try await call("add", "[() => 1]") }
  }
}
