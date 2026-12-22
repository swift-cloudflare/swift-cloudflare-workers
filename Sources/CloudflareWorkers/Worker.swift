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

  /// Handles messages from a queue this Worker consumes.
  ///
  /// Returning acknowledges every message you did not retry. Throwing retries every message you did not acknowledge.
  nonisolated(nonsending) func queue(
    _ batch: MessageBatch,
    env: Env,
    context: ExecutionContext
  ) async throws

  /// Handles a cron trigger. Throwing marks the run as failed.
  nonisolated(nonsending) func scheduled(
    _ event: ScheduledEvent,
    env: Env,
    context: ExecutionContext
  ) async throws
}

extension Worker {
  public nonisolated(nonsending) func queue(
    _ batch: MessageBatch,
    env: Env,
    context: ExecutionContext
  ) async throws {
    throw WorkersError.unhandledEvent("queue")
  }

  public nonisolated(nonsending) func scheduled(
    _ event: ScheduledEvent,
    env: Env,
    context: ExecutionContext
  ) async throws {
    throw WorkersError.unhandledEvent("scheduled")
  }

  public static func main() {
    JavaScriptEventLoop.installGlobalExecutor()
    JSObject.global["__swiftWorker"] = .object(handlers(for: Self()))
  }

  static func handlers(for worker: Self) -> JSObject {
    let handlers = JSObject()
    handlers["fetch"] = .object(
      JSClosure.async { arguments throws(JSException) -> JSValue in
        let response: Response
        do {
          let (request, env, context) = try unpack(arguments, event: "fetch")
          response = try await worker.fetch(Request(request), env: env, context: context)
        } catch {
          Console.error("Uncaught error: \(error)")
          return .object(Response("Internal Server Error", status: .internalServerError).jsObject())
        }
        return .object(response.jsObject())
      })
    handlers["queue"] = .object(
      JSClosure.async { arguments throws(JSException) -> JSValue in
        do {
          let (batch, env, context) = try unpack(arguments, event: "queue")
          try await worker.queue(MessageBatch(batch), env: env, context: context)
        } catch {
          throw report(error, event: "queue")
        }
        return .undefined
      })
    handlers["scheduled"] = .object(
      JSClosure.async { arguments throws(JSException) -> JSValue in
        do {
          let (event, env, context) = try unpack(arguments, event: "scheduled")
          try await worker.scheduled(ScheduledEvent(event), env: env, context: context)
        } catch {
          throw report(error, event: "scheduled")
        }
        return .undefined
      })
    return handlers
  }
}

private func unpack(_ arguments: [JSValue], event: String) throws(WorkersError) -> (JSObject, Env, ExecutionContext) {
  guard arguments.count >= 3, let subject = arguments[0].object, let env = arguments[1].object,
    let context = arguments[2].object
  else { throw .unexpectedValue(event) }
  return (subject, Env(object: env), ExecutionContext(object: context))
}

private func report(_ error: any Error, event: String) -> JSException {
  let message = "Uncaught error in \(event): \(error)"
  Console.error(message)
  return JSException(message: message)
}
