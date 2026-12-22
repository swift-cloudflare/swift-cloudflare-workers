import JavaScriptEventLoop
import JavaScriptKit

public struct ExecutionContext {
  let object: JSObject

  /// Keeps the Worker running after the response is sent. Errors go to the log.
  public func waitUntil(_ operation: @escaping () async throws -> Void) throws(WorkersError) {
    let promise = JSPromise.async { () throws(JSException) -> Void in
      do {
        try await operation()
      } catch {
        Console.error("Uncaught error in waitUntil: \(describe(error))")
      }
    }
    _ = try object.call("waitUntil", [promise])
  }
}
