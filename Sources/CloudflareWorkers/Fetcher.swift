import JavaScriptKit

/// Sends requests to the internet or to another Worker. Redirects are returned, not followed.
public struct Fetcher {
  let object: JSObject

  /// The global `fetch`.
  public static var global: Fetcher { Fetcher(object: .global) }

  public func fetch(_ request: Request) async throws(WorkersError) -> Response {
    guard let response = try await object.callAsync("fetch", [request.jsObject()]).object else {
      throw .unexpectedValue("fetch")
    }
    return try await Response(response)
  }
}
