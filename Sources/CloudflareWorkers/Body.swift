import JavaScriptKit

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
