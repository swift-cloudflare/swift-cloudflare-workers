import JavaScriptEventLoop
import JavaScriptKit

/// Bytes that arrive or are made in parts, so they need not fit into memory.
///
/// Use it once: read it with `for try await`, collect it with `bytes`, or pass it on, for example as `Response.stream`. A second
/// use throws. It is valid only while its request is being handled.
///
/// It needs `compatibility_date` 2024-12-16 or later. Before that, the runtime let `Writer.write` run ahead of a slow reader.
///
/// A part can end in the middle of a character, so do not make text of each part on its own.
public struct ByteStream: AsyncSequence {
  public typealias Element = [UInt8]
  public typealias Failure = WorkersError

  let object: JSObject

  init(_ object: JSObject) { self.object = object }

  /// Makes a stream of what `produce` writes. It ends when `produce` returns.
  ///
  /// `produce` starts right away and then waits for a reader, so call `cancel` on a stream that you do not use after all.
  ///
  /// If `produce` throws, the error goes to the log and the reader gets an error, so a client sees that the body broke off. If
  /// the reader stops early, `write` throws.
  public init(_ produce: @escaping (Writer) async throws -> Void) throws(WorkersError) {
    let transform = JSObject.global.TransformStream.function!.new()
    guard let readable = transform.readable.object, let writable = transform.writable.object,
      let writer = try writable.call("getWriter").object
    else { throw .unexpectedValue("TransformStream") }
    object = readable
    _ = JSPromise.async { () throws(JSException) -> Void in
      let writer = Writer(writer)
      do {
        try await produce(writer)
        try await writer.close()
      } catch {
        // That the reader has left is no failure, but what `produce` throws after that can be one.
        if let error = error as? WorkersError, error == writer.failure { return }
        let reported = report(error, event: "ByteStream")
        if writer.failure == nil { _ = try? await writer.object.callAsync("abort", [reported.thrownValue]) }
      }
    }
  }

  /// Reads all parts. Throws `.bodyTooLarge` for more than `maximumSize` bytes.
  public func bytes(maximumSize: Int? = nil) async throws(WorkersError) -> [UInt8] {
    try await readStream(object, limit: maximumSize)
  }

  /// Drops the rest, which frees the connection for other requests.
  public func cancel() async {
    _ = try? await object.callAsync("cancel")
  }

  /// Two streams with the same bytes, for example to store a body while it is sent. Do not use this one after that.
  ///
  /// What one of them has read and the other has not stays in memory. Read or cancel both.
  public func tee() throws(WorkersError) -> (ByteStream, ByteStream) {
    guard let pair = try object.call("tee").object, let first = pair[0].object, let second = pair[1].object else {
      throw .unexpectedValue("tee")
    }
    return (ByteStream(first), ByteStream(second))
  }

  /// The same bytes with a size that is known ahead. A `Response` then has a `Content-Length`, and R2 accepts the stream.
  ///
  /// The stream fails if it turns out to have more or fewer bytes. Do not use the original after that.
  public func withSize(_ size: Int64) throws(WorkersError) -> ByteStream {
    let fixed: JSObject
    do {
      guard let constructor = JSObject.global.FixedLengthStream.function else { throw WorkersError.unexpectedValue("FixedLengthStream") }
      fixed = try constructor.throws.new(Double(size))
    } catch {
      throw (error as? WorkersError) ?? WorkersError((error as? JSException)?.thrownValue ?? .undefined)
    }
    guard let stream = try object.call("pipeThrough", [fixed]).object else { throw .unexpectedValue("pipeThrough") }
    return ByteStream(stream)
  }

  /// Leaving the loop early drops the rest of the stream.
  public func makeAsyncIterator() -> AsyncIterator { AsyncIterator(reader: Reader(object)) }

  public struct AsyncIterator: AsyncIteratorProtocol {
    let reader: Reader

    public mutating func next() async throws(WorkersError) -> [UInt8]? { try await reader.read() }

    public mutating func next(isolation actor: isolated (any Actor)?) async throws(WorkersError) -> [UInt8]? {
      try await reader.read()
    }
  }

  /// Writes the parts of a stream.
  public final class Writer {
    let object: JSObject
    private(set) var failure: WorkersError?

    init(_ object: JSObject) { self.object = object }

    /// Waits until the reader has room, so a slow client does not fill the memory.
    public func write(_ bytes: [UInt8]) async throws(WorkersError) {
      guard !bytes.isEmpty else { return }
      do {
        _ = try await object.callAsync("write", [JSUint8Array(bytes).jsValue])
      } catch {
        failure = error
        throw error
      }
    }

    public func write(_ text: String) async throws(WorkersError) {
      try await write(Array(text.utf8))
    }

    func close() async throws(WorkersError) {
      do {
        _ = try await object.callAsync("close")
      } catch {
        failure = error
        throw error
      }
    }
  }
}

// `Request` and `Response` are `Sendable`. Workers has one thread, and JavaScriptKit stops a call from another one.
extension ByteStream: @unchecked Sendable {}

/// Locks the stream when it is first read, because `makeAsyncIterator` cannot throw.
final class Reader {
  private let stream: JSObject
  private var reader: JSObject?
  private var isFinished = false

  init(_ stream: JSObject) { self.stream = stream }

  func read() async throws(WorkersError) -> [UInt8]? {
    guard !isFinished else { return nil }
    do throws(WorkersError) {
      if reader == nil { reader = try stream.call("getReader").object }
      guard let reader else { throw .unexpectedValue("ReadableStream") }
      while true {
        let (bytes, isLast) = try await reader.readPart()
        if isLast { break }
        if !bytes.isEmpty { return bytes }
      }
    } catch {
      isFinished = true
      _ = try? await reader?.callAsync("cancel")
      throw error
    }
    isFinished = true
    return nil
  }

  func releaseLock() throws(WorkersError) {
    _ = try reader?.call("releaseLock")
    isFinished = true
    reader = nil
  }

  deinit {
    guard let reader, !isFinished else { return }
    _ = JSPromise.async { () throws(JSException) -> Void in _ = try? await reader.callAsync("cancel") }
  }
}

extension JSObject {
  /// The next part from a reader of a stream.
  func readPart() async throws(WorkersError) -> (bytes: [UInt8], isLast: Bool) {
    guard let result = try await callAsync("read").object, let isDone = result["done"].boolean else {
      throw .unexpectedValue("ReadableStream")
    }
    return isDone ? ([], true) : (try readBytes(of: result["value"]), false)
  }
}

/// The bytes of an `ArrayBuffer` or of a view of one, or the text of a string.
///
/// `new Uint8Array` alone would take a number for a length, and convert the elements of another view one by one.
func readBytes(of value: JSValue) throws(WorkersError) -> [UInt8] {
  if let text = value.string { return Array(text.utf8) }
  guard let object = value.object, let length = object["byteLength"].number else { throw .unexpectedValue("ReadableStream") }
  do {
    if let buffer = object["buffer"].object {
      return copyBytes(in: try JSUint8Array.constructor!.throws.new(buffer, object["byteOffset"], length))
    }
    return copyBytes(in: try JSUint8Array.constructor!.throws.new(object))
  } catch {
    throw WorkersError((error as? JSException)?.thrownValue ?? .undefined)
  }
}
