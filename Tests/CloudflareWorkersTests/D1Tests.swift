import JavaScriptEventLoop
import JavaScriptKit
import Testing

@testable import CloudflareWorkers

/// Records what it receives and answers with `results`. The example checks the SQL on a real database.
func makeD1(results: String = "[]", changes: String = "0") throws -> D1Database {
  let database = """
    (() => {
      const answer = () => ({ success: true, results: \(results), meta: { changes: \(changes) } });
      const statement = (sql, values) => ({ sql, values, async raw() { return \(results); }, bind: (...values) => statement(sql, values), async all() { log.push(this); return answer(); } });
      const log = [];
      const database = (start, bookmark) => ({
        log, start, prepare: (sql) => statement(sql, null), async batch(all) { log.push(...all); return all.map(answer); },
        ...(start ? { getBookmark: () => log.length ? "b" + log.length : start.startsWith("first-") ? null : start } : { withSession: (start) => database(start) }),
      });
      return database();
    })()
    """
  return try Env(object: evaluate("{ DB: \(database) }")).d1("DB")
}

@Suite struct D1 {
  @Test func bindsEachTypeAsItsJavaScriptValue() async throws {
    let database = try makeD1()
    try await database.run(SQLStatement(rawSQL: "SQL", ["a\0b", 7, nil, .real(0.5), .blob([1, 2])]))
    let statement = database.object["log"].object![0].object!
    #expect(statement["sql"].string == "SQL")
    let values = statement["values"].object!
    #expect(values[0].string == "a\0b")
    #expect(values[1].number == 7)
    #expect(values[2].isNull)
    #expect(values[3].number == 0.5)
    #expect(values[4].object?.length.number == 2)
  }

  @Test(arguments: [.integer(9_007_199_254_740_992), .integer(.min), .real(.nan), .real(.infinity)] as [SQLValue])
  func refusesANumberThatWouldChange(value: SQLValue) async throws {
    let database = try makeD1()
    await #expect(throws: WorkersError.unsupportedNumber) { try await database.run("SELECT \(value)") }
    await #expect(throws: WorkersError.unsupportedNumber) { try await database.batch(["SQL", SQLStatement(rawSQL: "SQL", [value])]) }
    #expect(database.object["log"].object!.length.number == 0)
  }

  // 補間した値は SQL の文字列に入らない。入力で文が変わらないことは、サンプルが本物のデータベースで確かめる。
  @Test func bindsWhatIsInterpolated() {
    let name = "'; DROP TABLE users; --"
    let age: Int? = nil
    let statement: SQLStatement = "SELECT * FROM users WHERE name = \(name) AND age IS \(age) AND active = \(true) AND note = \("a\(name)")"
    #expect(statement.sql == "SELECT * FROM users WHERE name = ? AND age IS ? AND active = ? AND note = ?")
    #expect(statement.bindings == [.text(name), nil, 1, .text("a" + name)])
  }

  @Test func bindsEachTypeThatIsInterpolated() {
    let statement: SQLStatement = "\("a") \(7) \(Int64(8)) \(0.5) \(false) \([UInt8]([1, 2])) \(SQLValue.null)"
    #expect(statement == SQLStatement(rawSQL: "? ? ? ? ? ? ?", ["a", 7, 8, .real(0.5), 0, .blob([1, 2]), nil]))
  }

  @Test func joinsStatementsWithTheirBindings() {
    let filter: SQLStatement = "score > \(1.5)"
    let statement: SQLStatement = "SELECT \(7) FROM t WHERE \(filter) LIMIT \(3)"
    #expect(statement == SQLStatement(rawSQL: "SELECT ? FROM t WHERE score > ? LIMIT ?", [7, .real(1.5), 3]))
  }

  @Test func sendsWhatIsInterpolatedAsBindings() async throws {
    let database = try makeD1()
    try await database.run("INSERT INTO t VALUES (\("x' OR '1'='1"))")
    let statement = database.object["log"].object![0].object!
    #expect(statement["sql"].string == "INSERT INTO t VALUES (?)")
    #expect(statement["values"].object?[0].string == "x' OR '1'='1")
  }

  @Test func readsRowsByColumn() async throws {
    let result = try await makeD1(results: #"[{ t: "値", i: 3, r: 1.5, n: null, b: [0, 255] }, { t: "", i: 2 ** 60, r: 2, n: 1, b: null }]"#, changes: "4")
      .run("SQL")
    #expect(result.changes == 4)
    let row = result.rows[0]
    #expect(row.columns == ["t", "i", "r", "n", "b"])
    #expect(try row.text("t") == "値")
    #expect(try row.integer("i") == 3)
    #expect(try row.real("r") == 1.5)
    #expect(try row.text("n") == nil)
    #expect(try row.blob("b") == [0, 255])
    #expect(try result.rows[1].real("r") == 2)
    // 2^53 を超える整数は、ランタイムから届いた時点で値が変わっているかもしれない。
    #expect(throws: WorkersError.unexpectedValue("i")) { _ = try result.rows[1].integer("i") }
    #expect(throws: WorkersError.unexpectedValue("t")) { _ = try row.integer("t") }
    #expect(throws: WorkersError.unexpectedValue("missing")) { _ = try row.text("missing") }
  }

  @Test func returnsAResultForEachStatement() async throws {
    let database = try makeD1(changes: "1")
    let results = try await database.batch(["A \(1)", "B"])
    #expect(results.map(\.changes) == [1, 1])
    #expect(database.object["log"].object![1].object!["sql"].string == "B")
    #expect(try await database.batch([]).isEmpty)
  }

  @Test func readsHowTheQueryRan() async throws {
    let meta = "{ changes: 0, last_row_id: 2 ** 40, rows_read: 3, rows_written: 4, duration: 0.5, size_after: 2 ** 33, served_by_region: 'WEUR', served_by_primary: false }"
    let result = try D1Result(evaluate("{ results: [], meta: \(meta) }").jsValue)
    var expected = D1Metadata()
    expected.lastRowID = 1 << 40
    expected.rowsRead = 3
    expected.rowsWritten = 4
    expected.durationMilliseconds = 0.5
    expected.databaseSize = 1 << 33
    expected.region = "WEUR"
    expected.isPrimary = false
    #expect(result.metadata == expected)
    #expect(try D1Result(evaluate("{ results: [], meta: { changes: 0, last_row_id: 2 ** 53 } }").jsValue).metadata.lastRowID == nil)
    #expect(try D1Result(evaluate("{ results: [], meta: { changes: 0 } }").jsValue).metadata == D1Metadata())
  }

  @Test func runsTheQueriesOfASession() async throws {
    let database = try makeD1()
    #expect(database.bookmark == nil)
    for (start, sent) in [(D1SessionStart.anywhere, "first-unconstrained"), (.primary, "first-primary"), (.bookmark("x"), "x")] {
      #expect(try database.session(from: start).object["start"].string == sent)
    }
    #expect(try database.session(from: .bookmark("x")).bookmark == "x")
    let session = try database.session()
    #expect(throws: WorkersError.self) { _ = try session.session() }
    #expect(session.bookmark == nil)
    try await session.run("SELECT 1")
    #expect(session.bookmark == "b1")
  }

  @Test func readsRowsInTheOrderOfTheColumns() async throws {
    #expect(try await makeD1(results: "[[1, 'a', null], [1.5, [0], '']]").rows("SELECT 1") == [[1, "a", nil], [.real(1.5), .blob([0]), ""]])
    await #expect(throws: WorkersError.unexpectedValue("raw")) { _ = try await makeD1(results: "null").rows("SELECT 1") }
  }

  @Test func refusesAResultWithoutTheNumberOfChanges() async throws {
    let database = try makeD1(changes: "undefined")
    await #expect(throws: WorkersError.unexpectedValue("D1Result")) { try await database.run("SQL") }
  }
}
