import JavaScriptEventLoop
import JavaScriptKit
import Testing

@testable import CloudflareWorkers

/// Keeps the active span as the runtime does, in the asynchronous context.
private let tracing = """
  (() => {
    const { AsyncLocalStorage } = process.getBuiltinModule("async_hooks");
    const active = new AsyncLocalStorage(), log = [];
    const make = (name) => ({ name, parent: active.getStore()?.name ?? "root", isTraced: true, ended: 0, notes: [],
      setAttribute(k, v) { this.notes.push([k, v]); }, setStatus(s) { this.notes.push(s); }, end() { this.ended++; } });
    return { log, startSpan(name) { const span = make(name); log.push(span); return span; }, bind: (span, run) => () => active.run(span, run),
      exit() {
        let open, resume;
        new Promise((resolve) => { open = resolve; }).then((nothing) => resume(nothing));
        return Object.assign(new Promise(() => {}), { then(resolve) { resume = resolve; open(); return this; } });
      },
      // Like a binding: takes its time, and belongs to the span in which it was called.
      async use(name, turns) { log.push({ name, parent: active.getStore()?.name ?? "root" }); for (let i = 0; i < turns; i++) await null; },
      parent: (name) => log.find((s) => s.name === name)?.parent, reset() { log.length = 0; },
      parents: () => log.map((s) => `${s.name}<${s.parent}`).sort().join(" "), open: () => log.filter((s) => s.ended === 0).length };
  })()
  """

@Suite struct Traces {
  let runtime = evaluate(tracing)

  func use(_ name: String, turns: Int = 1) async throws { _ = try await runtime.callAsync("use", [name, turns]) }

  @Test func keepsTheParentAcrossAwaits() async throws {
    let value = try await Tracing.withSpan("outer", tracing: runtime) { _ in
      try await use("o1")
      let value = try await Tracing.withSpan("inner", tracing: runtime) { _ in
        try await use("i1")
        try await use("i2")
        return 7
      }
      try await use("o2")
      return value
    }
    try await use("after")
    try await use("later")
    #expect(value == 7)
    #expect(runtime.parents!().string == "after<root i1<inner i2<inner inner<outer later<root o1<outer o2<outer outer<root")
    #expect(runtime.open!().number == 0)
  }

  // 同じ間隔で進むタスクは、JavaScriptKit が 1 つのマイクロタスクでまとめて再開する。
  @Test func keepsSpansApartThatRunAtTheSameTime() async throws {
    func start(_ name: String) -> JSPromise {
      JSPromise.async { () throws(JSException) -> Void in
        do {
          try await Tracing.withSpan(name, tracing: runtime) { _ in for index in 1...3 { try await use("\(name)\(index)") } }
          try await use("after-\(name)")
        } catch {
          throw JSException(message: "\(error)")
        }
      }
    }
    let promises = ["a", "b", "c"].map(start)
    for index in 1...6 { try await use("root\(index)") }
    for promise in promises { _ = try await promise.value() }
    #expect(
      runtime.parents!().string
        == "a1<a a2<a a3<a a<root after-a<root after-b<root after-c<root b1<b b2<b b3<b b<root c1<c c2<c c3<c c<root "
        + "root1<root root2<root root3<root root4<root root5<root root6<root")
  }

  // 長さの違う 2 つが同じときに終わると、続きが相手のスパンに付いていた。
  @Test func keepsApartWhatFollowsSpansThatEndTogether() async throws {
    func start(_ name: String, _ count: Int, _ turns: Int) -> JSPromise {
      JSPromise.async { () throws(JSException) -> Void in
        do {
          if count > 0 {
            try await Tracing.withSpan(name, tracing: runtime) { _ in for _ in 0..<count { try await use("in-\(name)", turns: turns) } }
          } else {
            try await use("plain", turns: turns)
          }
          try await use("after-\(name)")
        } catch {
          throw JSException(message: "\(error)")
        }
      }
    }
    var wrong: [String] = []
    for (first, second) in [(1, 1), (1, 2), (2, 3), (1, 0)] {
      for (i, j) in (0..<100).map({ ($0 / 10, $0 % 10) }) {
        _ = runtime.reset!()
        for promise in [start("a", first, i), start("b", second, j)] { _ = try await promise.value() }
        let found = ["after-a", "after-b", "in-a"].map { runtime.parent!($0).string ?? "none" }
        if found != ["root", "root", "a"] { wrong.append("\(first) \(second) \(i) \(j) \(found)") }
      }
    }
    #expect(wrong == [])
  }

  @Test func givesTheSpanToWorkThatGoesOn() async throws {
    var wrong: [String] = []
    for (i, j) in (0..<100).map({ ($0 / 10, $0 % 10) }) {
      _ = runtime.reset!()
      let other = JSPromise.async { () throws(JSException) -> Void in
        for index in 1...3 { _ = try? await use("other\(index)", turns: i) }
      }
      let later = try await Tracing.withSpan("a", tracing: runtime) { _ in
        JSPromise.background { () throws(JSException) -> Void in
          for index in 1...3 { _ = try? await use("later\(index)", turns: j) }
        }
      }
      try await use("after")
      _ = try await later.value()
      _ = try await other.value()
      let found = ["other1", "other2", "other3", "after", "later1", "later2", "later3"].map { runtime.parent!($0).string ?? "none" }
      if found != ["root", "root", "root", "root", "a", "a", "a"] { wrong.append("\(i) \(j) \(found)") }
    }
    #expect(wrong == [])
    let failing = try await Tracing.withSpan("a", tracing: runtime) { _ in
      JSPromise.background { () throws(JSException) -> Void in throw JSException(message: "no") }
    }
    await #expect(throws: JSException.self) { _ = try await failing.value() }
  }

  // 途中でやめたストリームの後始末も、裏で進む仕事になる。
  @Test func keepsOthersApartFromTheCleanupOfAStream() async throws {
    var wrong: [String] = []
    for (i, j) in (0..<72).map({ ($0 / 8, $0 % 8) }) {
      _ = runtime.reset!()
      let other = JSPromise.async { () throws(JSException) -> Void in
        for index in 1...3 { _ = try? await use("other\(index)", turns: i) }
      }
      try await Tracing.withSpan("a", tracing: runtime) { _ in
        try await use("in", turns: j)
        for try await _ in ByteStream(evaluate("new ReadableStream({ start(c) { c.enqueue(new Uint8Array(1)); } })")) { break }
      }
      _ = try await other.value()
      let found = ["other1", "other2", "other3"].map { runtime.parent!($0).string ?? "none" }
      if found != ["root", "root", "root"] { wrong.append("\(i) \(j) \(found)") }
    }
    #expect(wrong == [])
  }

  @Test func givesTheSpanToChildTasks() async throws {
    let box = Shared(runtime: runtime)
    try await Tracing.withSpan("parent", tracing: runtime) { _ in
      try await withThrowingTaskGroup(of: Void.self) { group in
        for name in ["x", "y"] {
          group.addTask {
            try await Tracing.withSpan(name, tracing: box.runtime) { _ in for index in 1...3 { _ = try await box.runtime.callAsync("use", ["\(name)\(index)", 1]) } }
            _ = try await box.runtime.callAsync("use", ["after-\(name)", 1])
          }
        }
        try await group.waitForAll()
      }
    }
    #expect(
      runtime.parents!().string
        == "after-x<parent after-y<parent parent<root x1<x x2<x x3<x x<parent y1<y y2<y y3<y y<parent")
  }

  @Test func endsAfterAnErrorWithoutItsText() async throws {
    await #expect(throws: DescribedError("secret")) {
      try await Tracing.withSpan("a", tracing: runtime) { span in
        span.setAttribute("text", "値")
        span.setAttribute("count", 3)
        span.setAttribute("share", 0.5)
        span.setAttribute("ok", true)
        try await use("a1")
        throw DescribedError("secret")
      }
    }
    try await use("after")
    #expect(runtime.parents!().string == "a1<a a<root after<root")
    #expect(runtime.open!().number == 0)
    #expect(JSObject.global.JSON.object?.stringify?(runtime.log[0].notes).string == #"[["text","値"],["count",3],["share",0.5],["ok",true],{"code":"error"}]"#)
  }

  @Test(arguments: [
    "undefined", "({})", "({ startSpan() { throw new Error('no'); }, bind() {} })", "({ startSpan() {}, bind() {} })",
    "({ startSpan: () => ({ isTraced: false, end() {} }), bind() { throw new Error('unused'); } })",
    "({ startSpan: () => ({ isTraced: false, end() { throw new Error('end'); }, setStatus() { throw new Error('status'); } }), bind() {} })",
  ])
  func runsTheBodyWithoutATrace(_ runtime: String) async throws {
    let object = JSObject.global.eval!(runtime).object
    let traced = try await Tracing.withSpan("a", tracing: object) { span in
      span.setAttribute("k", "v")
      span.setError("e")
      _ = try await self.runtime.callAsync("use", ["a", 1])
      return span.isTraced
    }
    #expect(!traced)
    await #expect(throws: DescribedError("x")) { try await Tracing.withSpan("a", tracing: object) { _ in throw DescribedError("x") } }
  }
}

/// Workers and these tests have one thread.
private struct Shared: @unchecked Sendable { let runtime: JSObject }
