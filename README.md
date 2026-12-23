# swift-cloudflare-workers

Write [Cloudflare Workers](https://developers.cloudflare.com/workers/) in Swift. Your code compiles to WebAssembly and talks to the runtime through [JavaScriptKit](https://github.com/swiftwasm/JavaScriptKit).

> [!WARNING]
> This is a prototype. The API can change.

```swift
import CloudflareWorkers

@main
struct App: Worker {
  func fetch(_ request: Request, env: Env, context: ExecutionContext) async throws -> Response {
    switch (request.method, request.path) {
    case (.get, "/"):
      return Response("Hello, \(request.query("name") ?? "world")")
    case (.get, "/cached"):
      return Response(try await env.kv("CACHE").get("value") ?? "nothing yet")
    default:
      return Response("Not Found", status: .notFound)
    }
  }
}
```

| | Workers |
|---|---|
| `Worker.fetch` | the `fetch` handler |
| `Env.string`, `Env.variables`, `Env.kv`, `Env.d1`, `Env.service` | variables and secrets, KV, D1, service bindings |
| `Worker.queue`, `Env.queue` | Queues: receiving and sending |
| `Worker.scheduled` | cron triggers |
| `DurableObject`, `Env.durableObjects` | Durable Objects with SQLite storage |
| `Env.rateLimiter` | rate limits |
| `Fetcher.global.fetch` | `fetch()`, with a timeout and a limit on the response body |
| `Fetcher.global.open` | `fetch()` that returns before the body is read |
| `ExecutionContext.waitUntil` | `ctx.waitUntil()` |
| `Console` | Workers Logs |

`Request` and `Response` are `Sendable` values built on [swift-http-types](https://github.com/apple/swift-http-types), which this library re-exports. There are no macros and no Foundation.

## Queues and cron

Add `queue` or `scheduled` to your Worker. Both are optional. If your `worker/index.js` comes from 0.2.0 or earlier, copy the new one from the example, because the old one forwards only `fetch`.

```swift
func queue(_ batch: MessageBatch, env: Env, context: ExecutionContext) async throws {
  for message in batch.messages {
    guard case .text(let job) = message.content else { continue }
    do {
      try await run(job)
    } catch {
      try message.retry(delaySeconds: 60)
    }
  }
}

func scheduled(_ event: ScheduledEvent, env: Env, context: ExecutionContext) async throws {
  try await env.queue(.jobs).send(.cleanup)
}

extension Queue.Name {
  static let jobs: Self = "JOBS"
}

extension QueueContent {
  static let cleanup: Self = "cleanup"
}
```

Returning acknowledges every message you did not retry. Throwing retries every message you did not acknowledge, so a message can arrive more than once.

## D1

```swift
let database = try env.d1("DB")
let result = try await database.run("SELECT name, age FROM users WHERE id = \(id)")
let name = try result.rows.first?.text("name")

let results = try await database.batch([
  "UPDATE accounts SET balance = balance - \(amount) WHERE id = \(from) AND balance >= \(amount)",
  "UPDATE accounts SET balance = balance + \(amount) WHERE id = \(to) AND changes() = 1",
])
let moved = results[1].changes == 1
```

A value you interpolate is bound to a `?` and never becomes part of the SQL, so a value from a request cannot change the statement. You can interpolate `String`, `Int`, `Int64`, `Double`, `Bool`, `[UInt8]`, `D1Value`, their optionals, and another `D1Statement`. A `String` variable does not compile where a statement is expected.

`D1Statement(rawSQL:_:)` takes SQL as it is, with the values for its `?1` parameters. Use it for a query builder or a table name you compute. Nothing protects that text, so check a name against a list of the names you allow.

A batch is one transaction. Integers go through JavaScript numbers, so one beyond 2^53 - 1 throws instead of changing.

## Durable Objects

```swift
final class Counter: DurableObject {
  let storage: DurableObjectStorage

  init(storage: DurableObjectStorage, env: Env) { self.storage = storage }

  func fetch(_ request: Request) async throws -> Response {
    let next = (try storage.json("count").flatMap { Int($0) } ?? 0) + 1
    try storage.putJSON("count", "\(next)")
    return Response("\(next)")
  }
}
```

List the class in your Worker with `static var durableObjects: [String: any DurableObject.Type] { ["Counter": Counter.self] }`, export it from `worker/index.js` as the [example](Examples/Basic/worker/index.js) does, and add it to `wrangler.jsonc`. Then call it with `env.durableObjects(.counters).object(named: "a").fetch(request)`.

Values are stored as JavaScript values, so a class written in JavaScript and one written in Swift can read the same storage.

## Names of bindings

Each method of `env` that returns a binding takes its own type of name, so the name of a queue does not compile where a KV namespace is expected. A string literal works too: `env.queue("JOBS")`. Wrap a name you compute: `env.queue(Queue.Name(name))`.

## Configuration

`env.variables` is a dictionary of every text variable and secret, so it works with [swift-configuration](https://github.com/apple/swift-configuration):

```swift
let config = ConfigReader(provider: EnvironmentVariablesProvider(environmentVariables: env.variables))
let baseURL = try config.requiredString(forKey: "api.base-url")  // API_BASE_URL
```

## Limits

- Bodies are read into memory, except the response of `Fetcher.open`, which arrives before its body. There is no streaming and no WebSocket. Implement `Worker.maximumBodySize(for:)` to refuse long requests with status 413, and `responseToUnreadableBody` to answer when a client breaks off.
- Durable Objects have no SQL and no RPC methods. Call them with `fetch`.
- D1 has no sessions (read replication).
- R2 and email handlers are not wrapped yet.
- `Int` is 32 bits in WebAssembly. Milliseconds since 1970 do not fit, so times are `Int64`. Converting a larger number to `Int` stops the Worker.
- `env` and what you get from it are valid only during the request. Do not keep them in globals.

## Setup

[`Examples/Basic`](Examples/Basic) is a complete project. Copy `build.sh`, `worker/index.js`, `wrangler.jsonc` and `package.json` from it, and turn on this setting in your target, because `Env` must stay on the caller's side of an `async` call:

```swift
swiftSettings: [.enableUpcomingFeature("NonisolatedNonsendingByDefault")]
```

The example is about 5 MB, or 0.3 MB with Embedded Swift. Workers allows [64 MiB before compression](https://developers.cloudflare.com/workers/platform/limits/#worker-size) on every plan. FoundationEssentials adds about 4 MB. Foundation adds about 42 MB, so prefer FoundationEssentials: a larger module takes longer to start and uses more of the 128 MB of memory.

## Embedded Swift

Embedded Swift makes the module much smaller, and the API is the same. It needs a commit of JavaScriptKit after 0.65.0, so depend on its `main` branch until the next release:

```swift
.package(url: "https://github.com/swiftwasm/JavaScriptKit.git", branch: "main")
```

Link the Unicode tables with `linkerSettings: [.linkedLibrary("swiftUnicodeDataTables")]`, and build with `--swift-sdk swift-6.4.4-RELEASE_wasm-embedded`. The example does both when you run `SWIFT_SDK=swift-6.4.4-RELEASE_wasm-embedded npm run build`.

Embedded Swift has no key paths, no `Codable` and no casts to protocols. The log shows `unknown error` for your own error types, so throw `DescribedError` where the text matters.

## Development

Needs Swift 6.4.4 from [swiftly](https://www.swift.org/install/), its Swift SDK for WebAssembly, Node.js, and optionally `wasm-opt` from binaryen, which makes the module smaller.

```bash
swift package --disable-sandbox --swift-sdk swift-6.4.4-RELEASE_wasm js test --environment node
```

```bash
cd Examples/Basic && npm install && npm run build && npm test
```

## Similar projects

- [WorkerKit](https://github.com/sevki/WorkerKit) follows workers-rs and covers much more, including R2, email and Durable Objects.
- [swift-workers](https://github.com/k2wanko/swift-workers) generates a typed `Env` from `wrangler.jsonc`.
- [swift-web-cloudflare](https://github.com/1amageek/swift-web-cloudflare) runs SwiftWeb applications on Workers.
