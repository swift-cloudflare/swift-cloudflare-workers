import HTTPTypes
import JavaScriptEventLoop
import JavaScriptKit
import Testing

@testable import CloudflareWorkers

/// Answers with the size of each part of the body.
private struct Measuring: Worker {
  func maximumBodySize(for request: HTTPRequest) -> Int? { 1 }
  func streamsBody(of request: HTTPRequest) -> Bool { request.path == "/stream" }

  func fetch(_ request: Request, env: Env, context: ExecutionContext) async throws -> Response {
    var sizes: [String] = []
    if let stream = request.stream {
      for try await part in stream { sizes.append("\(part.count)") }
    }
    return Response("\(request.body.count) \(sizes.joined(separator: ","))")
  }
}

private func parts(_ script: String) -> ByteStream {
  ByteStream(evaluate("new ReadableStream({ start(c) { \(script) } })"))
}

/// Lets JavaScript and the tasks of Swift run.
private func pause() async throws {
  _ = try await JSPromise(evaluate("new Promise((done) => setTimeout(done, 5))"))!.value()
}

@Suite struct ByteStreams {
  @Test func readsThePartsInOrder() async throws {
    var read: [[UInt8]] = []
    for try await part in parts("c.enqueue(new Uint8Array([1, 2])); c.enqueue(new Uint8Array()); c.enqueue('値'); c.enqueue(new Uint8Array([3]).buffer); c.close();") {
      read.append(part)
    }
    #expect(read == [[1, 2], Array("値".utf8), [3]])
    #expect(try await parts("c.enqueue(new Uint8Array([1, 2])); c.close();").bytes() == [1, 2])
    await #expect(throws: WorkersError.bodyTooLarge(limit: 1)) {
      try await parts("c.enqueue(new Uint8Array([1, 2])); c.close();").bytes(maximumSize: 1)
    }
  }

  // 数を new Uint8Array に渡すと、その長さのメモリーを確保してしまう。
  @Test func refusesWhatIsNotBytes() async throws {
    for value in ["1e9", "{}", "null"] {
      var iterator = parts("c.enqueue(\(value));").makeAsyncIterator()
      await #expect(throws: WorkersError.unexpectedValue("ReadableStream")) { try await iterator.next() }
      #expect(try await iterator.next() == nil)
    }
  }

  @Test func throwsTheErrorOfTheStreamAndOfASecondReader() async throws {
    var broken = parts("c.error(new TypeError('broken'));").makeAsyncIterator()
    await #expect(throws: WorkersError.javaScript(name: "TypeError", message: "broken")) { try await broken.next() }
    let stream = parts("c.enqueue(new Uint8Array([1])); setTimeout(() => c.close(), 1);")
    var first = stream.makeAsyncIterator()
    #expect(try await first.next() == [1])
    var second = stream.makeAsyncIterator()
    await #expect(throws: WorkersError.self) { try await second.next() }
    #expect(try await first.next() == nil)
  }

  // 途中で抜けたループが読み手を放さないと、接続が残り続ける。
  @Test func cancelsWhatIsLeftOfALoop() async throws {
    let state = evaluate("{ cancelled: 0 }")
    JSObject.global["streamState"] = .object(state)
    let script = "new ReadableStream({ start(c) { c.enqueue(new Uint8Array([1])); }, cancel() { streamState.cancelled += 1; } })"
    for try await _ in ByteStream(evaluate(script)) { break }
    try await pause()
    #expect(state["cancelled"].number == 1)
    await ByteStream(evaluate(script)).cancel()
    #expect(state["cancelled"].number == 2)
  }

  @Test func writesAsFastAsTheReaderReads() async throws {
    var written = 0
    let stream = try ByteStream { writer in
      for _ in 0..<100 {
        try await writer.write("値")
        try await writer.write([])
        written += 1
      }
    }
    try await pause()
    #expect(written < 5)
    #expect(try await stream.bytes().count == 300)
    #expect(written == 100)
  }

  @Test func tellsTheReaderThatTheWriterFailed() async throws {
    var iterator = try ByteStream { writer in
      try await writer.write([1])
      throw Failure()
    }.makeAsyncIterator()
    #expect(try await iterator.next() == [1])
    await #expect(throws: WorkersError.self) { try await iterator.next() }
  }

  @Test func tellsTheWriterThatTheReaderLeft() async throws {
    var failure: (any Error)?
    let stream = try ByteStream { writer in
      do {
        while true { try await writer.write([1]) }
      } catch {
        failure = error
        throw error
      }
    }
    for try await _ in stream { break }
    try await pause()
    #expect(failure is WorkersError)
  }

  // 捨てられたストリームの書き手は、読み手を待ったまま残り続ける。
  @Test func endsTheWriterOfAStreamThatNobodyReads() async throws {
    var ended = 0
    func make() throws -> ByteStream {
      try ByteStream { writer in
        defer { ended += 1 }
        while true { try await writer.write([1]) }
      }
    }
    _ = Response(status: HTTPResponse.Status(code: 700), stream: try make()).jsObject()
    try await pause()
    #expect(ended == 1)
    let bucket = R2Bucket(object: evaluate("{ async put() { throw new TypeError('size'); } }"))
    await #expect(throws: WorkersError.javaScript(name: "TypeError", message: "size")) { _ = try await bucket.put("a", try make()) }
    try await pause()
    #expect(ended == 2)
  }

  @Test func throwsForAReaderThatAnswersSomethingElse() async throws {
    for answer in ["undefined", "5", "{}"] {
      let stream = evaluate("{ getReader() { return { async read() { return \(answer); }, cancel: async () => { this.cancelled = true; } }; } }")
      var iterator = ByteStream(stream).makeAsyncIterator()
      await #expect(throws: WorkersError.unexpectedValue("ReadableStream")) { _ = try await iterator.next() }
      let message = evaluate("{ headers: new Headers() }")
      message["body"] = .object(stream)
      await #expect(throws: WorkersError.unexpectedValue("ReadableStream")) { _ = try await readBody(of: message, limit: 5) }
    }
  }

  @Test func passesStreamsToMoreBindings() async throws {
    let upload = try R2MultipartUpload(.object(evaluate("{ key: 'k', uploadId: 'u', async uploadPart(n, b) { return { etag: await new Response(b).text() }; } }")), encryptionKey: nil)
    #expect(try await upload.uploadPart(1, ByteStream(evaluate("new Response('値').body"))).etag == "値")
    let email = try IncomingEmail(evaluate("{ from: 'a', to: 'b', headers: new Headers(), rawSize: 3, raw: new Response('raw').body }"))
    #expect(try await email.stream.bytes() == Array("raw".utf8))
    let cache = Cache(object: evaluate("{ async match(r) { return r.url.endsWith('a') ? new Response('値', { status: 203 }) : undefined; } }"))
    let stored = try await cache.open(Request(url: "https://a.test/a"))
    #expect(stored?.status.code == 203)
    #expect(try await stored?.stream?.bytes() == Array("値".utf8))
    #expect(try await cache.open(Request(url: "https://a.test/b")) == nil)
  }

  @Test func splitsAStream() async throws {
    let stream = parts("c.enqueue(new Uint8Array([1, 2])); c.close();")
    let (first, second) = try stream.tee()
    #expect(try await first.bytes() == [1, 2])
    #expect(try await second.bytes() == [1, 2])
    #expect(throws: WorkersError.self) { _ = try stream.tee() }
  }

  @Test func isTheBodyOfMessages() async throws {
    let response = Response(status: .created, headers: [.contentType: "a/b"], stream: parts("c.enqueue(new Uint8Array([1])); c.close();"))
    let sent = try await Response(response.jsObject())
    #expect(sent.status == .created)
    #expect(sent.headers[.contentType] == "a/b")
    #expect(sent.body == [1])

    var request = try Request(method: .post, url: "https://a.test/")
    request.stream = parts("c.enqueue(new Uint8Array([2])); c.close();")
    #expect(try await Request(request.jsObject()).body == [2])

    // 本文を持てない応答に付けたストリームは、読まれないまま残る。
    let state = evaluate("{}")
    JSObject.global["unusedState"] = .object(state)
    let unused = ByteStream(evaluate("new ReadableStream({ cancel() { unusedState.cancelled = true; } })"))
    #expect(try await Response(Response(status: .noContent, stream: unused).jsObject()).status == .noContent)
    try await pause()
    #expect(state["cancelled"].boolean == true)
    #expect(try IncomingResponse(evaluate("new Response(null)")).stream == nil)
    #expect(try await IncomingResponse(evaluate("new Response('a')")).stream?.bytes() == Array("a".utf8))
  }

  @Test func givesTheBodyOfARequestInParts() async throws {
    let fetch = Measuring.handlers(for: Measuring())["fetch"].function!
    func send(_ request: String) async throws -> String {
      let returned = fetch(evaluate(request), JSObject(), JSObject())
      return try await Response(try await JSPromise(from: returned)!.value().object!).text
    }
    let body = "new ReadableStream({ start(c) { c.enqueue(new Uint8Array(3)); c.enqueue(new Uint8Array(4)); c.close(); } })"
    #expect(try await send("new Request('https://a.test/stream', { method: 'POST', duplex: 'half', body: \(body) })") == "0 3,4")
    #expect(try await send("new Request('https://a.test/stream')") == "0 ")
    #expect(try await send("new Request('https://a.test/', { method: 'POST', body: 'a' })") == "1 ")
  }

  @Test func passesStreamsToBindings() async throws {
    let store = "{ async put(k, v) { this.value = v; return this.answer; }, async get(k, o) { return o.type === 'stream' && k === 'a' ? new Response('値').body : null; } }"
    let cache = KVNamespace(object: evaluate(store))
    let stream = parts("c.close();")
    try await cache.put("a", stream)
    #expect(cache.object.value.object == stream.object)
    #expect(try await cache.stream("a")?.bytes() == Array("値".utf8))
    #expect(try await cache.stream("b") == nil)

    let ai = AI(object: evaluate("{ async run(model, input) { this.input = JSON.stringify(input); return model === 'text' ? new Response('data: 1').body : { a: 1 }; } }"))
    #expect(try await ai.stream("text", #"{"prompt":"p"}"#).bytes() == Array("data: 1".utf8))
    #expect(ai.object.input.string == #"{"prompt":"p","stream":true}"#)
    await #expect(throws: WorkersError.unexpectedValue("run")) { _ = try await ai.stream("image", "{}") }
  }
}
