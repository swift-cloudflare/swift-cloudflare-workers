public import HTTPTypes
import JavaScriptEventLoop
import JavaScriptKit

/// One end of a WebSocket connection. Valid only while its request, or the Durable Object that accepted it, is alive.
///
/// To answer a request with a WebSocket, use `Response.webSocket`. In a Durable Object use `pair` and
/// `DurableObjectState.acceptWebSocket`, so the object can sleep between messages. To connect to a server, use
/// `Fetcher.webSocket`.
public struct WebSocket {
  let object: JSObject

  init(_ object: JSObject) { self.object = object }

  /// Two connected ends. Accept `server`, and send `client` with `Response(webSocket:)`.
  public static func pair() throws(WorkersError) -> (client: WebSocket, server: WebSocket) {
    guard let pair = JSObject.global.WebSocketPair.function?.new(), let client = pair["0"].object, let server = pair["1"].object else {
      throw .unexpectedValue("WebSocketPair")
    }
    return (WebSocket(client), WebSocket(server))
  }

  /// Starts to receive. Call it once, and not for the socket of `Response(webSocket:)`.
  ///
  /// Read the messages, or call `WebSocketMessages.discard` if you only send. With a `compatibility_date` before 2026-04-07 also
  /// call `close` after the last message.
  ///
  /// - Parameter unreadLimit: How many bytes of messages can wait to be read. WebSockets have no way to slow down the other side,
  ///   so for more the connection is closed with code 1008, and the loop throws `.bodyTooLarge`. A single message can have
  ///   32 MiB, whatever the limit.
  public func accept(unreadLimit: Int = 32 << 20) throws(WorkersError) -> WebSocketMessages {
    // Binary messages are a `Blob` by default since 2026-03-17.
    object["binaryType"] = "arraybuffer"
    let messages = try WebSocketMessages(object, unreadLimit: unreadLimit)
    _ = try object.call("accept")
    return messages
  }

  /// Returns before the message is sent. Throws after the connection was closed. A message can still get lost if the
  /// connection breaks.
  public func send(_ text: String) throws(WorkersError) {
    _ = try object.call("send", [text])
  }

  public func send(_ bytes: [UInt8]) throws(WorkersError) {
    _ = try object.call("send", [JSUint8Array(bytes).jsValue])
  }

  public func send(_ message: WebSocketMessage) throws(WorkersError) {
    switch message {
    case .text(let text): try send(text)
    case .bytes(let bytes): try send(bytes)
    }
  }

  /// Closes the connection. Does nothing if it is closed already.
  public func close() throws(WorkersError) {
    _ = try object.call("close")
  }

  /// Closes the connection. Does nothing if it is closed already.
  ///
  /// - Parameters:
  ///   - code: Use 1000 for a normal end, or 4000 to 4999 for your own meaning. The runtime refuses 1004, 1005, 1006 and 1015,
  ///     and with the compatibility flag `pedantic_wpt` all from 1001 to 2999.
  ///   - reason: Up to 123 bytes.
  public func close(code: Int, reason: String = "") throws(WorkersError) {
    _ = try object.call("close", [code, reason])
  }

  /// Closes with the code of the other side, if that is one that can be sent.
  public func close(replyingTo close: WebSocketClose) throws(WorkersError) {
    guard (1000..<5000).contains(close.code), ![1004, 1005, 1006, 1015].contains(close.code) else { return try self.close() }
    do {
      try self.close(code: close.code, reason: close.reason)
    } catch {
      // Without an answer the connection would stay half open.
      try self.close()
    }
  }

  /// Keeps a JSON value with a socket that a Durable Object accepted, up to 16 KiB. It outlives the sleep of the object and is
  /// gone when the connection closes.
  public func putAttachment(_ json: String) throws(WorkersError) {
    _ = try object.call("serializeAttachment", [parseJSON(json)])
  }

  /// The JSON from `putAttachment`, or `nil`.
  public func attachment() throws(WorkersError) -> String? {
    let value = try object.call("deserializeAttachment")
    return value.isNull || value.isUndefined ? nil : try stringifyJSON(value)
  }
}

extension WebSocket: Equatable {}

// See `ByteStream`.
extension WebSocket: @unchecked Sendable {}

public enum WebSocketMessage: Sendable, Equatable {
  case text(String)
  case bytes([UInt8])

  fileprivate var size: Int {
    switch self {
    case .text(let text): text.utf8.count
    case .bytes(let bytes): bytes.count
    }
  }

  init(_ value: JSValue) throws(WorkersError) {
    if let text = value.string {
      self = .text(text)
    } else {
      self = .bytes(try readBytes(of: value))
    }
  }
}

/// How the other side ended a connection.
public struct WebSocketClose: Sendable, Equatable {
  /// 1005 if the other side gave none, and 1006 if the connection broke.
  public var code: Int
  public var reason: String
  /// `false` if the connection broke.
  public var wasClean: Bool

  init(code: JSValue, reason: JSValue, wasClean: JSValue) {
    self.code = code.integer.flatMap { Int(exactly: $0) } ?? 1005
    self.reason = reason.string ?? ""
    self.wasClean = wasClean.boolean ?? false
  }
}

/// The messages of a socket. The loop ends when the connection closes, and throws when it breaks with an error.
///
/// Messages that you have not read yet stay in memory, up to the limit of `WebSocket.accept`. To cancel the task does not end the
/// loop. Close the socket instead.
public final class WebSocketMessages: AsyncSequence {
  public typealias Element = WebSocketMessage
  public typealias Failure = WorkersError

  /// How the connection ended. `nil` while it is open, and after an error.
  public private(set) var close: WebSocketClose?
  private var messages: [Result<WebSocketMessage, WorkersError>] = []
  private var next = 0
  private var hasEnded = false
  private var readsWithoutWaiting = 0
  private var isDiscarding = false
  private var unread = 0
  private let unreadLimit: Int
  private var waiting: [CheckedContinuation<Void, Never>] = []

  init(_ socket: JSObject, unreadLimit: Int) throws(WorkersError) {
    self.unreadLimit = unreadLimit
    try listen(socket, "message") { messages, event in messages.receive(event) }
    try listen(socket, "close") { messages, event in
      messages.close = WebSocketClose(code: event["code"], reason: event["reason"], wasClean: event["wasClean"])
      messages.hasEnded = true
    }
    try listen(socket, "error") { messages, event in
      messages.messages.append(.failure(.javaScript(name: "WebSocketError", message: event["message"].string ?? "")))
      messages.hasEnded = true
    }
  }

  /// Drops the messages that wait and those that still come. The loop goes on to wait for the end of the connection.
  public func discard() {
    isDiscarding = true
    messages = []
    next = 0
    unread = 0
  }

  private func receive(_ event: JSObject) {
    if isDiscarding { return }
    let message = Result { () throws(WorkersError) in try WebSocketMessage(event.property("data")) }
    let size = (try? message.get().size) ?? 0
    guard unread == 0 || size <= unreadLimit - unread else {
      messages.append(.failure(.bodyTooLarge(limit: unreadLimit)))
      hasEnded = true
      // Holding the socket in this object would keep both in memory.
      if let socket = event["target"].object { try? WebSocket(socket).close(code: 1008, reason: "Too many unread messages") }
      return
    }
    unread += size
    messages.append(message)
  }

  private func listen(_ socket: JSObject, _ name: String, _ handle: @escaping (WebSocketMessages, JSObject) -> Void) throws(WorkersError) {
    let listener = Callback.collected { arguments in
      guard let event = arguments.first?.object, !self.hasEnded else { return .undefined }
      handle(self, event)
      let waiting = self.waiting
      self.waiting = []
      for continuation in waiting { continuation.resume() }
      return .undefined
    }
    _ = try socket.call("addEventListener", [name, listener])
  }

  fileprivate func read() async throws(WorkersError) -> WebSocketMessage? {
    // In WebAssembly each `await` that does not wait leaves something on the stack, so a loop over many messages that are
    // there already would overflow it.
    readsWithoutWaiting += 1
    if readsWithoutWaiting > 16 {
      readsWithoutWaiting = 0
      await Task.yield()
    }
    while next == messages.count {
      if hasEnded { return nil }
      readsWithoutWaiting = 0
      await withCheckedContinuation { waiting.append($0) }
    }
    let message = messages[next]
    // Lets go of the content, which can be large, before the array gets shorter.
    messages[next] = .success(.text(""))
    unread -= (try? message.get().size) ?? 0
    next += 1
    // Removing the first of many each time would copy the rest.
    if next == messages.count || next > 64 {
      messages.removeFirst(next)
      next = 0
    }
    return try message.get()
  }

  public func makeAsyncIterator() -> AsyncIterator { AsyncIterator(messages: self) }

  public struct AsyncIterator: AsyncIteratorProtocol {
    let messages: WebSocketMessages

    public mutating func next() async throws(WorkersError) -> WebSocketMessage? { try await messages.read() }

    public mutating func next(isolation actor: isolated (any Actor)?) async throws(WorkersError) -> WebSocketMessage? {
      try await messages.read()
    }
  }
}

extension Response {
  /// Accepts the WebSocket that `request` asks for, and runs `handle` for the connection. Answers a request without
  /// `Upgrade: websocket` with status 426.
  ///
  /// A page of any site can connect with the cookies of the user. If you use cookies, compare the `Origin` header with your own
  /// sites before you call this.
  ///
  /// `handle` can run as long as the connection is open. When the client closes it, the runtime can drop work that starts after
  /// that, unless it runs in `ExecutionContext.waitUntil`.
  ///
  /// When `handle` returns, the connection is closed. If it throws, the error goes to the log and the client gets code 1011.
  ///
  /// ```swift
  /// return try Response.webSocket(for: request) { socket, messages in
  ///   for try await message in messages { try socket.send(message) }
  /// }
  /// ```
  public static func webSocket(
    for request: Request, headers: HTTPFields = [:], _ handle: @escaping (WebSocket, WebSocketMessages) async throws -> Void
  ) throws(WorkersError) -> Response {
    // The runtime would refuse the response, and `handle` would wait forever.
    guard request.headers[.upgrade]?.lowercased() == "websocket" else {
      var response = Response("Upgrade Required", status: .upgradeRequired)
      response.headers[.upgrade] = "websocket"
      return response
    }
    let (client, server) = try WebSocket.pair()
    let messages = try server.accept()
    _ = JSPromise.async { () throws(JSException) -> Void in
      // The client can go on sending until it answers the end.
      defer { messages.discard() }
      do {
        try await handle(server, messages)
        try? server.close(code: 1000)
      } catch {
        Console.error("Uncaught error in webSocket: \(describe(error))")
        try? server.close(code: 1011)
      }
    }
    return Response(webSocket: client, headers: headers)
  }

  /// Gives one end of a connection to the client, with status 101. `headers` can name the protocol you chose in
  /// `Sec-WebSocket-Protocol`.
  public init(webSocket: WebSocket, headers: HTTPFields = [:]) {
    self.init(status: .switchingProtocols, headers: headers)
    self.webSocket = webSocket
  }
}

extension Fetcher {
  /// Connects to a WebSocket server. The URL starts with `https` or `http`, not `wss`. Then call `WebSocket.accept`.
  ///
  /// Throws `.unexpectedValue` with the status if the server refuses. To read its answer, use `open` with the header
  /// `Upgrade: websocket`, and look at `IncomingResponse.webSocket`.
  public func webSocket(_ request: Request) async throws(WorkersError) -> WebSocket {
    var request = request
    request.head.headerFields[.upgrade] = "websocket"
    let response = try await open(request)
    guard let socket = response.webSocket else {
      await response.cancel()
      throw .unexpectedValue("WebSocket, status \(response.status.code)")
    }
    return socket
  }
}

extension DurableObjectState {
  /// Accepts a socket in a way that lets the object sleep while the connection stays open. The runtime calls
  /// `DurableObject.webSocketMessage` and `webSocketClose` for it, on a new instance if it slept.
  ///
  /// Compare the `Origin` header with your own sites before, as for `Response.webSocket`.
  ///
  /// - Parameter tags: Up to 10 names of up to 256 characters, to find the socket with `webSockets(tag:)`.
  public func acceptWebSocket(_ socket: WebSocket, tags: [String] = []) throws(WorkersError) {
    _ = try object.call("acceptWebSocket", [socket.object, makeArray(tags)])
  }

  /// The sockets this object accepted, or those with the tag.
  ///
  /// One that you closed can be among them until the client answers, and `send` throws for it. Catch that for each socket, or
  /// one client keeps the others from getting a message.
  public func webSockets(tag: String? = nil) throws(WorkersError) -> [WebSocket] {
    objects(in: try object.call("getWebSockets", tag.map { [$0] } ?? [])).map { WebSocket($0) }
  }

  public func tags(of socket: WebSocket) throws(WorkersError) -> [String] {
    try elements(of: object.call("getTags", [socket.object]), in: "getTags").compactMap { $0.string }
  }

  /// Answers this text message with that one without waking the object, for example `ping` with `pong`. It holds for all
  /// sockets and replaces an earlier one.
  public func setWebSocketAutoResponse(request: String, response: String) throws(WorkersError) {
    let pair: JSObject
    do {
      guard let constructor = JSObject.global.WebSocketRequestResponsePair.function else {
        throw WorkersError.unexpectedValue("WebSocketRequestResponsePair")
      }
      pair = try constructor.throws.new(request, response)
    } catch {
      throw (error as? WorkersError) ?? WorkersError((error as? JSException)?.thrownValue ?? .undefined)
    }
    _ = try object.call("setWebSocketAutoResponse", [pair])
  }

  public func removeWebSocketAutoResponse() throws(WorkersError) {
    _ = try object.call("setWebSocketAutoResponse")
  }
}
