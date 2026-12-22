import JavaScriptKit

/// The bindings of the Worker. Valid only while its request is being handled.
public struct Env {
  let object: JSObject

  /// A variable or a secret.
  public func string(_ name: String) throws(WorkersError) -> String {
    guard let value = object[name].string else { throw .missingBinding(name) }
    return value
  }

  public func kv(_ name: String) throws(WorkersError) -> KVNamespace {
    KVNamespace(object: try binding(name, providing: "getWithMetadata"))
  }

  /// A service binding to another Worker.
  public func service(_ name: String) throws(WorkersError) -> Fetcher {
    Fetcher(object: try binding(name, providing: "fetch"))
  }

  private func binding(_ name: String, providing method: String) throws(WorkersError) -> JSObject {
    guard let binding = object[name].object, binding[method].function != nil else { throw .missingBinding(name) }
    return binding
  }
}
