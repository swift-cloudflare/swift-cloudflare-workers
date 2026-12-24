import CloudflareWorkers

/// Returns one line for each check, which `test.mjs` compares.
func checkRPC(_ env: Env) async throws -> String {
  var lines: [String] = []
  let tools = try env.service("TOOLS")
  let value: RPCValue = [
    "text": "値", "empty": nil, "flag": true, "numbers": [1, -2.5], "bytes": .bytes([0, 255]), "date": .date(milliseconds: 1_800_000_000_001),
    "constructor": "x",
  ]
  let echoed = try await tools.call("echo", value, "二")
  lines.append("echo \(echoed == [2, value, "二"]) \(try await tools.call("echo") == [0])")
  do {
    try await tools.call("fail", "no such thing")
  } catch .javaScript(let name, let message) {
    lines.append("error \(name) \(message)")
  }
  do {
    try await tools.call("unknown")
  } catch {
    lines.append("unknown")
  }
  do {
    try await tools.call("hidden")
  } catch {
    lines.append("hidden")
  }

  let counter = try env.durableObjects(.counters).object(named: "rpc")
  try await counter.call("add", 5)
  let count = try await counter.call("add", 2).integer ?? 0
  let description = try await counter.call("describe")
  lines.append("count \(count) \(description["name"]?.text ?? "") \(description["count"]?.integer ?? 0)")
  do {
    try await counter.call("add", "x")
  } catch .javaScript(let name, let message) {
    lines.append("refused \(name) \(message)")
  }
  return lines.joined(separator: "\n")
}
