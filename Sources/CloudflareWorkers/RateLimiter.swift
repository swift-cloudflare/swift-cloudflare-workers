import JavaScriptKit

/// Counts calls for each key. The counts are local to a Cloudflare location, so the limit is approximate.
public struct RateLimiter {
  let object: JSObject

  /// Counts a call for `key`. Returns `false` when the key is over the limit in `wrangler.jsonc`.
  public func allows(_ key: String) async throws(WorkersError) -> Bool {
    guard let success = try await object.callAsync("limit", [makeObject(["key": key])]).object?["success"].boolean else {
      throw .unexpectedValue("limit")
    }
    return success
  }
}
