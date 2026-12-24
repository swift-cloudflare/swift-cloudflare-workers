import JavaScriptKit

/// The body of a queue message.
public enum QueueContent: Sendable, Equatable {
  case text(String)
  case bytes([UInt8])
  /// Serialized JSON. A received value of any other JavaScript type also arrives in this form.
  case json(String)
}

extension QueueContent: ExpressibleByStringInterpolation {
  /// Creates `.text`, even when the literal looks like JSON.
  public init(stringLiteral value: String) {
    self = .text(value)
  }
}

/// Sends messages to a queue.
public struct Queue {
  let object: JSObject

  public func send(_ content: QueueContent, delaySeconds: Int? = nil) async throws(WorkersError) {
    let message = try content.jsMessage()
    let options = makeObject(["contentType": message.type, "delaySeconds": delaySeconds])
    _ = try await object.callAsync("send", [message.body, options])
  }

  public func metrics() async throws(WorkersError) -> QueueMetrics {
    guard let metrics = try await object.callAsync("metrics").object, let count = metrics["backlogCount"].integer,
      let bytes = metrics["backlogBytes"].integer
    else { throw .unexpectedValue("metrics") }
    return QueueMetrics(
      backlogCount: count, backlogBytes: bytes,
      oldestMessageTimestampMilliseconds: try metrics["oldestMessageTimestamp"].object?.call("getTime").integer)
  }

  /// The runtime accepts up to 100 messages at once.
  public func sendBatch(_ contents: [QueueContent], delaySeconds: Int? = nil) async throws(WorkersError) {
    var messages: [OutgoingMessage] = []
    for content in contents { messages.append(OutgoingMessage(content)) }
    try await sendBatch(messages, delaySeconds: delaySeconds)
  }

  /// Sends messages that each have their own delay. `delaySeconds` is for those without one. The runtime accepts up to 100
  /// messages at once.
  @_disfavoredOverload
  public func sendBatch(_ messages: [OutgoingMessage], delaySeconds: Int? = nil) async throws(WorkersError) {
    let array = JSObject.global.Array.function!.new()
    for (index, outgoing) in messages.enumerated() {
      let message = try outgoing.content.jsMessage()
      array[index] = .object(
        makeObject(["body": message.body, "contentType": message.type, "delaySeconds": outgoing.delaySeconds]))
    }
    _ = try await object.callAsync("sendBatch", [array, makeObject(["delaySeconds": delaySeconds])])
  }
}

/// A message for `Queue.sendBatch`.
public struct OutgoingMessage: Sendable, Equatable {
  public let content: QueueContent
  public let delaySeconds: Int?

  public init(_ content: QueueContent, delaySeconds: Int? = nil) {
    self.content = content
    self.delaySeconds = delaySeconds
  }
}

/// How many messages wait in a queue.
public struct QueueMetrics: Sendable, Equatable {
  public let backlogCount: Int64
  public let backlogBytes: Int64
  /// When the oldest waiting message was sent, in milliseconds since 1970.
  public let oldestMessageTimestampMilliseconds: Int64?
}

/// Messages delivered together from one queue.
public struct MessageBatch {
  let object: JSObject
  public let queue: String
  public let messages: [Message]

  init(_ object: JSObject) throws(WorkersError) {
    guard let queue = object["queue"].string, let list = object["messages"].object else {
      throw .unexpectedValue("MessageBatch")
    }
    self.object = object
    self.queue = queue
    var messages: [Message] = []
    for index in 0..<Int(list.length.number ?? 0) {
      guard let message = list[index].object else { throw .unexpectedValue("Message") }
      messages.append(try Message(message))
    }
    self.messages = messages
  }

  public func acknowledgeAll() throws(WorkersError) {
    _ = try object.call("ackAll")
  }

  public func retryAll(delaySeconds: Int? = nil) throws(WorkersError) {
    _ = try object.call("retryAll", [makeObject(["delaySeconds": delaySeconds])])
  }
}

public struct Message {
  let object: JSObject
  public let id: String
  /// `nil` when the sender used a JavaScript value that JSON cannot represent, such as a `BigInt`.
  public let content: QueueContent?
  /// Starts at 1 and grows each time the message is delivered.
  public let attempts: Int
  /// When the message was sent, in milliseconds since 1970.
  public let timestampMilliseconds: Int64

  init(_ object: JSObject) throws(WorkersError) {
    guard let id = object["id"].string, let attempts = object["attempts"].integer.flatMap({ Int(exactly: $0) }),
      let timestamp = try object["timestamp"].object?.call("getTime").integer
    else { throw .unexpectedValue("Message") }
    self.object = object
    self.id = id
    self.attempts = attempts
    timestampMilliseconds = timestamp
    content = QueueContent(object["body"])
  }

  /// Marks the message as done, so that it is not delivered again even if the handler throws later.
  public func acknowledge() throws(WorkersError) {
    _ = try object.call("ack")
  }

  /// Delivers the message again, until the queue's `max_retries` is reached.
  public func retry(delaySeconds: Int? = nil) throws(WorkersError) {
    _ = try object.call("retry", [makeObject(["delaySeconds": delaySeconds])])
  }
}

extension QueueContent {
  init?(_ value: JSValue) {
    if let text = value.string {
      self = .text(text)
    } else if let object = value.object, let bytes = try? binaryContents(of: object) {
      self = .bytes(bytes)
    } else if let json = try? stringifyJSON(value) {
      self = .json(json)
    } else {
      return nil
    }
  }

  func jsMessage() throws(WorkersError) -> (body: JSValue, type: String) {
    switch self {
    case .text(let text): return (text.jsValue, "text")
    case .bytes(let bytes): return (JSUint8Array(bytes).jsValue, "bytes")
    case .json(let json): return (try parseJSON(json), "json")
    }
  }
}

private func binaryContents(of object: JSObject) throws(WorkersError) -> [UInt8]? {
  guard let arrayBuffer = JSObject.global.ArrayBuffer.object else { return nil }
  if object.isInstanceOf(arrayBuffer) { return copyBytes(object.jsValue) }
  guard try arrayBuffer.call("isView", [object]).boolean == true else { return nil }
  let view = JSUint8Array.constructor!.new(object["buffer"], object["byteOffset"], object["byteLength"])
  return copyBytes(view.jsValue)
}
