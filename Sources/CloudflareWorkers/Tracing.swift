import JavaScriptEventLoop
import JavaScriptKit

/// Shows parts of your own code in the traces of Workers, next to those of `fetch`, KV and the like.
///
/// It needs `observability.traces.enabled` in `wrangler.jsonc`.
public enum Tracing {
  /// Runs `body` in a span with this name. What happens in it, also after an `await`, belongs to the span: other spans, and
  /// those that the runtime makes for `fetch` and the bindings.
  ///
  /// The span ends when `body` returns or throws. After an error it has the status `error`, without the text of the error. If
  /// the request is not traced, only `body` runs.
  ///
  /// Tasks of `async let` and of task groups belong to the span as well, and so does what you start in it with
  /// `ExecutionContext.waitUntil`.
  ///
  /// With Embedded Swift, in functions of the main actor, and where you start a `Task { }` of your own in a span, tasks that go
  /// on at the very same time can be mixed up: what one of them does then appears in the span of another. One task after the
  /// other is always right.
  ///
  /// The runtime cuts the name of a span at 64 bytes.
  public static func withSpan<Value>(
    _ name: String, _ body: @escaping (Span) async throws -> Value
  ) async throws -> Value {
    try await withSpan(name, tracing: JSObject.global["__swiftRuntime"].object?["tracing"].object, body)
  }

  static func withSpan<Value>(
    _ name: String, tracing: JSObject?, _ body: @escaping (Span) async throws -> Value
  ) async throws -> Value {
    guard let object = try? tracing?.call("startSpan", [name]).object else { return try await body(Span(object: nil)) }
    let span = Span(object: object)
    guard span.isTraced, let tracing, let executor = SpanExecutor(tracing: tracing, span: object),
      let exit = (try? tracing.call("exit")).flatMap({ JSPromise(from: $0) })
    else {
      defer { span.end() }
      return try await body(span)
    }
    let work = SpanWork(body, in: span, on: executor, exit)
    #if hasFeature(Embedded)
    await SpanActor(executor: executor).run(work)
    await work.leave()
    #else
    // Leaves while still on the executor. If the task went back to the queue of JavaScriptKit in the context of the span, it
    // would take the other tasks there with it.
    await withTaskExecutorPreference(executor) {
      await work.run()
      await work.leave()
    }
    #endif
    return try work.result.get()
  }
}

/// A part of a trace. Valid only in the closure of `Tracing.withSpan`.
public struct Span {
  let object: JSObject?

  /// Whether the span is recorded. If it is not, you can save the work of finding out attributes.
  public var isTraced: Bool { (try? object?.property("isTraced"))?.boolean ?? false }

  /// Attributes are stored with the trace, so leave out secrets and personal data. One span holds about 64 KB
  /// of them.
  public func setAttribute(_ name: String, _ value: String) { set(name, value) }
  public func setAttribute(_ name: String, _ value: Bool) { set(name, value) }
  public func setAttribute(_ name: String, _ value: Double) { set(name, value) }
  public func setAttribute(_ name: String, _ value: Int) { set(name, value) }

  /// Marks the span as failed, for an error that you handle in it.
  public func setError(_ message: String) { setStatus("error", message) }

  func setStatus(_ code: String, _ message: String? = nil) {
    _ = try? object?.call("setStatus", [makeObject(["code": code, "message": message])])
  }

  func end() { _ = try? object?.call("end") }

  private func set(_ name: String, _ value: any ConvertibleToJSValue) { _ = try? object?.call("setAttribute", [name, value]) }
}

// The runtime keeps the active span in the asynchronous context of JavaScript. JavaScriptKit resumes the tasks of Swift
// together, in the context of the one that was first. So `enterSpan` would not reach the Swift code in it. This makes the
// span active again for each piece of a task, as workers-rs does.
#if hasFeature(Embedded)
// Embedded Swift has no `withTaskExecutorPreference`. Functions that stay on the actor of their caller do nearly the same. But
// each `await` resumes in the queue of JavaScriptKit before it returns to the actor, and so can still reach other tasks.
private actor SpanActor {
  private nonisolated let executor: SpanExecutor
  nonisolated var unownedExecutor: UnownedSerialExecutor { unsafe executor.asUnownedSerialExecutor() }

  init(executor: SpanExecutor) { self.executor = executor }

  final func run<Value>(_ work: SpanWork<Value>) async { await work.run() }
}

private typealias SpanExecutorKind = SerialExecutor
#else
private typealias SpanExecutorKind = TaskExecutor
#endif

/// The body of a span, with what has to happen at its end. Workers has one thread, so it can go to another actor.
private final class SpanWork<Value>: @unchecked Sendable {
  private let body: (Span) async throws -> Value
  private let span: Span
  private let executor: SpanExecutor
  /// Goes on in the context outside of the span, in which it was made. Without it, what follows would belong to the span too.
  private let exit: JSPromise
  private(set) var result: Result<Value, any Error> = .failure(CancellationError())

  init(_ body: @escaping (Span) async throws -> Value, in span: Span, on executor: SpanExecutor, _ exit: JSPromise) {
    self.body = body
    self.span = span
    self.executor = executor
    self.exit = exit
  }

  func run() async {
    do {
      result = .success(try await body(span))
    } catch {
      span.setStatus("error")
      result = .failure(error)
    }
    span.end()
    executor.finish()
  }

  func leave() async { _ = try? await exit.value() }
}

private final class SpanExecutor: SpanExecutorKind, @unchecked Sendable {
  /// The one whose job is running, if its span has not ended.
  nonisolated(unsafe) private(set) static var current: SpanExecutor?

  private let tracing: JSObject
  private let span: JSObject
  private var jobs: [UnownedJob] = []
  /// Makes the span active and runs the next job.
  private var runNext: JSObject?

  init?(tracing: JSObject, span: JSObject) {
    self.tracing = tracing
    self.span = span
    let run = JSClosure { [self] _ in
      runJob()
      return .undefined
    }
    guard let bound = try? tracing.call("bind", [span, run]).object else { return nil }
    runNext = bound
  }

  /// Another one for the same span, for a task that goes on after this one has finished.
  func another() -> SpanExecutor? { SpanExecutor(tracing: tracing, span: span) }

  func enqueue(_ job: consuming ExecutorJob) {
    jobs.append(UnownedJob(job))
    guard let runNext else { return JavaScriptEventLoop.shared.queueMicrotask { self.runJob() } }
    _ = JSObject.global.queueMicrotask.function?(runNext)
  }

  /// Leaves the span, and breaks the cycle with the closure. Jobs that follow run in the context of whoever resumes them.
  func finish() {
    runNext = nil
    unsafe Self.current = nil
  }

  private func runJob() {
    let job = jobs.removeFirst()
    unsafe Self.current = runNext == nil ? nil : self
    defer { unsafe Self.current = nil }
    #if hasFeature(Embedded)
    unsafe job.runSynchronously(on: asUnownedSerialExecutor())
    #else
    unsafe job.runSynchronously(on: asUnownedTaskExecutor())
    #endif
  }

  #if hasFeature(Embedded)
  func asUnownedSerialExecutor() -> UnownedSerialExecutor { unsafe UnownedSerialExecutor(ordinary: self) }
  #endif
}

extension JSPromise {
  /// Like `async`, for work that goes on by itself and belongs to the span in which it starts.
  static func background(_ body: @escaping () async throws(JSException) -> Void) -> JSPromise {
    #if !hasFeature(Embedded)
    if let executor = unsafe SpanExecutor.current?.another() {
      return JSPromise { resolve in
        let work = BackgroundWork(body: body, resolve: resolve)
        Task(executorPreference: executor) {
          await work.run()
          executor.finish()
        }
      }
    }
    #endif
    return .async { () throws(JSException) -> Void in try await body() }
  }
}

#if !hasFeature(Embedded)
private struct BackgroundWork: @unchecked Sendable {
  let body: () async throws(JSException) -> Void
  let resolve: (JSPromise.Result) -> Void

  func run() async {
    do {
      try await body()
      resolve(.success(.undefined))
    } catch {
      resolve(.failure(error.thrownValue))
    }
  }
}
#endif
