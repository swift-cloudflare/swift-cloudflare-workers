public import HTTPTypes
import JavaScriptEventLoop
import JavaScriptKit

/// An HTTP response. Its body is in memory, unless there is a `stream`.
public struct Response: Sendable {
  public var head: HTTPResponse
  public var body: [UInt8]
  /// The body in parts, which is sent instead of `body`.
  public var stream: ByteStream?
  /// Whether the body is already in the form that its `Content-Encoding` names. It must have that header. The default is `false`:
  /// for `gzip` and `br`, the runtime then compresses the body to match the header.
  ///
  /// Send such a body only to a client that accepts it, by `CloudflareProperties.clientAcceptEncoding`. The runtime can give it
  /// back from `Cache` still compressed, so store the original there, without `Content-Encoding`.
  public var isBodyEncoded = false
  /// Goes to the client with status 101. See `webSocket(for:headers:_:)`.
  public var webSocket: WebSocket?

  public init(status: HTTPResponse.Status = .ok, headers: HTTPFields = [:], body: [UInt8] = []) {
    head = HTTPResponse(status: status, headerFields: headers)
    self.body = body
  }

  /// Sends the head right away and the body as it comes.
  ///
  /// To pass a response on, take the parts of an `IncomingResponse`: `Response(status: a.status, headers: a.headers, stream: a.stream)`.
  public init(status: HTTPResponse.Status = .ok, headers: HTTPFields = [:], stream: ByteStream?) {
    self.init(status: status, headers: headers)
    self.stream = stream
  }

  public init(
    _ text: String,
    status: HTTPResponse.Status = .ok,
    contentType: String = "text/plain; charset=utf-8"
  ) {
    self.init(status: status, headers: [.contentType: contentType], body: Array(text.utf8))
  }

  public var status: HTTPResponse.Status { head.status }
  public var headers: HTTPFields {
    get { head.headerFields }
    set { head.headerFields = newValue }
  }
  public var text: String { String(decoding: body, as: UTF8.self) }

  init(_ object: JSObject, maximumBodySize: Int? = nil) async throws(WorkersError) {
    try await self.init(IncomingResponse(object), maximumBodySize: maximumBodySize)
  }

  init(_ response: IncomingResponse, maximumBodySize: Int?) async throws(WorkersError) {
    self.init(
      status: response.status, headers: response.headers, body: try await response.body(maximumSize: maximumBodySize))
    webSocket = response.webSocket
  }

  /// The response to send. An invalid one becomes a status 500.
  func jsObject() -> JSObject {
    do {
      return try validJSObject()
    } catch {
      Console.error("Invalid response: \(describe(error))")
      cancelStream()
      // The other end learns of it only if this one was accepted.
      if let webSocket {
        _ = try? webSocket.object.call("accept")
        try? webSocket.close(code: 1011)
      }
      return JSObject.global.Response.function!.new(JSValue.null, makeObject(["status": 500]))
    }
  }

  /// Lets the one who writes the stream end, when nobody will read it.
  private func cancelStream() {
    guard let stream else { return }
    _ = JSPromise.background { () throws(JSException) -> Void in await stream.cancel() }
  }

  func validJSObject() throws(WorkersError) -> JSObject {
    let allowsBody = ![101, 204, 205, 304].contains(status.code)
    let content: JSValue =
      if !allowsBody { .null } else if let stream { .object(stream.object) } else if !body.isEmpty { JSUint8Array(body).jsValue } else { .null }
    if !allowsBody { cancelStream() }
    let options = makeObject([
      "status": status.code, "headers": headers.jsArray(), "webSocket": webSocket?.object,
      "encodeBody": isBodyEncoded ? "manual" : nil,
    ])
    do {
      return try JSObject.global.Response.function!.throws.new(content, options)
    } catch {
      throw WorkersError((error as? JSException)?.thrownValue ?? .undefined)
    }
  }
}
