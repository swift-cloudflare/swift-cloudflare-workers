import JavaScriptKit

/// A run of a cron trigger.
public struct ScheduledEvent {
  let object: JSObject
  /// The expression in `wrangler.jsonc` that started this run.
  public let cron: String
  /// When the run was due, in milliseconds since 1970.
  public let scheduledTimeMilliseconds: Int64

  init(_ object: JSObject) throws(WorkersError) {
    guard let cron = object["cron"].string, let time = object["scheduledTime"].number else {
      throw .unexpectedValue("ScheduledEvent")
    }
    self.object = object
    self.cron = cron
    scheduledTimeMilliseconds = Int64(time)
  }
}
