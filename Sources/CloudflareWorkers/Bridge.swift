import JavaScriptEventLoop
import JavaScriptKit

extension JSObject {
  func call(_ method: String, _ arguments: [any ConvertibleToJSValue] = []) throws(WorkersError) -> JSValue {
    guard let function = self[method].function else { throw .unexpectedValue(method) }
    do {
      return try function.throws(this: self, arguments: arguments)
    } catch {
      throw WorkersError((error as? JSException)?.thrownValue ?? .undefined)
    }
  }

  func callAsync(_ method: String, _ arguments: [any ConvertibleToJSValue] = []) async throws(WorkersError) -> JSValue {
    try await wait(for: try call(method, arguments))
  }

  /// Calls a method of an object that stands for one elsewhere, such as the step of a workflow.
  ///
  /// `call` would go through `apply` of the function, which such an object takes for the name of a method over there.
  func callRemote(_ method: String, _ arguments: [any ConvertibleToJSValue] = []) async throws(WorkersError) -> JSValue {
    guard let reflect = JSObject.global.Reflect.object else { throw .unexpectedValue("Reflect") }
    let array = JSObject.global.Array.function!.new()
    for (index, argument) in arguments.enumerated() { array[index] = argument.jsValue }
    return try await wait(for: try reflect.call("apply", [property(method), self, array]))
  }

  /// The value of this promise.
  func settled() async throws(WorkersError) -> JSValue {
    try await wait(for: .object(self))
  }

  private func wait(for value: JSValue) async throws(WorkersError) -> JSValue {
    var returned = value
    // What comes through RPC, such as the steps of a workflow, can be awaited but is no `Promise`.
    if JSPromise(from: returned) == nil, returned.object?["then"].function != nil {
      returned = try JSObject.global.Promise.object?.call("resolve", [returned]) ?? returned
    }
    guard let promise = JSPromise(from: returned) else { return returned }
    switch await promise.outcome() {
    case .fulfilled(let value): return value
    case .rejected(let error): throw WorkersError(error)
    }
  }
}

extension JSObject {
  /// Reads a property that the runtime can refuse. An error in a plain `object[name]` goes through the Swift code without
  /// unwinding it, and the Worker answers no request after that.
  func property(_ name: String) throws(WorkersError) -> JSValue {
    guard let reflect = JSObject.global.Reflect.object else { throw .unexpectedValue("Reflect") }
    return try reflect.call("get", [self, name])
  }
}

extension JSValue {
  var integer: Int64? {
    number.flatMap { Int64(exactly: $0.rounded(.towardZero)) }
  }
}

/// The elements of an array or a typed array.
func elements(of value: JSValue, in place: String) throws(WorkersError) -> [JSValue] {
  guard let object = value.object else { throw .unexpectedValue(place) }
  let isArray = try JSObject.global.Array.object?.call("isArray", [object]).boolean ?? false
  let isView = try JSObject.global.ArrayBuffer.object?.call("isView", [object]).boolean ?? false
  guard isArray || isView, let count = object.length.integer.flatMap({ Int(exactly: $0) }), count >= 0
  else { throw .unexpectedValue(place) }
  return (0..<count).map { object[$0] }
}

func makeObject(_ properties: KeyValuePairs<String, (any ConvertibleToJSValue)?>) -> JSObject {
  let object = JSObject()
  for (key, value) in properties {
    if let value { object[key] = value.jsValue }
  }
  return object
}

func makeArray(_ strings: [String]) -> JSObject {
  let array = JSObject.global.Array.function!.new()
  for (index, string) in strings.enumerated() { array[index] = string.jsValue }
  return array
}

/// The JavaScript value that `json` describes.
func parseJSON(_ json: String) throws(WorkersError) -> JSValue {
  guard let parser = JSObject.global.JSON.object else { throw .unexpectedValue("JSON") }
  do {
    return try parser.call("parse", [json])
  } catch {
    // The message of the runtime quotes the text, which can hold a secret and would go to the log.
    throw .javaScript(name: "SyntaxError", message: "Invalid JSON")
  }
}

/// `nil` for a value that JSON has no text for, such as `undefined`.
func stringifyJSON(_ value: JSValue) throws(WorkersError) -> String? {
  try JSObject.global.JSON.object?.call("stringify", [value]).string
}

func copyBytes(_ arrayBuffer: JSValue) -> [UInt8] {
  copyBytes(in: JSUint8Array.constructor!.new(arrayBuffer))
}

func copyBytes(in uint8Array: JSObject) -> [UInt8] {
  let view = JSUint8Array(unsafelyWrapping: uint8Array)
  let length = view.length
  return unsafe [UInt8](unsafeUninitializedCapacity: length) { buffer, count in
    unsafe view.copyMemory(to: buffer)
    count = length
  }
}
