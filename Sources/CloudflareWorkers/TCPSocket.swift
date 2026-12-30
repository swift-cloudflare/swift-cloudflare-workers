import JavaScriptEventLoop
import JavaScriptKit

/// A TCP connection to a server, or from a client in `Worker.connect`. Valid only while the event that it belongs to is being
/// handled.
public final class TCPSocket {
  let object: JSObject
  private let reader: Reader
  private let writer: JSObject
  private var isOpened = false
  private var failure: WorkersError?
  /// The client, such as `203.0.113.7:12345` or `[2001:db8::1]:12345`, or the host and the port that you gave to `connect`. `nil`
  /// until `opened`, or if the runtime does not know it.
  public private(set) var remoteAddress: String?
  /// Where the client connected to. Its port tells which application the connection is for. Through a service binding it is what the
  /// caller asked for. `nil` for a connection that you opened.
  public private(set) var localAddress: String?

  public enum Security: String, Sendable {
    /// No encryption.
    case off
    /// TLS from the start. The certificate must be valid for the host name and come from a public authority.
    case tls = "on"
    /// No encryption until `startTLS`.
    case startTLS = "starttls"
  }

  /// Starts to connect and returns before the connection is there. If it fails, `opened`, `read` and `write` throw. There is no
  /// limit to the time it takes.
  ///
  /// The runtime refuses port 25 and the addresses of Cloudflare. Do not take the host from a user, unless it is equal to one in
  /// a list of the hosts you allow. An address can be written in many ways, so a list of what you refuse does not help.
  ///
  /// - Parameter allowsHalfOpen: Lets you write on after the server has finished. By default the connection closes then.
  public static func connect(
    host: String, port: Int, security: Security = .off, allowsHalfOpen: Bool = false
  ) throws(WorkersError) -> TCPSocket {
    guard let runtime = JSObject.global["__swiftRuntime"].object, runtime["connect"].function != nil else {
      throw .unexpectedValue("connect of worker.js")
    }
    let address = makeObject(["hostname": host, "port": port])
    let options = makeObject(["secureTransport": security.rawValue, "allowHalfOpen": allowsHalfOpen])
    return try TCPSocket(try runtime.call("connect", [address, options]))
  }

  init(_ value: JSValue) throws(WorkersError) {
    guard let object = value.object, let readable = object["readable"].object,
      let writer = try object["writable"].object?.call("getWriter").object
    else { throw .unexpectedValue("connect") }
    self.object = object
    self.writer = writer
    reader = Reader(readable)
  }

  /// Waits until the connection is there. You need not call it before `read` or `write`.
  public func opened() async throws(WorkersError) {
    guard let promise = object["opened"].object else { throw .unexpectedValue("opened") }
    let addresses = try await checked { () throws(WorkersError) in try await promise.settled() }.object
    remoteAddress = addresses?["remoteAddress"].string
    localAddress = addresses?["localAddress"].string
    isOpened = true
  }

  /// The next bytes, as many as have arrived. `nil` when the server has finished.
  ///
  /// The parts have nothing to do with what the server wrote at once. Collect them until your protocol says that a message is
  /// complete.
  public func read() async throws(WorkersError) -> [UInt8]? {
    if let failure { throw failure }
    // A stream that is first read after the connection failed looks like one that has ended.
    if !isOpened { try await opened() }
    return try await checked { () throws(WorkersError) in try await reader.read() }
  }

  /// What the server sends, to pass it on, for example to a `Response`. Use it instead of `read`. Waits for the connection.
  public func stream() async throws(WorkersError) -> ByteStream {
    if let failure { throw failure }
    if !isOpened { try await opened() }
    guard let stream = object["readable"].object else { throw .unexpectedValue("readable") }
    return ByteStream(stream)
  }

  public func write(_ bytes: [UInt8]) async throws(WorkersError) {
    guard !bytes.isEmpty else { return }
    if let failure { throw failure }
    try await checked { () throws(WorkersError) in _ = try await writer.callAsync("write", [JSUint8Array(bytes).jsValue]) }
  }

  public func write(_ text: String) async throws(WorkersError) {
    try await write(Array(text.utf8))
  }

  /// Tells the server that nothing more comes. You can still read its answer.
  ///
  /// It throws if the server finished first, unless you set `allowsHalfOpen`.
  public func finishWriting() async throws(WorkersError) {
    _ = try await writer.callAsync("close")
  }

  /// Ends the connection in both directions, and does not wait until that is done.
  ///
  /// A `read` that waits throws then. A `write` that waits goes on until the other side has read everything or leaves.
  public func close() {
    _ = JSPromise.background { [object] () throws(JSException) -> Void in _ = try? await object.callAsync("close") }
  }

  /// Encrypts a connection that was opened with `.startTLS`. Go on with the socket that this returns. This one throws after that.
  ///
  /// Call it when the server has agreed, and when nothing follows its answer in what you read. Somebody in the network can add
  /// bytes before the encryption starts, so close the connection if there are any, and never use them after this. If the server
  /// does not agree, do not go on without encryption. A connection from a client cannot be encrypted this way.
  public func startTLS() throws(WorkersError) -> TCPSocket {
    try reader.releaseLock()
    _ = try writer.call("releaseLock")
    failure = .unexpectedValue("TCPSocket after startTLS")
    return try TCPSocket(try object.call("startTls"))
  }

  /// Keeps an error, because the runtime can tell of it only once.
  private func checked<Value>(_ body: () async throws(WorkersError) -> Value) async throws(WorkersError) -> Value {
    do {
      return try await body()
    } catch {
      failure = error
      throw error
    }
  }
}
