import CloudflareWorkers

/// Returns one line for each check, which `test.mjs` compares.
func checkKV(_ cache: KVNamespace) async throws -> String {
  var lines: [String] = []
  try await cache.put("meta/a", "値", expirationMilliseconds: 2_000_000_000_000, metadata: #"{"owner":"健康"}"#)
  try await cache.put("meta/b", [0, 255])
  let a = try await cache.getWithMetadata("meta/a", cacheTTL: 60)
  lines.append("text \(a?.value ?? "") \(a?.metadata ?? "")")
  let b = try await cache.bytesWithMetadata("meta/b")
  lines.append("bytes \(b?.value == [0, 255]) \(b?.metadata == nil)")
  lines.append("missing \(try await cache.getWithMetadata("meta/none") == nil)")
  try await cache.put("meta/c", "")
  let many = try await cache.get(["meta/a", "meta/none", "meta/c"])
  lines.append("many \(many.count) \(many[0] ?? "") \(many[1] == nil) \(many[2] == "")")
  lines.append("many with metadata \(try await cache.getWithMetadata(["meta/none", "meta/a"])[1]?.metadata ?? "")")
  for key in try await cache.list(prefix: "meta/").keys {
    lines.append("key \(key.name) \(key.expirationMilliseconds ?? 0) \(key.metadata ?? "none")")
  }
  return lines.joined(separator: "\n")
}
