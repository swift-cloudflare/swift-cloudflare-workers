import HTTPTypes
import JavaScriptEventLoop
import JavaScriptKit
import Testing

@testable import CloudflareWorkers

private let socket = """
  Object.assign(new EventTarget(), {
    sent: [], attachment: null,
    accept() { this.accepted = this.binaryType; },
    send(m) { this.sent.push(typeof m === "string" ? m : [...m]); },
    close(...a) { this.closed = JSON.stringify(a); },
    serializeAttachment(v) { this.attachment = structuredClone(v); }, deserializeAttachment() { return this.attachment; },
    emit(type, fields) { this.dispatchEvent(Object.assign(new Event(type), fields)); },
  })
  """

private func fields(_ script: String) -> JSObject { evaluate(script) }

private final class Room: DurableObject {
  let state: DurableObjectState
  init(state: DurableObjectState, env: Env) { self.state = state }
  func fetch(_ request: Request) async throws -> Response { Response("") }
  func webSocketMessage(_ socket: WebSocket, _ message: WebSocketMessage) async throws { try socket.send(message) }
}

@Suite struct WebSockets {
  @Test func receivesMessagesUntilTheEnd() async throws {
    let object = evaluate(socket)
    let messages = try WebSocket(object).accept()
    #expect(object.accepted.string == "arraybuffer")
    _ = object.emit!("message", fields("{ data: '値' }"))
    _ = object.emit!("message", fields("{ data: new Uint8Array([0, 255]).buffer }"))
    let later = evaluate("{ run(s) { setTimeout(() => { s.emit('message', { data: 'late' }); s.emit('close', { code: 4001, reason: 'r', wasClean: true }); }, 5); } }")
    _ = later.run!(object)
    var read: [WebSocketMessage] = []
    for try await message in messages { read.append(message) }
    #expect(read == [.text("値"), .bytes([0, 255]), .text("late")])
    #expect(messages.close?.code == 4001)
    #expect(messages.close?.reason == "r")
    #expect(messages.close?.wasClean == true)
  }

  // 途中の古いメッセージをまとめて捨てるとき、読む位置がずれると順が狂う。待たずに読み続けると、スタックがあふれる。
  @Test func keepsTheOrderOfManyMessages() async throws {
    let object = evaluate(socket)
    let messages = try WebSocket(object).accept()
    var iterator = messages.makeAsyncIterator()
    for number in 0..<2000 { _ = object.emit!("message", fields("{ data: '\(number)' }")) }
    for number in 0..<2000 {
      #expect(try await iterator.next() == .text("\(number)"))
      if number % 100 == 0 { _ = object.emit!("message", fields("{ data: 'x\(number)' }")) }
    }
    #expect(try await iterator.next() == .text("x0"))
  }

  @Test func throwsForAnErrorAndForUnexpectedData() async throws {
    let object = evaluate(socket)
    var iterator = try WebSocket(object).accept().makeAsyncIterator()
    _ = object.emit!("message", fields("{ data: 5 }"))
    _ = object.emit!("error", fields("{ message: 'broken' }"))
    await #expect(throws: WorkersError.unexpectedValue("ReadableStream")) { _ = try await iterator.next() }
    await #expect(throws: WorkersError.javaScript(name: "WebSocketError", message: "broken")) { _ = try await iterator.next() }
    #expect(try await iterator.next() == nil)
  }

  // 相手の送る速さは抑えられないので、上限がないとメモリーを使い切られる。
  @Test func closesWhenTooMuchWaits() async throws {
    let object = evaluate(socket)
    var iterator = try WebSocket(object).accept(unreadLimit: 5).makeAsyncIterator()
    func send(_ text: String) { _ = object.emit!("message", fields("{ data: '\(text)' }")) }
    send("longer than the limit")
    #expect(try await iterator.next() == .text("longer than the limit"))
    send("abc")
    send("de")
    #expect(try await iterator.next() == .text("abc"))
    send("fgh")
    #expect(object.closed.isUndefined)
    send("i")
    #expect(object.closed.string == #"[1008,"Too many unread messages"]"#)
    send("j")
    #expect(try await iterator.next() == .text("de"))
    #expect(try await iterator.next() == .text("fgh"))
    await #expect(throws: WorkersError.bodyTooLarge(limit: 5)) { _ = try await iterator.next() }
    #expect(try await iterator.next() == nil)
  }

  @Test func dropsMessages() async throws {
    let object = evaluate(socket)
    let messages = try WebSocket(object).accept(unreadLimit: 5)
    _ = object.emit!("message", fields("{ data: 'a' }"))
    messages.discard()
    for _ in 0..<10 { _ = object.emit!("message", fields("{ data: 'abc' }")) }
    #expect(object.closed.isUndefined)
    _ = object.emit!("close", fields("{ code: 1000 }"))
    var iterator = messages.makeAsyncIterator()
    #expect(try await iterator.next() == nil)
    #expect(messages.close?.code == 1000)
  }

  @Test func answersOnlyRequestsForAWebSocket() async throws {
    JSObject.global["WebSocketPair"] = evaluate("{ pair: class { constructor() { this[0] = \(socket); this[1] = \(socket); globalThis.lastPair = this; } } }")["pair"]
    var ended = false
    func answer(_ headers: HTTPFields) throws -> Response {
      try Response.webSocket(for: Request(url: "https://a.test/", headers: headers)) { socket, messages in
        for try await message in messages { try socket.send(message) }
        ended = true
      }
    }
    // Upgrade のない応答は送れない。先に処理を始めると、終わりの来ない接続を待ち続ける。
    let refused = try answer([:])
    #expect(refused.status.code == 426)
    #expect(refused.webSocket == nil)
    #expect(JSObject.global.lastPair.isUndefined)

    let accepted = try answer([.upgrade: "WebSocket"])
    let server = JSObject.global.lastPair.object!["1"].object!
    #expect(accepted.status == .switchingProtocols)
    #expect(accepted.webSocket != nil)
    _ = server.emit!("message", fields("{ data: 'a' }"))
    _ = server.emit!("close", fields("{ code: 1000 }"))
    for _ in 0..<20 where !ended { _ = try await JSPromise(evaluate("new Promise((done) => setTimeout(done, 1))"))!.value() }
    #expect(ended)
    #expect(try stringifyJSON(server["sent"]) == #"["a"]"#)

    // Node の Response は 101 を拒む。送れない応答の接続は、待っている側に終わりを知らせる。
    _ = accepted.jsObject()
    #expect(accepted.webSocket?.object.closed.string == #"[1011,""]"#)
  }

  @Test func answersACloseThatCannotBeRepeated() throws {
    let object = evaluate("{ log: [], close(...a) { this.log.push(a); if (a[0] === 1001) throw new Error('InvalidAccessError'); } }")
    try WebSocket(object).close(replyingTo: WebSocketClose(code: 1001, reason: .string(""), wasClean: .boolean(true)))
    #expect(try stringifyJSON(object["log"]) == #"[[1001,""],[]]"#)
  }

  @Test func sendsAndCloses() throws {
    let object = evaluate(socket)
    let socket = WebSocket(object)
    try socket.send("a")
    try socket.send([1, 2])
    #expect(try stringifyJSON(object["sent"]) == #"["a",[1,2]]"#)
    try socket.close(code: 4000, reason: "r")
    #expect(object.closed.string == #"[4000,"r"]"#)
    // 送れない番号をそのまま返すと、ランタイムが例外を投げる。
    for (code, sent) in [(1000, #"[1000,"r"]"#), (1001, #"[1001,"r"]"#), (1005, "[]"), (1006, "[]"), (1015, "[]"), (5000, "[]")] {
      try socket.close(replyingTo: WebSocketClose(code: .number(Double(code)), reason: .string("r"), wasClean: .boolean(true)))
      #expect(object.closed.string == sent)
    }
    #expect(try socket.attachment() == nil)
    try socket.putAttachment(#"{"a":1}"#)
    #expect(try socket.attachment() == #"{"a":1}"#)
  }

  @Test func connectsToAServer() async throws {
    let fetcher = Fetcher(object: evaluate("""
      { async fetch(r) { this.upgrade = r.headers.get("upgrade"); return this.refuses ? new Response("no", { status: 403 }) : Object.defineProperty(new Response(null), "webSocket", { value: \(socket) }); } }
      """))
    let connected = try await fetcher.webSocket(Request(url: "https://a.test/"))
    #expect(fetcher.object.upgrade.string == "websocket")
    try connected.send("a")
    fetcher.object["refuses"] = .boolean(true)
    await #expect(throws: WorkersError.unexpectedValue("WebSocket, status 403")) { _ = try await fetcher.webSocket(Request(url: "https://a.test/")) }
  }

  @Test func handlesTheSocketsOfADurableObject() async throws {
    let context = evaluate("""
      { storage: {}, sockets: [], acceptWebSocket(s, tags) { this.sockets.push([s, tags]); }, getTags(s) { return this.sockets.find((e) => e[0] === s)[1]; },
        getWebSockets(tag) { return this.sockets.filter((e) => tag === undefined || e[1].includes(tag)).map((e) => e[0]); }, setWebSocketAutoResponse(...a) { this.auto = a.length; } }
      """)
    let state = try DurableObjectState(object: context, transact: JSObject())
    let object = evaluate(socket)
    try state.acceptWebSocket(WebSocket(object), tags: ["a"])
    #expect(try state.webSockets().count == 1)
    #expect(try state.webSockets(tag: "a") == [WebSocket(object)])
    #expect(try state.webSockets(tag: "b").isEmpty)
    #expect(try state.tags(of: WebSocket(object)) == ["a"])
    try state.removeWebSocketAutoResponse()
    #expect(context.auto.number == 0)

    let room = handlers(for: Room(state: state, env: Env(object: JSObject())), named: "Room")
    _ = try await room.callAsync("webSocketMessage", [object, "値"])
    _ = try await room.callAsync("webSocketMessage", [object, evaluate("new Uint8Array([7]).buffer")])
    #expect(try stringifyJSON(object["sent"]) == #"["値",[7]]"#)
    // 既定では、相手と同じ番号で閉じ返す。返さないと、相手の接続が閉じ終わらない。
    _ = try await room.callAsync("webSocketClose", [object, 4002, "bye", true])
    #expect(object.closed.string == #"[4002,"bye"]"#)
    _ = try await room.callAsync("webSocketError", [object, evaluate("new Error('e')")])
    await #expect(throws: WorkersError.self) { _ = try await room.callAsync("webSocketMessage", [object]) }
  }
}
