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
    guard let status = object.status.number, let headers = object.headers.object else {
      throw .unexpectedValue("Response")
    }
    let fields = try HTTPFields(headers)
    let body = try await readBody(of: object, limit: maximumBodySize)
    self.init(status: HTTPResponse.Status(code: Int(status)), headers: fields, body: body)
  }

  func jsObject() -> JSObject {
    let allowsBody = ![101, 204, 205, 304].contains(status.code)
    let content: any ConvertibleToJSValue = allowsBody && !body.isEmpty ? JSUint8Array(body) : JSValue.null
    let options = makeObject(["status": status.code, "headers": headers.jsArray()])
    do {
      return try JSObject.global.Response.function!.throws.new(content, options)
    } catch {
      Console.error("Invalid response: \(error)")
      return JSObject.global.Response.function!.new(JSValue.null, makeObject(["status": 500]))
    }
  }
}
