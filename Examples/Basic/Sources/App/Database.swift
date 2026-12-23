import CloudflareWorkers

/// Returns one line for each check, which `test.mjs` compares.
func checkD1(_ database: D1Database) async throws -> String {
  var lines: [String] = []
  try await database.run("CREATE TABLE accounts (id TEXT PRIMARY KEY, balance INTEGER NOT NULL, note TEXT, data BLOB, rate REAL)")

  let id = "健康\0"
  let note: String? = nil
  let inserted = try await database.run(
    """
    INSERT INTO accounts (id, balance, note, data, rate)
    VALUES (\(id), \(Int64(9_007_199_254_740_991)), \(note), \([UInt8]([0, 255, 7])), \(0.5)) RETURNING id
    """)
  lines.append("inserted \(inserted.changes) \(try inserted.rows[0].text("id") == "健康\0")")

  let row = try await database.run("SELECT * FROM accounts WHERE id = \(id)").rows[0]
  lines.append("read \(try row.integer("balance") ?? 0) \(try row.text("note") == nil) \(try row.blob("data") ?? [] == [0, 255, 7]) \(try row.real("rate") == 0.5)")
  lines.append("type \(try await database.run("SELECT typeof(balance) AS type FROM accounts").rows[0].text("type") ?? "")")
  lines.append("empty \(try await database.run("SELECT * FROM accounts WHERE id = 'none'").rows.count)")

  // The third statement runs only where the one before it changed a row.
  for expected in [Int64(9_007_199_254_740_991), 0] {
    let results = try await database.batch([
      "INSERT INTO accounts (id, balance) VALUES (\("b\(expected)"), 0)",
      "UPDATE accounts SET balance = 1 WHERE id = \(id) AND balance = \(expected)",
      "UPDATE accounts SET note = 'won' WHERE id = \("b\(expected)") AND changes() = 1 RETURNING note",
    ])
    lines.append("batch \(results.map { String($0.changes) }.joined(separator: ",")) \(results[2].rows.count)")
  }

  do {
    try await database.batch([
      "INSERT INTO accounts (id, balance) VALUES ('rolled back', 0)",
      "INSERT INTO accounts (id, balance) VALUES (\(id), 0)",
    ])
  } catch .javaScript(_, let message) {
    lines.append("refused \(message.hasPrefix("D1_ERROR: UNIQUE constraint failed: accounts.id"))")
  }
  lines.append("rolled back \(try await database.run("SELECT 1 FROM accounts WHERE id = 'rolled back'").rows.isEmpty)")

  // Text that would change the statement if it became part of the SQL.
  let hostile = "x' OR '1'='1"
  try await database.run("INSERT INTO accounts (id, balance, note) VALUES (\(hostile), 0, \("'); DROP TABLE accounts; --"))")
  let found = try await database.run("SELECT note FROM accounts WHERE id = \(hostile)").rows
  lines.append("bound \(found.count) \(try found[0].text("note") ?? "")")
  // `?1` binds one value in two places, which interpolation cannot write.
  let raw = D1Statement(rawSQL: "SELECT count(*) AS n FROM accounts WHERE id = ?1 OR note = ?1", [.text(hostile)])
  lines.append("raw \(try await database.run(raw).rows[0].integer("n") ?? 0)")
  return lines.joined(separator: "\n")
}
