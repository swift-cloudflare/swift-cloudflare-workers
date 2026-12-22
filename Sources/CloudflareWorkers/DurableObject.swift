import JavaScriptEventLoop
import JavaScriptKit

/// An object with its own storage, which one instance handles at a time.
///
/// List the type in `Worker.durableObjects` and export a class of the same name from `worker/index.js`.
public protocol DurableObject: AnyObject {
  init(storage: DurableObjectStorage, env: Env)

  /// Handles a request sent through `DurableObjectNamespace`.
  ///
  /// Other requests can run while this one waits at an `await`. Read, change and write the storage without an `await`
  /// in between.
  nonisolated(nonsending) func fetch(_ request: Request) async throws -> Response

  /// Runs at the time given to `DurableObjectStorage.setAlarm`. Throwing runs it again later, a limited number of times.
  nonisolated(nonsending) func alarm() async throws
}

extension DurableObject {
  public nonisolated(nonsending) func alarm() async throws {
    throw WorkersError.unhandledEvent("alarm")
  }
}

/// Calls only requirements of the protocol, because Embedded Swift cannot call its extensions on an existential.
func handlers(for instance: any DurableObject, named name: String) -> JSObject {
  let handlers = JSObject()
  handlers["fetch"] = .object(
    JSClosure.async { arguments throws(JSException) -> JSValue in
      do {
        guard let request = arguments.first?.object else { throw WorkersError.unexpectedValue("fetch") }
        return .object(try await instance.fetch(Request(request)).jsObject())
      } catch {
        throw report(error, event: "\(name).fetch")
      }
    })
  handlers["alarm"] = .object(
    JSClosure.async { _ throws(JSException) -> JSValue in
      do {
        try await instance.alarm()
      } catch {
        throw report(error, event: "\(name).alarm")
      }
      return .undefined
    })
  return handlers
}

/// The Durable Objects of one class.
public struct DurableObjectNamespace {
  let object: JSObject

  /// The object with this name. It is created when it first receives a request.
  public func object(named name: String) throws(WorkersError) -> Fetcher {
    guard let stub = try object.call("getByName", [name]).object else { throw .unexpectedValue("getByName") }
    return Fetcher(object: stub)
  }
}

/// The storage of a Durable Object whose class is in `new_sqlite_classes`.
public struct DurableObjectStorage {
  let object: JSObject
  let transact: JSObject

  /// The value for a key, as JSON. It also reads values that a JavaScript class stored, if JSON can represent them.
  public func json(_ key: String) throws(WorkersError) -> String? {
    let value = try values().call("get", [key])
    guard !value.isUndefined else { return nil }
    guard let json = try JSObject.global.JSON.object?.call("stringify", [value]).string else {
      throw .unexpectedValue("storage.\(key)")
    }
    return json
  }

  /// Stores the JavaScript value that `json` describes, so a JavaScript class can read it too.
  public func putJSON(_ key: String, _ json: String) throws(WorkersError) {
    guard let parser = JSObject.global.JSON.object else { throw .unexpectedValue("JSON") }
    _ = try values().call("put", [key, try parser.call("parse", [json])])
  }

  public func delete(_ key: String) throws(WorkersError) {
    _ = try values().call("delete", [key])
  }

  /// Undoes every write in `body` if it throws.
  public func transaction<Value>(_ body: () throws -> Value) throws -> Value {
    var result: Result<Value, any Error>?
    do {
      try withoutActuallyEscaping(body) { body in
        let closure = JSOneshotClosure { _ in
          let outcome = Result { try body() }
          result = outcome
          if case .failure(let error) = outcome { return JSError(message: "\(describe(error))").jsValue }
          return .undefined
        }
        _ = try transact.throws(object, closure)
      }
    } catch {
      if case .failure(let error) = result { throw error }
      throw WorkersError((error as? JSException)?.thrownValue ?? .undefined)
    }
    guard let result else { throw WorkersError.unexpectedValue("transactionSync") }
    return try result.get()
  }

  /// Runs `DurableObject.alarm` at this time, in milliseconds since 1970. It replaces an earlier alarm.
  ///
  /// A time in the past runs it right away. The runtime refuses zero and negative times.
  public func setAlarm(atMilliseconds time: Int64) async throws(WorkersError) {
    _ = try await object.callAsync("setAlarm", [Double(time)])
  }

  public func alarmMilliseconds() async throws(WorkersError) -> Int64? {
    try await object.callAsync("getAlarm").integer
  }

  public func deleteAlarm() async throws(WorkersError) {
    _ = try await object.callAsync("deleteAlarm")
  }

  private func values() throws(WorkersError) -> JSObject {
    guard let values = object["kv"].object else { throw .unexpectedValue("storage.kv") }
    return values
  }
}
