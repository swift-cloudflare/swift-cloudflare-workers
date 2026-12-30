import JavaScriptEventLoop
import JavaScriptKit
import Testing

@testable import CloudflareWorkers

/// 1 時間より長い `setTimeout` を、記録してすぐに終わらせる。短いものは本物に任せる。
private let recorder = """
  (() => {
    const { setTimeout, clearTimeout } = globalThis, seen = { delays: [], pending: new Set() };
    globalThis.setTimeout = (run, delay, ...rest) => {
      if (delay < 3_600_000) return setTimeout(run, delay, ...rest);
      seen.delays.push(delay);
      const id = delay === 3_600_000 ? setTimeout(run, delay) : setTimeout(run, 0);
      if (delay === 3_600_000) seen.pending.add(id);
      return id;
    };
    globalThis.clearTimeout = (id) => { seen.pending.delete(id); return clearTimeout(id); };
    seen.restore = () => Object.assign(globalThis, { setTimeout, clearTimeout });
    return seen;
  })()
  """

@Suite(.serialized) struct Sleeping {
  @Test func waits() async throws {
    let clock = ContinuousClock()
    let waited = try await clock.measure { try await pause(for: .milliseconds(50)) }
    // Node.js のタイマーは、1 ミリ秒ほど早く終わることがある。
    #expect(waited >= .milliseconds(48))
    #expect(waited < .seconds(5))
  }

  @Test func doesNotWaitForNothing() async throws {
    let seen = evaluate("{ delays: [] }")
    let original = JSObject.global.setTimeout
    defer { JSObject.global["setTimeout"] = original }
    // 負の値は、ほかのタイマーと区別できるので残す。
    JSObject.global["setTimeout"] = JSObject.global.eval!(
      "(seen, original) => (run, delay, ...rest) => { if (delay <= 0) seen.delays.push(delay); return original(run, delay, ...rest); }"
    ).function!(seen, original)
    for duration in [Duration.zero, .milliseconds(-5), .seconds(-1_000_000_000)] { try await pause(for: duration) }
    #expect(try stringifyJSON(seen["delays"]) == "[0,0,0]")
  }

  // `setTimeout` は 2^31 ミリ秒以上を渡すと、待たずに終わる。
  @Test func splitsWhatIsTooLongForOneTimer() async throws {
    let seen = evaluate(recorder)
    defer { _ = seen.restore!() }
    try await pause(for: .seconds(30 * 24 * 60 * 60))
    #expect(try stringifyJSON(seen["delays"]) == "[2147483647,444516353]")
  }

  @Test func endsWhenTheTaskIsCancelled() async throws {
    let seen = evaluate(recorder)
    defer { _ = seen.restore!() }
    let task = Task { try await pause(for: .seconds(3600)) }
    try await pause(for: .milliseconds(20))
    #expect(seen.pending.size.number == 1)
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    // 残っていると、Worker の実行が終わるのを妨げうる。
    #expect(seen.pending.size.number == 0)
    #expect(try stringifyJSON(seen["delays"]) == "[3600000]")
  }

  // 長い待ちは、タイマーをいくつか続けて使う。2 つ目の途中でも終わる。
  @Test func endsInALaterTimer() async throws {
    let seen = evaluate(recorder)
    defer { _ = seen.restore!() }
    let task = Task { try await pause(for: .milliseconds(Int64(2_147_483_647) + 3_600_000)) }
    while seen.pending.size.number == 0 { try await pause(for: .milliseconds(5)) }
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(try stringifyJSON(seen["delays"]) == "[2147483647,3600000]")
    #expect(seen.pending.size.number == 0)
  }

  @Test func failsWhenTheRuntimeRefusesTheTimer() async throws {
    let original = JSObject.global.setTimeout
    defer { JSObject.global["setTimeout"] = original }
    JSObject.global["setTimeout"] = JSObject.global.eval!(
      "(original) => (run, delay, ...rest) => { if (delay === 7_200_000) throw new Error('too many'); return original(run, delay, ...rest); }"
    ).function!(original)
    await #expect(throws: WorkersError.javaScript(name: "Error", message: "too many")) { try await pause(for: .seconds(7200)) }
  }

  // Node.js 互換のタイマーを有効にした Worker では、`setTimeout` が関数を持ったままのオブジェクトを返す。
  @Test func freesACancelledTimer() async throws {
    let seen = evaluate("{ refs: [], left() { return this.refs.filter((ref) => ref.deref()).length; } }")
    let original = JSObject.global.setTimeout, originalClear = JSObject.global.clearTimeout
    defer {
      JSObject.global["setTimeout"] = original
      JSObject.global["clearTimeout"] = originalClear
    }
    JSObject.global["setTimeout"] = JSObject.global.eval!(
      "(seen, original) => (run, delay, ...rest) => { if (delay !== 7_200_000) return original(run, delay, ...rest); seen.refs.push(new WeakRef(run)); return { run }; }"
    ).function!(seen, original)
    JSObject.global["clearTimeout"] = JSObject.global.eval!("(original) => (id) => { if (!id?.run) original(id); }").function!(originalClear)
    for _ in 0..<5 {
      let count = seen.refs.length.number ?? 0
      let task = Task { try await pause(for: .seconds(7200)) }
      while seen.refs.length.number == count { try await pause(for: .milliseconds(1)) }
      task.cancel()
      await #expect(throws: CancellationError.self) { try await task.value }
    }
    try await collectGarbage()
    #expect(seen.refs.length.number == 5)
    #expect(seen.left!().number == 0)
  }

  @Test func doesNotStartInACancelledTask() async throws {
    let seen = evaluate(recorder)
    defer { _ = seen.restore!() }
    let task = Task {
      while !Task.isCancelled { await Task.yield() }
      try await pause(for: .seconds(3600))
    }
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(try stringifyJSON(seen["delays"]) == "[]")
  }

  @Test func waitsManyAtOnce() async throws {
    let order = try await withThrowingTaskGroup(of: Int.self) { group in
      for delay in [60, 20, 40] { group.addTask { try await pause(for: .milliseconds(delay)); return delay } }
      return try await group.reduce(into: []) { $0.append($1) }
    }
    #expect(order == [20, 40, 60])
  }
}
