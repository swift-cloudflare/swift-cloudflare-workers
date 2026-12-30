import JavaScriptKit

/// Writes to Workers Logs.
///
/// The name of the function is the level of the log: `TailEvent.Log.level` of a Tail Worker has it.
public enum Console {
  public static func debug(_ message: String) { _ = JSObject.global.console.object?.debug?(message) }
  public static func log(_ message: String) { _ = JSObject.global.console.object?.log?(message) }
  public static func info(_ message: String) { _ = JSObject.global.console.object?.info?(message) }
  public static func warn(_ message: String) { _ = JSObject.global.console.object?.warn?(message) }
  public static func error(_ message: String) { _ = JSObject.global.console.object?.error?(message) }
}
