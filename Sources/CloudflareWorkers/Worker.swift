import HTTPTypes
import JavaScriptEventLoop
import JavaScriptKit

/// The entry point of a Worker. Mark the conforming type with `@main`.
public protocol Worker: Sendable {
  init()

  nonisolated(nonsending) func fetch(
    _ request: Request,
    env: Env,
    context: ExecutionContext
  ) async throws -> Response
}

extension Worker {
  public static func main() {
    JavaScriptEventLoop.installGlobalExecutor()
    let handlers = JSObject()
    handlers["fetch"] = .object(handler(for: Self()))
    JSObject.global["__swiftWorker"] = .object(handlers)
  }

  static func handler(for worker: Self) -> JSClosure {
    JSClosure.async { arguments throws(JSException) -> JSValue in
      let response: Response
      do {
        guard let request = arguments[0].object, let env = arguments[1].object, let context = arguments[2].object else {
          throw WorkersError.unexpectedValue("fetch")
        }
        response = try await worker.fetch(
          Request(request), env: Env(object: env), context: ExecutionContext(object: context))
      } catch {
        Console.error("Uncaught error: \(error)")
        return .object(Response("Internal Server Error", status: .internalServerError).jsObject())
      }
      return .object(response.jsObject())
    }
  }
}
