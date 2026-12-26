import HTTPTypes
import JavaScriptEventLoop
import JavaScriptKit
import Testing

@testable import CloudflareWorkers

func evaluate(_ script: String) -> JSObject {
  JSObject.global.eval!("(\(script))").object!
}

let memoryKV = """
  (() => {
    const store = new Map();
    const text = (v) => typeof v === "string" ? v : new TextDecoder().decode(v);
    return {
      store, options: [], reads: [],
      async get(key, options) {
        this.reads.push(options);
        if (Array.isArray(key)) return new Map(key.map((k) => [k, store.has(k) ? text(store.get(k)) : null]));
        if (!store.has(key)) return null;
        const v = store.get(key);
        return options.type === "text" ? text(v) : (typeof v === "string" ? new TextEncoder().encode(v) : v).slice().buffer;
      },
      async getWithMetadata(key, options) {
        const metadata = (k) => this.options.findLast((o) => o.key === k)?.metadata ?? null;
        const value = await this.get(key, options);
        if (Array.isArray(key)) return new Map(key.map((k) => [k, { value: value.get(k), metadata: metadata(k) }]));
        return { value, metadata: metadata(key) };
      },
      async put(key, value, options) {
        if (options.expirationTtl < 60) throw new TypeError("Invalid expiration_ttl");
        this.options.push({ key, ...options }); store.set(key, value);
      },
      async delete(key) { store.delete(key); },
      async list({ prefix = "", limit = 1000, cursor = "0" }) {
        const all = [...store.keys()].filter((k) => k.startsWith(prefix)).sort();
        const start = Number(cursor), end = start + limit;
        return { keys: all.slice(start, end).map((name) => ({ name })), list_complete: end >= all.length, cursor: String(end) };
      },
    };
  })()
  """

@Suite struct Requests {
  @Test func readsAJavaScriptRequest() async throws {
    let request = try await Request(
      evaluate(#"new Request("https://example.test/a%20b?q=%E5%80%A4&q=2", { method: "POST", body: "本文", headers: { "X-A": "1" } })"#))
    #expect(request.method == .post)
    #expect(request.path == "/a%20b")
    #expect(request.query("q") == "値")
    #expect(request.query("missing") == nil)
    #expect(request.text == "本文")
    #expect(request.headers[HTTPField.Name("x-a")!] == "1")
    #expect(request.url == "https://example.test/a%20b?q=%E5%80%A4&q=2")
  }

  // JavaScriptKit 0.65.0 までは最初の NUL で切れ、%00 の後ろに置いた文字が検証をすり抜けた。
  @Test func keepsWhatFollowsANULInAQuery() throws {
    let request = try Request(url: "https://example.test/?token=a%00%7B")
    #expect(request.query("token") == "a\0{")
  }

  @Test func refusesAnInvalidURL() {
    #expect(throws: WorkersError.self) { _ = try Request(url: "not a url") }
  }

  @Test func makesAJavaScriptRequest() throws {
    let object = try Request(method: .put, url: "http://localhost:8787/x?y=1", headers: [.accept: "text/html"], body: [1, 2]).jsObject()
    #expect(object.url.string == "http://localhost:8787/x?y=1")
    #expect(object.method.string == "PUT")
    #expect(object.redirect.string == "manual")
    #expect(object.headers.object?.get?("accept").string == "text/html")
  }
}

@Suite struct Responses {
  // Set-Cookie を 1 行にまとめないのは、カンマが Expires の日付にも出てくるので、
  // まとめるとブラウザが Cookie を正しく分けられないため。
  @Test func keepsSetCookieHeadersApart() async throws {
    var response = Response("hi", status: .created)
    response.headers.append(HTTPField(name: .setCookie, value: "a=1; Expires=Wed, 21 Oct 2026 07:28:00 GMT"))
    response.headers.append(HTTPField(name: .setCookie, value: "b=2"))
    let object = response.jsObject()
    #expect(object.headers.object?.getSetCookie?().object?.length.number == 2)
    let back = try await Response(object)
    #expect(back.status == .created)
    #expect(back.text == "hi")
    #expect(back.headers[values: .setCookie].count == 2)
  }

  @Test(arguments: [204, 205, 304]) func sendsNoBodyWhereHTTPForbidsIt(status: Int) {
    let object = Response("ignored", status: .init(code: status)).jsObject()
    #expect(object.status.number == Double(status))
    #expect(object.body.isNull)
  }

  @Test func turnsAnInvalidStatusIntoA500() {
    #expect(Response(status: .init(code: 999)).jsObject().status.number == 500)
  }
}

@Suite struct Bindings {
  @Test func storesTextAndBytes() async throws {
    let kv = try Env(object: evaluate("{ KV: \(memoryKV) }")).kv("KV")
    #expect(try await kv.get("a") == nil)
    #expect(try await kv.bytes("a") == nil)
    try await kv.put("a", "値", expirationTTL: 60)
    #expect(try await kv.get("a") == "値")
    try await kv.put("b", [0, 255, 7])
    #expect(try await kv.bytes("b") == [0, 255, 7])
    try await kv.delete("a")
    #expect(try await kv.get("a") == nil)
  }

  @Test func keepsWhatFollowsANULInText() async throws {
    let env = Env(object: evaluate(#"{ KV: \#(memoryKV), TEXT: "a\u0000b" }"#))
    let kv = try env.kv("KV")
    try await kv.put("k\0ey", "a\0b")
    #expect(try await kv.get("k\0ey") == "a\0b")
    #expect(try await kv.list().names == ["k\0ey"])
    #expect(try env.string("TEXT") == "a\0b")
    #expect(env.variables == ["TEXT": "a\0b"])
  }

  @Test func listsPageByPage() async throws {
    let kv = try Env(object: evaluate("{ KV: \(memoryKV) }")).kv("KV")
    for key in ["u/1", "u/2", "u/3", "x"] { try await kv.put(key, "") }
    let first = try await kv.list(prefix: "u/", limit: 2)
    #expect(first.names == ["u/1", "u/2"])
    let second = try await kv.list(prefix: "u/", limit: 2, cursor: first.cursor)
    #expect(second.names == ["u/3"])
    #expect(second.cursor == nil)
  }

  @Test func keepsMetadataWithTheValue() async throws {
    let kv = try Env(object: evaluate("{ KV: \(memoryKV) }")).kv("KV")
    try await kv.put("a", "値", metadata: #"{"n":[1,"二"]}"#)
    try await kv.put("b", [0, 255])
    #expect(try await kv.getWithMetadata("a") == .init(value: "値", metadata: #"{"n":[1,"二"]}"#))
    #expect(try await kv.bytesWithMetadata("b") == .init(value: [0, 255], metadata: nil))
    #expect(try await kv.getWithMetadata("none") == nil)
    #expect(try await kv.bytesWithMetadata("none") == nil)
    await #expect(throws: WorkersError.self) { try await kv.put("a", "", metadata: "{") }
    #expect(try await kv.get("a") == "値")
  }

  @Test func readsManyKeysAtOnce() async throws {
    let kv = try Env(object: evaluate("{ KV: \(memoryKV) }")).kv("KV")
    try await kv.put("a", "1", metadata: "true")
    try await kv.put("b", "")
    #expect(try await kv.get(["a", "none", "b", "a"]) == ["1", nil, "", "1"])
    #expect(try await kv.getWithMetadata(["a", "none", "b"]) == [.init(value: "1", metadata: "true"), nil, .init(value: "", metadata: nil)])
    let reads = kv.object.reads.length.number
    #expect(try await kv.get([]).isEmpty)
    #expect(kv.object.reads.length.number == reads)
  }

  // Swift の String は、合成済みの é と、e に結合文字を付けた é を等しいとみなす。KV では別のキー。
  @Test func tellsKeysApartThatSwiftTakesForEqual() async throws {
    let kv = try Env(object: evaluate("{ KV: \(memoryKV) }")).kv("KV")
    try await kv.put("\u{e9}", "composed")
    #expect("\u{e9}" == "e\u{301}")
    #expect(try await kv.get(["\u{e9}", "e\u{301}"]) == ["composed", nil])
    try await kv.put("e\u{301}", "decomposed")
    #expect(try await kv.getWithMetadata(["\u{e9}", "e\u{301}"]).map { $0?.value } == ["composed", "decomposed"])
  }

  @Test func sendsTimesInSeconds() async throws {
    let kv = try Env(object: evaluate("{ KV: \(memoryKV) }")).kv("KV")
    try await kv.put("a", "", expirationMilliseconds: 4_102_444_800_999)
    #expect(kv.object.options[0].expiration.number == 4_102_444_800)
    _ = try await kv.get("a", cacheTTL: 30)
    #expect(kv.object.reads[0].cacheTtl.number == 30)
  }

  @Test func listsWhatIsKnownOfAKey() async throws {
    let list = "{ async list() { return { keys: [{ name: 'a', expiration: 4102444800, metadata: { k: 1 } }, { name: 'b', expiration: 1e18 }], list_complete: true }; } }"
    let keys = try await KVNamespace(object: evaluate(list)).list().keys
    #expect(
      keys == [
        .init(name: "a", expirationMilliseconds: 4_102_444_800_000, metadata: #"{"k":1}"#), .init(name: "b", expirationMilliseconds: nil, metadata: nil),
      ])
  }

  @Test func reportsWhatTheRuntimeRefuses() async throws {
    let kv = try Env(object: evaluate("{ KV: \(memoryKV) }")).kv("KV")
    await #expect(throws: WorkersError.javaScript(name: "TypeError", message: "Invalid expiration_ttl")) {
      try await kv.put("a", "b", expirationTTL: 1)
    }
  }

  @Test func namesTheMissingBinding() throws {
    let env = Env(object: evaluate(#"{ TEXT: "value", OTHER: { get() {} } }"#))
    #expect(try env.string("TEXT") == "value")
    #expect(throws: WorkersError.missingBinding("SECRET")) { _ = try env.string("SECRET") }
    #expect(throws: WorkersError.missingBinding("OTHER")) { _ = try env.kv("OTHER") }
    #expect(throws: WorkersError.missingBinding("TEXT")) { _ = try env.service("TEXT") }
  }

  @Test func collectsOnlyTheTextVariables() {
    let env = Env(object: evaluate(#"{ TEXT: "value", EMPTY: "", JSON: { a: 1 }, NUMBER: 1, KV: { get() {} } }"#))
    #expect(env.variables == ["TEXT": "value", "EMPTY": ""])
    #expect(Env(object: evaluate("{}")).variables.isEmpty)
  }

  @Test func callsAServiceBinding() async throws {
    let env = Env(object: evaluate(#"{ API: { async fetch(r) { return new Response(r.method + " " + await r.text(), { status: 201 }); } } }"#))
    let response = try await env.service(.api).fetch(Request(method: .post, url: "https://api.test/", body: Array("x".utf8)))
    #expect(response.status == .created)
    #expect(response.text == "POST x")
  }
}

extension KVNamespace.Name {
  static let store: Self = "KV"
}

extension Queue.Name {
  static let jobs: Self = "Q"
}

extension Fetcher.Name {
  static let api: Self = "API"
}

struct Failure: Error {}

struct FetchOnly: Worker {
  func fetch(_ request: Request, env: Env, context: ExecutionContext) async throws -> Response { Response("ok") }
}

struct Recorder: Worker {
  func fetch(_ request: Request, env: Env, context: ExecutionContext) async throws -> Response { throw Failure() }

  func queue(_ batch: MessageBatch, env: Env, context: ExecutionContext) async throws {
    for message in batch.messages {
      switch message.content {
      case .text("retry"): try message.retry(delaySeconds: 30)
      case .text("fail"): throw Failure()
      default: try message.acknowledge()
      }
    }
  }

  func scheduled(_ event: ScheduledEvent, env: Env, context: ExecutionContext) async throws {
    try await env.kv(.store).put(event.cron, "\(event.scheduledTimeMilliseconds)")
  }
}

func deliver(_ worker: some Worker, _ event: String, _ subject: JSObject, env: JSObject = JSObject()) async throws -> JSValue {
  let handler = type(of: worker).handlers(for: worker)[event].function!
  return try await JSPromise(from: handler(subject, env, JSObject()))!.value()
}

func batch(_ bodies: String) -> JSObject {
  evaluate("""
    (() => {
      const log = [];
      const message = (body, i) => ({
        id: `m${i}`, timestamp: new Date(1700000000000 + i), attempts: i + 1, body,
        ack() { log.push(`ack m${i}`); }, retry(o) { log.push(`retry m${i} ${o.delaySeconds}`); },
      });
      return { queue: "jobs", messages: \(bodies).map(message), log, summary: () => log.join(","),
        ackAll() { log.push("ackAll"); }, retryAll(o) { log.push(`retryAll ${o.delaySeconds}`); } };
    })()
    """)
}

@Suite struct Queues {
  @Test func readsEveryKindOfBody() throws {
    let batch = try MessageBatch(batch(#"["値", new Uint8Array([1, 255]).buffer, new Uint8Array([2]), { a: [1] }, null, 3]"#))
    #expect(batch.queue == "jobs")
    #expect(batch.messages.map(\.content) == [.text("値"), .bytes([1, 255]), .bytes([2]), .json(#"{"a":[1]}"#), .json("null"), .json("3")])
    #expect(batch.messages[1].id == "m1")
    #expect(batch.messages[1].attempts == 2)
    #expect(batch.messages[1].timestampMilliseconds == 1_700_000_000_001)
  }

  // new Uint8Array(view) で写さないのは、要素を 1 つずつ 8 ビットに変換して上位のバイトを捨て、
  // DataView では空になるため。
  @Test func readsTheUnderlyingBytesOfAnyView() throws {
    let batch = try MessageBatch(batch("""
      (() => {
        const { buffer } = new Uint8Array([0, 0, 1, 2, 3, 4, 0, 0]);
        return [new Uint16Array(buffer, 2, 2), new DataView(buffer, 3, 2), new Uint8Array(buffer, 5, 1), new DataView(buffer, 8)];
      })()
      """))
    #expect(batch.messages.map(\.content) == [.bytes([1, 2, 3, 4]), .bytes([2, 3]), .bytes([4]), .bytes([])])
  }

  // JSON に見えるリテラルも .json にしないのは、中身で種類が変わると、受け取る側の形が
  // 書いた人に見えないところで変わるため。
  @Test func readsAStringLiteralAsText() throws {
    let content: QueueContent = #"{"a":1}"#
    #expect(content == .text(#"{"a":1}"#))
    let id = 7
    let interpolated: QueueContent = "cleanup-\(id)"
    #expect(interpolated == .text("cleanup-7"))
    let batch = try MessageBatch(batch(#"["flaky"]"#))
    #expect(batch.messages[0].content == "flaky")
  }

  // 読めない中身を失敗にしないのは、1 件のために同時に届いたすべてのメッセージが再配信され、
  // 何度届いても処理できないため。
  @Test func deliversTheRestOfABatchWithAnUnreadableBody() throws {
    let batch = try MessageBatch(batch(#"["a", undefined, 1n, (() => { const o = {}; o.o = o; return o; })(), "b\u0000c"]"#))
    #expect(batch.messages.map(\.content) == ["a", nil, nil, nil, "b\0c"])
  }

  @Test(arguments: ["NaN", "Infinity", "1e300"]) func refusesNumbersThatAreNotIntegers(number: String) async throws {
    let queue = Queue(object: evaluate("{ async metrics() { return { backlogCount: \(number), backlogBytes: 0 }; } }"))
    await #expect(throws: WorkersError.unexpectedValue("metrics")) { _ = try await queue.metrics() }
    let message = "{ id: 'm', timestamp: new Date(0), attempts: \(number), body: '' }"
    #expect(throws: WorkersError.unexpectedValue("Message")) {
      _ = try MessageBatch(evaluate("{ queue: 'jobs', messages: [\(message)] }"))
    }
    #expect(throws: WorkersError.unexpectedValue("ScheduledEvent")) {
      _ = try ScheduledEvent(evaluate("{ cron: '* * * * *', scheduledTime: \(number) }"))
    }
  }

  @Test func acknowledgesAndRetriesEachMessage() async throws {
    let object = batch(#"["done", "retry"]"#)
    _ = try await deliver(Recorder(), "queue", object)
    #expect(object.summary!().string == "ack m0,retry m1 30")
  }

  @Test func acknowledgesAndRetriesTheWholeBatch() throws {
    let object = batch(#"["a"]"#)
    try MessageBatch(object).acknowledgeAll()
    try MessageBatch(object).retryAll(delaySeconds: 5)
    #expect(object.summary!().string == "ackAll,retryAll 5")
  }

  // 失敗を握りつぶさず JavaScript 側にも投げるのは、Workers がハンドラーの失敗を見て
  // 再試行するため。正常に返すと、処理していないメッセージが済んだことになって消える。
  @Test func rejectsWhenTheHandlerThrows() async throws {
    await #expect(throws: JSException.self) { _ = try await deliver(Recorder(), "queue", batch(#"["fail"]"#)) }
  }

  @Test func rejectsEventsWithoutAHandler() async throws {
    await #expect(throws: JSException.self) { _ = try await deliver(FetchOnly(), "queue", batch("[]")) }
    await #expect(throws: JSException.self) {
      _ = try await deliver(FetchOnly(), "scheduled", evaluate(#"{ cron: "* * * * *", scheduledTime: 1 }"#))
    }
  }

  @Test func sendsWithTheContentTypeOfTheBody() async throws {
    let env = Env(object: evaluate("""
      (() => {
        const sent = [];
        const show = (b, type) => `${type}:${b instanceof Uint8Array ? `[${b}]` : JSON.stringify(b)}`;
        return { sent, summary: () => sent.join(" "), Q: {
          async send(b, o) { sent.push(show(b, o.contentType) + (o.delaySeconds ?? "")); },
          async sendBatch(m, o) { sent.push(`batch(${m.map((x) => show(x.body, x.contentType) + (x.delaySeconds ?? "")).join("|")})${o.delaySeconds ?? ""}`); } } };
      })()
      """))
    let queue = try env.queue(.jobs)
    try await queue.send("a")
    try await queue.send(.bytes([1, 2]), delaySeconds: 9)
    try await queue.sendBatch([.json(#"{"b":1}"#), .text("c")], delaySeconds: 3)
    try await queue.sendBatch([OutgoingMessage("d", delaySeconds: 0), OutgoingMessage("e")], delaySeconds: 4)
    #expect(env.object.summary!().string == #"text:"a" bytes:[1,2]9 batch(json:{"b":1}|text:"c")3 batch(text:"d"0|text:"e")4"#)
    await #expect(throws: WorkersError.self) { try await queue.send(.json("{")) }
    #expect(throws: WorkersError.missingBinding("NONE")) { _ = try env.queue(Queue.Name("NONE")) }
  }
}

@Suite struct Schedules {
  @Test func asksForNoRetry() throws {
    let object = evaluate("{ cron: '* * * * *', scheduledTime: 1, noRetry() { this.asked = true; } }")
    try ScheduledEvent(object).noRetry()
    #expect(object.asked.boolean == true)
  }

  @Test func givesTheExpressionAndTheTime() async throws {
    let env = evaluate("{ KV: \(memoryKV) }")
    _ = try await deliver(Recorder(), "scheduled", evaluate(#"{ cron: "*/5 * * * *", scheduledTime: 1700000000000 }"#), env: env)
    #expect(try await Env(object: env).kv("KV").get("*/5 * * * *") == "1700000000000")
  }

  // 0.8.0 までの index.js は version を持たない。
  @Test(arguments: [("({ version: 1 })", true), ("({ version: 2 })", false), ("({ connect() {} })", false), ("undefined", false)])
  func checksTheVersionOfTheJavaScript(_ runtime: String, fits: Bool) {
    #expect(fitsRuntime(JSObject.global.eval!(runtime)) == fits)
  }
}
