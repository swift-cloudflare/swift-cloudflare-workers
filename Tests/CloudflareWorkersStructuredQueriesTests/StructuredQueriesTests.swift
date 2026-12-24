// The tests need the `StructuredQueries` trait. Without it this target is empty.
#if StructuredQueries
import Foundation
import JavaScriptEventLoop
import JavaScriptKit
import StructuredQueries
import Testing

@testable import CloudflareWorkers
@testable import CloudflareWorkersStructuredQueries

@Table struct Reminder: Equatable {
  let id: Int
  var title = ""
  var isCompleted = false
  var priority: Int?
  var listID: Int
}

@Table struct RemindersList: Equatable {
  let id: Int
  var title = ""
}

@Table struct Event: Equatable {
  let id: UUID
  var date: Date
  var size: Int64
  var ratio: Double
  var data: [UInt8]
}

struct Unencodable: Error {}

/// Records what it receives and answers `raw` with `rows`. It does not run the SQL.
func makeD1(rows: String = "[]") throws -> D1Database {
  let database = """
    (() => {
      const log = [];
      const statement = (sql, values) => ({
        sql, values, bind: (...values) => statement(sql, values),
        async all() { log.push({ sql, values, method: "all" }); return { success: true, results: [], meta: { changes: 2 } }; },
        async raw() { log.push({ sql, values, method: "raw" }); return \(rows); },
      });
      return { log, prepare: (sql) => statement(sql, null) };
    })()
    """
  return try Env(object: JSObject.global.eval!("({ DB: \(database) })").object!).d1("DB")
}

func log(_ database: D1Database) -> String? {
  JSObject.global.JSON.object?.stringify?(database.object["log"]).string
}

@Suite struct StructuredQueriesOnD1 {
  @Test func bindsTheValuesOfAQuery() throws {
    let title = "'; DROP TABLE reminders; --"
    let statement = try SQLStatement(Reminder.where { $0.title.eq(title) && $0.isCompleted.eq(true) && $0.listID.eq(7) })
    #expect(!statement.sql.contains("DROP"))
    #expect(statement.sql.count { $0 == "?" } == 3)
    #expect(statement.bindings == [.text(title), 1, 7])
  }

  // D1 は数値をすべて REAL で渡す。CAST がないと整数の割り算が小数になり、INTEGER の列に 3.5 が入る。
  // + がないと、TEXT の列との比較で 7 が '007' にも一致する。
  @Test func bindsIntegersAsIntegers() throws {
    let update = try SQLStatement(Reminder.update { $0.listID /= 2 })
    #expect(update.sql.contains("+CAST(? AS INTEGER)"))
    #expect(update.bindings == [2])
    let others = try SQLStatement(Event.where { $0.ratio.eq(0.5) && $0.data.eq([1]) })
    #expect(!others.sql.contains("CAST"))
  }

  // SQLite のドライバーと同じ形で保存する。同じデータベースを両方から読めるようにするため。
  @Test func bindsEachTypeAsTheSQLiteDriverDoes() throws {
    #expect(try SQLValue(QueryBinding.bool(false)) == 0)
    #expect(try SQLValue(QueryBinding.date(Date(timeIntervalSince1970: 86_400.5))) == "1970-01-02 00:00:00.500")
    #expect(try SQLValue(QueryBinding.uuid(UUID(uuidString: "DEADBEEF-DEAD-BEEF-DEAD-BEEFDEADBEEF")!)) == "deadbeef-dead-beef-dead-beefdeadbeef")
    #expect(try SQLValue(QueryBinding.uint(7)) == 7)
    #expect(try SQLValue(QueryBinding.blob([0, 255])) == .blob([0, 255]))
    #expect(try SQLValue(QueryBinding.double(0.5)) == .real(0.5))
    #expect(try SQLValue(QueryBinding.null) == nil)
  }

  @Test func refusesAValueThatCannotBeBound() async throws {
    #expect(throws: WorkersError.unsupportedNumber) { _ = try SQLValue(QueryBinding.uint(.max)) }
    #expect(throws: Unencodable.self) { _ = try SQLValue(QueryBinding.invalid(Unencodable())) }
    // 2^53 を超える整数は、中核が送る前に断る。
    let database = try makeD1()
    await #expect(throws: WorkersError.unsupportedNumber) {
      try await database.fetchAll(Event.where { $0.size.eq(Int64(1) << 60) })
    }
    #expect(log(database) == "[]")
  }

  @Test func readsTheRowsOfATable() async throws {
    let database = try makeD1(rows: #"[[1, "牛乳", 0, null, 7], [2, "", 1, 3, 7]]"#)
    let reminders = try await database.fetchAll(Reminder.where { $0.listID.eq(7) })
    #expect(
      reminders == [
        Reminder(id: 1, title: "牛乳", isCompleted: false, priority: nil, listID: 7),
        Reminder(id: 2, title: "", isCompleted: true, priority: 3, listID: 7),
      ])
    #expect(log(database)?.hasSuffix(#""values":[7],"method":"raw"}]"#) == true)
  }

  // all() は行をオブジェクトで返すので、reminders.id と remindersLists.id が 1 つに潰れる。raw() の配列を位置で読む。
  @Test func readsJoinedTablesWithColumnsOfTheSameName() async throws {
    let database = try makeD1(rows: #"[[1, "牛乳", 0, null, 7, 7, "買い物"]]"#)
    let rows = try await database.fetchAll(Reminder.join(RemindersList.all) { $0.listID.eq($1.id) })
    #expect(rows.count == 1)
    #expect(rows[0].0 == Reminder(id: 1, title: "牛乳", listID: 7))
    #expect(rows[0].1 == RemindersList(id: 7, title: "買い物"))
  }

  @Test func readsSelectedColumns() async throws {
    let database = try makeD1(rows: #"[[1, 3], [2, null]]"#)
    let rows = try await database.fetchAll(Reminder.select { ($0.id, $0.priority) })
    #expect(rows.map(\.0) == [1, 2])
    #expect(rows.map(\.1) == [3, nil])
    let titles = try await makeD1(rows: #"[["a"], ["b"]]"#).fetchAll(Reminder.select(\.title))
    #expect(titles == ["a", "b"])
  }

  @Test func readsDatesNumbersAndBytes() async throws {
    let id = "deadbeef-dead-beef-dead-beefdeadbeef"
    // 小数のない REAL は整数として届く。
    let database = try makeD1(rows: #"[["\#(id)", "1970-01-02 00:00:00.500", 9007199254740991, 2, [0, 255]], ["\#(id)", "1970-01-02 00:00:00", 0, 0.5, []]]"#)
    let events = try await database.fetchAll(Event.all)
    #expect(
      events == [
        Event(id: UUID(uuidString: id)!, date: Date(timeIntervalSince1970: 86_400.5), size: 9_007_199_254_740_991, ratio: 2, data: [0, 255]),
        Event(id: UUID(uuidString: id)!, date: Date(timeIntervalSince1970: 86_400), size: 0, ratio: 0.5, data: []),
      ])
  }

  @Test(arguments: [
    #"[[1, null, 0, null, 7]]"#,  // NULL where the type has no optional
    #"[[1, "a", 0, null]]"#,  // fewer columns than the type
    #"[["1", "a", 0, null, 7]]"#,  // text for an integer
    #"[[2 ** 60, "a", 0, null, 7]]"#,  // an integer that may have changed on the way
    #"[[2 ** 40, "a", 0, null, 7]]"#,  // more than the 32 bits of Int
    #"[[1.5, "a", 0, null, 7]]"#,
  ])
  func refusesARowThatDoesNotFitTheType(rows: String) async throws {
    let database = try makeD1(rows: rows)
    await #expect(throws: (any Error).self) { try await database.fetchAll(Reminder.all) }
  }

  @Test func refusesTextThatIsNoDateOrUUID() {
    #expect(throws: QueryDecodingError.self) { var decoder = D1QueryDecoder(values: ["yesterday"]); _ = try decoder.decode(Date.self) }
    #expect(throws: QueryDecodingError.self) { var decoder = D1QueryDecoder(values: ["x"]); _ = try decoder.decode(UUID.self) }
    #expect(throws: QueryDecodingError.self) { var decoder = D1QueryDecoder(values: [-1]); _ = try decoder.decode(UInt64.self) }
  }

  // Foundation は 10 桁まで Int に読み込むので、Int が 32 ビットの Wasm では桁あふれで Worker が止まる。
  @Test(arguments: ["9999999999", "9999999999-01-01 00:00:00", "1970-01-01 00:00:00.9999999999"])
  func refusesADateWithTooManyDigits(text: String) {
    #expect(throws: QueryDecodingError.self) { var decoder = D1QueryDecoder(values: [.text(text)]); _ = try decoder.decode(Date.self) }
  }

  @Test func runsAQueryWithoutRows() async throws {
    let database = try makeD1()
    let result = try await database.run(Reminder.where { $0.isCompleted }.delete())
    #expect(result.changes == 2)
    #expect(log(database)?.hasPrefix(#"[{"sql":"DELETE FROM \"reminders\""#) == true)
    #expect(log(database)?.hasSuffix(#""values":null,"method":"all"}]"#) == true)
  }

  @Test func asksNothingForAnEmptyQuery() async throws {
    let database = try makeD1()
    #expect(try await database.fetchAll(Reminder.none).isEmpty)
    #expect(try await database.run(Reminder.none.delete()) == D1Result(rows: [], changes: 0))
    #expect(try await database.run(RemindersList.insert { [RemindersList]() }) == D1Result(rows: [], changes: 0))
    #expect(log(database) == "[]")
    #expect(throws: DescribedError.self) { _ = try SQLStatement(Reminder.none.delete()) }
  }

  // Optional は missingRequiredColumn を nil と読むので、列が足りないことに気づけない。
  @Test func refusesAMissingColumnThatIsOptional() async throws {
    let database = try makeD1(rows: "[[1]]")
    await #expect(throws: QueryDecodingError.self) { try await database.fetchAll(Reminder.select { ($0.id, $0.priority) }) }
  }
}
#endif
