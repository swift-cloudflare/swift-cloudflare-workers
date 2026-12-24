import JavaScriptKit

/// A KV namespace.
///
/// `cacheTTL` is how long this location keeps the value it read, in seconds. The default is 60, and the runtime refuses
/// less than 30. Metadata is JSON of up to 1024 bytes.
public struct KVNamespace {
  let object: JSObject

  public struct Entry<Value: Sendable & Equatable>: Sendable, Equatable {
    public let value: Value
    /// JSON, or `nil` if the key has no metadata.
    public let metadata: String?
  }

  public struct Key: Sendable, Equatable {
    public let name: String
    /// When the key goes away, in milliseconds since 1970.
    public let expirationMilliseconds: Int64?
    /// JSON, or `nil` if the key has no metadata.
    public let metadata: String?
  }

  public struct List: Sendable, Equatable {
    public let keys: [Key]
    /// Pass it to `list` to read the next page. `nil` on the last page.
    public let cursor: String?

    public var names: [String] { keys.map { $0.name } }
  }

  public func get(_ key: String, cacheTTL: Int? = nil) async throws(WorkersError) -> String? {
    try await object.callAsync("get", [key, options("text", cacheTTL)]).string
  }

  public func bytes(_ key: String, cacheTTL: Int? = nil) async throws(WorkersError) -> [UInt8]? {
    let value = try await object.callAsync("get", [key, options("arrayBuffer", cacheTTL)])
    return value.object == nil ? nil : copyBytes(value)
  }

  /// The value in parts. KV stores up to 25 MiB for a key.
  public func stream(_ key: String, cacheTTL: Int? = nil) async throws(WorkersError) -> ByteStream? {
    try await object.callAsync("get", [key, options("stream", cacheTTL)]).object.map { ByteStream($0) }
  }

  /// The values in the order of `keys`, with `nil` for a key that does not exist. The runtime accepts up to 100 keys at
  /// once.
  public func get(_ keys: [String], cacheTTL: Int? = nil) async throws(WorkersError) -> [String?] {
    var values: [String?] = []
    for value in try await results("get", keys, cacheTTL) { values.append(value.string) }
    return values
  }

  public func getWithMetadata(_ key: String, cacheTTL: Int? = nil) async throws(WorkersError) -> Entry<String>? {
    let result = try await object.callAsync("getWithMetadata", [key, options("text", cacheTTL)])
    guard let value = result.object?["value"].string else { return nil }
    return Entry(value: value, metadata: try metadata(of: result))
  }

  public func bytesWithMetadata(_ key: String, cacheTTL: Int? = nil) async throws(WorkersError) -> Entry<[UInt8]>? {
    let result = try await object.callAsync("getWithMetadata", [key, options("arrayBuffer", cacheTTL)])
    guard let value = result.object?["value"], value.object != nil else { return nil }
    return Entry(value: copyBytes(value), metadata: try metadata(of: result))
  }

  /// The values and the metadata in the order of `keys`, with `nil` for a key that does not exist. The runtime accepts up
  /// to 100 keys at once.
  public func getWithMetadata(_ keys: [String], cacheTTL: Int? = nil) async throws(WorkersError) -> [Entry<String>?] {
    var entries: [Entry<String>?] = []
    for result in try await results("getWithMetadata", keys, cacheTTL) {
      guard let value = result.object?["value"].string else {
        entries.append(nil)
        continue
      }
      entries.append(Entry(value: value, metadata: try metadata(of: result)))
    }
    return entries
  }

  /// - Parameters:
  ///   - expirationTTL: The seconds until the key goes away. The runtime refuses less than 60.
  ///   - expirationMilliseconds: When the key goes away, in milliseconds since 1970. `expirationTTL` wins over it. KV counts
  ///     in seconds, and the runtime refuses a time less than 60 seconds ahead or after January 2038.
  ///   - metadata: JSON.
  public func put(
    _ key: String, _ value: String, expirationTTL: Int? = nil, expirationMilliseconds: Int64? = nil, metadata: String? = nil
  ) async throws(WorkersError) {
    try await put(key, value.jsValue, expirationTTL, expirationMilliseconds, metadata)
  }

  /// - Parameters:
  ///   - expirationTTL: The seconds until the key goes away. The runtime refuses less than 60.
  ///   - expirationMilliseconds: When the key goes away, in milliseconds since 1970. `expirationTTL` wins over it. KV counts
  ///     in seconds, and the runtime refuses a time less than 60 seconds ahead or after January 2038.
  ///   - metadata: JSON.
  public func put(
    _ key: String, _ value: [UInt8], expirationTTL: Int? = nil, expirationMilliseconds: Int64? = nil, metadata: String? = nil
  ) async throws(WorkersError) {
    try await put(key, JSUint8Array(value).jsValue, expirationTTL, expirationMilliseconds, metadata)
  }

  /// Stores what comes from a stream. The parameters are those of the other `put`.
  public func put(
    _ key: String, _ value: ByteStream, expirationTTL: Int? = nil, expirationMilliseconds: Int64? = nil, metadata: String? = nil
  ) async throws(WorkersError) {
    try await put(key, value.object.jsValue, expirationTTL, expirationMilliseconds, metadata)
  }

  public func delete(_ key: String) async throws(WorkersError) {
    _ = try await object.callAsync("delete", [key])
  }

  public func list(prefix: String? = nil, limit: Int? = nil, cursor: String? = nil) async throws(WorkersError) -> List {
    let options = makeObject(["prefix": prefix, "limit": limit, "cursor": cursor])
    guard let result = try await object.callAsync("list", [options]).object, let list = result["keys"].object else {
      throw .unexpectedValue("list")
    }
    var keys: [Key] = []
    for index in 0..<Int(list.length.number ?? 0) {
      guard let key = list[index].object, let name = key["name"].string else { throw .unexpectedValue("list") }
      let seconds = key["expiration"].integer.map { $0.multipliedReportingOverflow(by: 1000) }
      keys.append(
        Key(
          name: name, expirationMilliseconds: seconds.flatMap { $0.overflow ? nil : $0.partialValue },
          metadata: try metadata(of: list[index])))
    }
    return List(keys: keys, cursor: result["list_complete"].boolean == true ? nil : result["cursor"].string)
  }

  private func options(_ type: String, _ cacheTTL: Int?) -> JSObject {
    makeObject(["type": type, "cacheTtl": cacheTTL])
  }

  private func metadata(of value: JSValue) throws(WorkersError) -> String? {
    guard let metadata = value.object?["metadata"], !metadata.isNull else { return nil }
    return try stringifyJSON(metadata)
  }

  /// Reads many keys at once. The runtime answers with a `Map`.
  ///
  /// It is not made a `Dictionary`, because Swift takes two ways to write "é" for one key and KV does not.
  private func results(_ method: String, _ keys: [String], _ cacheTTL: Int?) async throws(WorkersError) -> [JSValue] {
    guard !keys.isEmpty else { return [] }
    guard let map = try await object.callAsync(method, [makeArray(keys), options("text", cacheTTL)]).object else {
      throw .unexpectedValue(method)
    }
    var results: [JSValue] = []
    for key in keys { results.append(try map.call("get", [key])) }
    return results
  }

  private func put(
    _ key: String, _ value: JSValue, _ expirationTTL: Int?, _ expirationMilliseconds: Int64?, _ metadata: String?
  ) async throws(WorkersError) {
    let options = makeObject([
      "expirationTtl": expirationTTL, "expiration": expirationMilliseconds.map { Double($0 / 1000) },
      "metadata": try metadata.map(parseJSON),
    ])
    _ = try await object.callAsync("put", [key, value, options])
  }
}
