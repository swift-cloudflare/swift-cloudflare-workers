import JavaScriptEventLoop
import JavaScriptKit

/// A JavaScript function that runs Swift code, and that can be freed.
///
/// Workaround for https://github.com/swift-cloudflare/swift-cloudflare-workers/issues/73: a `JSClosure` and what it captures
/// stay in memory forever. So there is only one, and each function is that one with its number bound as the first argument.
final class Callback {
  let function: JSObject
  private let number: Int

  /// Call `release` when JavaScript does not need the function any more.
  init(_ body: @escaping ([JSValue]) -> JSValue) {
    (number, function) = unsafe callbacks.add(body)
  }

  func release() {
    unsafe callbacks.remove(number)
  }

  /// A function that lives as long as JavaScript can reach it. `body` must not capture anything that leads back to it.
  static func collected(_ body: @escaping ([JSValue]) -> JSValue) -> JSObject {
    let callback = Callback(body)
    unsafe callbacks.releaseWithFunction(callback.function, callback.number)
    return callback.function
  }

  /// Like `collected`, for a function that returns a promise.
  static func async(_ body: @escaping ([JSValue]) async throws(JSException) -> JSValue) -> JSObject {
    collected { arguments in promise { () throws(JSException) in try await body(arguments) } }
  }

  /// Runs `body` and returns the promise of its result.
  static func promise(_ body: @escaping () async throws(JSException) -> JSValue) -> JSValue {
    JSPromise.async { () throws(JSException) -> JSValue in try await body() }.jsValue
  }

}

// Workers has one thread.
nonisolated(unsafe) private let callbacks = CallbackTable()

private final class CallbackTable {
  private(set) var bodies: [Int: ([JSValue]) -> JSValue] = [:]
  private var last = 0
  private var call: JSClosure?
  private var registry: JSObject?

  func add(_ body: @escaping ([JSValue]) -> JSValue) -> (Int, JSObject) {
    let call = call ?? JSClosure { arguments in
      guard let number = arguments.first?.number, let body = self.bodies[Int(number)] else { return .undefined }
      return body(Array(arguments.dropFirst()))
    }
    self.call = call
    repeat { last = last == .max ? 1 : last + 1 } while bodies[last] != nil
    bodies[last] = body
    return (last, call["bind"].function!(this: call, JSValue.undefined, last).object!)
  }

  func remove(_ number: Int) {
    // What the function captured must end after the table has changed, because it can use the table itself.
    let body = bodies.removeValue(forKey: number)
    withExtendedLifetime(body) {}
  }

  func releaseWithFunction(_ function: JSObject, _ number: Int) {
    if registry == nil {
      registry = JSObject.global.FinalizationRegistry.function?.new(
        JSClosure { arguments in
          if let number = arguments.first?.number { self.remove(Int(number)) }
          return .undefined
        })
    }
    _ = registry?["register"].function?(this: registry!, function, number)
  }
}

enum PromiseOutcome {
  case fulfilled(JSValue)
  case rejected(JSValue)
}

extension JSPromise {
  /// Use this instead of `value`, which leaves one of its two closures in memory. See `Callback`.
  func outcome() async -> PromiseOutcome {
    var outcome = PromiseOutcome.rejected(.undefined)
    var hasSettled = false
    var used: [Callback] = []
    defer { for callback in used { callback.release() } }
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let fulfilled = Callback {
        guard !hasSettled else { return .undefined }
        hasSettled = true
        outcome = .fulfilled($0.first ?? .undefined)
        continuation.resume()
        return .undefined
      }
      let rejected = Callback {
        guard !hasSettled else { return .undefined }
        hasSettled = true
        outcome = .rejected($0.first ?? .undefined)
        continuation.resume()
        return .undefined
      }
      used = [fulfilled, rejected]
      do {
        guard let then = jsObject["then"].function else { throw WorkersError.unexpectedValue("Promise") }
        _ = try then.throws(this: jsObject, arguments: [fulfilled.function, rejected.function])
      } catch {
        guard !hasSettled else { return }
        hasSettled = true
        outcome = .rejected((error as? JSException)?.thrownValue ?? .undefined)
        continuation.resume()
      }
    }
    return outcome
  }
}
