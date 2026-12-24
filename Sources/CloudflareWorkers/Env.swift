import JavaScriptKit

/// The bindings of the Worker. Valid only while its request is being handled.
public struct Env {
  let object: JSObject

  /// A variable or a secret.
  public func string(_ name: String) throws(WorkersError) -> String {
    guard let value = object[name].string else { throw .missingBinding(name) }
    return value
  }

  /// A variable that is not text in `wrangler.jsonc`, such as a list or an object, as JSON.
  public func json(_ name: String) throws(WorkersError) -> String {
    let value = object[name]
    // A binding is an object of a class. The JSON of some holds a password.
    if let variable = value.object, let constructor = variable["constructor"].object,
      constructor != JSObject.global.Object.object, constructor != JSObject.global.Array.object
    {
      throw .missingBinding(name)
    }
    guard let json = try stringifyJSON(value) else { throw .missingBinding(name) }
    return json
  }

  /// A secret of the [Secrets Store](https://developers.cloudflare.com/secrets-store/), by its `binding`.
  public func storedSecret(_ name: String) async throws(WorkersError) -> String {
    guard let secret = try await binding(name, providing: "get").callAsync("get").string else { throw .missingBinding(name) }
    return secret
  }

  /// The version of this Worker, by the `binding` of `version_metadata`.
  public func version(_ name: String) throws(WorkersError) -> WorkerVersion {
    guard let version = object[name].object, let id = version["id"].string else { throw .missingBinding(name) }
    return WorkerVersion(id: id, tag: version["tag"].string ?? "", timestamp: version["timestamp"].string ?? "")
  }

  /// Where to reach a database through Hyperdrive, by its `binding`. This library has no driver to connect with.
  public func hyperdrive(_ name: String) throws(WorkersError) -> Hyperdrive {
    guard let hyperdrive = object[name].object, try hyperdrive.property("connectionString").string != nil else { throw .missingBinding(name) }
    return try Hyperdrive(hyperdrive)
  }

  /// Every variable and secret whose value is text. It contains the secrets, so do not log it.
  public var variables: [String: String] {
    guard let names = try? JSObject.global.Object.object?.call("keys", [object]).object else { return [:] }
    var variables: [String: String] = [:]
    for index in 0..<Int(names.length.number ?? 0) {
      guard let name = names[index].string, let value = object[name].string else { continue }
      variables[name] = value
    }
    return variables
  }

  public func kv(_ name: KVNamespace.Name) throws(WorkersError) -> KVNamespace {
    KVNamespace(object: try binding(name.rawValue, providing: "getWithMetadata"))
  }

  public func d1(_ name: D1Database.Name) throws(WorkersError) -> D1Database {
    D1Database(object: try binding(name.rawValue, providing: "prepare"))
  }

  public func r2(_ name: R2Bucket.Name) throws(WorkersError) -> R2Bucket {
    R2Bucket(object: try binding(name.rawValue, providing: "createMultipartUpload"))
  }

  /// A queue this Worker sends to.
  public func queue(_ name: Queue.Name) throws(WorkersError) -> Queue {
    Queue(object: try binding(name.rawValue, providing: "sendBatch"))
  }

  public func analytics(_ name: AnalyticsDataset.Name) throws(WorkersError) -> AnalyticsDataset {
    AnalyticsDataset(object: try binding(name.rawValue, providing: "writeDataPoint"))
  }

  public func email(_ name: EmailSender.Name) throws(WorkersError) -> EmailSender {
    EmailSender(object: try binding(name.rawValue, providing: "send"))
  }

  /// The `binding` of `ai` in `wrangler.jsonc`.
  public func ai(_ name: String) throws(WorkersError) -> AI {
    AI(object: try binding(name, providing: "run"))
  }

  /// The `binding` of `images` in `wrangler.jsonc`.
  public func images(_ name: String) throws(WorkersError) -> Images {
    Images(object: try binding(name, providing: "input"))
  }

  /// The `binding` of `browser` in `wrangler.jsonc`.
  public func browser(_ name: String) throws(WorkersError) -> Browser {
    Browser(object: try binding(name, providing: "quickAction"))
  }

  public func vectorIndex(_ name: VectorIndex.Name) throws(WorkersError) -> VectorIndex {
    VectorIndex(object: try binding(name.rawValue, providing: "query"))
  }

  public func workflow(_ name: WorkflowBinding.Name) throws(WorkersError) -> WorkflowBinding {
    WorkflowBinding(object: try binding(name.rawValue, providing: "create"))
  }

  public func pipeline(_ name: Pipeline.Name) throws(WorkersError) -> Pipeline {
    Pipeline(object: try binding(name.rawValue, providing: "send"))
  }

  public func dispatchNamespace(_ name: DispatchNamespace.Name) throws(WorkersError) -> DispatchNamespace {
    DispatchNamespace(object: try binding(name.rawValue, providing: "get"))
  }

  /// A service binding to another Worker, or the binding of the static assets.
  public func service(_ name: Fetcher.Name) throws(WorkersError) -> Fetcher {
    Fetcher(object: try binding(name.rawValue, providing: "fetch"))
  }

  public func rateLimiter(_ name: RateLimiter.Name) throws(WorkersError) -> RateLimiter {
    RateLimiter(object: try binding(name.rawValue, providing: "limit"))
  }

  public func durableObjects(_ name: DurableObjectNamespace.Name) throws(WorkersError) -> DurableObjectNamespace {
    DurableObjectNamespace(object: try binding(name.rawValue, providing: "getByName"))
  }

  private func binding(_ name: String, providing method: String) throws(WorkersError) -> JSObject {
    guard let binding = object[name].object, binding[method].function != nil else { throw .missingBinding(name) }
    return binding
  }
}
