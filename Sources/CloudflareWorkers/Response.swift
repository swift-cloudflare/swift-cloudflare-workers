public import HTTPTypes
import JavaScriptKit

/// An HTTP response whose body is already in memory.
public struct Response: Sendable {
  public var head: HTTPResponse
  public var body: [UInt8]

  public init(status: HTTPResponse.Status = .ok, headers: HTTPFields = [:], body: [UInt8] = []) {
    head = HTTPResponse(status: status, headerFields: headers)
    self.body = body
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
  }

  /// The response to send. An invalid one becomes a status 500.
  func jsObject() -> JSObject {
    do {
      return try validJSObject()
    } catch {
      Console.error("Invalid response: \(describe(error))")
      return JSObject.global.Response.function!.new(JSValue.null, makeObject(["status": 500]))
    }
  }

  func validJSObject() throws(WorkersError) -> JSObject {
    let allowsBody = ![101, 204, 205, 304].contains(status.code)
    let content: JSValue = allowsBody && !body.isEmpty ? JSUint8Array(body).jsValue : .null
    let options = makeObject(["status": status.code, "headers": headers.jsArray()])
    do {
      return try JSObject.global.Response.function!.throws.new(content, options)
    } catch {
      throw WorkersError((error as? JSException)?.thrownValue ?? .undefined)
    }
  }
}
