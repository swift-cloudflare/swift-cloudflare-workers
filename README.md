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
| `Env.string`, `Env.variables`, `Env.kv`, `Env.d1`, `Env.r2`, `Env.service` | variables and secrets, KV, D1, R2, service bindings |
| `Worker.queue`, `Env.queue` | Queues: receiving and sending |
| `Worker.scheduled` | cron triggers |
| `Worker.email`, `Env.email` | Email Routing: receiving, forwarding, answering and sending |
| `Worker.connect` | TCP connections and UDP packets from clients |
| `Worker.tail` | Tail Workers |
| `DurableObject`, `Env.durableObjects` | Durable Objects with SQLite storage |
| `DurableObjectState.container` | Containers: starting, stopping and requests to a port |
| `Workflow`, `Env.workflow` | Workflows: defining, starting and controlling |
| `Fetcher.call`, `Worker.rpc`, `DurableObject.rpc` | RPC: calling methods of other Workers and Durable Objects, and exposing your own |
| `Env.rateLimiter` | rate limits |
| `Env.json`, `Env.storedSecret`, `Env.version` | variables that are not text, Secrets Store, version metadata |
| `Env.analytics`, `Env.pipeline`, `Env.hyperdrive`, `Env.dispatchNamespace` | Analytics Engine, Pipelines, Hyperdrive (connection details only), Workers for Platforms |
| `Env.service("ASSETS")` | static assets |
| `Env.images`, `Env.browser` | Images (transformations), Browser Run (Quick Actions) |
| `Env.ai`, `Env.vectorIndex` | Workers AI, Vectorize |
| `Fetcher.global.fetch` | `fetch()`, with a timeout, a limit on the response body, redirects and `cf` options |
| `Fetcher.global.open` | `fetch()` that returns before the body is read |
| `ByteStream` | `ReadableStream`: bodies that arrive or are sent in parts |
| `Response.webSocket`, `Fetcher.webSocket`, `DurableObjectState.acceptWebSocket` | WebSockets: server, client, and with hibernation in Durable Objects |
| `TCPSocket` | `connect()`: TCP connections with and without TLS |
| `HTMLRewriter` | HTMLRewriter |
| `Request.form` | HTML forms and file uploads |
| `Request.signal`, `AbortController` | noticing that the client left, and stopping a `fetch` |
| `Request.cf` | the country, the network, the client certificate and more of the client |
| `Cache` | the Cache API |
| `ExecutionContext.waitUntil`, `passThroughOnException` | the methods of `ctx` |
| `Console` | Workers Logs, with the levels `debug`, `log`, `info`, `warn` and `error` |
| `Tracing.withSpan` | your own spans in the traces |

`Request` and `Response` are `Sendable` values built on [swift-http-types](https://github.com/apple/swift-http-types), which this library re-exports. There are no macros and no Foundation.

## Streams

A body is in memory unless you ask for a stream. A Worker has 128 MB of memory, so use one for bodies that can be large, or to send the first part before the last one is ready.

```swift
func streamsBody(of request: HTTPRequest) -> Bool { request.path == "/upload" }

func fetch(_ request: Request, env: Env, context: ExecutionContext) async throws -> Response {
  if let upload = request.stream {
    try await env.kv("CACHE").put("upload", upload)
  }
  return Response(headers: [.contentType: "text/plain"], stream: try ByteStream { writer in
    for line in 1...1000 { try await writer.write("\(line)\n") }
  })
}
```

Read a stream with `for try await part in stream`, collect it with `stream.bytes(maximumSize:)`, or pass it on. What you pass on does not go through Swift. `Fetcher.open`, `Cache.open`, `KVNamespace.stream`, `R2Bucket.get`, `IncomingEmail` and `AI.stream` give streams, and `Response`, `Request`, KV and R2 take them. R2 must know the size before: `stream.withSize(size)`.

If the closure of `ByteStream` throws, the status is already sent. The client sees that the body broke off.

## Compressed bodies

The runtime compresses what you send, if the client allows it. To send a body that is compressed already, such as a file you compressed while building, say so:

```swift
var response = Response(headers: [.contentType: "text/html", .contentEncoding: "br", .vary: "Accept-Encoding"], body: page)
response.isBodyEncoded = true
```

It needs both: without `isBodyEncoded` it is compressed twice, and without `Content-Encoding` the client cannot read it. Send it only to a client that accepts it, and the original otherwise. `request.cf?.clientAcceptEncoding` tells what the client accepts. The `Accept-Encoding` in `request.headers` does not, because Cloudflare always sets it to `br, gzip`.

## Forms

```swift
let form = try await request.form()
let title = form.text("title") ?? ""
if let photo = form.file("photo") {
  guard ["image/jpeg", "image/png", "image/webp"].contains(photo.contentType) else {
    return Response("Unsupported Media Type", status: .unsupportedMediaType)
  }
  try await env.r2("UPLOADS").put("photos/\(id)", photo.content, httpMetadata: R2HTTPMetadata(contentType: photo.contentType))
}
```

`form` reads `multipart/form-data` and `application/x-www-form-urlencoded`. It throws for anything else, for a broken `multipart` body, and for more than 1,000 fields and files. Change that with `form(maximumFields:)`. A name can be there several times: use `texts` and `files`, or `entries` for everything in order. `file` is `nil` if the user chose none.

A form is read into memory as a whole and takes several times its size there, so set a limit with `Worker.maximumBodySize(for:)`, or with `form(maximumSize:)` if the body is a stream. For large files, let the browser send the file alone as the body, and stream it.

The sender chooses the names and the types of the files. Store a file under a key that you make, and allow only types you know, as above. If you serve it with another type of the sender, such as `text/html` or `image/svg+xml`, or with no type at all, a script of the sender can run on your domain. Send `X-Content-Type-Options: nosniff` with it, because the content need not be of the type it claims.

A page of any site can send a form to your Worker with the cookies of its visitor. If you use cookies, check `Origin` as for [WebSockets](#websockets).

## Client certificates

With [mTLS](https://developers.cloudflare.com/ssl/client-certificates/), `request.cf?.clientCertificate` is the certificate that the client presented. **Having one is no authentication.** Anybody can present a certificate that says anything, so let only `verified` through, and compare the fingerprint:

```swift
let expected = try env.string("CLIENT_FINGERPRINT")
guard let certificate = request.cf?.clientCertificate, certificate.status == .verified,
  let fingerprint = certificate.fingerprintSHA256, fingerprint == expected
else { return Response("Forbidden", status: .forbidden) }
```

| | |
|---|---|
| `nil` | the client presented none, or the hostname does not ask for one |
| `.failed(reason)` | expired, signed by somebody else, and so on |
| `.revoked` | valid, but revoked. Only for certificates of the authority that Cloudflare manages |
| `.verified` | valid. Every certificate of the authority gets here, also one made for another domain of your account |

- The fingerprint has 64 lowercase digits without colons: `openssl x509 -in client.crt -outform DER | openssl dgst -sha256`.
- Do not compare the subject instead. Every certificate whose key Cloudflare made has the same one, `CN=Cloudflare,C=US`.
- Cloudflare does not know what your own authority revoked. Such a certificate is still `verified`, so take its fingerprint off your list.
- Check it in the Worker that gets the request from the client. In a request through a service binding, `cf` is what the calling Worker wrote. A Durable Object, and a request that you send on, have no `cf`.

Turn mTLS on for the hostname first. The local `wrangler dev` never has a certificate.

## Stopping early

```swift
let answer = try await Fetcher.global.fetch(upstream, signal: request.signal)
```

`request.signal` is aborted when the client leaves while your code still works on the response: before `fetch` has returned, or while the closure of a `ByteStream` writes. Give it to `fetch` or `open`, and the request to the other server stops too, with an `AbortError` as `.javaScript`. To clean up, use `onAbort`. What must still finish there belongs in `context.waitUntil`:

```swift
let id = request.query("id") ?? ""
try request.signal?.onAbort {
  try? context.waitUntil { try await env.kv("JOBS").delete(id) }
}
```

Copy what you need out of the request first, as with `id`. If the closure uses `request` or its signal, both stay in memory after every request whose client does not leave.

The signal is not aborted while the runtime sends a body on its own: one that is in memory, or a stream that you pass on from another server. Such a stream is closed when the client leaves, but nothing tells you. Do not rely on `onAbort` for work that must always happen.

It needs `compatibility_date` 2026-11-17 or later, or the flag `enable_request_signal`. In `wrangler dev`, a client that leaves before the response has begun goes unnoticed.

To stop a request for a reason of your own, make an `AbortController`, give its `signal` to `fetch`, and call `abort()`. `AbortSignal.any` joins several signals, and `timeout` works together with a signal.

## WebSockets

```swift
return try Response.webSocket(for: request) { socket, messages in
  for try await message in messages { try socket.send(message) }
}
```

The closure runs while the connection is open. After the client closes it, the runtime can drop new work, so put what must still happen into `context.waitUntil`. `Fetcher.global.webSocket(request)` connects to a server.

To connect clients with each other, let a Durable Object accept them. It can sleep while the connections stay open:

```swift
func fetch(_ request: Request) async throws -> Response {
  let (client, server) = try WebSocket.pair()
  try state.acceptWebSocket(server, tags: ["chat"])
  return Response(webSocket: client)
}

func webSocketMessage(_ socket: WebSocket, _ message: WebSocketMessage) async throws {
  for other in try state.webSockets(tag: "chat") { try? other.send(message) }
}
```

`send` throws for a socket that is about to close, so `try?` keeps one client from stopping the message for the others.

A page of any site can open a WebSocket to your Worker with the cookies of its visitor. If you use cookies, check where the request comes from:

```swift
guard request.headers[.origin] == "https://example.com" else { return Response("Forbidden", status: .forbidden) }
```

A client can send messages of up to 32 MiB faster than you read them. More than 32 MiB that wait close the connection. Change it with `accept(unreadLimit:)`.

The properties of the object are gone after it slept. Keep what belongs to a connection with `socket.putAttachment(json)`, and the rest in the storage.

## TCP

```swift
let socket = try TCPSocket.connect(host: "gopher.floodgap.com", port: 70)
try await socket.write("/\r\n")
return Response(stream: try await socket.stream())
```

`read` gives the bytes that have arrived, which can be a part of a message or several. Use `security: .tls` for an encrypted connection, or `.startTLS` and `startTLS()` to encrypt it later.

Never connect to a host that a user names, unless it is in a list of the hosts you allow. Before `startTLS()`, check that nothing follows the answer of the server in what you read. What was read before the encryption can come from an attacker.

### Connections from clients

`connect` gets the TCP connections and the UDP packets that [Spectrum](https://developers.cloudflare.com/spectrum/how-to/route-traffic-to-a-worker/) sends to your Worker. Cloudflare calls this a public beta.

```swift
func connect(_ socket: TCPSocket, env: Env, context: ExecutionContext) async throws {
  while let bytes = try await socket.read() { try await socket.write(bytes) }
}

func connect(_ flow: UDPFlow, env: Env, context: ExecutionContext) async throws {
  while let packet = try await flow.read() { try await flow.write(packet) }
}
```

Turn it on in `worker/index.js`, in place of the line `export { default } from`. Without this, the runtime refuses every connection:

```js
import worker, { connect } from "./generated/worker.js";

export default { ...worker, connect };
```

A connection closes when the function returns or throws, and the client cannot tell which. A UDP flow is all packets from one address and port, until that is silent for a while. Each `read` gives one whole packet, and each `write` sends one.

UDP needs a `compatibility_date` of 2026-12-16 or later, or the flag `udp_ingress`. TCP needs neither. To listen with `wrangler dev`, use wrangler 4.139.0 or later and name the ports in `wrangler.jsonc`:

```jsonc
"connect": [{ "protocol": "tcp", "port": 8788 }, { "protocol": "udp", "port": 9000 }]
```

Another Worker can open a TCP connection to yours through a service binding, but not to a class from `entrypoint` or `durableObject`.

Anybody can connect, so limit what one client can use up:

- Count the bytes and the packets, and return when there are too many. Do not collect them without a limit.
- `read` waits as long as the client is silent. Call `socket.close()` after a while in a `context.waitUntil`, and `read` throws.
- `write` waits as long as the client does not read, and `close` does not end that. Send long answers only to clients you know.
- The address of a UDP client can be false. Do not take it for a login, and do not answer a short packet with a long one before you know the client.
- With Embedded Swift each `read` and `write` [leaks a little](#embedded-swift), so a client can use up the memory.

## HTML

```swift
let page = try await Fetcher.global.open(Request(url: "https://example.com/"))
return try HTMLRewriter()
  .onElement("a[href]") { try $0.setAttribute("rel", "nofollow") }
  .onElement("h1") { try $0.append(.text(" for \(name)")) }
  .transform(Response(status: page.status, headers: page.headers, stream: page.stream))
```

`.text` escapes what you insert, and `.html` does not. Do not insert a value from a request into a `script` or a `style`, not even with `.text`. The page is changed while it passes, so it need not fit into memory.

## Queues and cron

Add `queue` or `scheduled` to your Worker. Both are optional.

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

To give messages of a batch their own delay, send `OutgoingMessage("later", delaySeconds: 60)`. `event.noRetry()` asks the runtime not to run a failed cron trigger again.

Returning acknowledges every message you did not retry. Throwing retries every message you did not acknowledge, so a message can arrive more than once.

## KV

```swift
let cache = try env.kv(.cache)
try await cache.put("user/1", json, expirationTTL: 3600, metadata: #"{"version":2}"#)
let entry = try await cache.getWithMetadata("user/1")
let users = try await cache.get(["user/1", "user/2"])
```

Metadata is JSON as text. `list` returns it too, with the time each key goes away, so small values can live in the metadata and be read without a `get` for each key.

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

A value you interpolate is bound to a `?` and never becomes part of the SQL, so a value from a request cannot change the statement. You can interpolate `String`, `Int`, `Int64`, `Double`, `Bool`, `[UInt8]`, `SQLValue`, their optionals, and another `SQLStatement`. A `String` variable does not compile where a statement is expected.

`SQLStatement(rawSQL:_:)` takes SQL as it is, with the values for its `?1` parameters. Use it for a query builder or a table name you compute. Nothing protects that text, so check a name against a list of the names you allow.

`rows` returns the values in the order of the columns, for a join whose columns have the same name. `result.metadata` tells how many rows a query read, which row it inserted and where it ran.

With [read replication](https://developers.cloudflare.com/d1/best-practices/read-replication/), run the queries of a request in `database.session()`. They can then use a replica near the user and still see their own writes. Send `session.bookmark` to the client, and start the next request with `database.session(from: .bookmark(bookmark))`.

A batch is one transaction. Integers go through JavaScript numbers, so one beyond 2^53 - 1 throws instead of changing.

## Typed queries

With the `StructuredQueries` trait, D1 runs the queries of [swift-structured-queries](https://github.com/pointfreeco/swift-structured-queries). Values you pass to the query builder are bound or escaped, and the compiler checks the columns and their types.

```swift
import CloudflareWorkersStructuredQueries
import StructuredQueriesSQLite

@Table struct Reminder {
  let id: Int
  var title = ""
  var isCompleted = false
}

let database = try env.d1("DB")
try await database.run(Reminder.insert { Reminder.Draft(title: title) })
let open = try await database.fetchAll(Reminder.where { !$0.isCompleted }.order(by: \.title))
let changes = try await database.run(Reminder.where { $0.id.eq(id) }.update { $0.isCompleted = true }).changes
```

Turn on the trait where you depend on this package, and add both products to your target:

```swift
.package(url: "https://github.com/swift-cloudflare/swift-cloudflare-workers.git", from: "0.9.0", traits: ["StructuredQueries"]),
.package(url: "https://github.com/pointfreeco/swift-structured-queries.git", from: "0.39.2"),
```

```swift
.product(name: "CloudflareWorkersStructuredQueries", package: "swift-cloudflare-workers"),
.product(name: "StructuredQueriesSQLite", package: "swift-structured-queries"),
```

`run` is for a query whose rows you do not need. `fetchAll` returns the rows of a table, of joined tables, or of the columns you select. `SQLStatement(query)` gives the statement for `batch`.

swift-structured-queries needs Foundation, so the module grows from about 5 MB to about 47 MB. Without the trait your package does not download it.

After 0.9.0 the queries also work with Embedded Swift, where they add about 0.2 MB. This needs a [fork](https://github.com/swift-cloudflare/swift-structured-queries), so until the next release depend on both by their branch:

```swift
.package(url: "https://github.com/swift-cloudflare/swift-cloudflare-workers.git", branch: "main", traits: ["StructuredQueries"]),
.package(url: "https://github.com/swift-cloudflare/swift-structured-queries.git", branch: "main"),
```

Key paths such as `\.title` work in the queries there, although Embedded Swift has no others. A column cannot be a `Date`, a `UUID` or JSON. A query can select up to 10 columns and use up to 5 tables. The [README of the fork](https://github.com/swift-cloudflare/swift-structured-queries#embedded-swift) lists the other differences. [`Queries.swift`](Examples/Basic/Sources/App/Queries.swift) of the example runs such queries.

`\(raw:)`, in `#sql` or any `QueryFragment`, puts text into the SQL as it is, and so does `QueryFragment(stringLiteral:)`. Do not give them a value from a request.

Check the range of a date or a number of seconds from a request before you put it in a query. In a `UnixTimeRepresentation` column, a date beyond the range of `Int64` makes the query throw, but with 0.9.0 it stops the Worker. In a column of the type `Date`, a date before 4713 BC or after the year 506713 is stored as another date. The date modifier `.seconds` stops the Worker for a number that is not finite.

A date inside a JSON column stops the Worker when its text has 10 or more digits in a row ([#64](https://github.com/swift-cloudflare/swift-cloudflare-workers/issues/64)). If others can write that column, use `String` for the date.

An integer is bound as `+CAST(? AS INTEGER)`, because D1 passes numbers as `REAL` and `7 / 2` would be 3.5.

Dates and UUIDs are stored as text, in the form its SQLite driver writes. D1 takes up to 100 values in one statement, so insert many rows in parts.

## R2

```swift
let bucket = try env.r2("UPLOADS")
try await bucket.put("cat.png", request.body, httpMetadata: R2HTTPMetadata(contentType: "image/png"))

guard let object = try await bucket.get("cat.png") else { return Response("Not Found", status: .notFound) }
let bytes = try await object.body(maximumSize: 10_000_000)
```

`get` returns before the body is read, so you can check `object.metadata.size` first. Then call `body` or `cancel`.

`object.stream` gives the body in parts, and `put` takes a stream whose size is known. To store an object over several requests, upload it in parts:

```swift
let upload = try await bucket.createMultipartUpload("video.mp4")
let part = try await upload.uploadPart(1, bytes)  // all of the same size of at least 5 MiB, except the last
try await upload.complete([part])
```

`get` and `put` take a condition, such as `onlyIf: .etagMatches(etag)`. `get` then tells an object that does not meet it apart from a missing one, and `put` returns `nil` and stores nothing. `.etagDoesNotMatch("*")` stores an object only where there is none.

`put` compares the body with a checksum that you give, such as `checksum: .sha256(digest)`, and stores nothing if they differ. `storageClass: .infrequentAccess` is for objects that are rarely read. It costs less to keep, but you pay for each read and for at least 30 days.

To encrypt objects with a key of your own (SSE-C), store and read them through `encrypted(with:)`:

```swift
let key = try R2EncryptionKey(hex: env.string("R2_KEY"))  // openssl rand -hex 32
let contracts = try env.r2("CONTRACTS").encrypted(with: key)
try await contracts.put("2027.pdf", bytes)
let contract = try await contracts.get("2027.pdf")
```

R2 does not keep the key, so without it the objects are lost. Store it with `wrangler secret put`, and keep a copy elsewhere. What you store through the bucket without the key is not encrypted with it, and nothing tells you, so make the encrypted bucket in one place. The key protects the bodies only. Names, metadata, sizes, etags and checksums can be read without it.

A local bucket ignores the key and the storage class. To test them, set `"remote": true` in the binding of a bucket that is only for tests, because this changes real data, and check that `encryptionKeyMD5` of what `put` returns is not `nil`.

The range and the condition can also be headers of a request. To serve files to a browser, start from `serve` in the [example](Examples/Basic/Sources/App/Files.swift), which answers with the statuses 206, 304 and 416.

## Durable Objects

```swift
final class Counter: DurableObject {
  let storage: DurableObjectStorage

  init(state: DurableObjectState, env: Env) { storage = state.storage }

  func prepare() async throws {
    try storage.run("CREATE TABLE IF NOT EXISTS hits (path TEXT PRIMARY KEY, count INTEGER NOT NULL)")
  }

  func fetch(_ request: Request) async throws -> Response {
    let path = request.path
    let rows = try storage.run("INSERT INTO hits VALUES (\(path), 1) ON CONFLICT DO UPDATE SET count = count + 1 RETURNING count").rows
    return Response("\(try rows[0].integer("count") ?? 0)")
  }
}
```

List the class in your Worker with `static var durableObjects: [String: any DurableObject.Type] { ["Counter": Counter.self] }`, export it from `worker/index.js` as the [example](Examples/Basic/worker/index.js) does, and add it to `wrangler.jsonc`. Then call it with `env.durableObjects(.counters).object(named: "a").fetch(request)`.

`run` takes the same statements as D1 and binds what you interpolate. It does not suspend, so no other request can come in between. `storage.json` and `putJSON` store single values without a table. `prepare` runs before the first request, and is the place to create tables.

Those values are stored as JavaScript values, so a class written in JavaScript and one written in Swift can read the same storage.

### Containers

A Durable Object whose class has a [container](https://developers.cloudflare.com/containers/) starts it and talks to it:

```swift
func fetch(_ request: Request) async throws -> Response {
  let container = try state.container
  if try !container.isRunning { try container.start(environment: ["MODE": "fast"]) }
  for _ in 1..<20 {
    guard try container.isRunning else {
      return Response("ended with \(try await container.waitUntilExit())", status: .badGateway)
    }
    // It throws until the program listens.
    if let answer = try? await container.port(8080).fetch(Request(url: "http://container/"), timeout: .seconds(5)) { return answer }
    try await Task.sleep(for: .milliseconds(250))
  }
  return Response("not ready", status: .serviceUnavailable)
}
```

Repeat only what may run twice. For anything else, ask a path that does nothing until it answers, and then send the request once. To pass on a request that you got, set `request.head.scheme = "http"` first.

`waitUntilExit` returns the exit code and throws if the container failed to start. `signal(15)` asks the program to end, and `destroy` stops it at once. Cloudflare stops the container soon after the Durable Object has nothing to do, and its disk is gone then. `setInactivityTimeout` keeps it longer, and it costs money as long as it runs.

Let the program keep its connections open, as HTTP/1.1 does. With one that closes them after each answer, some requests fail with `Network connection lost.` ([#113](https://github.com/swift-cloudflare/swift-cloudflare-workers/issues/113)).

It cannot reach the internet unless you start it with `allowsInternet: true`. With the scheduling policy `durable_object`, give `start` an image too: `image: container.image(named: "base")`. `wrangler dev` needs Docker.

## RPC

Call a method of another Worker or of a Durable Object, written in Swift or in JavaScript. To name the class to call, set `entrypoint` in `wrangler.jsonc`: `"services": [{ "binding": "CALCULATOR", "service": "tools", "entrypoint": "Calculator" }]`.

```swift
let sum = try await env.service("CALCULATOR").call("add", 1, 2)
let count = try await env.durableObjects(.counters).object(named: "a").call("add", ["amount": 5])
```

To expose methods, name them in `worker/index.js`. Only those can be called:

```js
export const Calculator = entrypoint("Calculator", ["add"]);
export const Counter = durableObject("Counter", ["add"]);
```

```swift
func rpc(_ call: RPCCall, env: Env, context: ExecutionContext) async throws -> RPCValue {
  switch (call.entrypoint, call.method) {
  case ("Calculator", "add"): return .number((call[0].number ?? 0) + (call[1].number ?? 0))
  default: throw WorkersError.unhandledEvent(call.method)
  }
}
```

A Durable Object has `rpc(_:)` for the same. Values are JSON-like, with bytes and dates in addition. The caller gets the text of every error, also of one from a database. If you do not trust the caller, catch errors and throw `WorkersError.javaScript(name:message:)` to choose what it sees. The name arrives only if both Workers have `compatibility_date` 2026-04-21 or later.

## Workflows

```swift
struct Signup: Workflow {
  let env: Env

  init(env: Env) { self.env = env }

  func run(_ event: WorkflowEvent, step: WorkflowStep) async throws -> String? {
    try await step.run("welcome") { try await sendWelcome(event.payload) }
    try await step.sleep("wait", for: .seconds(86_400))
    let answer = try await step.waitForEvent("confirm", type: "confirmed")
    return answer
  }
}
```

List the type in your Worker with `static var workflows: [String: any Workflow.Type] { ["Signup": Signup.self] }`, export it from `worker/index.js` as the [example](Examples/Basic/worker/index.js) does, and add it to `wrangler.jsonc`. Start it with `env.workflow(.signup).create(payload: json)`.

The runtime can stop the Worker during a wait. `run` then starts from the beginning, and the steps that are done return their old result. Work outside of steps runs again each time.

## Names of bindings

Each method of `env` that returns a binding takes its own type of name, so the name of a queue does not compile where a KV namespace is expected. A string literal works too: `env.queue("JOBS")`. Wrap a name you compute: `env.queue(Queue.Name(name))`.

## Cryptography

[swift-webcrypto](https://github.com/swift-cloudflare/swift-webcrypto) calls the Web Crypto API of the runtime: random bytes, SHA-2, HMAC, AES-GCM and ECDSA. It works with Embedded Swift and adds little to the size.

## Configuration

`env.variables` is a dictionary of every text variable and secret, so it works with [swift-configuration](https://github.com/apple/swift-configuration):

```swift
let config = ConfigReader(provider: EnvironmentVariablesProvider(environmentVariables: env.variables))
let baseURL = try config.requiredString(forKey: "api.base-url")  // API_BASE_URL
```

## Traces

```swift
let answer = try await Tracing.withSpan("load profile") { span in
  span.setAttribute("profile.source", "origin")
  return try await Fetcher.global.fetch(upstream)
}
```

With `"observability": { "traces": { "enabled": true } }` in `wrangler.jsonc`, the span appears in the trace of the request, and the `fetch` in it below. It ends when the closure returns or throws. Spans can contain each other and run at the same time. Attributes are stored with the trace, so leave out secrets and personal data. An error sets the status of the span, which the runtime sends to OpenTelemetry but does not show in the dashboard.

With Embedded Swift, tasks that go on at the very same time can appear in each other's spans.

A current `wrangler dev` records spans too, without that setting. They are listed at `/cdn-cgi/local/explorer` of the local server.

## Limits

- Bodies are read into memory unless you ask for a stream. Implement `Worker.maximumBodySize(for:)` to refuse long requests with status 413, and `responseToUnreadableBody` to answer when a client breaks off. Neither applies where `streamsBody` returns `true`: use `stream.bytes(maximumSize:)` or `form(maximumSize:)` there, or count the bytes.
- Images covers transformations, not the images that Cloudflare stores. Browser Run covers Quick Actions, not Puppeteer or sessions.
- RPC carries data only: no functions, streams or objects with methods.
- `Int` is 32 bits in WebAssembly. Milliseconds since 1970 do not fit, so times are `Int64`. Converting a larger number to `Int` stops the Worker.
- `env` and what you get from it are valid only during the request. Do not keep them in globals.

## When Swift stops

An index out of range, an integer that overflows or a `fatalError` stops the WebAssembly instance, and it cannot run again. A JavaScript error does the same if you call JavaScriptKit yourself without `throws`. `worker.js` then writes the error to the log and ends the isolate, so that the next request starts in a new one. The other requests that the isolate was working on fail too, so throw an error for what a request can cause. With Embedded Swift the log shows where it stopped only as `RuntimeError`, without the message.

`wrangler dev` starts its runtime again after this, and requests fail until it is back. A workflow that stopped this way stays `running` there.

## Setup

[`Examples/Basic`](Examples/Basic) is a complete project. Copy `build.sh`, `worker/index.js`, `wrangler.jsonc` and `package.json` from it. Your package must depend on JavaScriptKit itself too, because `build.sh` uses its plugin:

```swift
.package(url: "https://github.com/swiftwasm/JavaScriptKit.git", from: "0.66.0"),
```

In `build.sh`, set `PRODUCT` to the name of your executable target. In `worker/index.js`, export your own classes, or none:

```js
import { durableObject, entrypoint, workflow } from "./generated/worker.js";

export { default } from "./generated/worker.js";
export const Counter = durableObject("Counter");
```

`npm run build` writes `worker/generated`: your module, and the JavaScript of this library from the same version as its Swift code. Do not edit or commit it. It needs wrangler 4.87.0 or later. `compatibility_date` must be 2025-05-05 or later, because JavaScriptKit needs `FinalizationRegistry`. Turn on this setting in your target, because `Env` must stay on the caller's side of an `async` call:

```swift
swiftSettings: [.enableUpcomingFeature("NonisolatedNonsendingByDefault")]
```

The example is about 5.6 MB, or 1.1 MB with Embedded Swift, which includes the typed queries. Workers allows [64 MiB before compression](https://developers.cloudflare.com/workers/platform/limits/#worker-size) on every plan. FoundationEssentials adds about 4 MB. Foundation adds about 42 MB, so prefer FoundationEssentials: a larger module takes longer to start and uses more of the 128 MB of memory.

## Updating

Raise the version of the package and build again. The JavaScript in `worker/generated` changes with it.

A project from 0.8.0 or earlier has that JavaScript in its own `worker/index.js`, which no longer works: every request fails, and the log says that the JavaScript does not fit. Change it once:

1. Replace `build.sh` with the one from the [example](Examples/Basic/build.sh), and set `PRODUCT` to the name of your target.
2. Replace `worker/index.js` as shown in [Setup](#setup), and keep your own `export const` lines.
3. Update wrangler to 4.87.0 or later.
4. In your `Package.swift`, ask for JavaScriptKit `from: "0.66.0"`.
5. Give your Durable Objects `init(state: DurableObjectState, env: Env)` instead of `init(storage:env:)`. The storage is `state.storage`.
6. Raise `compatibility_date` in `wrangler.jsonc` to 2025-05-05 or later.

## Embedded Swift

Embedded Swift makes the module much smaller. The API is the same, except for the limits of [typed queries](#typed-queries).

Link the Unicode tables with `linkerSettings: [.linkedLibrary("swiftUnicodeDataTables")]`, and build with `--swift-sdk swift-6.4.4-RELEASE_wasm-embedded`. The example does both when you run `SWIFT_SDK=swift-6.4.4-RELEASE_wasm-embedded npm run build`.

Each call from JavaScript into Swift, and so each `await` of a binding, leaks about 100 bytes with Embedded Swift ([#84](https://github.com/swift-cloudflare/swift-cloudflare-workers/issues/84)). A million writes to a stream use up the 128 MB of a Worker, so build without it for long streams.

Embedded Swift has no `Task.sleep`. This library adds the form that you need most, `try await Task.sleep(for: .seconds(1))`, so it works in a file that imports `CloudflareWorkers`. Those with `nanoseconds:`, `until:`, `tolerance:` or `clock:` are missing.

Embedded Swift has no key paths, no `Codable` and no casts to protocols. The log shows `unknown error` for your own error types, so throw `DescribedError` where the text matters.

## Development

Needs Swift 6.4.4 from [swiftly](https://www.swift.org/install/), its Swift SDK for WebAssembly, Node.js, and optionally `wasm-opt` from binaryen, which makes the module smaller.

```bash
swift package --traits StructuredQueries --disable-sandbox --swift-sdk swift-6.4.4-RELEASE_wasm js test --environment node
```

```bash
cd Examples/Basic && npm install && npm run build && npm test
```

## Similar projects

- [WorkerKit](https://github.com/sevki/WorkerKit) follows workers-rs and covers much more, including R2, email and Durable Objects.
- [swift-workers](https://github.com/k2wanko/swift-workers) generates a typed `Env` from `wrangler.jsonc`.
- [swift-web-cloudflare](https://github.com/1amageek/swift-web-cloudflare) runs SwiftWeb applications on Workers.
