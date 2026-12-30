import JavaScriptEventLoop
import JavaScriptKit
import Testing

@testable import CloudflareWorkers

struct Answering: Worker {
  func fetch(_ request: Request, env: Env, context: ExecutionContext) async throws -> Response { Response("") }

  func connect(_ socket: TCPSocket, env: Env, context: ExecutionContext) async throws {
    try await socket.write("\(socket.remoteAddress ?? "-") \(socket.localAddress ?? "-") ")
    while let bytes = try await socket.read() { try await socket.write(bytes) }
    try await socket.write("!")
  }

  func connect(_ flow: UDPFlow, env: Env, context: ExecutionContext) async throws {
    try await flow.write("\(flow.remoteAddress ?? "-") \(flow.localAddress ?? "-")")
    while let packet = try await flow.read() {
      if packet == Array("fail".utf8) { throw Failure() }
      try await flow.write(packet)
    }
    #expect(try await flow.read() == nil)
  }
}

struct Deaf: Worker {
  func fetch(_ request: Request, env: Env, context: ExecutionContext) async throws -> Response { Response("") }
}

/// `sent` は、書き込みごとに分けて残す。
private func socket(_ kind: String, _ parts: String, opened: String = "Promise.resolve({ remoteAddress: '[::1]:5', localAddress: 'a:7' })") -> JSObject {
  evaluate(
    """
    (() => {
      const socket = { \(kind) sent: [], opened: \(opened) };
      socket.readable = new ReadableStream({ start(c) { for (const part of \(parts)) c.enqueue(new TextEncoder().encode(part)); c.close(); } });
      socket.writable = new WritableStream({ write(c) { socket.sent.push(new TextDecoder().decode(c)); } });
      return socket;
    })()
    """)
}

@Suite struct Connecting {
  func connect(_ handlers: JSObject, _ socket: JSObject) async throws {
    _ = try await JSPromise(from: handlers["connect"].function!(socket, JSObject(), JSObject()))!.value()
  }

  // `protocol` は、`udp_ingress` のないランタイムにはない。
  @Test(arguments: ["protocol: 'tcp',", ""])
  func answersOverTCP(_ kind: String) async throws {
    let socket = socket(kind, "['値', '', 'b']")
    try await connect(Answering.handlers(for: Answering()), socket)
    #expect(try stringifyJSON(socket["sent"]) == #"["[::1]:5 a:7 ","値","b","!"]"#)
  }

  @Test func keepsThePacketsOfUDPApart() async throws {
    let socket = socket("protocol: 'udp',", "['a', '', '値', '']")
    try await connect(Answering.handlers(for: Answering()), socket)
    // 空のパケットを終わりと取り違えると、続きが届かない。
    #expect(try stringifyJSON(socket["sent"]) == #"["[::1]:5 a:7","a","","値",""]"#)
  }

  @Test(arguments: ["Promise.resolve({})", "Promise.resolve()"])
  func doesWithoutAddresses(_ opened: String) async throws {
    for kind in ["tcp", "udp"] {
      let socket = socket("protocol: '\(kind)',", "[]", opened: opened)
      try await connect(Answering.handlers(for: Answering()), socket)
      #expect(try stringifyJSON(socket["sent"])?.hasPrefix(#"["- -"#) == true)
    }
  }

  @Test func breaksOffWithAnError() async throws {
    let handlers = Answering.handlers(for: Answering())
    await #expect(throws: JSException.self) { try await connect(handlers, socket("protocol: 'udp',", "['fail']")) }
    for kind in ["tcp", "udp"] {
      let refused = socket("protocol: '\(kind)',", "[]", opened: "Promise.reject(new Error('refused'))")
      await #expect(throws: JSException.self) { try await connect(handlers, refused) }
      await #expect(throws: JSException.self) { try await connect(handlers, evaluate("{ protocol: '\(kind)', opened: Promise.resolve({}) }")) }
    }
  }

  @Test func tellsThatThereIsNoHandler() async throws {
    for (kind, name) in [("tcp", "TCP"), ("udp", "UDP")] {
      do {
        try await connect(Deaf.handlers(for: Deaf()), socket("protocol: '\(kind)',", "[]"))
        Issue.record("no error")
      } catch let error as JSException {
        #expect(error.thrownValue.object?.message.string == #"Uncaught error in connect: unhandledEvent("connect over \#(name)")"#)
      }
    }
  }
}
