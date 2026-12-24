import JavaScriptEventLoop
import JavaScriptKit
import Testing

@testable import CloudflareWorkers

private let images = """
  (() => {
    const log = [];
    const make = (name) => ({ name, transform(o) { log.push([name, "transform", o]); return this; }, draw(i, o) { log.push([name, "draw", i.name, o]); return this; },
      async output(o) { log.push([name, "output", o]); if (o.format === "x") throw new Error("9400"); return { contentType: () => o.format, image: () => new Response("bytes").body }; } });
    return { log, async info(s) { const text = await new Response(s).text(); return text === "svg" ? { format: "image/svg+xml" } : text === "" ? null : { format: "image/png", fileSize: 5e9, width: 8, height: 4 }; },
      input: (s) => make("image"), text: (t, o) => { log.push([t, o]); return make("text"); } };
  })()
  """

private func stream(_ text: String) -> ByteStream { ByteStream(evaluate("new Response('\(text)').body")) }

@Suite struct ImagesAndBrowsers {
  @Test func readsWhatAnImageIs() async throws {
    let images = Images(object: evaluate(images))
    #expect(try await images.info(stream("a")) == .init(format: "image/png", fileSize: 5_000_000_000, width: 8, height: 4))
    #expect(try await images.info(stream("svg")) == .init(format: "image/svg+xml", fileSize: nil, width: nil, height: nil))
    await #expect(throws: WorkersError.unexpectedValue("info")) { _ = try await images.info(stream("")) }
  }

  @Test func sendsTheSteps() async throws {
    let env = Env(object: JSObject())
    env.object["IMAGES"] = .object(evaluate(images))
    let images = try env.images("IMAGES")
    let label = try images.text("値", options: #"{"size":20}"#)
    let output = try await images.input(stream("a")).resized(width: 5, fit: .scaleDown).draw(label, options: #"{"top":1}"#).transformed(#"{"blur":2}"#)
      .output("image/webp", quality: 80)
    #expect(output.contentType == "image/webp")
    #expect(try await output.stream.bytes() == Array("bytes".utf8))
    #expect(
      try stringifyJSON(images.object["log"])
        == #"[["image","transform",{"width":5,"fit":"scale-down"}],["値",{"size":20}],["image","draw","text",{"top":1}],["image","transform",{"blur":2}],["image","output",{"format":"image/webp","quality":80}]]"#)
    await #expect(throws: WorkersError.javaScript(name: "Error", message: "9400")) { _ = try await images.input(stream("a")).output("x") }
    #expect(throws: WorkersError.missingBinding("NONE")) { _ = try env.images("NONE") }
  }

  // ランタイムの変換器は書き換わるので、そのまま使うと、分けたつもりの手順が混ざる。
  @Test func keepsTheStepsOfEachImageApart() async throws {
    let images = Images(object: evaluate(images))
    let base = images.input(stream("a")).resized(width: 9)
    let small = base.resized(width: 1)
    _ = base.resized(width: 2)
    _ = try await small.output("image/png")
    #expect(
      try stringifyJSON(images.object["log"])
        == #"[["image","transform",{"width":9}],["image","transform",{"width":1}],["image","output",{"format":"image/png"}]]"#)
  }

  // ローカルのバインディングは別の Worker の代理で、関数の apply を相手のメソッド名と受け取る。
  @Test func callsABrowserThatIsElsewhere() async throws {
    let browser = Browser(object: evaluate("""
      { quickAction: new Proxy(async () => new Response("a"), { get(target, name) { return () => { throw new TypeError("no method " + String(name)); }; } }) }
      """))
    #expect(try await browser.run(.pdf, "{}").body() == Array("a".utf8))
  }

  @Test func runsActionsOfABrowser() async throws {
    let env = Env(object: evaluate("{ BROWSER: { async quickAction(a, o) { return new Response(JSON.stringify([a, o]), { status: 422 }); } } }"))
    let response = try await env.browser("BROWSER").run(.accessibilityTree, #"{"html":"<p>"}"#)
    #expect(response.status.code == 422)
    #expect(try await response.body() == Array(#"["accessibilityTree",{"html":"<p>"}]"#.utf8))
    await #expect(throws: WorkersError.self) { _ = try await env.browser("BROWSER").run(.pdf, "{") }
  }
}
