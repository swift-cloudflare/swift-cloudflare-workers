import CloudflareWorkers

struct NotAllowed: Error {}

@main
struct App: Worker {
  func fetch(_ request: Request, env: Env, context: ExecutionContext) async throws -> Response {
    switch (request.method, request.path) {
    case (.get, "/"):
      return Response("\(try env.string("GREETING")), \(request.query("name") ?? "world")")

    case (.get, "/variables"):
      return Response(env.variables.keys.sorted().joined(separator: ","))

    case (.get, "/kv"):
      let key = request.query("key") ?? "default"
      guard let value = try await env.kv(.cache).get(key) else { return Response("Not Found", status: .notFound) }
      return Response(value)

    case (.put, "/kv"):
      try await env.kv(.cache).put(request.query("key") ?? "default", request.text, expirationTTL: 60)
      return Response(status: .noContent)

    case (.post, "/echo"):
      return Response(headers: request.headers, body: request.body)

    case (.get, "/proxy"):
      let upstream = try Request(url: request.query("url") ?? "")
      return try await Fetcher.global.fetch(upstream)

    case (.get, "/later"):
      let cache = try env.kv(.cache)
      let id = request.query("id") ?? ""
      try context.waitUntil { try await cache.put("later-\(id)", "done \(id)") }
      return Response("accepted \(id)")

    case (.post, "/jobs"):
      try await env.queue(.jobs).send(.text(request.text))
      return Response("queued", status: .accepted)

    case (.get, "/fail"):
      throw NotAllowed()

    default:
      return Response("Not Found", status: .notFound)
    }
  }

  func queue(_ batch: MessageBatch, env: Env, context: ExecutionContext) async throws {
    let cache = try env.kv(.cache)
    for message in batch.messages {
      guard case .text(let name) = message.content else { continue }
      let job = Job(name)
      if job == .flaky && message.attempts == 1 {
        try message.retry()
        continue
      }
      try await cache.put("job-\(job.name)", "attempt \(message.attempts)")
    }
  }

  func scheduled(_ event: ScheduledEvent, env: Env, context: ExecutionContext) async throws {
    try await env.kv(.cache).put("cron", event.cron)
  }
}

extension KVNamespace.Name {
  static let cache: Self = "CACHE"
}

extension Queue.Name {
  static let jobs: Self = "JOBS"
}

struct Job: ExpressibleByStringLiteral, Equatable {
  let name: String

  init(_ name: String) { self.name = name }
  init(stringLiteral value: String) { name = value }

  static let flaky: Job = "flaky"
}
