import JavaScriptKit

/// Embedded Swift has no `Task.sleep`.
func pause(milliseconds: Int) async {
  await withCheckedContinuation { continuation in
    let resume = JSOneshotClosure { _ in
      continuation.resume()
      return .undefined
    }
    _ = JSObject.global.setTimeout.function?(resume, milliseconds)
  }
}
