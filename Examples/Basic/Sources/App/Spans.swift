import CloudflareWorkers

/// Makes the spans whose parents `test.mjs` compares. Each `get` makes one of the runtime, below the span it belongs to.
func checkSpans(_ request: Request, env: Env, context: ExecutionContext) async throws -> Response {
  let cache = try env.kv(.cache)
  func get(_ key: String) async throws { _ = try await cache.get(key) }

  let inner = try await Tracing.withSpan("outer") { span in
    span.setAttribute("text", "値")
    span.setAttribute("number", 1.5)
    span.setAttribute("flag", span.isTraced)
    try await get("outer1")
    let inner = try await Tracing.withSpan("inner") { _ in
      try await get("inner1")
      try await get("inner2")
      return "inner"
    }
    try await get("outer2")
    return inner
  }
  try await get("after outer")

  do {
    try await Tracing.withSpan("throws") { _ in
      try await get("throws1")
      throw DescribedError("no")
    }
  } catch {
    try await get("after throws")
  }
  try await Tracing.withSpan("handled") { $0.setError("handled it") }

  try await Tracing.withSpan("starts") { _ in
    try context.waitUntil {
      try await get("later1")
      try await get("later2")
    }
  }

  #if hasFeature(Embedded)
  return Response("\(inner)")
  #else
  // Embedded Swift can mix up what runs at the same time.
  for name in ["a", "b"] {
    try context.waitUntil {
      try await Tracing.withSpan(name) { _ in for index in 1...3 { try await get("\(name)\(index)") } }
      try await get("after \(name)")
    }
  }
  let upstream = try Request(url: request.query("url") ?? "")
  try await Tracing.withSpan("children") { _ in
    async let x = Tracing.withSpan("x") { _ in try await twice(upstream) }
    async let y = Tracing.withSpan("y") { _ in try await twice(upstream) }
    _ = try await (x, y)
  }
  return Response("\(inner) concurrent")
  #endif
}

#if !hasFeature(Embedded)
private func twice(_ request: Request) async throws {
  for _ in 1...2 { _ = try await Fetcher.global.fetch(request) }
}
#endif
