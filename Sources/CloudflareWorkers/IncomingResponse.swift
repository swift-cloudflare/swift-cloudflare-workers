public import HTTPTypes
import JavaScriptKit

/// A response whose body has not been read. Valid only while the request that asked for it is being handled.
public struct IncomingResponse {
  let object: JSObject
  public let head: HTTPResponse

  init(_ object: JSObject) throws(WorkersError) {
    guard let status = object.status.integer.flatMap({ Int(exactly: $0) }), let headers = object.headers.object else {
      throw .unexpectedValue("Response")
    }
    self.object = object
    head = HTTPResponse(status: HTTPResponse.Status(code: status), headerFields: try HTTPFields(headers))
  }

  public var status: HTTPResponse.Status { head.status }
  public var headers: HTTPFields { head.headerFields }

  /// The connection, if the request asked for one with `Upgrade: websocket` and the server agreed. Call `WebSocket.accept`, or
  /// pass it on with `Response(webSocket:)`.
  public var webSocket: WebSocket? { object["webSocket"].object.map { WebSocket($0) } }

  /// The body in parts. `nil` if there is none. Use it instead of `body`.
  public var stream: ByteStream? { object["body"].object.map { ByteStream($0) } }

  /// Reads the body. Call it once. Throws `.bodyTooLarge` for a body longer than `maximumSize` bytes.
  public func body(maximumSize: Int? = nil) async throws(WorkersError) -> [UInt8] {
    try await readBody(of: object, limit: maximumSize)
  }

  /// Drops the body, which frees the connection for other requests.
  public func cancel() async {
    _ = try? await object["body"].object?.callAsync("cancel")
  }
}
