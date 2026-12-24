import JavaScriptKit

/// A D1 database, or a session with one.
public struct D1Database {
  let object: JSObject

  /// Starts a session, whose queries can run on a read replica near the user.
  ///
  /// Each query of a session sees what the ones before it saw and wrote. Without a session, every query goes to the
  /// primary database. To go on in the next request, send `bookmark` to the client and start from it. Throws if this is
  /// already a session.
  public func session(from start: D1SessionStart = .anywhere) throws(WorkersError) -> D1Database {
    let constraint =
      switch start {
      case .anywhere: "first-unconstrained"
      case .primary: "first-primary"
      case .bookmark(let bookmark): bookmark
      }
    guard let session = try object.call("withSession", [constraint]).object else { throw .unexpectedValue("withSession") }
    return D1Database(object: session)
  }

  /// The state of the database that the last query of this session saw. Before the first query it is the bookmark that the
  /// session started from, or `nil`. Always `nil` outside of a session.
  public var bookmark: String? {
    (try? object.call("getBookmark"))?.string
  }

  @discardableResult
  public func run(_ statement: SQLStatement) async throws(WorkersError) -> D1Result {
    // `run` asks D1 for no rows. It returns them today, but only `all` promises to.
    try D1Result(try await prepare(statement).callAsync("all"))
  }

  /// Runs the statements in order in one transaction. If one fails, none of them has any effect.
  ///
  /// The results are in the order of the statements. `unexpectedValue` can come after the transaction was committed, for
  /// example if a statement holds only a comment.
  @discardableResult
  public func batch(_ statements: [SQLStatement]) async throws(WorkersError) -> [D1Result] {
    guard !statements.isEmpty else { return [] }
    let prepared = JSObject.global.Array.object!.new()
    for (index, statement) in statements.enumerated() { prepared[index] = .object(try prepare(statement)) }
    guard let array = try await object.callAsync("batch", [prepared]).object,
      Int(array.length.number ?? -1) == statements.count
    else { throw .unexpectedValue("batch") }
    var results: [D1Result] = []
    for index in statements.indices { results.append(try D1Result(array[index])) }
    return results
  }

  /// The rows as arrays in the order of the columns. `run` reads rows by name, where two columns of the same name
  /// leave one value.
  public func rows(_ statement: SQLStatement) async throws(WorkersError) -> [[SQLValue]] {
    guard let array = try await prepare(statement).callAsync("raw").object, let count = array.length.number else {
      throw .unexpectedValue("raw")
    }
    var rows: [[SQLValue]] = []
    for index in 0..<Int(count) {
      guard let row = array[index].object, let width = row.length.number else { throw .unexpectedValue("raw") }
      var values: [SQLValue] = []
      for column in 0..<Int(width) { values.append(try SQLValue(row[column])) }
      rows.append(values)
    }
    return rows
  }

  private func prepare(_ statement: SQLStatement) throws(WorkersError) -> JSObject {
    var bindings: [any ConvertibleToJSValue] = []
    for binding in statement.bindings { bindings.append(try binding.javaScriptValue()) }
    guard let prepared = try object.call("prepare", [statement.sql]).object else { throw .unexpectedValue("prepare") }
    guard !bindings.isEmpty else { return prepared }
    guard let bound = try prepared.call("bind", bindings).object else { throw .unexpectedValue("bind") }
    return bound
  }
}

/// What the first query of a session must see.
public enum D1SessionStart: Sendable, Equatable {
  /// Any state of the database, for the fastest answer.
  case anywhere
  /// The latest state, from the primary database.
  case primary
  /// At least the state of an earlier session, from `D1Database.bookmark`.
  ///
  /// D1 does not check it here. With a bookmark that a client made up, the first query can fail, or the session can miss
  /// what an earlier one wrote. It gives no access to other data.
  case bookmark(String)
}

public struct D1Result: Sendable, Equatable {
  /// The rows of `SELECT` or `RETURNING`.
  public let rows: [SQLRow]
  /// The number of rows that the statement inserted, updated or deleted.
  public let changes: Int
  public let metadata: D1Metadata

  package init(rows: [SQLRow], changes: Int, metadata: D1Metadata = D1Metadata()) {
    self.rows = rows
    self.changes = changes
    self.metadata = metadata
  }

  init(_ value: JSValue) throws(WorkersError) {
    guard let result = value.object, let array = result["results"].object, let count = array.length.number,
      let metadata = result["meta"].object, let changes = metadata["changes"].integer.flatMap({ Int(exactly: $0) })
    else { throw .unexpectedValue("D1Result") }
    self.changes = changes
    self.metadata = D1Metadata(metadata)
    rows = try SQLRow.rows(of: array, count: Int(count))
  }
}

/// How a query ran. A value is `nil` if D1 did not report it.
public struct D1Metadata: Sendable, Equatable {
  /// The `rowid` of the last row that this connection inserted. It says nothing after a statement that inserts no row, or
  /// one into a table `WITHOUT ROWID`. `nil` beyond 2^53 - 1, where it could be another row.
  public var lastRowID: Int64?
  /// The rows that the query read, which D1 bills. An index makes it smaller.
  public var rowsRead: Int64?
  public var rowsWritten: Int64?
  /// The time that the query took, without the network.
  public var durationMilliseconds: Double?
  /// The size of the database after the query, in bytes.
  public var databaseSize: Int64?
  /// Where the query ran, such as `WEUR`.
  public var region: String?
  /// `false` if a read replica answered.
  public var isPrimary: Bool?

  package init() {}

  init(_ object: JSObject) {
    lastRowID = object["last_row_id"].integer.flatMap { SQLValue.safeIntegers.contains($0) ? $0 : nil }
    rowsRead = object["rows_read"].integer
    rowsWritten = object["rows_written"].integer
    durationMilliseconds = object["duration"].number
    databaseSize = object["size_after"].integer
    region = object["served_by_region"].string
    isPrimary = object["served_by_primary"].boolean
  }
}
