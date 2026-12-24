import JavaScriptKit

/// The bindings of the Worker. Valid only while its request is being handled.
public struct Env {
  let object: JSObject

  /// A variable or a secret.
  public func string(_ name: String) throws(WorkersError) -> String {
    guard let value = object[name].string else { throw .missingBinding(name) }
    return value
  }

  /// Every variable and secret whose value is text. It contains the secrets, so do not log it.
  public var variables: [String: String] {
    guard let names = try? JSObject.global.Object.object?.call("keys", [object]).object else { return [:] }
    var variables: [String: String] = [:]
    for index in 0..<Int(names.length.number ?? 0) {
      guard let name = names[index].string, let value = object[name].string else { continue }
      variables[name] = value
    }
    return variables
  }

  public func kv(_ name: KVNamespace.Name) throws(WorkersError) -> KVNamespace {
    KVNamespace(object: try binding(name.rawValue, providing: "getWithMetadata"))
  }

  public func d1(_ name: D1Database.Name) throws(WorkersError) -> D1Database {
    D1Database(object: try binding(name.rawValue, providing: "prepare"))
  }

  public func r2(_ name: R2Bucket.Name) throws(WorkersError) -> R2Bucket {
    R2Bucket(object: try binding(name.rawValue, providing: "createMultipartUpload"))
  }

  /// A queue this Worker sends to.
  public func queue(_ name: Queue.Name) throws(WorkersError) -> Queue {
    Queue(object: try binding(name.rawValue, providing: "sendBatch"))
  }

  /// A service binding to another Worker.
  public func service(_ name: Fetcher.Name) throws(WorkersError) -> Fetcher {
    Fetcher(object: try binding(name.rawValue, providing: "fetch"))
  }

  public func rateLimiter(_ name: RateLimiter.Name) throws(WorkersError) -> RateLimiter {
    RateLimiter(object: try binding(name.rawValue, providing: "limit"))
  }

  public func durableObjects(_ name: DurableObjectNamespace.Name) throws(WorkersError) -> DurableObjectNamespace {
    DurableObjectNamespace(object: try binding(name.rawValue, providing: "getByName"))
  }

  private func binding(_ name: String, providing method: String) throws(WorkersError) -> JSObject {
    guard let binding = object[name].object, binding[method].function != nil else { throw .missingBinding(name) }
    return binding
  }
}
