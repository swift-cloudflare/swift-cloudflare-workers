import HTTPTypes
import JavaScriptKit

extension HTTPFields {
  init(_ headers: JSObject) throws(WorkersError) {
    self.init()
    let entries = try JSObject.global.Array.object?.call("from", [headers]).object ?? JSObject()
    for index in 0..<Int(entries.length.number ?? 0) {
      guard let entry = entries[index].object, let name = entry[0].string.flatMap({ HTTPField.Name($0) }), let value = entry[1].string
      else { continue }
      append(HTTPField(name: name, value: value))
    }
  }

  func jsHeaders() throws(WorkersError) -> JSObject {
    do {
      return try JSObject.global.Headers.function!.throws.new(jsArray())
    } catch {
      throw WorkersError((error as? JSException)?.thrownValue ?? .undefined)
    }
  }

  func jsArray() -> JSObject {
    let array = JSObject.global.Array.function!.new()
    for (index, field) in enumerated() {
      let entry = JSObject.global.Array.function!.new()
      entry[0] = field.name.rawName.jsValue
      entry[1] = field.value.jsValue
      array[index] = .object(entry)
    }
    return array
  }
}
