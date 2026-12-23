import HTTPTypes
import JavaScriptEventLoop
import JavaScriptKit
import Testing

@testable import CloudflareWorkers

/// Sends one chunk and then fails.
private let broken = """
  new ReadableStream({
    pull(controller) {
      if (this.sent) return controller.error(new TypeError("secret"));
      this.sent = true;
      controller.enqueue(new Uint8Array([1, 2]));
    },
  })
  """

private struct Echo: Worker {
  func fetch(_ request: Request, env: Env, context: ExecutionContext) async throws -> Response { Response(request.text) }
}

private struct Careful: Worker {
  func maximumBodySize(for request: HTTPRequest) -> Int? { 10 }

  func responseToUnreadableBody(for request: HTTPRequest, error: WorkersError) -> Response {
    Response("\(request.path ?? "") \(error)", status: .badRequest)
  }

  func fetch(_ request: Request, env: Env, context: ExecutionContext) async throws -> Response { Response(request.text) }
}

@Suite struct IncomingResponses {
  private func fetcher(_ response: String) -> Fetcher {
    Fetcher(object: evaluate("{ async fetch() { return \(response); } }"))
  }

  @Test func givesTheStatusOfAResponseWhoseBodyBreaksOff() async throws {
    let request = try Request(url: "https://example.test/")
    let response = try await fetcher(#"new Response(\#(broken), { status: 201, headers: { "X-A": "1" } })"#).open(request)
    #expect(response.status == .created)
    #expect(response.headers[HTTPField.Name("x-a")!] == "1")
    await #expect(throws: WorkersError.javaScript(name: "TypeError", message: "secret")) { try await response.body() }
    await #expect(throws: WorkersError.self) {
      try await fetcher("new Response(\(broken))").fetch(request)
    }
  }

  @Test func readsTheBodyUpToTheLimit() async throws {
    let request = try Request(url: "https://example.test/")
    let fetcher = fetcher(#"new Response("four")"#)
    #expect(try await fetcher.open(request).body(maximumSize: 4) == Array("four".utf8))
    await #expect(throws: WorkersError.bodyTooLarge(limit: 3)) { try await fetcher.open(request).body(maximumSize: 3) }
    #expect(try await self.fetcher("new Response(null)").open(request).body() == [])
  }

  @Test func cancelsTheBody() async throws {
    let state = evaluate("{ cancelled: false }")
    JSObject.global["cancelState"] = .object(state)
    let stream = "new ReadableStream({ cancel() { cancelState.cancelled = true; } })"
    let request = try Request(url: "https://example.test/")
    await (try fetcher("new Response(\(stream))").open(request)).cancel()
    #expect(state["cancelled"].boolean == true)
    await (try fetcher("new Response(null)").open(request)).cancel()
  }

  @Test func answersARequestWhoseBodyBreaksOff() async throws {
    let request = #"new Request("https://example.test/a", { method: "POST", duplex: "half", body: \#(broken) })"#
    func send(_ handlers: JSObject) async throws -> Response {
      let returned = handlers["fetch"].function!(evaluate(request), evaluate("{}"), evaluate("{}"))
      return try await Response(JSPromise(from: returned)!.value().object!)
    }
    let careful = try await send(Careful.handlers(for: Careful()))
    #expect(careful.status == .badRequest)
    #expect(careful.text == #"/a javaScript(name: "TypeError", message: "secret")"#)
    let standard = try await send(Echo.handlers(for: Echo()))
    #expect(standard.status == .internalServerError)
    #expect(standard.text == "Internal Server Error")
  }
}
