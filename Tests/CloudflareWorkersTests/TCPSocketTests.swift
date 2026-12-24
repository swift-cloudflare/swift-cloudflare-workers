import JavaScriptEventLoop
import JavaScriptKit
import Testing

@testable import CloudflareWorkers

private let socket = """
  (() => {
    const make = (name) => {
      const socket = { name, written: [], opened: Promise.resolve({}), async close() { this.isClosed = true; }, startTls() {
        if (this.readable.locked || this.writable.locked) throw new Error("locked");
        return make("tls");
      } };
      socket.writable = new WritableStream({ write(c) { socket.written.push(...c); }, close() { socket.isFinished = true; } });
      socket.readable = new ReadableStream({ start(c) { c.enqueue(new TextEncoder().encode(name)); if (name === "tls") c.close(); } });
      return socket;
    };
    return { connect(address, options) { this.sent = JSON.stringify([address, options]); if (address.port === 0) throw new TypeError("port"); return this.last = make("plain"); } };
  })()
  """

@Suite(.serialized) struct TCPSockets {
  @Test func readsAndWrites() async throws {
    JSObject.global["__swiftRuntime"] = .undefined
    #expect(throws: WorkersError.unexpectedValue("connect of worker/index.js")) { _ = try TCPSocket.connect(host: "a", port: 1) }
    let runtime = evaluate(socket)
    JSObject.global["__swiftRuntime"] = .object(runtime)
    #expect(throws: WorkersError.javaScript(name: "TypeError", message: "port")) { _ = try TCPSocket.connect(host: "a", port: 0) }

    let plain = try TCPSocket.connect(host: "a.test", port: 5432, security: .startTLS)
    #expect(runtime.sent.string == #"[{"hostname":"a.test","port":5432},{"secureTransport":"starttls","allowHalfOpen":false}]"#)
    try await plain.opened()
    #expect(try await plain.read() == Array("plain".utf8))
    try await plain.write([1])
    try await plain.write([])
    try await plain.write("a")
    #expect(try stringifyJSON(plain.object["written"]) == "[1,97]")

    // 読み書きの途中で掴んだままだと、ランタイムが TLS への切り替えを拒む。
    let secure = try plain.startTLS()
    #expect(try await secure.read() == Array("tls".utf8))
    #expect(try await secure.read() == nil)
    try await secure.finishWriting()
    #expect(secure.object["isFinished"].boolean == true)
    secure.close()
    _ = try await JSPromise(evaluate("new Promise((done) => setTimeout(done, 1))"))!.value()
    #expect(secure.object["isClosed"].boolean == true)
    // nil を返すと、サーバーが送り終えたように見える。
    await #expect(throws: WorkersError.unexpectedValue("TCPSocket after startTLS")) { _ = try await plain.read() }
    await #expect(throws: WorkersError.unexpectedValue("TCPSocket after startTLS")) { try await plain.write("a") }
  }

  @Test func keepsReadingWhenTheRuntimeRefusesTLS() async throws {
    let object = evaluate("""
      { opened: Promise.resolve(), writable: new WritableStream(), readable: { getReader() { return { n: 0, async read() { return { done: false, value: new Uint8Array([++this.n]) }; }, releaseLock() { throw new TypeError("reading"); }, async cancel() {} }; } } }
      """)
    let socket = try TCPSocket(.object(object))
    #expect(try await socket.read() == [1])
    #expect(throws: WorkersError.javaScript(name: "TypeError", message: "reading")) { _ = try socket.startTLS() }
    #expect(try await socket.read() == [2])
  }

  @Test func throwsWhenTheConnectionFails() async throws {
    // 失敗した後に読み始めると、ランタイムのストリームは普通に終わったように見える。
    let failing = evaluate("{ readable: new ReadableStream({ start(c) { c.close(); } }), writable: new WritableStream(), opened: Promise.reject(new Error('refused')) }")
    let socket = try TCPSocket(.object(failing))
    for _ in 0..<2 {
      await #expect(throws: WorkersError.javaScript(name: "Error", message: "refused")) { _ = try await socket.read() }
      await #expect(throws: WorkersError.javaScript(name: "Error", message: "refused")) { _ = try await socket.stream() }
      await #expect(throws: WorkersError.javaScript(name: "Error", message: "refused")) { try await socket.opened() }
    }
    #expect(throws: WorkersError.unexpectedValue("connect")) { _ = try TCPSocket(.undefined) }
  }
}
