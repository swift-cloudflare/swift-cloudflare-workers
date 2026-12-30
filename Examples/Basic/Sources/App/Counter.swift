import CloudflareWorkers

struct Refused: Error {}

final class Counter: DurableObject {
  private let state: DurableObjectState
  private var storage: DurableObjectStorage { state.storage }

  init(state: DurableObjectState, env: Env) {
    self.state = state
  }

  func streamsBody(of request: HTTPRequest) -> Bool { request.path?.hasPrefix("/stream/") == true }

  func prepare() async throws {
    try createTables()
  }

  private func createTables() throws {
    try storage.run("CREATE TABLE IF NOT EXISTS visits (id INTEGER PRIMARY KEY, name TEXT NOT NULL, size INTEGER, data BLOB)")
  }

  func fetch(_ request: Request) async throws -> Response {
    switch (request.method, request.path) {
    case (.post, "/count"):
      return Response("\(try add(1))")
    case (.post, "/stream/count"):
      guard let source = request.stream else { return Response(status: .badRequest) }
      return Response(stream: try ByteStream { writer in
        var count = 0
        for try await part in source { count += part.count }
        try await writer.write("\(count)")
      })
    case (.get, "/count/socket"):
      let name = request.query("user") ?? ""
      // The name goes into JSON.
      guard name.utf8.allSatisfy({ (97...122).contains($0) }) else { return Response(status: .badRequest) }
      let (client, server) = try WebSocket.pair()
      try state.acceptWebSocket(server, tags: [name])
      try server.putAttachment("{\"user\":\"\(name)\"}")
      try state.setWebSocketAutoResponse(request: "ping", response: "pong")
      return Response(webSocket: client)
    case (.post, "/count/later"):
      try await storage.setAlarm(atMilliseconds: 1)
      return Response(status: .accepted)
    case (.post, "/count/fail"):
      return try storage.transaction {
        _ = try add(100)
        throw Refused()
      }
    case (.post, "/count/trap"):
      fatalError("trapped in a Durable Object")
    case (.get, "/count/container"):
      // `wrangler.jsonc` gives this class no container.
      do {
        return Response("\(try state.container.isRunning)")
      } catch {
        return Response("\(error)")
      }
    case (.get, "/count/storage"):
      return Response(try await checkStorage())
    default:
      return Response("\(try count())")
    }
  }

  func rpc(_ call: RPCCall) async throws -> RPCValue {
    switch call.method {
    case "add":
      guard let amount = call[0].integer.flatMap({ Int(exactly: $0) }) else {
        throw WorkersError.javaScript(name: "TypeError", message: "not a number")
      }
      return .number(Double(try add(amount)))
    case "describe": return ["name": .text(try state.id.name ?? ""), "count": .number(Double(try count()))]
    default: throw WorkersError.unhandledEvent(call.method)
    }
  }

  func webSocketMessage(_ socket: WebSocket, _ message: WebSocketMessage) async throws {
    guard case .text(let text) = message else { return try socket.send(message) }
    if text == "close b" {
      for other in try state.webSockets(tag: "b") { try other.close(code: 4003) }
    }
    if text.hasPrefix("@") {
      for other in try state.webSockets(tag: String(text.dropFirst())) { try? other.send("hello") }
      return
    }
    let line = "\(try socket.attachment() ?? "") \(try state.tags(of: socket).joined(separator: ",")) \(text) \(try add(1))"
    for socket in try state.webSockets() { try? socket.send(line) }
  }

  func alarm(_ event: AlarmEvent) async throws {
    guard event.retryCount == 0, event.scheduledTimeMilliseconds != nil else { return }
    _ = try add(1000)
  }

  /// Returns one line for each check, which `test.mjs` compares.
  private func checkStorage() async throws -> String {
    var lines = ["id \(try state.id.name ?? "none") \(try state.id.string.count)"]
    let hostile = "x' OR '1'='1"
    let inserted = try storage.run("INSERT INTO visits (name, size, data) VALUES (\(hostile), \(7), \([UInt8]([0, 255]))), ('b', NULL, NULL)")
    lines.append("inserted \(inserted.rows.count) \(inserted.rowsWritten)")
    let row = try storage.run("SELECT name, size, data, typeof(size) AS type FROM visits WHERE name = \(hostile)").rows[0]
    lines.append("row \(try row.text("name") ?? "") \(try row.integer("size") ?? 0) \(try row.blob("data") == [0, 255]) \(try row.text("type") ?? "")")
    let pair = try storage.run("SELECT a.name, b.name FROM visits a JOIN visits b ON a.id < b.id").rows[0]
    lines.append("join \(pair.columns.joined(separator: ",")) \(pair.values == [.text(hostile), "b"])")
    do {
      try storage.transaction {
        try storage.run("DELETE FROM visits")
        throw Refused()
      }
    } catch {}
    lines.append("undone \(try storage.run("SELECT count(*) AS n FROM visits").rows[0].integer("n") ?? 0)")

    for key in ["list/a", "list/b", "list/c"] { try storage.putJSON(key, #"{"key":"\#(key)"}"#) }
    let page = try storage.list(prefix: "list/", limit: 2)
    let rest = try storage.list(prefix: "list/", startAfter: page[1].key)
    lines.append("list \(page.count) \(page[0].json) \(rest.count) \(rest[0].key) \(try storage.list(prefix: "list/", reverse: true)[0].key)")
    lines.append("deleted \(try storage.delete("list/a")) \(try storage.delete("list/a"))")

    var order = "before"
    try await state.blockConcurrency { order += " during" }
    lines.append("blocked \(order) after")

    try await storage.setAlarm(atMilliseconds: 4_000_000_000_000)
    let size = try storage.databaseSize
    try await storage.deleteAll()
    defer { try? createTables() }
    let tables = try storage.run("SELECT count(*) AS n FROM sqlite_master WHERE name = 'visits'").rows[0].integer("n") ?? -1
    lines.append("empty \(size > 0) \(try storage.list().count) \(tables) \(try await storage.alarmMilliseconds() == nil)")
    return lines.joined(separator: "\n")
  }

  private func count() throws -> Int {
    try storage.json("count").flatMap { Int($0) } ?? 0
  }

  private func add(_ amount: Int) throws -> Int {
    let next = try count() + amount
    try storage.putJSON("count", "\(next)")
    return next
  }
}
