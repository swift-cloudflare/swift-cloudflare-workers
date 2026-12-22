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
| `Env.string`, `Env.variables`, `Env.kv`, `Env.service` | variables and secrets, KV, service bindings |
| `Fetcher.global.fetch` | `fetch()` |
| `ExecutionContext.waitUntil` | `ctx.waitUntil()` |
| `Console` | Workers Logs |

`Request` and `Response` are `Sendable` values built on [swift-http-types](https://github.com/apple/swift-http-types), which this library re-exports. There are no macros and no Foundation.

## Configuration

`env.variables` is a dictionary of every text variable and secret, so it works with [swift-configuration](https://github.com/apple/swift-configuration):

```swift
let config = ConfigReader(provider: EnvironmentVariablesProvider(environmentVariables: env.variables))
let baseURL = try config.requiredString(forKey: "api.base-url")  // API_BASE_URL
```

## Limits

- Bodies are read into memory. There is no streaming and no WebSocket.
- D1, R2, Queues, Durable Objects, and cron and email handlers are not wrapped yet.
- `env` and what you get from it are valid only during the request. Do not keep them in globals.

## Setup

[`Examples/Basic`](Examples/Basic) is a complete project. Copy `build.sh`, `worker/index.js`, `wrangler.jsonc` and `package.json` from it, and turn on this setting in your target, because `Env` must stay on the caller's side of an `async` call:

```swift
swiftSettings: [.enableUpcomingFeature("NonisolatedNonsendingByDefault")]
```

The example is about 5 MB. Workers allows [64 MiB before compression](https://developers.cloudflare.com/workers/platform/limits/#worker-size) on every plan. FoundationEssentials adds about 4 MB. Foundation adds about 42 MB, so prefer FoundationEssentials: a larger module takes longer to start and uses more of the 128 MB of memory.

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
