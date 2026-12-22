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
    let returned = try call(method, arguments)
    guard let promise = JSPromise(from: returned) else { return returned }
    do {
      return try await promise.value()
    } catch {
      throw WorkersError(error.thrownValue)
    }
  }
}

extension JSValue {
  var text: String? {
    guard jsString != nil, let bytes = JSObject.global.TextEncoder.function?.new().encode?(self) else { return nil }
    return String(decoding: copyBytes(bytes), as: UTF8.self)
  }

  var integer: Int64? {
    number.flatMap { Int64(exactly: $0.rounded(.towardZero)) }
  }
}

func makeObject(_ properties: KeyValuePairs<String, (any ConvertibleToJSValue)?>) -> JSObject {
  let object = JSObject()
  for (key, value) in properties {
    if let value { object[key] = value.jsValue }
  }
  return object
}

func copyBytes(_ arrayBuffer: JSValue) -> [UInt8] {
  let view = JSUint8Array(unsafelyWrapping: JSUint8Array.constructor!.new(arrayBuffer))
  let length = view.length
  return unsafe [UInt8](unsafeUninitializedCapacity: length) { buffer, count in
    unsafe view.copyMemory(to: buffer)
    count = length
  }
}
