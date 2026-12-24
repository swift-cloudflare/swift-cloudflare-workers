import JavaScriptEventLoop
import JavaScriptKit

/// The cache of the Cloudflare location where the Worker runs. It is not shared with other locations.
///
/// Use it on your own domain. It has no effect in the previews of the dashboard.
public struct Cache {
  let object: JSObject

  /// The cache that `fetch` uses too.
  public static var `default`: Cache {
    get throws(WorkersError) {
      guard let cache = try JSObject.global.caches.object?.property("default").object else { throw .unexpectedValue("caches.default") }
      return Cache(object: cache)
    }
  }

  /// A cache of its own, apart from `default`.
  public static func named(_ name: String) async throws(WorkersError) -> Cache {
    guard let cache = try await JSObject.global.caches.object?.callAsync("open", [name]).object else {
      throw .unexpectedValue("caches.open")
    }
    return Cache(object: cache)
  }

  /// The stored response, or `nil` if there is none.
  ///
  /// Answers `Range`, `If-None-Match` and `If-Modified-Since` of the request with status 206 or 304.
  public func match(_ request: Request, maximumBodySize: Int? = nil) async throws(WorkersError) -> Response? {
    guard let response = try await object.callAsync("match", [request.jsObject()]).object else { return nil }
    return try await Response(response, maximumBodySize: maximumBodySize)
  }

  /// Like `match`, but returns before the body is read. Then call `IncomingResponse.body` or `cancel`, or use its `stream`.
  public func open(_ request: Request) async throws(WorkersError) -> IncomingResponse? {
    try await object.callAsync("match", [request.jsObject()]).object.map { object throws(WorkersError) in try IncomingResponse(object) }
  }

  /// Stores the response for as long as its `Cache-Control` says.
  ///
  /// The URL and the method are the key. The headers of the request are not, so never store what depends on who asks. The
  /// runtime does not store a response with `Set-Cookie`, and throws for a method other than `GET` and for status 206.
  public func put(_ request: Request, _ response: Response) async throws(WorkersError) {
    _ = try await object.callAsync("put", [request.jsObject(), response.validJSObject()])
  }

  /// Returns whether there was a response. Other locations keep theirs.
  @discardableResult
  public func delete(_ request: Request) async throws(WorkersError) -> Bool {
    try await object.callAsync("delete", [request.jsObject()]).boolean ?? false
  }
}
