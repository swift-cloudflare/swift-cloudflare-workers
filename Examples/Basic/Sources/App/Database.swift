import CloudflareWorkers

/// Returns one line for each check, which `test.mjs` compares.
func checkD1(_ database: D1Database) async throws -> String {
  var lines: [String] = []
  try await database.run("CREATE TABLE accounts (id TEXT PRIMARY KEY, balance INTEGER NOT NULL, note TEXT, data BLOB, rate REAL)")

  let insert = "INSERT INTO accounts (id, balance, note, data, rate) VALUES (?1, ?2, ?3, ?4, ?5) RETURNING id"
  let inserted = try await database.run(insert, ["健康\0", 9_007_199_254_740_991, nil, .blob([0, 255, 7]), .real(0.5)])
  lines.append("inserted \(inserted.changes) \(try inserted.rows[0].text("id") == "健康\0")")

  let row = try await database.run("SELECT * FROM accounts WHERE id = ?1", ["健康\0"]).rows[0]
  lines.append("read \(try row.integer("balance") ?? 0) \(try row.text("note") == nil) \(try row.blob("data") ?? [] == [0, 255, 7]) \(try row.real("rate") == 0.5)")
  lines.append("type \(try await database.run("SELECT typeof(balance) AS type FROM accounts").rows[0].text("type") ?? "")")
  lines.append("empty \(try await database.run("SELECT * FROM accounts WHERE id = 'none'").rows.count)")

  // The third statement runs only where the one before it changed a row.
  for expected in [Int64(9_007_199_254_740_991), 0] {
    let results = try await database.batch([
      D1Statement("INSERT INTO accounts (id, balance) VALUES (?1, 0)", [.text("b\(expected)")]),
      D1Statement("UPDATE accounts SET balance = 1 WHERE id = ?1 AND balance = ?2", ["健康\0", .integer(expected)]),
      D1Statement("UPDATE accounts SET note = 'won' WHERE id = ?1 AND changes() = 1 RETURNING note", [.text("b\(expected)")]),
    ])
    lines.append("batch \(results.map { String($0.changes) }.joined(separator: ",")) \(results[2].rows.count)")
  }

  do {
    try await database.batch([
      D1Statement("INSERT INTO accounts (id, balance) VALUES ('rolled back', 0)"),
      D1Statement("INSERT INTO accounts (id, balance) VALUES (?1, 0)", ["健康\0"]),
    ])
  } catch .javaScript(_, let message) {
    lines.append("refused \(message.hasPrefix("D1_ERROR: UNIQUE constraint failed: accounts.id"))")
  }
  lines.append("rolled back \(try await database.run("SELECT 1 FROM accounts WHERE id = 'rolled back'").rows.isEmpty)")
  return lines.joined(separator: "\n")
}
