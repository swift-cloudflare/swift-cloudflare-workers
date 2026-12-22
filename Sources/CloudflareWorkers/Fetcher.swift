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
    let signal = try timeout.map { timeout throws(WorkersError) in
      try JSObject.global.AbortSignal.object?.call("timeout", [timeout.milliseconds]) ?? .undefined
    }
    guard let response = try await object.callAsync("fetch", [request.jsObject(), makeObject(["signal": signal])]).object else {
      throw .unexpectedValue("fetch")
    }
    return try await Response(response, maximumBodySize: maximumBodySize)
  }
}

extension Duration {
  var milliseconds: Double {
    max(0, Double(components.seconds) * 1_000 + (Double(components.attoseconds) / 1e15).rounded(.up))
  }
}
