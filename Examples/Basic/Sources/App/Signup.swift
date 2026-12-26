import CloudflareWorkers

/// Waits for a confirmation between two steps.
struct Signup: Workflow {
  let env: Env

  init(env: Env) { self.env = env }

  func run(_ event: WorkflowEvent, step: WorkflowStep) async throws -> String? {
    if event.payload == #""refuse""# {
      try await step.run("refuse") { throw NonRetryableError("refused") }
    }
    if event.payload == #""trap""# {
      try await step.run("trap") { fatalError("trapped in a workflow") }
    }
    // The first try fails, and the second one finds the mark of the first.
    let cache = try env.kv(.cache)
    let key = "signup-\(event.instanceID)"
    let greeting = try await step.run("greet", retries: WorkflowRetries(limit: 2, delay: .milliseconds(10), backoff: .constant)) {
      guard try await cache.get(key) != nil else {
        try await cache.put(key, "tried")
        throw DescribedError("try again")
      }
      return "hello \(event.payload)"
    }
    try await step.sleep("pause", for: .milliseconds(10))
    let answer = try await step.waitForEvent("confirm", type: "confirmed", timeout: .seconds(60))
    return "[\"\(greeting.filter { $0 != "\"" })\",\(answer)]"
  }
}
