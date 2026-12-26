import JavaScriptEventLoop
import JavaScriptKit

/// A job that runs in steps, survives restarts and can wait for days.
///
/// List the type in `Worker.workflows` and export a class of the same name from `worker/index.js`.
public protocol Workflow {
  init(env: Env)

  /// Runs the job. Returns its output as JSON, or `nil`.
  ///
  /// This can run many times from the start, for example after each `sleep`. Steps that are done return what they returned
  /// before. Do all work with side effects inside of steps, and give the steps the same names and order each time.
  nonisolated(nonsending) func run(_ event: WorkflowEvent, step: WorkflowStep) async throws -> String?
}

/// What started an instance.
public struct WorkflowEvent: Sendable, Equatable {
  public let instanceID: String
  /// What was passed to `create`, as JSON. `null` if nothing was.
  public let payload: String
  /// When the instance was created, in milliseconds since 1970.
  public let timestampMilliseconds: Int64

  init(_ object: JSObject) throws(WorkersError) {
    guard let instanceID = object["instanceId"].string,
      let timestamp = try object["timestamp"].object?.call("getTime").integer
    else { throw .unexpectedValue("WorkflowEvent") }
    self.instanceID = instanceID
    payload = try stringifyJSON(object["payload"]) ?? "null"
    timestampMilliseconds = timestamp
  }
}

/// How often a step runs again when it throws. The default of the runtime is 5 times, first after 10 seconds, then doubling.
public struct WorkflowRetries: Sendable, Equatable {
  public enum Backoff: String, Sendable {
    case constant, linear, exponential
  }

  public var limit: Int
  public var delay: Duration
  public var backoff: Backoff

  public init(limit: Int, delay: Duration, backoff: Backoff = .exponential) {
    self.limit = limit
    self.delay = delay
    self.backoff = backoff
  }
}

/// Throw it in a step to end the instance without more tries.
///
/// `WorkflowInstance.Status.error` has the text since the compatibility date 2026-05-14. Local development also needs the flag
/// `workflows_preserve_non_retryable_error_message`.
public struct NonRetryableError: Error, Equatable, Sendable, CustomStringConvertible {
  public let description: String

  public init(_ description: String) {
    self.description = description
  }
}

/// Runs the steps of a workflow.
public struct WorkflowStep {
  let object: JSObject

  /// Runs a step once, and again if it throws. Returns the text that the step returned, now or in an earlier run.
  ///
  /// The step can run more than once even if it succeeds, so make it safe to repeat. The text is stored, up to 1 MiB.
  @discardableResult
  public func run(
    _ name: String, retries: WorkflowRetries? = nil, timeout: Duration? = nil,
    _ operation: @escaping () async throws -> String
  ) async throws(WorkersError) -> String {
    let limits = retries.map { retries in
      makeObject(["limit": retries.limit, "delay": retries.delay.milliseconds, "backoff": retries.backoff.rawValue])
    }
    // Not a `JSOneshotClosure`, because a step that fails runs again.
    //
    // The garbage collector frees it, but does not see how much `operation` holds in the memory of Swift. So let go of that as
    // soon as the step is done.
    var running: (() async throws -> String)? = operation
    defer { running = nil }
    let body = JSClosure.async { _ throws(JSException) -> JSValue in
      do {
        guard let running else { throw WorkersError.unexpectedValue(name) }
        return .string(try await running())
      } catch {
        return try fail(with: error, in: "step \(name)")
      }
    }
    let config = makeObject(["retries": limits, "timeout": timeout?.milliseconds])
    guard let text = try await object.callRemote("do", [name, config, body]).string else { throw .unexpectedValue(name) }
    return text
  }

  /// Runs a step that returns nothing.
  @_disfavoredOverload
  public func run(
    _ name: String, retries: WorkflowRetries? = nil, timeout: Duration? = nil,
    _ operation: @escaping () async throws -> Void
  ) async throws(WorkersError) {
    try await run(name, retries: retries, timeout: timeout) {
      try await operation()
      return ""
    }
  }

  /// Waits without using CPU time, up to 5 years.
  public func sleep(_ name: String, for duration: Duration) async throws(WorkersError) {
    _ = try await object.callRemote("sleep", [name, duration.milliseconds])
  }

  /// Waits until a time in milliseconds since 1970. Throws if that time is over when the wait starts.
  public func sleep(_ name: String, untilMilliseconds time: Int64) async throws(WorkersError) {
    _ = try await object.callRemote("sleepUntil", [name, Double(time)])
  }

  /// Waits for `WorkflowInstance.send` with this type, and returns the payload as JSON. Throws if none comes in time.
  ///
  /// `timeout` is 24 hours by default.
  public func waitForEvent(_ name: String, type: String, timeout: Duration? = nil) async throws(WorkersError) -> String {
    let options = makeObject(["type": type, "timeout": timeout?.milliseconds])
    guard let event = try await object.callRemote("waitForEvent", [name, options]).object else { throw .unexpectedValue(name) }
    return try stringifyJSON(event["payload"]) ?? "null"
  }
}

/// The instances of a workflow.
public struct WorkflowBinding {
  let object: JSObject

  /// Starts an instance.
  ///
  /// - Parameters:
  ///   - id: Up to 100 letters, digits, `-` and `_`. Throws if there is an instance with it. A random one by default.
  ///   - payload: JSON for `WorkflowEvent.payload`.
  public func create(id: String? = nil, payload: String? = nil) async throws(WorkersError) -> WorkflowInstance {
    let options = makeObject(["id": id, "params": try payload.map(parseJSON)])
    return try WorkflowInstance(try await object.callAsync("create", [options]))
  }

  /// An instance that was created before. Throws if there is none.
  public func instance(_ id: String) async throws(WorkersError) -> WorkflowInstance {
    try WorkflowInstance(try await object.callAsync("get", [id]))
  }
}

/// One run of a workflow.
public struct WorkflowInstance {
  let object: JSObject
  public let id: String

  public struct Status: Sendable, Equatable {
    /// `queued`, `running`, `paused`, `errored`, `terminated`, `complete`, `waiting` or another word.
    public let name: String
    /// What `run` returned, as JSON. `nil` before the end.
    public let output: String?
    public let error: String?
  }

  init(_ value: JSValue) throws(WorkersError) {
    guard let object = value.object, let id = try object.property("id").string else { throw .unexpectedValue("WorkflowInstance") }
    self.object = object
    self.id = id
  }

  public func status() async throws(WorkersError) -> Status {
    guard let status = try await object.callAsync("status").object, let name = status["status"].string else {
      throw .unexpectedValue("status")
    }
    let output = status["output"]
    let error = status["error"].object
    return Status(
      name: name, output: output.isNull ? nil : try stringifyJSON(output),
      error: error.map { "\($0["name"].string ?? "Error"): \($0["message"].string ?? "")" })
  }

  /// Gives an event to `WorkflowStep.waitForEvent` with the same type. The payload is JSON.
  public func send(type: String, payload: String) async throws(WorkersError) {
    _ = try await object.callAsync("sendEvent", [makeObject(["type": type, "payload": try parseJSON(payload)])])
  }

  public func pause() async throws(WorkersError) {
    _ = try await object.callAsync("pause")
  }

  public func resume() async throws(WorkersError) {
    _ = try await object.callAsync("resume")
  }

  public func terminate() async throws(WorkersError) {
    _ = try await object.callAsync("terminate")
  }

  /// Runs it again from the start.
  public func restart() async throws(WorkersError) {
    _ = try await object.callAsync("restart")
  }
}

/// Fails for the runtime, which looks at the name of the error to see whether it may try again, and at the message to see
/// whether it stopped the run itself, as `pause` does. So an error that came from JavaScript goes back as it was.
///
/// `JSException` cannot carry a name, so such an error goes out as a rejected promise.
func fail(with error: any Error, in place: String) throws(JSException) -> JSValue {
  let name: String
  let message: String
  if let error = error as? NonRetryableError {
    (name, message) = ("NonRetryableError", error.description)
  } else if case .javaScript(let thrownName, let thrownMessage)? = error as? WorkersError {
    (name, message) = (thrownName, thrownMessage)
  } else {
    throw report(error, event: place)
  }
  if !message.hasPrefix("Aborting engine") { _ = report(error, event: place) }
  guard let object = JSObject.global.Error.function?.new(message),
    let rejection = try? JSObject.global.Promise.object?.call("reject", [object])
  else { throw JSException(message: message) }
  object["name"] = name.jsValue
  return rejection
}
