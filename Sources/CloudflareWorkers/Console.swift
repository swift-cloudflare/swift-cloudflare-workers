import JavaScriptKit

/// Writes to Workers Logs.
public enum Console {
  public static func log(_ message: String) { _ = JSObject.global.console.object?.log?(message) }
  public static func error(_ message: String) { _ = JSObject.global.console.object?.error?(message) }
}
