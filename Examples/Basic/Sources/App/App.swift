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
      guard let value = try await env.kv("CACHE").get(key) else { return Response("Not Found", status: .notFound) }
      return Response(value)

    case (.put, "/kv"):
      try await env.kv("CACHE").put(request.query("key") ?? "default", request.text, expirationTTL: 60)
      return Response(status: .noContent)

    case (.post, "/echo"):
      return Response(headers: request.headers, body: request.body)

    case (.get, "/proxy"):
      let upstream = try Request(url: request.query("url") ?? "")
      return try await Fetcher.global.fetch(upstream)

    case (.get, "/later"):
      let cache = try env.kv("CACHE")
      let id = request.query("id") ?? ""
      try context.waitUntil { try await cache.put("later-\(id)", "done \(id)") }
      return Response("accepted \(id)")

    case (.get, "/fail"):
      throw NotAllowed()

    default:
      return Response("Not Found", status: .notFound)
    }
  }
}
