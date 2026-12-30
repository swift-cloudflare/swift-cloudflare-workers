import JavaScriptKit

/// The packets of one UDP client, from `Worker.connect`. Valid only until that returns.
///
/// A client is an IP address and a port. The runtime starts a new flow when it was silent for a while, or when its address or port
/// changes, so keep what must last in a Durable Object.
public final class UDPFlow {
  let object: JSObject
  private let reader: JSObject
  private let writer: JSObject
  private var isFinished = false
  /// The client, such as `203.0.113.7:12345` or `[2001:db8::1]:12345`. `nil` if the runtime does not know it.
  ///
  /// Anybody can send packets with the address of somebody else, so it does not tell who the client is.
  public let remoteAddress: String?
  /// Where the packets arrived. Its port tells which application they are for.
  public let localAddress: String?

  init(_ object: JSObject, _ addresses: JSObject?) throws(WorkersError) {
    guard let reader = try object["readable"].object?.call("getReader").object,
      let writer = try object["writable"].object?.call("getWriter").object
    else { throw .unexpectedValue("connect") }
    self.object = object
    self.reader = reader
    self.writer = writer
    remoteAddress = addresses?["remoteAddress"].string
    localAddress = addresses?["localAddress"].string
  }

  /// The next packet, whole. It can be empty. `nil` when the client was silent for so long that the flow ends.
  public func read() async throws(WorkersError) -> [UInt8]? {
    guard !isFinished else { return nil }
    let (packet, isLast) = try await reader.readPart()
    isFinished = isLast
    return isLast ? nil : packet
  }

  /// Sends one packet to the client. It can get lost, as any packet of UDP. After this threw, every other `write` throws too.
  ///
  /// Keep it under 1,200 bytes, because what has to be split on the way is dropped. Do not answer an unknown client with much more
  /// than it sent: with a false address it could aim your answers at somebody else.
  public func write(_ packet: [UInt8]) async throws(WorkersError) {
    _ = try await writer.callAsync("write", [JSUint8Array(packet).jsValue])
  }

  public func write(_ packet: String) async throws(WorkersError) {
    try await write(Array(packet.utf8))
  }
}
