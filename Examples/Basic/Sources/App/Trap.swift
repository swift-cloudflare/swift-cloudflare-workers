import CloudflareWorkers
import JavaScriptKit

/// Differs between isolates.
let isolateID = "\(UInt64.random(in: 0 ... .max))"

/// Breaks the WebAssembly instance on purpose, so that `test.mjs` can check that the next request gets a new one.
func trap(_ kind: String?, env: Env) async throws {
  switch kind {
  case "later":
    _ = try await env.kv(.cache).get("missing")
    fatalError("trapped later")
  case "error":
    // Without `throws`, the JavaScript error goes through the Swift code.
    _ = JSObject.global.JSON.object?.parse?("{")
  default:
    fatalError("trapped")
  }
}
