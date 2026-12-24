import JavaScriptKit

/// A dataset of Analytics Engine.
public struct AnalyticsDataset {
  let object: JSObject

  /// Writes one data point. It returns at once, and the runtime sends the point in the background without telling whether it
  /// arrived.
  ///
  /// Queries see the values as `blob1`, `double1` and so on, so keep their order.
  ///
  /// - Parameter index: What Analytics Engine samples by when there are many points, such as the ID of a customer.
  public func write(index: String? = nil, blobs: [String] = [], doubles: [Double] = []) throws(WorkersError) {
    let numbers = JSObject.global.Array.function!.new()
    for (index, double) in doubles.enumerated() { numbers[index] = .number(double) }
    let point = makeObject(["indexes": index.map { makeArray([$0]) }, "blobs": makeArray(blobs), "doubles": numbers])
    _ = try object.call("writeDataPoint", [point])
  }
}

/// A stream of Cloudflare Pipelines.
public struct Pipeline {
  let object: JSObject

  /// Sends records, each a JSON object as text. They are stored once this returns.
  public func send(_ records: [String]) async throws(WorkersError) {
    let array = JSObject.global.Array.function!.new()
    for (index, record) in records.enumerated() { array[index] = try parseJSON(record) }
    _ = try await object.callAsync("send", [array])
  }
}

/// The Workers that your customers uploaded, in Workers for Platforms.
public struct DispatchNamespace {
  let object: JSObject

  /// The Worker with this name. If there is none, this or `fetch` throws `.javaScript`.
  ///
  /// - Parameters:
  ///   - cpuMilliseconds: The CPU time that one request may use.
  ///   - subrequests: How many requests to elsewhere one request may make.
  public func worker(_ name: String, cpuMilliseconds: Int? = nil, subrequests: Int? = nil) throws(WorkersError) -> Fetcher {
    let limits = makeObject(["cpuMs": cpuMilliseconds, "subRequests": subrequests])
    guard let worker = try object.call("get", [name, JSObject(), makeObject(["limits": limits])]).object else {
      throw .unexpectedValue("get")
    }
    return Fetcher(object: worker)
  }
}

/// Where to reach a database through Hyperdrive. It contains the password, so do not log it.
public struct Hyperdrive: Sendable {
  public let connectionString: String
  public let host: String
  public let port: Int
  public let user: String
  public let password: String
  public let database: String

  init(_ object: JSObject) throws(WorkersError) {
    guard let connectionString = try object.property("connectionString").string, let host = try object.property("host").string,
      let port = try object.property("port").integer.flatMap({ Int(exactly: $0) }), let user = try object.property("user").string,
      let password = try object.property("password").string, let database = try object.property("database").string
    else { throw .unexpectedValue("Hyperdrive") }
    self.connectionString = connectionString
    self.host = host
    self.port = port
    self.user = user
    self.password = password
    self.database = database
  }
}

/// The deployed version of this Worker.
public struct WorkerVersion: Sendable, Equatable {
  public let id: String
  /// The `--tag` of the deployment, or empty.
  public let tag: String
  /// When the version was made, such as `2026-12-24T01:02:03.456Z`.
  public let timestamp: String
}
