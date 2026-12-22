import HTTPTypes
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
      store, options: [],
      async get(key, type) {
        if (!store.has(key)) return null;
        const v = store.get(key);
        return type === "text" ? text(v) : (typeof v === "string" ? new TextEncoder().encode(v) : v).slice().buffer;
      },
      async getWithMetadata() {},
      async put(key, value, options) {
        if (options.expirationTtl < 60) throw new TypeError("Invalid expiration_ttl");
        this.options.push(options); store.set(key, value);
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

  @Test func listsPageByPage() async throws {
    let kv = try Env(object: evaluate("{ KV: \(memoryKV) }")).kv("KV")
    for key in ["u/1", "u/2", "u/3", "x"] { try await kv.put(key, "") }
    let first = try await kv.list(prefix: "u/", limit: 2)
    #expect(first.names == ["u/1", "u/2"])
    let second = try await kv.list(prefix: "u/", limit: 2, cursor: first.cursor)
    #expect(second == .init(names: ["u/3"], cursor: nil))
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
    let response = try await env.service("API").fetch(Request(method: .post, url: "https://api.test/", body: Array("x".utf8)))
    #expect(response.status == .created)
    #expect(response.text == "POST x")
  }
}
