import JavaScriptKit

/// A D1 database.
public struct D1Database {
  let object: JSObject

  @discardableResult
  public func run(_ statement: D1Statement) async throws(WorkersError) -> D1Result {
    // `run` asks D1 for no rows. It returns them today, but only `all` promises to.
    try D1Result(try await prepare(statement).callAsync("all"))
  }

  /// Runs the statements in order in one transaction. If one fails, none of them has any effect.
  ///
  /// The results are in the order of the statements. `unexpectedValue` can come after the transaction was committed, for
  /// example if a statement holds only a comment.
  @discardableResult
  public func batch(_ statements: [D1Statement]) async throws(WorkersError) -> [D1Result] {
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
  package func rows(_ statement: D1Statement) async throws(WorkersError) -> [[D1Value]] {
    guard let array = try await prepare(statement).callAsync("raw").object, let count = array.length.number else {
      throw .unexpectedValue("raw")
    }
    var rows: [[D1Value]] = []
    for index in 0..<Int(count) {
      guard let row = array[index].object, let width = row.length.number else { throw .unexpectedValue("raw") }
      var values: [D1Value] = []
      for column in 0..<Int(width) { values.append(try D1Value(row[column])) }
      rows.append(values)
    }
    return rows
  }

  private func prepare(_ statement: D1Statement) throws(WorkersError) -> JSObject {
    var bindings: [any ConvertibleToJSValue] = []
    for binding in statement.bindings { bindings.append(try binding.javaScriptValue()) }
    guard let prepared = try object.call("prepare", [statement.sql]).object else { throw .unexpectedValue("prepare") }
    guard !bindings.isEmpty else { return prepared }
    guard let bound = try prepared.call("bind", bindings).object else { throw .unexpectedValue("bind") }
    return bound
  }
}

/// SQL and the values for its parameters.
///
/// Write it as a string literal. A value you interpolate is bound to a `?` and never becomes part of the SQL, so a value
/// from a request cannot change the statement:
///
/// ```swift
/// try await database.run("SELECT * FROM users WHERE name = \(name)")
/// ```
///
/// A `String` variable does not compile where a statement is expected.
public struct D1Statement: Sendable, Equatable {
  public let sql: String
  public let bindings: [D1Value]

  /// Takes the SQL as it is, with the values for its `?` or `?1` parameters.
  ///
  /// Nothing protects this text. Do not put values from a request into it, and check a table or column name you compute
  /// against a list of the names you allow.
  public init(rawSQL sql: String, _ bindings: [D1Value] = []) {
    self.sql = sql
    self.bindings = bindings
  }
}

extension D1Statement: ExpressibleByStringInterpolation {
  public init(stringLiteral value: String) {
    self.init(rawSQL: value)
  }

  public init(stringInterpolation: StringInterpolation) {
    self.init(rawSQL: stringInterpolation.sql, stringInterpolation.bindings)
  }

  public struct StringInterpolation: StringInterpolationProtocol {
    var sql = ""
    var bindings: [D1Value] = []

    public init(literalCapacity: Int, interpolationCount: Int) {
      sql.reserveCapacity(literalCapacity + interpolationCount)
      bindings.reserveCapacity(interpolationCount)
    }

    public mutating func appendLiteral(_ literal: String) {
      sql += literal
    }

    /// Binds the value to a `?`.
    public mutating func appendInterpolation(_ value: some D1ValueConvertible) {
      sql += "?"
      bindings.append(value.d1Value)
    }

    /// Binds the value to a `?`, and `NULL` for `nil`.
    public mutating func appendInterpolation(_ value: (some D1ValueConvertible)?) {
      appendInterpolation(value?.d1Value ?? .null)
    }

    /// Inserts another statement with its bindings, to build a statement from parts. Use only `?` in the parts,
    /// because a number such as `?1` counts over the whole statement.
    public mutating func appendInterpolation(_ statement: D1Statement) {
      sql += statement.sql
      bindings += statement.bindings
    }
  }
}

/// A type you can interpolate into a `D1Statement`.
public protocol D1ValueConvertible {
  var d1Value: D1Value { get }
}

extension D1Value: D1ValueConvertible {
  public var d1Value: D1Value { self }
}

extension String: D1ValueConvertible {
  public var d1Value: D1Value { .text(self) }
}

extension Int: D1ValueConvertible {
  public var d1Value: D1Value { .integer(Int64(self)) }
}

extension Int64: D1ValueConvertible {
  public var d1Value: D1Value { .integer(self) }
}

extension Double: D1ValueConvertible {
  public var d1Value: D1Value { .real(self) }
}

extension Bool: D1ValueConvertible {
  /// SQLite has no Boolean, so `true` is 1 and `false` is 0.
  public var d1Value: D1Value { .integer(self ? 1 : 0) }
}

extension Array: D1ValueConvertible where Element == UInt8 {
  public var d1Value: D1Value { .blob(self) }
}

/// A value in a database. JavaScript has one type of number, so a whole `REAL` is read as `integer`.
public enum D1Value: Sendable, Equatable {
  case null
  /// D1 passes integers as JavaScript numbers. Binding one beyond ±(2^53 - 1) throws, because it would change.
  ///
  /// SQLite receives a `REAL`. An `INTEGER` column stores it as an integer, but `?1 / 2` or a `TEXT` column needs
  /// `CAST(?1 AS INTEGER)`.
  case integer(Int64)
  case real(Double)
  case text(String)
  case blob([UInt8])

  static let safeIntegers: ClosedRange<Int64> = -9_007_199_254_740_991...9_007_199_254_740_991

  init(_ value: JSValue) throws(WorkersError) {
    if value.isNull {
      self = .null
    } else if let text = value.string {
      self = .text(text)
    } else if let number = value.number {
      if let integer = Int64(exactly: number), Self.safeIntegers.contains(integer) {
        self = .integer(integer)
      } else {
        self = .real(number)
      }
    } else if value.object != nil {
      self = .blob(copyBytes(value))
    } else {
      throw .unexpectedValue("column")
    }
  }

  func javaScriptValue() throws(WorkersError) -> JSValue {
    switch self {
    case .null: return .null
    case .integer(let integer):
      guard Self.safeIntegers.contains(integer) else { throw .unsupportedNumber }
      return .number(Double(integer))
    case .real(let real):
      // D1 would store NULL.
      guard real.isFinite else { throw .unsupportedNumber }
      return .number(real)
    case .text(let text): return text.jsValue
    case .blob(let bytes): return JSUint8Array(bytes).jsValue
    }
  }
}

extension D1Value: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByNilLiteral {
  public init(stringLiteral value: String) { self = .text(value) }
  public init(integerLiteral value: Int64) { self = .integer(value) }
  public init(nilLiteral: ()) { self = .null }
}

public struct D1Result: Sendable, Equatable {
  /// The rows of `SELECT` or `RETURNING`.
  public let rows: [D1Row]
  /// The number of rows that the statement inserted, updated or deleted.
  public let changes: Int

  package init(rows: [D1Row], changes: Int) {
    self.rows = rows
    self.changes = changes
  }

  init(_ value: JSValue) throws(WorkersError) {
    guard let result = value.object, let array = result["results"].object, let count = array.length.number,
      let changes = result["meta"].object?["changes"].integer.flatMap({ Int(exactly: $0) })
    else { throw .unexpectedValue("D1Result") }
    self.changes = changes
    var rows: [D1Row] = []
    var columns: [String] = []
    for index in 0..<Int(count) {
      guard let row = array[index].object else { throw .unexpectedValue("D1Result") }
      if index == 0 {
        guard let names = try JSObject.global.Object.object?.call("keys", [row]).object else { throw .unexpectedValue("D1Result") }
        columns = (0..<Int(names.length.number ?? 0)).compactMap { names[$0].string }
      }
      var values: [D1Value] = []
      for column in columns { values.append(try D1Value(row[column])) }
      rows.append(D1Row(columns: columns, values: values))
    }
    self.rows = rows
  }
}

/// A row, read by the name of the column. If two columns have the same name, only the last one is kept.
///
/// The methods return `nil` for `NULL`. They throw `unexpectedValue` if there is no such column, or if it holds another
/// type.
public struct D1Row: Sendable, Equatable {
  public let columns: [String]
  public let values: [D1Value]

  public subscript(column: String) -> D1Value? {
    columns.firstIndex(of: column).map { values[$0] }
  }

  public func text(_ column: String) throws(WorkersError) -> String? {
    switch self[column] {
    case .some(.null): return nil
    case .some(.text(let text)): return text
    default: throw .unexpectedValue(column)
    }
  }

  public func integer(_ column: String) throws(WorkersError) -> Int64? {
    switch self[column] {
    case .some(.null): return nil
    case .some(.integer(let integer)): return integer
    default: throw .unexpectedValue(column)
    }
  }

  public func real(_ column: String) throws(WorkersError) -> Double? {
    switch self[column] {
    case .some(.null): return nil
    case .some(.integer(let integer)): return Double(integer)
    case .some(.real(let real)): return real
    default: throw .unexpectedValue(column)
    }
  }

  public func blob(_ column: String) throws(WorkersError) -> [UInt8]? {
    switch self[column] {
    case .some(.null): return nil
    case .some(.blob(let bytes)): return bytes
    default: throw .unexpectedValue(column)
    }
  }
}
