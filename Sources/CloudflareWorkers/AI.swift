import JavaScriptKit

/// The models of Workers AI. Each run costs money, also during local development.
public struct AI {
  let object: JSObject

  /// What a model answered.
  public enum Output: Sendable, Equatable {
    case json(String)
    /// Everything that is not JSON, such as an image or speech.
    case bytes([UInt8])
  }

  /// Runs a model and waits for the whole answer. `stream` gives the answer in parts.
  ///
  /// - Parameters:
  ///   - model: A name from [the list](https://developers.cloudflare.com/workers-ai/models/), such as
  ///     `@cf/baai/bge-m3`. The page of each model describes its input and output.
  ///   - input: A JSON object. With `"stream":true` in it, this waits for all events and returns their text as `bytes`.
  ///   - gateway: The options of AI Gateway as a JSON object, such as `{"id":"my-gateway"}`.
  public func run(_ model: String, _ input: String, gateway: String? = nil) async throws(WorkersError) -> Output {
    let options = makeObject(["gateway": try gateway.map(parseJSON)])
    let output = try await object.callAsync("run", [model, parseJSON(input), options])
    if let stream = output.object, let type = JSObject.global.ReadableStream.object, stream.isInstanceOf(type) {
      return .bytes(try await readStream(stream, limit: nil))
    }
    guard let json = try stringifyJSON(output) else { throw .unexpectedValue("run") }
    return .json(json)
  }
}

extension AI {
  /// Runs a model that answers in parts, such as a language model. Pass the stream on with the content type
  /// `text/event-stream`. Each event holds a piece of the answer as JSON.
  ///
  /// The parameters are those of `run`. `"stream":true` is added to the input.
  public func stream(_ model: String, _ input: String, gateway: String? = nil) async throws(WorkersError) -> ByteStream {
    let options = makeObject(["gateway": try gateway.map(parseJSON)])
    guard let input = try parseJSON(input).object else { throw .unexpectedValue("input") }
    input["stream"] = .boolean(true)
    guard let output = try await object.callAsync("run", [model, input, options]).object, output["getReader"].function != nil else {
      throw .unexpectedValue("run")
    }
    return ByteStream(output)
  }
}

/// An index of Vectorize, of the version that Wrangler creates since 2024. The older version answers differently, so this
/// throws for it, even where a change succeeded.
///
/// It runs only at Cloudflare. For local development set `"remote": true` on the binding, which uses the real index. Changes
/// appear in queries after some seconds.
public struct VectorIndex {
  let object: JSObject

  public struct Vector: Sendable, Equatable {
    public var id: String
    /// As many as the index has dimensions.
    public var values: [Double]
    public var namespace: String?
    /// A JSON object.
    public var metadata: String?

    public init(id: String, values: [Double], namespace: String? = nil, metadata: String? = nil) {
      self.id = id
      self.values = values
      self.namespace = namespace
      self.metadata = metadata
    }
  }

  public struct Match: Sendable, Equatable {
    public let id: String
    /// How close it is, in the metric of the index. With `cosine`, 1 is the same direction.
    public let score: Double
    public let namespace: String?
    /// `nil` unless the query asked for them.
    public let values: [Double]?
    /// A JSON object. `nil` unless the query asked for it.
    public let metadata: String?
  }

  /// Which metadata a query returns.
  public enum MetadataLevel: String, Sendable {
    case none
    /// Only what has a metadata index. Long text can be cut off.
    case indexed
    case all
  }

  /// Adds vectors. One whose ID exists is left as it is. Returns the ID of the change.
  @discardableResult
  public func insert(_ vectors: [Vector]) async throws(WorkersError) -> String {
    try await change("insert", jsArray(vectors))
  }

  /// Adds vectors, and replaces those whose ID exists. Returns the ID of the change.
  @discardableResult
  public func upsert(_ vectors: [Vector]) async throws(WorkersError) -> String {
    try await change("upsert", jsArray(vectors))
  }

  /// Returns the ID of the change.
  @discardableResult
  public func delete(_ ids: [String]) async throws(WorkersError) -> String {
    try await change("deleteByIds", makeArray(ids))
  }

  /// The vectors that exist among these.
  public func vectors(_ ids: [String]) async throws(WorkersError) -> [Vector] {
    var vectors: [Vector] = []
    for element in try elements(of: try await object.callAsync("getByIds", [makeArray(ids)]), in: "getByIds") {
      guard let vector = element.object, let id = vector["id"].string else { throw .unexpectedValue("getByIds") }
      vectors.append(
        Vector(id: id, values: try numbers(in: vector["values"], "getByIds"), namespace: vector["namespace"].string, metadata: try metadata(of: vector)))
    }
    return vectors
  }

  /// The closest vectors, the best first.
  ///
  /// - Parameters:
  ///   - limit: Up to 100, or fewer with values or all metadata.
  ///   - filter: A JSON object with conditions on indexed metadata, such as `{"language":"ja"}`. Build it with a JSON encoder
  ///     when it holds values from a request.
  public func query(
    _ values: [Double], limit: Int = 5, namespace: String? = nil, filter: String? = nil, returnsValues: Bool = false,
    metadata: MetadataLevel = .none
  ) async throws(WorkersError) -> [Match] {
    let options = makeObject([
      "topK": limit, "namespace": namespace, "filter": try filter.map(parseJSON), "returnValues": returnsValues,
      "returnMetadata": metadata.rawValue,
    ])
    guard let result = try await object.callAsync("query", [jsNumbers(values), options]).object else {
      throw .unexpectedValue("query")
    }
    var matches: [Match] = []
    for element in try elements(of: result["matches"], in: "query") {
      guard let match = element.object, let id = match["id"].string, let score = match["score"].number else {
        throw .unexpectedValue("query")
      }
      let values = match["values"]
      matches.append(
        Match(
          id: id, score: score, namespace: match["namespace"].string, values: values.isUndefined || values.isNull ? nil : try numbers(in: values, "query"),
          metadata: try self.metadata(of: match)))
    }
    return matches
  }

  private func change(_ method: String, _ argument: JSObject) async throws(WorkersError) -> String {
    guard let id = try await object.callAsync(method, [argument]).object?["mutationId"].string else { throw .unexpectedValue(method) }
    return id
  }

  private func jsArray(_ vectors: [Vector]) throws(WorkersError) -> JSObject {
    let array = JSObject.global.Array.function!.new()
    for (index, vector) in vectors.enumerated() {
      array[index] = .object(
        makeObject([
          "id": vector.id, "values": try jsNumbers(vector.values), "namespace": vector.namespace,
          "metadata": try vector.metadata.map(parseJSON),
        ]))
    }
    return array
  }

  /// JSON turns NaN and the infinities into `null`.
  private func jsNumbers(_ numbers: [Double]) throws(WorkersError) -> JSObject {
    guard numbers.allSatisfy({ $0.isFinite }) else { throw .unsupportedNumber }
    let array = JSObject.global.Array.function!.new()
    for (index, number) in numbers.enumerated() { array[index] = .number(number) }
    return array
  }

  private func numbers(in value: JSValue, _ place: String) throws(WorkersError) -> [Double] {
    var numbers: [Double] = []
    for element in try elements(of: value, in: place) {
      guard let number = element.number else { throw .unexpectedValue(place) }
      numbers.append(number)
    }
    return numbers
  }

  private func metadata(of object: JSObject) throws(WorkersError) -> String? {
    let metadata = object["metadata"]
    return metadata.isNull ? nil : try stringifyJSON(metadata)
  }
}
