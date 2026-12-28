import HTTPTypes
import JavaScriptEventLoop
import JavaScriptKit
import Testing

@testable import CloudflareWorkers

/// Calls each handler once and answers with what the handlers did.
private let rewriter = """
  class {
    handlers = [];
    on(selector, handlers) { if (selector === "!") throw new TypeError("selector"); this.handlers.push(handlers); return this; }
    onDocument(handlers) { this.handlers.push(handlers); return this; }
    transform(response) {
      const log = [];
      const record = (name, more = {}) => new Proxy(more, {
        get: (t, k) => k in t ? t[k] : (...a) => { log.push([name, k, ...a.map((x) => typeof x === "function" ? "f" : x)]); },
        set: (t, k, v) => { if (v === "") throw new TypeError(k); log.push([name, "set", k, v]); return true; },
      });
      const tokens = {
        element: () => record("element", { tagName: "a", removed: false, attributes: new Map([["href", "/"], ["id", "x"]]).entries(), getAttribute: (n) => n === "href" ? "/" : null }),
        text: () => record("text", { text: "t", lastInTextNode: true }), comments: () => record("comment", { text: "c" }), end: () => record("end"),
      };
      const run = async () => { for (const h of this.handlers) for (const k in h) await h[k](tokens[k]()); return JSON.stringify(log); };
      return new Response(new ReadableStream({ async start(c) { try { c.enqueue(new TextEncoder().encode(await run())); c.close(); } catch (e) { c.error(e); } } }), response);
    }
  }
  """

@Suite(.serialized) struct HTMLRewriters {
  init() { JSObject.global["HTMLRewriter"] = .object(evaluate(rewriter)) }

  @Test func givesTheTokensToTheHandlers() async throws {
    let response = try HTMLRewriter()
      .onElement("a") { element in
        #expect(try element.tagName == "a")
        #expect(try element.attributes == [.init(name: "href", value: "/"), .init(name: "id", value: "x")])
        #expect(try element.attribute("href") == "/")
        #expect(try element.attribute("none") == nil)
        #expect(try !element.isRemoved)
        try element.setTagName("b")
        // ランタイムは空の名前を拒む。素の代入だと、そこで Worker が固まる。
        #expect(throws: WorkersError.javaScript(name: "TypeError", message: "tagName")) { try element.setTagName("") }
        // `&` を残すと、`javascript&#58;` がブラウザーで `javascript:` に戻る。
        try element.setAttribute("href", "a&#58;\"é")
        try element.setAttribute("href", rawValue: "&amp;")
        try element.append("<")
        try element.replace(with: .html("<i>"))
      }
      .onText { text in
        #expect(text.text == "t" && text.isLast)
        try text.remove()
      }
      .onComment("a") { try $0.setText("d") }
      .onEnd { try $0.append(.text("e")) }
      .transform(Response(status: .created, headers: [.contentType: "text/html", .contentLength: "1"], body: [1]))
    #expect(response.status == .created)
    #expect(response.headers[.contentType] == "text/html")
    #expect(response.headers[.contentLength] == nil)
    let log = String(decoding: try await response.stream?.bytes() ?? [], as: UTF8.self)
    #expect(
      log
        == #"[["element","set","tagName","b"],["element","setAttribute","href","a&amp;#58;\"é"],["element","setAttribute","href","&amp;"],["element","append","<",{"html":false}],["element","replace","<i>",{"html":true}],["text","remove"],["comment","set","text","d"],["end","append","e",{"html":false}]]"#)
  }

  @Test func failsWithTheHandler() async throws {
    let response = try HTMLRewriter().onElement("a") { _ in throw Failure() }.transform(Response("a"))
    await #expect(throws: WorkersError.self) { _ = try await response.stream?.bytes() }
    #expect(throws: WorkersError.javaScript(name: "TypeError", message: "selector")) { _ = try HTMLRewriter().onElement("!") { _ in } }
  }

  // ランタイムは圧縮されたまま通し、ハンドラーを呼ばない。
  @Test func refusesAnEncodedBody() throws {
    var response = Response(headers: [.contentEncoding: "gzip"], body: [1])
    response.isBodyEncoded = true
    #expect(throws: WorkersError.javaScript(name: "TypeError", message: "HTMLRewriter cannot read an encoded body")) {
      _ = try HTMLRewriter().transform(response)
    }
  }
}
