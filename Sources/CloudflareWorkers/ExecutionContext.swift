import JavaScriptEventLoop
import JavaScriptKit

public struct ExecutionContext {
  let object: JSObject
  let failure = FailureMode()

  init(object: JSObject) { self.object = object }

  /// Sends the request on to the origin server if `fetch` throws or its response is invalid, instead of answering with
  /// status 500.
  ///
  /// It needs a route on a domain with an origin. A request with a body still gets status 500, because its body was read
  /// already and would not reach the origin.
  public func passThroughOnException() throws(WorkersError) {
    _ = try object.call("passThroughOnException")
    failure.passesThrough = true
  }

  /// Keeps the Worker running after the response is sent. Errors go to the log.
  public func waitUntil(_ operation: @escaping () async throws -> Void) throws(WorkersError) {
    let promise = JSPromise.background { () throws(JSException) -> Void in
      do {
        try await operation()
      } catch {
        Console.error("Uncaught error in waitUntil: \(describe(error))")
      }
    }
    _ = try object.call("waitUntil", [promise])
  }
}

/// Shared by the copies of an `ExecutionContext`.
final class FailureMode {
  var passesThrough = false
}
