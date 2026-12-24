import JavaScriptKit

/// A run of a cron trigger.
public struct ScheduledEvent {
  let object: JSObject
  /// The expression in `wrangler.jsonc` that started this run.
  public let cron: String
  /// When the run was due, in milliseconds since 1970.
  public let scheduledTimeMilliseconds: Int64

  init(_ object: JSObject) throws(WorkersError) {
    guard let cron = object["cron"].string, let time = object["scheduledTime"].integer else {
      throw .unexpectedValue("ScheduledEvent")
    }
    self.object = object
    self.cron = cron
    scheduledTimeMilliseconds = time
  }

  /// Asks the runtime not to run this again if it fails.
  public func noRetry() throws(WorkersError) {
    _ = try object.call("noRetry")
  }
}
