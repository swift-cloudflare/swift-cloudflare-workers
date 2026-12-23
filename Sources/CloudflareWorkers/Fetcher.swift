import JavaScriptKit

/// Sends requests to the internet or to another Worker. Redirects are returned, not followed.
public struct Fetcher {
  let object: JSObject

  /// The global `fetch`.
  public static var global: Fetcher { Fetcher(object: .global) }

  /// - Parameters:
  ///   - timeout: The time for the whole exchange, including the body. After it, this throws `TimeoutError` as `.javaScript`.
  ///   - maximumBodySize: The longest response body to read, in bytes. A longer one throws `.bodyTooLarge`.
  public func fetch(
    _ request: Request,
    timeout: Duration? = nil,
    maximumBodySize: Int? = nil
  ) async throws(WorkersError) -> Response {
    try await Response(await open(request, timeout: timeout), maximumBodySize: maximumBodySize)
  }

  /// Returns as soon as the status and the headers arrive, so you can use them even if the body breaks off.
  ///
  /// Then call `IncomingResponse.body` or `cancel`. `timeout` includes the time until the body is read.
  public func open(_ request: Request, timeout: Duration? = nil) async throws(WorkersError) -> IncomingResponse {
    let signal = try timeout.map { timeout throws(WorkersError) in
      try JSObject.global.AbortSignal.object?.call("timeout", [timeout.milliseconds]) ?? .undefined
    }
    let options = makeObject(["signal": signal])
    guard let response = try await object.callAsync("fetch", [request.jsObject(), options]).object else {
      throw .unexpectedValue("fetch")
    }
    return try IncomingResponse(response)
  }
}

extension Duration {
  var milliseconds: Double {
    max(0, Double(components.seconds) * 1_000 + (Double(components.attoseconds) / 1e15).rounded(.up))
  }
}
