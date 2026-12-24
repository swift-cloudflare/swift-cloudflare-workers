import CloudflareWorkers

func answerWithStream(_ request: Request, env: Env, context: ExecutionContext) async throws -> Response {
  let cache = try env.kv(.cache)
  switch (request.method, request.path) {
  case (.get, "/stream/later"):
    // The upstream answers only after the client has read the first part.
    let gate = try Request(url: request.query("url") ?? "")
    return Response(stream: try ByteStream { writer in
      try await writer.write("first")
      try await writer.write(Fetcher.global.fetch(gate).text)
    })

  case (.get, "/stream/broken"):
    return Response(stream: try ByteStream { writer in
      try await writer.write("part")
      throw DescribedError("broke off")
    })

  case (.get, "/stream/endless"):
    let stream = try ByteStream { writer in
      while true { try await writer.write([UInt8](repeating: 0, count: 1000)) }
    }
    var count = 0
    for try await part in stream {
      count += part.count
      if count >= 5000 { break }
    }
    return Response("\(count)")

  case (.get, "/stream/left"):
    // The client leaves in the middle.
    return Response(stream: try ByteStream { writer in
      do {
        while true { try await writer.write([UInt8](repeating: 0, count: 100_000)) }
      } catch {
        try context.waitUntil { try await cache.put("stream-left", "yes") }
        throw error
      }
    })

  case (.get, "/stream/short"):
    let stream = try ByteStream { try await $0.write("ab") }.withSize(3)
    do { return Response("\(try await stream.bytes().count)") } catch { return Response("failed") }

  case (.put, "/stream/file"):
    guard let stream = request.stream, let size = (request.headers[.contentLength] ?? request.query("size")).flatMap({ Int64($0) }) else {
      return Response(status: .lengthRequired)
    }
    let bucket = try env.r2(.files)
    let stored = try await bucket.put("stream", stream.withSize(size))
    let made = try ByteStream { writer in
      for _ in 0..<3 { try await writer.write("値") }
    }
    let sized = try await bucket.put("sized", made.withSize(9))
    return Response("\(stored.size) \(sized.size)")

  case (.get, "/stream/file"):
    guard let object = try await env.r2(.files).get(request.query("key") ?? "") else { return Response("Not Found", status: .notFound) }
    let (body, copy) = try object.stream.tee()
    try context.waitUntil { try await cache.put("stream-copy", copy) }
    return Response(stream: try body.withSize(object.metadata.size))

  default:
    return Response("Not Found", status: .notFound)
  }
}

extension IncomingResponse {
  /// Passes the response on without reading it.
  var response: Response { Response(status: status, headers: headers, stream: stream) }
}
