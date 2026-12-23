import JavaScriptEventLoop
import JavaScriptKit
import Testing

@testable import CloudflareWorkers

/// Records what it receives and answers with `results`. The example checks the SQL on a real database.
func makeD1(results: String = "[]", changes: String = "0") throws -> D1Database {
  let database = """
    (() => {
      const answer = () => ({ success: true, results: \(results), meta: { changes: \(changes) } });
      const statement = (sql, values) => ({ sql, values, bind: (...values) => statement(sql, values), async all() { log.push(this); return answer(); } });
      const log = [];
      return { log, prepare: (sql) => statement(sql, null), async batch(all) { log.push(...all); return all.map(answer); } };
    })()
    """
  return try Env(object: evaluate("{ DB: \(database) }")).d1("DB")
}

@Suite struct D1 {
  @Test func bindsEachTypeAsItsJavaScriptValue() async throws {
    let database = try makeD1()
    try await database.run(D1Statement(rawSQL: "SQL", ["a\0b", 7, nil, .real(0.5), .blob([1, 2])]))
    let statement = database.object["log"].object![0].object!
    #expect(statement["sql"].string == "SQL")
    let values = statement["values"].object!
    #expect(values[0].string == "a\0b")
    #expect(values[1].number == 7)
    #expect(values[2].isNull)
    #expect(values[3].number == 0.5)
    #expect(values[4].object?.length.number == 2)
  }

  @Test(arguments: [.integer(9_007_199_254_740_992), .integer(.min), .real(.nan), .real(.infinity)] as [D1Value])
  func refusesANumberThatWouldChange(value: D1Value) async throws {
    let database = try makeD1()
    await #expect(throws: WorkersError.unsupportedNumber) { try await database.run("SELECT \(value)") }
    await #expect(throws: WorkersError.unsupportedNumber) { try await database.batch(["SQL", D1Statement(rawSQL: "SQL", [value])]) }
    #expect(database.object["log"].object!.length.number == 0)
  }

  // 補間した値は SQL の文字列に入らない。入力で文が変わらないことは、サンプルが本物のデータベースで確かめる。
  @Test func bindsWhatIsInterpolated() {
    let name = "'; DROP TABLE users; --"
    let age: Int? = nil
    let statement: D1Statement = "SELECT * FROM users WHERE name = \(name) AND age IS \(age) AND active = \(true) AND note = \("a\(name)")"
    #expect(statement.sql == "SELECT * FROM users WHERE name = ? AND age IS ? AND active = ? AND note = ?")
    #expect(statement.bindings == [.text(name), nil, 1, .text("a" + name)])
  }

  @Test func bindsEachTypeThatIsInterpolated() {
    let statement: D1Statement = "\("a") \(7) \(Int64(8)) \(0.5) \(false) \([UInt8]([1, 2])) \(D1Value.null)"
    #expect(statement == D1Statement(rawSQL: "? ? ? ? ? ? ?", ["a", 7, 8, .real(0.5), 0, .blob([1, 2]), nil]))
  }

  @Test func joinsStatementsWithTheirBindings() {
    let filter: D1Statement = "score > \(1.5)"
    let statement: D1Statement = "SELECT \(7) FROM t WHERE \(filter) LIMIT \(3)"
    #expect(statement == D1Statement(rawSQL: "SELECT ? FROM t WHERE score > ? LIMIT ?", [7, .real(1.5), 3]))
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

  @Test func refusesAResultWithoutTheNumberOfChanges() async throws {
    let database = try makeD1(changes: "undefined")
    await #expect(throws: WorkersError.unexpectedValue("D1Result")) { try await database.run("SQL") }
  }
}
