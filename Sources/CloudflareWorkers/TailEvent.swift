import JavaScriptKit

/// What one run of another Worker did, for a Tail Worker.
public struct TailEvent {
  let object: JSObject
  public let scriptName: String?
  /// `ok`, `exception`, `exceededCpu`, `exceededMemory`, `canceled` or another word. It is `ok` for a run that answered with
  /// status 500.
  public let outcome: String
  /// When the run started, in milliseconds since 1970.
  public let timestampMilliseconds: Int64?
  public let cpuMilliseconds: Double?
  public let wallMilliseconds: Double?
  /// The request, for a run of `fetch`.
  public let request: Request?
  public let logs: [Log]
  public let exceptions: [Exception]

  public struct Request: Sendable, Equatable {
    public let method: String
    /// The runtime hides what looks like a secret in it.
    public let url: String
    /// `nil` if the run ended without a response.
    public let status: Int?
  }

  public struct Log: Sendable, Equatable {
    /// `log`, `error`, `warn`, `info` or `debug`.
    public let level: String
    /// The arguments of the call, as a JSON array.
    public let message: String
    public let timestampMilliseconds: Int64
  }

  public struct Exception: Sendable, Equatable {
    public let name: String
    public let message: String
    public let stack: String?
    public let timestampMilliseconds: Int64
  }

  init(_ object: JSObject) throws(WorkersError) {
    guard let outcome = object["outcome"].string else { throw .unexpectedValue("TailEvent") }
    self.object = object
    self.outcome = outcome
    scriptName = object["scriptName"].string
    timestampMilliseconds = object["eventTimestamp"].integer
    cpuMilliseconds = object["cpuTime"].number
    wallMilliseconds = object["wallTime"].number
    let event = object["event"].object
    request = event?["request"].object.flatMap { request in
      guard let method = request["method"].string, let url = request["url"].string else { return nil }
      return Request(method: method, url: url, status: event?["response"].object?["status"].integer.flatMap { Int(exactly: $0) })
    }
    var logs: [Log] = []
    for log in objects(in: object["logs"]) {
      logs.append(
        Log(
          level: log["level"].string ?? "", message: (try? stringifyJSON(log["message"])) ?? "null",
          timestampMilliseconds: log["timestamp"].integer ?? 0))
    }
    self.logs = logs
    exceptions = objects(in: object["exceptions"]).map { exception in
      Exception(
        name: exception["name"].string ?? "", message: exception["message"].string ?? "", stack: exception["stack"].string,
        timestampMilliseconds: exception["timestamp"].integer ?? 0)
    }
  }

  /// Everything the runtime gave, as JSON, for a service that stores logs.
  public func json() throws(WorkersError) -> String {
    guard let json = try stringifyJSON(.object(object)) else { throw .unexpectedValue("TailEvent") }
    return json
  }
}

func objects(in value: JSValue) -> [JSObject] {
  guard let array = value.object, let count = array.length.integer.flatMap({ Int(exactly: $0) }), count > 0 else { return [] }
  return (0..<count).compactMap { array[$0].object }
}
