import JavaScriptKit
import Testing

@testable import CloudflareWorkers

@Suite struct Consoles {
  @Test func writesWithTheLevelOfTheFunction() {
    let console = JSObject.global.console
    let recorder = JSObject.global.eval!(
      "(calls) => new Proxy({}, { get: (_, level) => (...values) => { calls.push([level, ...values]); } })"
    ).object!
    let list = JSObject.global.Array.function!.new()
    JSObject.global["console"] = recorder(list)
    Console.debug("a")
    Console.log("二")
    Console.info("")
    Console.warn("d\n")
    Console.error("e")
    // テストの出力も console を通る。戻す前に判定すると、失敗の説明が消える。
    JSObject.global["console"] = console
    let written = JSObject.global.JSON.object?.stringify?(list).string
    #expect(written == #"[["debug","a"],["log","二"],["info",""],["warn","d\n"],["error","e"]]"#)
  }
}
