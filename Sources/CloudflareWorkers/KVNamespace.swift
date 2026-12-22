import JavaScriptKit

public struct KVNamespace {
  let object: JSObject

  public struct List: Sendable, Equatable {
    public let names: [String]
    /// Pass it to `list` to read the next page. `nil` on the last page.
    public let cursor: String?
  }

  public func get(_ key: String) async throws(WorkersError) -> String? {
    try await object.callAsync("get", [key, "text"]).string
  }

  public func bytes(_ key: String) async throws(WorkersError) -> [UInt8]? {
    let value = try await object.callAsync("get", [key, "arrayBuffer"])
    return value.object == nil ? nil : copyBytes(value)
  }

  /// `expirationTTL` is in seconds. The runtime refuses less than 60.
  public func put(_ key: String, _ value: String, expirationTTL: Int? = nil) async throws(WorkersError) {
    try await put(key, value.jsValue, expirationTTL)
  }

  public func put(_ key: String, _ value: [UInt8], expirationTTL: Int? = nil) async throws(WorkersError) {
    try await put(key, JSUint8Array(value).jsValue, expirationTTL)
  }

  public func delete(_ key: String) async throws(WorkersError) {
    _ = try await object.callAsync("delete", [key])
  }

  public func list(prefix: String? = nil, limit: Int? = nil, cursor: String? = nil) async throws(WorkersError) -> List {
    let options = makeObject(["prefix": prefix, "limit": limit, "cursor": cursor])
    guard let result = try await object.callAsync("list", [options]).object, let keys = result["keys"].object else {
      throw .unexpectedValue("list")
    }
    return List(
      names: (0..<Int(keys.length.number ?? 0)).compactMap { keys[$0].object?["name"].string },
      cursor: result["list_complete"].boolean == true ? nil : result["cursor"].string)
  }

  private func put(_ key: String, _ value: JSValue, _ expirationTTL: Int?) async throws(WorkersError) {
    _ = try await object.callAsync("put", [key, value, makeObject(["expirationTtl": expirationTTL])])
  }
}
