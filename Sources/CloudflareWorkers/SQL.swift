import JavaScriptKit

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
public struct SQLStatement: Sendable, Equatable {
  public let sql: String
  public let bindings: [SQLValue]

  /// Takes the SQL as it is, with the values for its `?` or `?1` parameters.
  ///
  /// Nothing protects this text. Do not put values from a request into it, and check a table or column name you compute
  /// against a list of the names you allow.
  public init(rawSQL sql: String, _ bindings: [SQLValue] = []) {
    self.sql = sql
    self.bindings = bindings
  }
}

extension SQLStatement: ExpressibleByStringInterpolation {
  public init(stringLiteral value: String) {
    self.init(rawSQL: value)
  }

  public init(stringInterpolation: StringInterpolation) {
    self.init(rawSQL: stringInterpolation.sql, stringInterpolation.bindings)
  }

  public struct StringInterpolation: StringInterpolationProtocol {
    var sql = ""
    var bindings: [SQLValue] = []

    public init(literalCapacity: Int, interpolationCount: Int) {
      sql.reserveCapacity(literalCapacity + interpolationCount)
      bindings.reserveCapacity(interpolationCount)
    }

    public mutating func appendLiteral(_ literal: String) {
      sql += literal
    }

    /// Binds the value to a `?`.
    public mutating func appendInterpolation(_ value: some SQLValueConvertible) {
      sql += "?"
      bindings.append(value.sqlValue)
    }

    /// Binds the value to a `?`, and `NULL` for `nil`.
    public mutating func appendInterpolation(_ value: (some SQLValueConvertible)?) {
      appendInterpolation(value?.sqlValue ?? .null)
    }

    /// Inserts another statement with its bindings, to build a statement from parts. Use only `?` in the parts,
    /// because a number such as `?1` counts over the whole statement.
    public mutating func appendInterpolation(_ statement: SQLStatement) {
      sql += statement.sql
      bindings += statement.bindings
    }
  }
}

/// A type you can interpolate into a `SQLStatement`.
public protocol SQLValueConvertible {
  var sqlValue: SQLValue { get }
}

extension SQLValue: SQLValueConvertible {
  public var sqlValue: SQLValue { self }
}

extension String: SQLValueConvertible {
  public var sqlValue: SQLValue { .text(self) }
}

extension Int: SQLValueConvertible {
  public var sqlValue: SQLValue { .integer(Int64(self)) }
}

extension Int64: SQLValueConvertible {
  public var sqlValue: SQLValue { .integer(self) }
}

extension Double: SQLValueConvertible {
  public var sqlValue: SQLValue { .real(self) }
}

extension Bool: SQLValueConvertible {
  /// SQLite has no Boolean, so `true` is 1 and `false` is 0.
  public var sqlValue: SQLValue { .integer(self ? 1 : 0) }
}

extension Array: SQLValueConvertible where Element == UInt8 {
  public var sqlValue: SQLValue { .blob(self) }
}

/// A value in a database. JavaScript has one type of number, so a whole `REAL` is read as `integer`.
public enum SQLValue: Sendable, Equatable {
  case null
  /// Integers are passed as JavaScript numbers. Binding one beyond ±(2^53 - 1) throws, because it would change.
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

extension SQLValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByNilLiteral {
  public init(stringLiteral value: String) { self = .text(value) }
  public init(integerLiteral value: Int64) { self = .integer(value) }
  public init(nilLiteral: ()) { self = .null }
}

/// A row, read by the name of the column. If two columns have the same name, this reads the last one. The other one is only
/// in `values`, and D1 leaves it out there too.
///
/// The methods return `nil` for `NULL`. They throw `unexpectedValue` if there is no such column, or if it holds another
/// type.
public struct SQLRow: Sendable, Equatable {
  public let columns: [String]
  public let values: [SQLValue]

  public subscript(column: String) -> SQLValue? {
    columns.lastIndex(of: column).map { values[$0] }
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

extension SQLRow {
  /// Reads an array of objects that have the names of the columns.
  static func rows(of array: JSObject, count: Int) throws(WorkersError) -> [SQLRow] {
    var rows: [SQLRow] = []
    var columns: [String] = []
    for index in 0..<count {
      guard let row = array[index].object else { throw .unexpectedValue("SQLRow") }
      if index == 0 {
        guard let names = try JSObject.global.Object.object?.call("keys", [row]).object else { throw .unexpectedValue("SQLRow") }
        columns = (0..<Int(names.length.number ?? 0)).compactMap { names[$0].string }
      }
      var values: [SQLValue] = []
      for column in columns { values.append(try SQLValue(row[column])) }
      rows.append(SQLRow(columns: columns, values: values))
    }
    return rows
  }
}
