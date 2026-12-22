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
    try await database.run("SQL", ["a\0b", 7, nil, .real(0.5), .blob([1, 2])])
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
    await #expect(throws: WorkersError.unsupportedNumber) { try await database.run("SQL", [value]) }
    await #expect(throws: WorkersError.unsupportedNumber) { try await database.batch([D1Statement("SQL"), D1Statement("SQL", [value])]) }
    #expect(database.object["log"].object!.length.number == 0)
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
    let results = try await database.batch([D1Statement("A", [1]), D1Statement("B")])
    #expect(results.map(\.changes) == [1, 1])
    #expect(database.object["log"].object![1].object!["sql"].string == "B")
    #expect(try await database.batch([]).isEmpty)
  }

  @Test func refusesAResultWithoutTheNumberOfChanges() async throws {
    let database = try makeD1(changes: "undefined")
    await #expect(throws: WorkersError.unexpectedValue("D1Result")) { try await database.run("SQL") }
  }
}
