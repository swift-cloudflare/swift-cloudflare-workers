#if hasFeature(Embedded)
import CloudflareWorkers
import CloudflareWorkersStructuredQueries
import StructuredQueriesSQLite

@Table struct Reminder: Equatable {
  let id: Int
  var title = ""
  var isCompleted = false
  var priority: Int?
  var listID: Int
  var size: Int64 = 0
  var ratio = 0.5
  var data: [UInt8] = []
}

@Table struct RemindersList: Equatable {
  let id: Int
  var title = ""
}

enum A: AliasName { static let aliasName = "a" }
enum B: AliasName { static let aliasName = "b" }
enum C: AliasName { static let aliasName = "c" }

/// Returns one line for each check, which `test.mjs` compares.
func checkQueries(_ database: D1Database) async throws -> String {
  var lines: [String] = []
  try await database.run("CREATE TABLE remindersLists (id INTEGER PRIMARY KEY, title TEXT NOT NULL)")
  try await database.run(
    """
    CREATE TABLE reminders (id INTEGER PRIMARY KEY, title TEXT NOT NULL, isCompleted INTEGER NOT NULL, priority INTEGER,
      listID INTEGER NOT NULL, size INTEGER NOT NULL, ratio REAL NOT NULL, data BLOB NOT NULL)
    """)

  try await database.run(RemindersList.insert { RemindersList(id: 7, title: "買い物") })
  let hostile = "'; DROP TABLE reminders; --"
  let first = Reminder(id: 1, title: "牛乳\0", priority: 3, listID: 7, size: 9_007_199_254_740_991, ratio: 2, data: [0, 255])
  let second = Reminder(id: 2, title: hostile, isCompleted: true, listID: 7)
  lines.append("inserted \(try await database.run(Reminder.insert { first; second }).changes)")
  lines.append("drafts \(try await database.fetchAll(Reminder.insert { Reminder.Draft(title: "draft", listID: 8) }.returning(\.id))[0])")

  let rows = try await database.fetchAll(Reminder.where { $0.listID.eq(7) }.order(by: \.id))
  lines.append("rows \(rows == [first, second])")
  lines.append("bound \(try await database.fetchAll(Reminder.where { $0.title.eq(hostile) }.select(\.id))[0])")
  let columns = try await database.fetchAll(Reminder.order(by: \.id).select { ($0.id, $0.priority, $0.title.length()) })
  lines.append("columns \(columns.map { "\($0.0) \($0.1 ?? -1) \($0.2)" }.joined(separator: ", "))")
  let joined = try await database.fetchAll(Reminder.where { !$0.isCompleted }.join(RemindersList.all) { $0.listID.eq($1.id) })
  lines.append("joined \(joined.count) \(joined[0].0 == first) \(joined[0].1.title)")
  let missing = try await database.fetchAll(
    Reminder.where { $0.id.eq(3) }.leftJoin(RemindersList.all) { $0.listID.eq($1.id) }.select { ($0.title, $1.title) })
  lines.append("left joined \(missing[0].0) \(missing[0].1 == nil)")
  lines.append("count \(try await database.fetchAll(Reminder.where(\.isCompleted).count())[0])")

  // Without the cast that this library adds, 7 / 2 would be 3.5.
  lines.append("updated \(try await database.run(Reminder.where { $0.id.eq(1) }.update { $0.listID /= 2; $0.title += "!" }).changes)")
  let updated = try await database.fetchAll(Reminder.find(1).select { ($0.listID, $0.title) })
  lines.append("integer \(updated[0].0) \(updated[0].1 == "牛乳\0!")")

  // The most columns and tables that a query can have.
  let wide = try await database.fetchAll(
    Reminder.where { $0.id.eq(1) }.join(RemindersList.all) { $1.id.eq(7) }
      .select { ($0.id, $0.isCompleted, $0.priority, $0.listID, $0.size, $0.ratio, $0.data, $0.title, $1.id, $1.title) })
  lines.append("wide \(wide[0].0) \(!wide[0].1 && wide[0].2 == 3 && wide[0].3 == 3) \(wide[0].9) \(wide[0].4) \(Int(wide[0].5)) \(wide[0].6 == [0, 255])")
  let tables = try await database.fetchAll(
    Reminder.where { $0.id.eq(1) }.join(RemindersList.all) { $1.id.eq(7) }
      .join(RemindersList.as(A.self).all) { $2.id.eq($1.id) }
      .join(RemindersList.as(B.self).all) { $3.id.eq($1.id) }
      .join(RemindersList.as(C.self).all) { $4.id.eq($1.id) })
  lines.append("tables \(tables.count) \(tables[0].0.id == 1) \(tables[0].1.title) \(tables[0].2.title) \(tables[0].3.title) \(tables[0].4.title)")

  let statements = [try SQLStatement(Reminder.find(2).delete()), try SQLStatement(Reminder.all.count())]
  lines.append("batch \(try await database.batch(statements).map { String($0.changes) }.joined(separator: ","))")
  lines.append("nothing \(try await database.fetchAll(Reminder.none).isEmpty) \(try await database.run(Reminder.none.delete()).changes)")
  do {
    _ = try await database.fetchAll(#sql("SELECT NULL", as: Int.self))
  } catch is QueryDecodingError {
    lines.append("refused")
  }
  return lines.joined(separator: "\n")
}
#endif
