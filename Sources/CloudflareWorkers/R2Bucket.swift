public import HTTPTypes
import JavaScriptKit

/// An R2 bucket.
public struct R2Bucket {
  let object: JSObject

  /// What is known about an object, without its body. `nil` if there is no such object.
  public func head(_ key: String) async throws(WorkersError) -> R2Object? {
    let value = try await object.callAsync("head", [key])
    guard !value.isNull else { return nil }
    return try R2Object(value)
  }

  /// The object, or `nil` if there is no such object. Then call `R2ObjectBody.body` or `cancel`.
  ///
  /// Throws `.javaScript` with a message that ends with `(10039)` for a range outside the object.
  public func get(_ key: String, range: R2Range? = nil) async throws(WorkersError) -> R2ObjectBody? {
    switch try await get(key, range: range, condition: nil) {
    case .object(let object): return object
    case .notFound: return nil
    case .conditionFailed: throw .unexpectedValue("get")
    }
  }

  /// The object, if it meets the condition.
  public func get(_ key: String, range: R2Range? = nil, onlyIf condition: R2Condition) async throws(WorkersError) -> R2GetResult {
    try await get(key, range: range, condition: condition)
  }

  @discardableResult
  public func put(
    _ key: String, _ body: [UInt8], httpMetadata: R2HTTPMetadata = R2HTTPMetadata(), customMetadata: [String: String] = [:]
  ) async throws(WorkersError) -> R2Object {
    guard let object = try await put(key, JSUint8Array(body).jsValue, httpMetadata, customMetadata, nil) else {
      throw .unexpectedValue("put")
    }
    return object
  }

  @discardableResult
  public func put(
    _ key: String, _ text: String, httpMetadata: R2HTTPMetadata = R2HTTPMetadata(), customMetadata: [String: String] = [:]
  ) async throws(WorkersError) -> R2Object {
    guard let object = try await put(key, text.jsValue, httpMetadata, customMetadata, nil) else { throw .unexpectedValue("put") }
    return object
  }

  /// Stores what comes from a stream. R2 must know its size: use `ByteStream.withSize`, unless it is the body of another object, or of a
  /// request or a response that has a `Content-Length` and is not compressed.
  @discardableResult
  public func put(
    _ key: String, _ stream: ByteStream, httpMetadata: R2HTTPMetadata = R2HTTPMetadata(), customMetadata: [String: String] = [:]
  ) async throws(WorkersError) -> R2Object {
    guard let object = try await put(key, stream.object.jsValue, httpMetadata, customMetadata, nil) else { throw .unexpectedValue("put") }
    return object
  }

  /// Stores the object only if the one that is there now meets the condition. Returns `nil` if it does not.
  public func put(
    _ key: String, _ stream: ByteStream, httpMetadata: R2HTTPMetadata = R2HTTPMetadata(), customMetadata: [String: String] = [:],
    onlyIf condition: R2Condition
  ) async throws(WorkersError) -> R2Object? {
    try await put(key, stream.object.jsValue, httpMetadata, customMetadata, condition)
  }

  /// Stores the object only if the one that is there now meets the condition. Returns `nil` if it does not.
  public func put(
    _ key: String, _ body: [UInt8], httpMetadata: R2HTTPMetadata = R2HTTPMetadata(), customMetadata: [String: String] = [:],
    onlyIf condition: R2Condition
  ) async throws(WorkersError) -> R2Object? {
    try await put(key, JSUint8Array(body).jsValue, httpMetadata, customMetadata, condition)
  }

  /// Stores the object only if the one that is there now meets the condition. Returns `nil` if it does not.
  public func put(
    _ key: String, _ text: String, httpMetadata: R2HTTPMetadata = R2HTTPMetadata(), customMetadata: [String: String] = [:],
    onlyIf condition: R2Condition
  ) async throws(WorkersError) -> R2Object? {
    try await put(key, text.jsValue, httpMetadata, customMetadata, condition)
  }

  /// Does nothing if there is no such object.
  public func delete(_ key: String) async throws(WorkersError) {
    _ = try await object.callAsync("delete", [key])
  }

  /// The runtime accepts up to 1000 keys at once.
  public func delete(_ keys: [String]) async throws(WorkersError) {
    guard !keys.isEmpty else { return }
    _ = try await object.callAsync("delete", [makeArray(keys)])
  }

  /// The objects in the order of their keys, up to 1000 at once. There can be fewer than `limit` even if more follow, so
  /// read on until `R2List.cursor` is `nil`.
  ///
  /// - Parameters:
  ///   - delimiter: Groups the keys that contain it after the prefix into `R2List.prefixes`, like folders.
  ///   - includesMetadata: Without it, `httpMetadata` and `customMetadata` of the objects are empty.
  public func list(
    prefix: String? = nil, delimiter: String? = nil, limit: Int? = nil, cursor: String? = nil, includesMetadata: Bool = false
  ) async throws(WorkersError) -> R2List {
    let include = makeArray(includesMetadata ? ["httpMetadata", "customMetadata"] : [])
    let options = makeObject(["prefix": prefix, "delimiter": delimiter, "limit": limit, "cursor": cursor, "include": include])
    guard let result = try await object.callAsync("list", [options]).object, let list = result["objects"].object,
      let truncated = result["truncated"].boolean
    else { throw .unexpectedValue("list") }
    var objects: [R2Object] = []
    for index in 0..<Int(list.length.number ?? 0) { objects.append(try R2Object(list[index])) }
    let prefixes = result["delimitedPrefixes"].object
    let next = result["cursor"].string
    // Without the cursor the caller would take this for the last page.
    guard !truncated || next != nil else { throw .unexpectedValue("list") }
    return R2List(
      objects: objects, prefixes: (0..<Int(prefixes?.length.number ?? 0)).compactMap { prefixes?[$0].string },
      cursor: truncated ? next : nil)
  }

  /// Starts to store an object in parts, for one that does not fit into memory. It appears in the bucket on `complete`.
  public func createMultipartUpload(
    _ key: String, httpMetadata: R2HTTPMetadata = R2HTTPMetadata(), customMetadata: [String: String] = [:]
  ) async throws(WorkersError) -> R2MultipartUpload {
    let options = makeObject(["httpMetadata": httpMetadata.jsObject(), "customMetadata": try jsObject(customMetadata)])
    return try R2MultipartUpload(try await object.callAsync("createMultipartUpload", [key, options]))
  }

  /// Goes on with an upload in another request. It is not checked here whether the upload exists.
  public func resumeMultipartUpload(_ key: String, id: String) throws(WorkersError) -> R2MultipartUpload {
    try R2MultipartUpload(try object.call("resumeMultipartUpload", [key, id]))
  }

  private func get(_ key: String, range: R2Range?, condition: R2Condition?) async throws(WorkersError) -> R2GetResult {
    let options = makeObject(["range": try range?.jsObject(), "onlyIf": try condition?.jsObject()])
    let value = try await object.callAsync("get", [key, options])
    guard !value.isNull else { return .notFound }
    let metadata = try R2Object(value)
    guard let object = value.object, object["body"].object != nil else { return .conditionFailed(metadata) }
    return .object(R2ObjectBody(object: object, metadata: metadata))
  }

  private func put(
    _ key: String, _ body: JSValue, _ httpMetadata: R2HTTPMetadata, _ customMetadata: [String: String], _ condition: R2Condition?
  ) async throws(WorkersError) -> R2Object? {
    let options = makeObject([
      "httpMetadata": httpMetadata.jsObject(), "customMetadata": try jsObject(customMetadata), "onlyIf": try condition?.jsObject(),
    ])
    let value = try await object.sendBody("put", [key, body, options], body)
    guard !value.isNull else { return nil }
    return try R2Object(value)
  }
}

/// What is known about an object in a bucket.
public struct R2Object: Sendable, Equatable {
  public let key: String
  /// Differs for each upload, even of the same bytes.
  public let version: String
  /// The size of the whole object in bytes, even if you asked for a range.
  public let size: Int64
  /// Without quotes, as `R2Condition` takes it.
  public let etag: String
  /// With quotes, as the `ETag` header needs it.
  public let httpETag: String
  /// When the object was stored, in milliseconds since 1970.
  public let uploadedMilliseconds: Int64
  public let httpMetadata: R2HTTPMetadata
  public let customMetadata: [String: String]
  /// The bytes in the body of `get`. It can also describe the whole object.
  public let range: Range<Int64>?
}

/// The headers that describe an object to a browser. R2 stores them but does not check them.
public struct R2HTTPMetadata: Sendable, Equatable {
  public var contentType: String?
  public var contentLanguage: String?
  public var contentDisposition: String?
  /// Such as `gzip`, for a body that is already compressed. To send it, put this into the headers of the `Response` and set
  /// `Response.isBodyEncoded`.
  public var contentEncoding: String?
  public var cacheControl: String?
  /// In milliseconds since 1970.
  public var cacheExpiryMilliseconds: Int64?

  public init(
    contentType: String? = nil, contentLanguage: String? = nil, contentDisposition: String? = nil, contentEncoding: String? = nil,
    cacheControl: String? = nil, cacheExpiryMilliseconds: Int64? = nil
  ) {
    self.contentType = contentType
    self.contentLanguage = contentLanguage
    self.contentDisposition = contentDisposition
    self.contentEncoding = contentEncoding
    self.cacheControl = cacheControl
    self.cacheExpiryMilliseconds = cacheExpiryMilliseconds
  }
}

/// An object whose body has not been read. Valid only while the request is being handled.
public struct R2ObjectBody {
  let object: JSObject
  public let metadata: R2Object

  /// The body in parts. Use it instead of `body`.
  public var stream: ByteStream {
    get throws(WorkersError) {
      guard let stream = object["body"].object else { throw .unexpectedValue("body") }
      return ByteStream(stream)
    }
  }

  /// Reads the body into memory. Call it once. Throws `.bodyTooLarge` for a body longer than `maximumSize` bytes.
  ///
  /// A Worker has 128 MB of memory, so check `metadata.size` or pass `maximumSize` where objects can be large.
  public func body(maximumSize: Int? = nil) async throws(WorkersError) -> [UInt8] {
    if let maximumSize, metadata.range.map({ $0.upperBound - $0.lowerBound }) ?? metadata.size > maximumSize {
      await cancel()
      throw .bodyTooLarge(limit: maximumSize)
    }
    return try await readBody(of: object, limit: maximumSize)
  }

  /// Drops the body, which frees the connection for other requests.
  public func cancel() async {
    _ = try? await object["body"].object?.callAsync("cancel")
  }
}

/// What a `get` with a condition found.
public enum R2GetResult {
  case object(R2ObjectBody)
  /// The object is there but does not meet the condition, so there is no body. R2 does not say which header of
  /// `R2Condition.headers` it was.
  case conditionFailed(R2Object)
  case notFound
}

/// The part of an object to read. If the object ends earlier, the body is shorter.
public enum R2Range: Sendable, Equatable {
  /// `length` bytes from `offset`, or all that follow.
  case offset(Int64, length: Int64? = nil)
  /// The last bytes.
  case suffix(Int64)
  /// The `Range` header of a request. The whole object if there is none, or if it is not a single valid range.
  ///
  /// R2 ignores `If-Range`. Read the whole object if the request has it, or a resumed download can mix two versions.
  case headers(HTTPFields)
}

/// What must be true of the object that is in the bucket now.
///
/// There is one condition at a time, because R2 does not require all of several: an etag that matches is enough for it,
/// whatever the date.
public enum R2Condition: Sendable, Equatable {
  /// Takes `R2Object.etag`.
  case etagMatches(String)
  /// Takes `R2Object.etag`, or `*` to store an object only where there is none.
  case etagDoesNotMatch(String)
  case uploadedBefore(milliseconds: Int64)
  case uploadedAfter(milliseconds: Int64)
  /// `If-Match`, `If-None-Match`, `If-Modified-Since` and `If-Unmodified-Since` of a request. Throws `.javaScript` for an
  /// etag without quotes.
  case headers(HTTPFields)
}

/// An object that is being stored in parts. R2 drops an upload that is not completed within 7 days,
/// unless a lifecycle rule of the bucket says otherwise.
public struct R2MultipartUpload {
  let object: JSObject
  public let key: String
  /// Pass it to `R2Bucket.resumeMultipartUpload` in another request. Whoever has it can write to the object, so do not take
  /// one from a client without checking whose it is.
  public let id: String

  init(_ value: JSValue) throws(WorkersError) {
    guard let object = value.object, let key = object["key"].string, let id = object["uploadId"].string else {
      throw .unexpectedValue("R2MultipartUpload")
    }
    self.object = object
    self.key = key
    self.id = id
  }

  /// Stores a part. Keep what it returns for `complete`.
  ///
  /// All parts but the last must have the same size, of at least 5 MiB.
  ///
  /// - Parameter number: From 1 to 10000. It gives the order of the parts, which can arrive in any order.
  public func uploadPart(_ number: Int, _ body: [UInt8]) async throws(WorkersError) -> R2UploadedPart {
    try await uploadPart(number, JSUint8Array(body).jsValue)
  }

  /// Stores a part from a stream whose size R2 knows, as for `R2Bucket.put`.
  public func uploadPart(_ number: Int, _ stream: ByteStream) async throws(WorkersError) -> R2UploadedPart {
    try await uploadPart(number, stream.object.jsValue)
  }

  private func uploadPart(_ number: Int, _ body: JSValue) async throws(WorkersError) -> R2UploadedPart {
    guard let part = try await object.sendBody("uploadPart", [number, body], body).object,
      let etag = part["etag"].string
    else { throw .unexpectedValue("uploadPart") }
    return R2UploadedPart(number: number, etag: etag)
  }

  @discardableResult
  public func complete(_ parts: [R2UploadedPart]) async throws(WorkersError) -> R2Object {
    let array = JSObject.global.Array.function!.new()
    for (index, part) in parts.enumerated() {
      array[index] = .object(makeObject(["partNumber": part.number, "etag": part.etag]))
    }
    return try R2Object(try await object.callAsync("complete", [array]))
  }

  /// Drops the parts that are stored.
  public func abort() async throws(WorkersError) {
    _ = try await object.callAsync("abort")
  }
}

public struct R2UploadedPart: Sendable, Equatable {
  public let number: Int
  public let etag: String

  public init(number: Int, etag: String) {
    self.number = number
    self.etag = etag
  }
}

/// Objects of a bucket, page by page.
public struct R2List: Sendable, Equatable {
  public let objects: [R2Object]
  /// The groups of keys that `delimiter` made. Their objects are not in `objects`.
  public let prefixes: [String]
  /// Pass it to `list` to read the next page. `nil` on the last page.
  public let cursor: String?
}

extension R2Object {
  init(_ value: JSValue) throws(WorkersError) {
    guard let object = value.object, let key = object["key"].string, let version = object["version"].string,
      let size = object["size"].integer, let etag = object["etag"].string, let httpETag = object["httpEtag"].string,
      let uploaded = try object["uploaded"].object?.call("getTime").integer
    else { throw .unexpectedValue("R2Object") }
    let range = object["range"].object
    self.init(
      key: key, version: version, size: size, etag: etag, httpETag: httpETag, uploadedMilliseconds: uploaded,
      httpMetadata: try R2HTTPMetadata(object["httpMetadata"].object), customMetadata: try strings(in: object["customMetadata"].object),
      range: range.flatMap { range in
        guard let offset = range["offset"].integer, let length = range["length"].integer, offset >= 0, length >= 0 else { return nil }
        let (end, overflows) = offset.addingReportingOverflow(length)
        return overflows ? nil : offset..<end
      })
  }
}

extension R2HTTPMetadata {
  init(_ object: JSObject?) throws(WorkersError) {
    self.init(
      contentType: object?["contentType"].string, contentLanguage: object?["contentLanguage"].string,
      contentDisposition: object?["contentDisposition"].string, contentEncoding: object?["contentEncoding"].string,
      cacheControl: object?["cacheControl"].string,
      cacheExpiryMilliseconds: try object?["cacheExpiry"].object?.call("getTime").integer)
  }

  func jsObject() -> JSObject {
    makeObject([
      "contentType": contentType, "contentLanguage": contentLanguage, "contentDisposition": contentDisposition,
      "contentEncoding": contentEncoding, "cacheControl": cacheControl, "cacheExpiry": cacheExpiryMilliseconds.map(makeDate),
    ])
  }
}

extension R2Range {
  func jsObject() throws(WorkersError) -> JSObject {
    switch self {
    case .offset(let offset, let length): makeObject(["offset": Double(offset), "length": length.map { Double($0) }])
    case .suffix(let length): makeObject(["suffix": Double(length)])
    case .headers(let headers): try headers.jsHeaders()
    }
  }
}

extension R2Condition {
  func jsObject() throws(WorkersError) -> JSObject {
    switch self {
    case .etagMatches(let etag): makeObject(["etagMatches": etag])
    case .etagDoesNotMatch(let etag): makeObject(["etagDoesNotMatch": etag])
    case .uploadedBefore(let milliseconds): makeObject(["uploadedBefore": makeDate(milliseconds)])
    case .uploadedAfter(let milliseconds): makeObject(["uploadedAfter": makeDate(milliseconds)])
    case .headers(let headers): try headers.jsHeaders()
    }
  }
}

private func makeDate(_ milliseconds: Int64) -> JSObject {
  JSObject.global.Date.function!.new(Double(milliseconds))
}

private func jsObject(_ customMetadata: [String: String]) throws(WorkersError) -> JSObject {
  // JavaScript would drop this name without an error.
  guard customMetadata["__proto__"] == nil else { throw .unexpectedValue("__proto__") }
  let object = JSObject()
  for (name, value) in customMetadata { object[name] = value.jsValue }
  return object
}

private func strings(in object: JSObject?) throws(WorkersError) -> [String: String] {
  guard let object, let names = try JSObject.global.Object.object?.call("keys", [object]).object else { return [:] }
  var strings: [String: String] = [:]
  for index in 0..<Int(names.length.number ?? 0) {
    guard let name = names[index].string, let value = object[name].string else { continue }
    strings[name] = value
  }
  return strings
}

extension JSObject {
  /// Drops a stream that the bucket refused, so the one who writes it ends.
  fileprivate func sendBody(_ method: String, _ arguments: [any ConvertibleToJSValue], _ body: JSValue) async throws(WorkersError) -> JSValue {
    do {
      return try await callAsync(method, arguments)
    } catch {
      if let stream = body.object, stream["getReader"].function != nil { await ByteStream(stream).cancel() }
      throw error
    }
  }
}
