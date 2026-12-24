import JavaScriptKit

/// Reads a stream that is not the body of a message. A stream that was read before throws.
func readStream(_ stream: JSObject, limit: Int?) async throws(WorkersError) -> [UInt8] {
  let response: JSObject
  do {
    response = try JSObject.global.Response.function!.throws.new(stream)
  } catch {
    throw WorkersError((error as? JSException)?.thrownValue ?? .undefined)
  }
  return try await readBody(of: response, limit: limit)
}

func readBody(of message: JSObject, limit: Int?) async throws(WorkersError) -> [UInt8] {
  guard let stream = message["body"].object else { return [] }
  guard let limit else { return copyBytes(try await message.callAsync("arrayBuffer")) }
  if let declared = try message["headers"].object?.call("get", ["content-length"]).string.flatMap({ Int64($0) }), declared > limit {
    _ = try? await stream.callAsync("cancel")
    throw .bodyTooLarge(limit: limit)
  }
  guard let reader = try stream.call("getReader").object else { throw .unexpectedValue("body") }
  var body: [UInt8] = []
  while let chunk = try await reader.callAsync("read").object, chunk["done"].boolean != true {
    let bytes = copyBytes(chunk["value"])
    guard body.count + bytes.count <= limit else {
      _ = try? await reader.callAsync("cancel")
      throw .bodyTooLarge(limit: limit)
    }
    body += bytes
  }
  return body
}
