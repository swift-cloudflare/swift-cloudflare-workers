import HTTPTypes
import JavaScriptEventLoop
import JavaScriptKit
import Testing

@testable import CloudflareWorkers

/// Answers with the city, or fails after asking for the origin.
struct Passing: Worker {
  func fetch(_ request: Request, env: Env, context: ExecutionContext) async throws -> Response {
    if request.path == "/pass" { try context.passThroughOnException() }
    if request.path == "/pass/invalid" {
      try context.passThroughOnException()
      return Response(status: HTTPResponse.Status(code: 999))
    }
    if request.path != "/" { throw Failure() }
    return Response("\(request.cf?.city ?? "-") \(request.cf?.botScore ?? 0)")
  }
}

@Suite struct Fetching {
  let passing = evaluate("{ passThroughOnException() { this.asked = true; } }")

  func answer(_ request: String) async throws -> Response {
    let fetch = Passing.handlers(for: Passing())["fetch"].function!
    return try await Response(try await JSPromise(from: fetch(evaluate(request), JSObject(), passing))!.value().object!)
  }

  // 失敗を 500 に変えると、ランタイムは成功とみなしてオリジンに流さない。
  @Test func failsForTheRuntimeOnlyWhenAskedTo() async throws {
    #expect(try await answer("new Request('https://w.test/fail')").status == .internalServerError)
    #expect(passing.asked.isUndefined)
    await #expect(throws: JSException.self) { _ = try await answer("new Request('https://w.test/pass')") }
    #expect(passing.asked.boolean == true)
    await #expect(throws: JSException.self) { _ = try await answer("new Request('https://w.test/pass/invalid')") }
    // 本文はもう読んだので、オリジンには本文のないリクエストが届いてしまう。
    #expect(try await answer("new Request('https://w.test/pass', { method: 'POST', body: 'a' })").status == .internalServerError)
  }

  @Test func tellsWhatCloudflareKnows() async throws {
    let request = "Object.defineProperty(new Request('https://w.test/'), 'cf', { value: { city: '東京', botManagement: { score: 30 } } })"
    #expect(try await answer(request).text == "東京 30")
    #expect(try await answer("new Request('https://w.test/')").text == "- 0")
    let properties = CloudflareProperties(evaluate("{ colo: 'NRT', latitude: '35.6', longitude: 'x', isEUCountry: '1', asn: 4294967295, clientAcceptEncoding: 'zstd' }"))
    #expect(properties?.colo == "NRT")
    #expect(properties?.clientAcceptEncoding == "zstd")
    #expect(properties?.latitude == 35.6)
    #expect(properties?.longitude == nil)
    #expect(properties?.isEUCountry == true)
    #expect(properties?.asn == 4_294_967_295)
    #expect(CloudflareProperties(nil) == nil)
    var made = CloudflareProperties()
    made.country = "JP"
    #expect(made.country == "JP")
  }

  @Test func sendsTheOptions() async throws {
    let fetcher = Fetcher(object: evaluate("{ async fetch(r, o) { this.sent = JSON.stringify([r.redirect, o]); return new Response(); } }"))
    _ = try await fetcher.fetch(Request(url: "https://a.test/"))
    #expect(fetcher.object.sent.string == #"["manual",{}]"#)
    _ = try await fetcher.fetch(Request(url: "https://a.test/"), followsRedirects: true, cf: #"{"cacheTtl":5}"#)
    #expect(fetcher.object.sent.string == #"["manual",{"redirect":"follow","cf":{"cacheTtl":5}}]"#)
    await #expect(throws: WorkersError.self) { _ = try await fetcher.fetch(Request(url: "https://a.test/"), cf: "{") }
  }

  @Test func storesResponses() async throws {
    let cache = Cache(object: evaluate("""
      (() => {
        const store = new Map();
        return { async match(r) { const body = store.get(r.url); return body && new Response(body); }, async put(r, s) { store.set(r.url, await s.arrayBuffer()); }, async delete(r) { return store.delete(r.url); } };
      })()
      """))
    let request = try Request(url: "https://a.test/x")
    #expect(try await cache.match(request) == nil)
    try await cache.put(request, Response("値"))
    #expect(try await cache.match(request)?.text == "値")
    await #expect(throws: WorkersError.bodyTooLarge(limit: 1)) { _ = try await cache.match(request, maximumBodySize: 1) }
    #expect(try await cache.delete(request))
    #expect(try await !cache.delete(request))
    // 送れない応答を 500 に変えて保存すると、キャッシュがエラーを返し続ける。
    await #expect(throws: WorkersError.self) { try await cache.put(request, Response(status: HTTPResponse.Status(code: 999))) }
    #expect(try await cache.match(request) == nil)
  }
}
