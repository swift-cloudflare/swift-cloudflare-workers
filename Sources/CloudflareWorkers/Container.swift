import JavaScriptEventLoop
import JavaScriptKit

/// The container of a Durable Object, from `DurableObjectState.container`.
///
/// Cloudflare stops it soon after the Durable Object has nothing to do, unless you call `setInactivityTimeout`. What the program
/// wrote to the disk is gone then.
public struct Container {
  let object: JSObject

  /// The size of a container, such as `basic`.
  /// See [the list](https://developers.cloudflare.com/containers/platform-details/limits/).
  public struct Instance: ExpressibleByStringLiteral, Equatable, Sendable {
    public let rawValue: String

    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
  }

  /// Whether it is starting or running. It says nothing about whether your program in it answers already.
  public var isRunning: Bool {
    get throws(WorkersError) {
      guard let running = try object.property("running").boolean else { throw .unexpectedValue("running") }
      return running
    }
  }

  /// The image that the configuration has under this name, for `start`. Only with the scheduling policy `durable_object`.
  public func image(named name: String) throws(WorkersError) -> String {
    guard let image = try object.property("images").object?.property(name).string else { throw .missingBinding(name) }
    return image
  }

  /// Starts it and returns before it is ready. Throws if it runs already.
  ///
  /// This does not throw if the container then fails to start, for example because the image is missing. `waitUntilExit`
  /// does.
  ///
  /// - Parameters:
  ///   - image: What to run: `image(named:)` or an image that Cloudflare manages. The scheduling policy `durable_object`
  ///     needs it. With the policy `default` leave it out, because the configuration says what to run.
  ///   - instance: `lite` by default. Only with the policy `durable_object`.
  ///   - entrypoint: The command and its arguments, instead of those of the image.
  ///   - environment: Variables for the program.
  ///   - allowsInternet: Lets the program connect to the outside.
  public func start(
    image: String? = nil, instance: Instance? = nil, entrypoint: [String]? = nil, environment: [String: String] = [:],
    allowsInternet: Bool = false
  ) throws(WorkersError) {
    // JavaScript would drop this name without an error.
    guard environment["__proto__"] == nil else { throw .unexpectedValue("__proto__") }
    let variables = JSObject()
    for (name, value) in environment { variables[name] = value.jsValue }
    let options = makeObject([
      "image": image, "instance": instance?.rawValue, "entrypoint": entrypoint.map(makeArray), "env": variables,
      "enableInternet": allowsInternet,
    ])
    _ = try object.call("start", [options])
  }

  /// Waits until the program ends and returns its exit code, also for one that has ended already. Throws if it failed to start, or
  /// if this Durable Object has not had a container since it came into memory.
  ///
  /// After `destroy` the code says nothing about the program, and differs between `wrangler dev` and Cloudflare. While you wait,
  /// the Durable Object stays in memory, for up to 15 minutes.
  public func waitUntilExit() async throws(WorkersError) -> Int {
    guard let promise = JSPromise(from: try object.call("monitor")) else { throw .unexpectedValue("monitor") }
    do {
      _ = try await promise.value()
      return 0
    } catch {
      // The runtime throws for every other code than 0.
      if let code = error.thrownValue.object?["exitCode"].integer, let code = Int(exactly: code) { return code }
      throw WorkersError(error.thrownValue)
    }
  }

  /// Sends a signal of POSIX to the program, such as 15 to ask it to end. Throws if the container does not run.
  public func signal(_ number: Int) throws(WorkersError) {
    _ = try object.call("signal", [number])
  }

  /// Stops it at once, without asking the program, and waits until it has stopped. Does nothing if it does not run.
  public func destroy() async throws(WorkersError) {
    _ = try await object.callAsync("destroy")
  }

  /// Keeps it running for this long, up to 6 hours, after the Durable Object has nothing to do.
  ///
  /// Call it after `start`, and again in a Durable Object that came back into memory and finds its container running.
  public func setInactivityTimeout(_ timeout: Duration) async throws(WorkersError) {
    _ = try await object.callAsync("setInactivityTimeout", [timeout.milliseconds])
  }

  /// Sends requests to a port that the program listens on.
  ///
  /// The URL must have `http`, such as `http://container/path`. The host is only what the program sees as `Host`. To pass on a
  /// request that you got, set `request.head.scheme = "http"` first: on Cloudflare its URL has `https`, which fails.
  ///
  /// A request throws as long as nothing listens there, so try again for a while after `start`, and call this for each try. The
  /// runtime replaces a port that failed only then.
  public func port(_ number: Int) throws(WorkersError) -> Fetcher {
    guard let port = try object.call("getTcpPort", [number]).object else { throw .unexpectedValue("getTcpPort") }
    return Fetcher(object: port)
  }
}

extension DurableObjectState {
  /// The container that `wrangler.jsonc` gives to this class. Throws `.missingBinding` if it gives none.
  public var container: Container {
    get throws(WorkersError) {
      guard let container = try object.property("container").object else { throw .missingBinding("container") }
      return Container(object: container)
    }
  }
}
