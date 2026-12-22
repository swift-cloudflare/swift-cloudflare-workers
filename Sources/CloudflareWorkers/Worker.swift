import HTTPTypes
import JavaScriptEventLoop
import JavaScriptKit

/// The entry point of a Worker. Mark the conforming type with `@main`.
public protocol Worker: Sendable {
  init()

  /// The Durable Objects of this Worker, by the class name in `wrangler.jsonc`.
  static var durableObjects: [String: any DurableObject.Type] { get }

  /// The longest request body to read, in bytes. A longer one gets status 413 before `fetch` runs. `nil` means no limit.
  static var maximumBodySize: Int? { get }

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
  public static var durableObjects: [String: any DurableObject.Type] { [:] }

  public static var maximumBodySize: Int? { nil }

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
          response = try await worker.fetch(
            Request(request, maximumBodySize: maximumBodySize), env: env, context: context)
        } catch WorkersError.bodyTooLarge(limit: maximumBodySize) {
          return .object(Response("Content Too Large", status: .contentTooLarge).jsObject())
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
    handlers["durableObject"] = .object(
      JSClosure { arguments in
        guard arguments.count >= 4, let name = arguments[0].string, let type = durableObjects[name],
          let storage = arguments[1].object?["storage"].object, let env = arguments[2].object,
          let transact = arguments[3].function
        else {
          Console.error("No Durable Object named \(arguments.first?.string ?? "")")
          return .undefined
        }
        return .object(type.jsObject(storage: DurableObjectStorage(object: storage, transact: transact), env: Env(object: env)))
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

func report(_ error: any Error, event: String) -> JSException {
  let message = "Uncaught error in \(event): \(error)"
  Console.error(message)
  return JSException(message: message)
}
