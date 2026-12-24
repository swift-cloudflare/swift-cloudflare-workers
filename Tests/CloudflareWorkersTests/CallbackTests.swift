import JavaScriptEventLoop
import JavaScriptKit
import Testing

@testable import CloudflareWorkers

/// Frees what JavaScript can no longer reach, and runs the finalizers.
private func collectGarbage() async throws {
  _ = try await JSPromise(evaluate("""
    (async () => {
      process.getBuiltinModule("v8").setFlagsFromString("--expose-gc");
      const gc = process.getBuiltinModule("vm").runInNewContext("gc");
      for (let i = 0; i < 5; i++) { await new Promise((done) => setTimeout(done, 1)); gc(); }
      await new Promise((done) => setTimeout(done, 1));
    })()
    """))!.value()
}

private final class Marker {
  let onEnd: () -> Void
  init(_ onEnd: @escaping () -> Void) { self.onEnd = onEnd }
  deinit { onEnd() }
}

// ほかのテストも同時に関数を作るので、全体の数ではなく、1 つずつ解放されたかで確かめる。
@Suite struct Callbacks {
  // JSPromise.value に戻すと、呼ばれなかったほうの関数が残って失敗する。
  @Test func freesBothFunctionsOfAnAwait() async throws {
    let object = evaluate("""
      { refs: [], watch(p) { p.then = (a, b) => { this.refs.push(new WeakRef(a), new WeakRef(b)); return Promise.prototype.then.call(p, a, b); }; return p; },
        ok() { return this.watch(Promise.resolve(1)); }, fail() { return this.watch(Promise.reject(new Error("x"))); },
        left() { return this.refs.filter((r) => r.deref()).length; } }
      """)
    let value = try await object.callAsync("ok")
    #expect(value.number == 1)
    await #expect(throws: WorkersError.javaScript(name: "Error", message: "x")) { _ = try await object.callAsync("fail") }
    try await collectGarbage()
    #expect(object.refs.length.number == 4)
    #expect(object.left!().number == 0)
  }

  @Test func throwsWhenAPromiseRefusesToBeAwaited() async throws {
    let object = evaluate("{ run() { return Object.assign(Promise.resolve(), { then() { throw new Error('then'); } }); } }")
    await #expect(throws: WorkersError.javaScript(name: "Error", message: "then")) { _ = try await object.callAsync("run") }
  }

  // 表を書き換えている最中に、捕まえた値の deinit がまた表に触ると止まる。
  @Test func freesAFunctionThatFreesAnother() {
    let inner = Callback { _ in .undefined }
    func make() -> Callback {
      let marker = Marker { inner.release() }
      return Callback { _ in withExtendedLifetime(marker) { .undefined } }
    }
    make().release()
  }

  @Test func freesWhatNeverRan() async throws {
    var ended = 0
    let refusing = evaluate("{ storage: {}, blockConcurrencyWhile: async () => { throw new Error('no'); } }")
    func block() async throws {
      let marker = Marker { ended += 1 }
      let state = try DurableObjectState(object: refusing, transact: evaluate("{ f() { throw new Error('no'); } }")["f"].function!)
      await #expect(throws: WorkersError.self) { try await state.blockConcurrency { withExtendedLifetime(marker) {} } }
      #expect(throws: WorkersError.javaScript(name: "Error", message: "no")) { try state.storage.transaction { withExtendedLifetime(marker) {} } }
    }
    try await block()
    #expect(ended == 1)
  }

  @Test func freesAReleasedFunction() {
    var ended = false
    func make() -> Callback {
      let marker = Marker { ended = true }
      return Callback { arguments in withExtendedLifetime(marker) { arguments[1] } }
    }
    let callback = make()
    #expect(callback.function(1, "値").string == "値")
    #expect(!ended)
    callback.release()
    #expect(ended)
    #expect(callback.function(1, 2).isUndefined)
  }

  @Test func freesAFunctionThatJavaScriptDropped() async throws {
    var ended = 0
    let holder = JSObject()
    func add(_ name: String) {
      let marker = Marker { ended += 1 }
      holder[name] = .object(Callback.async { _ throws(JSException) -> JSValue in withExtendedLifetime(marker) { .number(5) } })
    }
    add("a")
    add("b")
    holder["b"] = .undefined
    try await collectGarbage()
    #expect(ended == 1)
    let value = try await holder.callAsync("a")
    #expect(value.number == 5)
    holder["a"] = .undefined
    try await collectGarbage()
    #expect(ended == 2)
  }
}
