import JavaScriptKit

/// A value that goes from one Worker to another in a call of a method.
///
/// Write it as a literal: `["name": "a", "sizes": [1, 2]]`. Functions, streams, `Map` and objects of a class are not
/// supported, and throw. So do more than 100,000 values in one call. Send large lists as bytes.
public enum RPCValue: Sendable, Equatable {
  /// Also stands for `undefined`.
  case null
  case bool(Bool)
  /// JavaScript has no integers. A whole number beyond 2^53 - 1 is not exact.
  case number(Double)
  case text(String)
  case bytes([UInt8])
  /// In milliseconds since 1970.
  case date(milliseconds: Int64)
  case array([RPCValue])
  case object([String: RPCValue])

  public var bool: Bool? { if case .bool(let value) = self { value } else { nil } }
  public var number: Double? { if case .number(let value) = self { value } else { nil } }
  /// `nil` for a number that is not whole, too.
  public var integer: Int64? { number.flatMap { Int64(exactly: $0) } }
  public var text: String? { if case .text(let value) = self { value } else { nil } }
  public var bytes: [UInt8]? { if case .bytes(let value) = self { value } else { nil } }
  public var array: [RPCValue]? { if case .array(let value) = self { value } else { nil } }

  /// The value of a field, or `nil` if this is no object or has no such field.
  public subscript(_ name: String) -> RPCValue? { if case .object(let fields) = self { fields[name] } else { nil } }
}

extension RPCValue: ExpressibleByNilLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral,
  ExpressibleByStringLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral
{
  public init(nilLiteral: ()) { self = .null }
  public init(booleanLiteral value: Bool) { self = .bool(value) }
  public init(integerLiteral value: Int64) { self = .number(Double(value)) }
  public init(floatLiteral value: Double) { self = .number(value) }
  public init(stringLiteral value: String) { self = .text(value) }
  public init(arrayLiteral elements: RPCValue...) { self = .array(elements) }
  public init(dictionaryLiteral elements: (String, RPCValue)...) {
    self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
  }
}

/// A call of a method that `worker/index.js` exposes.
public struct RPCCall: Sendable, Equatable {
  /// The name of the class in `worker/index.js`. For a Durable Object, the name of its class.
  public let entrypoint: String
  public let method: String
  public let arguments: [RPCValue]

  init(entrypoint: String, method: String, arguments: [RPCValue]) {
    self.entrypoint = entrypoint
    self.method = method
    self.arguments = arguments
  }

  init(entrypoint: JSValue, method: JSValue, arguments: JSValue) throws(WorkersError) {
    guard let entrypoint = entrypoint.string, let method = method.string else { throw .unexpectedValue("rpc") }
    guard let arguments = arguments.object else { throw .unexpectedValue("rpc") }
    var budget = RPCBudget()
    self.init(entrypoint: entrypoint, method: method, arguments: try rpcValues(in: arguments, budget: &budget, depth: 0))
  }

  /// `.null` if the caller gave fewer arguments. Another Worker can call with any number and kind of values, so check them.
  public subscript(_ index: Int) -> RPCValue { arguments.indices.contains(index) ? arguments[index] : .null }
}

extension Fetcher {
  /// Calls a method of another Worker or of a Durable Object, written in Swift or in JavaScript.
  ///
  /// An error that the method throws arrives as `.javaScript` with its name and message. If the `compatibility_date` of one of
  /// the two Workers is before 2026-04-21, the name can be `Error`, with the real one at the start of the message.
  @discardableResult
  public func call(_ method: String, _ arguments: RPCValue...) async throws(WorkersError) -> RPCValue {
    var values: [any ConvertibleToJSValue] = []
    for argument in arguments { values.append(try argument.javaScriptValue()) }
    let result = try await object.callRemote(method, values)
    // The other Worker keeps what the result refers to until then.
    defer { dispose(result) }
    return try RPCValue(result)
  }
}

private func dispose(_ value: JSValue) {
  guard let object = value.object, let symbol = JSObject.global.Symbol.object?["dispose"], symbol.symbol != nil,
    let reflect = JSObject.global.Reflect.object,
    let function = try? reflect.call("get", [object, symbol]).function
  else { return }
  _ = try? reflect.call("apply", [function, object, JSObject.global.Array.function!.new()])
}

/// What is left to read of the values of one call.
///
/// RPC transfers a value that is used many times only once, and an empty array of any length for nearly nothing. A small
/// message could otherwise fill the memory and stop the Worker for everyone.
struct RPCBudget {
  var values = 100_000
  var bytes = 64 << 20

  fileprivate mutating func take(values count: Int) throws(WorkersError) {
    guard count <= values else { throw .unexpectedValue("RPC: more than 100000 values") }
    values -= count
  }

  fileprivate mutating func take(bytes count: Int) throws(WorkersError) {
    guard count <= bytes else { throw .unexpectedValue("RPC: more than 64 MiB") }
    bytes -= count
  }
}

/// Deeper values are more likely a loop, which RPC can transfer, than data.
private let maximumDepth = 64

extension RPCValue {
  init(_ value: JSValue) throws(WorkersError) {
    var budget = RPCBudget()
    try self.init(value, budget: &budget, depth: 0)
  }

  init(_ value: JSValue, budget: inout RPCBudget, depth: Int) throws(WorkersError) {
    if value.isNull || value.isUndefined {
      self = .null
    } else if let bool = value.boolean {
      self = .bool(bool)
    } else if let number = value.number {
      self = .number(number)
    } else if let text = value.string {
      try budget.take(bytes: text.utf8.count)
      self = .text(text)
    } else {
      guard let object = value.object, depth < maximumDepth, let type = JSObject.global.Object.object else {
        throw .unexpectedValue("RPC")
      }
      if try JSObject.global.Array.object?.call("isArray", [object]).boolean == true {
        self = .array(try rpcValues(in: object, budget: &budget, depth: depth + 1))
        return
      }
      let isView = try JSObject.global.ArrayBuffer.object?.call("isView", [object]).boolean == true
      if isView || object.isInstanceOf(JSObject.global.ArrayBuffer.object!) {
        guard let length = object["byteLength"].integer.flatMap({ Int(exactly: $0) }) else { throw .unexpectedValue("RPC") }
        try budget.take(bytes: length)
        self = .bytes(try readBytes(of: value))
        return
      }
      if object.isInstanceOf(JSObject.global.Date.object!) {
        guard let milliseconds = try object.call("getTime").integer else { throw .unexpectedValue("RPC") }
        self = .date(milliseconds: milliseconds)
        return
      }
      let prototype = try type.call("getPrototypeOf", [object])
      guard prototype.isNull || prototype == type["prototype"] else { throw .unexpectedValue("RPC") }
      var fields: [String: RPCValue] = [:]
      let entries = try elements(of: type.call("entries", [object]), in: "RPC")
      try budget.take(values: entries.count)
      for entry in entries {
        guard let entry = entry.object, let name = entry[0].string else { throw .unexpectedValue("RPC") }
        try budget.take(bytes: name.utf8.count)
        fields[name] = try RPCValue(entry[1], budget: &budget, depth: depth + 1)
      }
      // Swift takes two ways to write "é" for one key.
      guard fields.count == entries.count else { throw .unexpectedValue("RPC") }
      self = .object(fields)
    }
  }

  func javaScriptValue() throws(WorkersError) -> JSValue {
    switch self {
    case .null: return .null
    case .bool(let bool): return .boolean(bool)
    case .number(let number): return .number(number)
    case .text(let text): return text.jsValue
    case .bytes(let bytes): return JSUint8Array(bytes).jsValue
    case .date(let milliseconds): return .object(JSObject.global.Date.function!.new(Double(milliseconds)))
    case .array(let elements):
      let array = JSObject.global.Array.function!.new()
      for (index, element) in elements.enumerated() { array[index] = try element.javaScriptValue() }
      return .object(array)
    case .object(let fields):
      // JavaScript would take this for the prototype.
      guard fields["__proto__"] == nil else { throw .unexpectedValue("__proto__") }
      let object = JSObject()
      for (name, field) in fields { object[name] = try field.javaScriptValue() }
      return .object(object)
    }
  }
}

private func rpcValues(in array: JSObject, budget: inout RPCBudget, depth: Int) throws(WorkersError) -> [RPCValue] {
  guard let count = array["length"].integer.flatMap({ Int(exactly: $0) }) else { throw .unexpectedValue("RPC") }
  try budget.take(values: count)
  var values: [RPCValue] = []
  for index in 0..<max(0, count) { values.append(try RPCValue(array[index], budget: &budget, depth: depth)) }
  return values
}
