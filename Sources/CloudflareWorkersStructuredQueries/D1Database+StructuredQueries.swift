#if StructuredQueries
public import CloudflareWorkers
public import StructuredQueriesCore

#if !hasFeature(Embedded)
import Foundation
#endif

extension SQLStatement {
  /// The SQL of the query, with each of its values bound to a `?`.
  ///
  /// Throws `unsupportedNumber` for an unsigned integer that SQLite cannot hold, and the error of a value that could
  /// not be encoded. Throws `DescribedError` for a query without SQL, such as an insert of no rows, because D1 leaves it
  /// out of the results of a batch.
  public init(_ query: some StructuredQueriesCore.Statement) throws {
    try self.init(query.query)
  }

  init(_ fragment: QueryFragment) throws {
    guard !fragment.isEmpty else { throw DescribedError("The query has no SQL, for example because it inserts no rows.") }
    let bindings = try fragment.prepare { _ in "?" }.bindings.map { try SQLValue($0) }
    // D1 binds every number as a REAL. Without the cast `7 / 2` is 3.5, which an INTEGER column stores as it is.
    // The cast alone has INTEGER affinity, so 7 would match '007' in a TEXT column. The `+` removes the affinity.
    let sql = fragment.prepare { offset in
      if case .integer = bindings[offset - 1] { "+CAST(? AS INTEGER)" } else { "?" }
    }.sql
    self.init(rawSQL: sql, bindings)
  }
}

extension SQLValue {
  /// Follows the SQLite driver of swift-structured-queries, so both read what the other wrote.
  init(_ binding: QueryBinding) throws {
    switch binding {
    case .blob(let bytes): self = .blob(bytes)
    case .bool(let bool): self = .integer(bool ? 1 : 0)
    case .double(let double): self = .real(double)
    case .int(let integer): self = .integer(integer)
    case .null: self = .null
    case .text(let text): self = .text(text)
    case .uint(let integer):
      guard let integer = Int64(exactly: integer) else { throw WorkersError.unsupportedNumber }
      self = .integer(integer)
    case .invalid(let error): throw error.underlyingError
    #if !hasFeature(Embedded)
    case .date(let date): self = .text(date.formatted(Date.ISO8601FormatStyle.timestamp(fractionalSeconds: true)))
    case .uuid(let uuid): self = .text(uuid.uuidString.lowercased())
    #endif
    }
  }
}

#if !hasFeature(Embedded)
extension Date.ISO8601FormatStyle {
  /// `2026-12-24 01:02:03.456`, in UTC.
  static func timestamp(fractionalSeconds: Bool) -> Self {
    iso8601.year().month().day().dateTimeSeparator(.space).time(includingFractionalSeconds: fractionalSeconds)
  }
}
#endif

extension D1Database {
  /// Runs a query whose rows you do not need, such as an insert without `returning`. A query without SQL, such as an
  /// insert of no rows, does nothing.
  ///
  /// D1 takes up to 100 values in one statement, so insert many rows in parts.
  @discardableResult
  public nonisolated(nonsending) func run(_ query: some StructuredQueriesCore.Statement<()>) async throws -> D1Result {
    let fragment = query.query
    guard !fragment.isEmpty else { return D1Result(rows: [], changes: 0) }
    return try await run(SQLStatement(fragment))
  }

  /// The rows of a query that selects columns or returns them.
  public nonisolated(nonsending) func fetchAll<QueryValue: QueryRepresentable>(
    _ query: some StructuredQueriesCore.Statement<QueryValue>
  ) async throws -> [QueryValue.QueryOutput] {
    try await decode(query.query) { decoder in try QueryValue(decoder: &decoder).queryOutput }
  }

  // Embedded Swift cannot use parameter packs here. See D1Database+Embedded.swift.
  #if !hasFeature(Embedded)
  public nonisolated(nonsending) func fetchAll<each Value: QueryRepresentable>(
    _ query: some StructuredQueriesCore.Statement<(repeat each Value)>
  ) async throws -> [(repeat (each Value).QueryOutput)] {
    try await decode(query.query) { decoder in try decoder.decodeColumns((repeat each Value).self) }
  }
  #endif

  /// The rows of a table, for a query such as `Reminder.where { $0.isCompleted }`.
  public nonisolated(nonsending) func fetchAll<QueryValue>(
    _ query: some SelectStatementOf<QueryValue>
  ) async throws -> [QueryValue.QueryOutput] {
    try await decode(query.query) { decoder in try QueryValue(decoder: &decoder).queryOutput }
  }

  #if !hasFeature(Embedded)
  /// The rows of a table with the rows of the tables it joins.
  public nonisolated(nonsending) func fetchAll<Select: SelectStatement, each Join: Table>(
    _ query: Select
  ) async throws -> [(Select.From.QueryOutput, repeat (each Join).QueryOutput)]
  where Select.QueryValue == (), Select.Joins == (repeat each Join) {
    // Calling the overload for tuples from here stops a debug build when the task frees its memory (#60).
    try await decode(query.selectStar().query) { decoder in try decoder.decodeColumns((Select.From, repeat each Join).self) }
  }
  #endif

  nonisolated(nonsending) func decode<Output>(
    _ fragment: QueryFragment, _ row: (inout D1QueryDecoder) throws -> Output
  ) async throws -> [Output] {
    guard !fragment.isEmpty else { return [] }
    return try await rows(SQLStatement(fragment)).map { values in
      var decoder = D1QueryDecoder(values: values)
      return try row(&decoder)
    }
  }
}

/// Reads the values of a row in the order of the columns.
struct D1QueryDecoder: QueryDecoder {
  let values: [SQLValue]
  var index = 0

  /// `nil` for `NULL`. Throws instead of stopping the Worker when the query has fewer columns than the type.
  private mutating func next<Value>(_ type: Value.Type, _ read: (SQLValue) -> Value?) throws(QueryDecodingError) -> Value? {
    // An optional reads `missingRequiredColumn` as `nil`, which would hide the missing column.
    guard values.indices.contains(index) else { throw .other(WorkersError.unexpectedValue("column \(index + 1)")) }
    defer { index += 1 }
    if values[index] == .null { return nil }
    guard let value = read(values[index]) else { throw .typeMismatch(type) }
    return value
  }

  mutating func decode(_ columnType: [UInt8].Type) throws(QueryDecodingError) -> [UInt8]? {
    try next(columnType) { if case .blob(let bytes) = $0 { bytes } else { nil } }
  }

  /// D1 passes numbers as JavaScript numbers, so a `REAL` without a fraction arrives as an integer.
  mutating func decode(_ columnType: Double.Type) throws(QueryDecodingError) -> Double? {
    try next(columnType) {
      switch $0 {
      case .real(let real): real
      case .integer(let integer): Double(integer)
      default: nil
      }
    }
  }

  /// An integer beyond 2^53 - 1 arrives as `real` and is refused, because it may have changed on the way.
  mutating func decode(_ columnType: Int64.Type) throws(QueryDecodingError) -> Int64? {
    try next(columnType) { if case .integer(let integer) = $0 { integer } else { nil } }
  }

  mutating func decode(_ columnType: UInt64.Type) throws(QueryDecodingError) -> UInt64? {
    guard let integer = try decode(Int64.self) else { return nil }
    guard let unsigned = UInt64(exactly: integer) else { throw .typeMismatch(columnType) }
    return unsigned
  }

  mutating func decode(_ columnType: String.Type) throws(QueryDecodingError) -> String? {
    try next(columnType) { if case .text(let text) = $0 { text } else { nil } }
  }

  mutating func decode(_ columnType: Bool.Type) throws(QueryDecodingError) -> Bool? {
    try decode(Int64.self).map { $0 != 0 }
  }

  /// `Int` is 32 bits in WebAssembly.
  mutating func decode(_ columnType: Int.Type) throws(QueryDecodingError) -> Int? {
    guard let integer = try decode(Int64.self) else { return nil }
    guard let narrow = Int(exactly: integer) else { throw .typeMismatch(columnType) }
    return narrow
  }

  #if !hasFeature(Embedded)
  mutating func decode(_ columnType: Date.Type) throws(QueryDecodingError) -> Date? {
    guard let text = try decode(String.self) else { return nil }
    // Foundation reads up to 10 digits into an `Int`, which overflows and stops the Worker where `Int` is 32 bits
    // (#64). A date inside a JSON column does not come through here.
    guard text.split(whereSeparator: { !$0.isNumber }).allSatisfy({ $0.count < 10 }) else { throw .typeMismatch(columnType) }
    for fractionalSeconds in [true, false] {
      if let date = try? Date(text, strategy: Date.ISO8601FormatStyle.timestamp(fractionalSeconds: fractionalSeconds)) { return date }
    }
    throw .typeMismatch(columnType)
  }

  mutating func decode(_ columnType: UUID.Type) throws(QueryDecodingError) -> UUID? {
    guard let text = try decode(String.self) else { return nil }
    guard let uuid = UUID(uuidString: text) else { throw .typeMismatch(columnType) }
    return uuid
  }
  #endif
}
#endif
