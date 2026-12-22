import JavaScriptKit

public enum WorkersError: Error, Equatable, Sendable {
  /// `wrangler.jsonc` has no binding with this name, or it is of another kind.
  case missingBinding(String)
  /// The runtime returned something other than the documented value.
  case unexpectedValue(String)
  /// The runtime delivered an event that the Worker has no handler for.
  case unhandledEvent(String)
  /// A body was longer than the limit, in bytes. The rest was not read.
  case bodyTooLarge(limit: Int)
  /// The runtime threw a JavaScript error.
  case javaScript(name: String, message: String)

  init(_ thrown: JSValue) {
    self = .javaScript(name: thrown.object?.name.string ?? "Error", message: thrown.object?.message.string ?? "\(thrown)")
  }
}
