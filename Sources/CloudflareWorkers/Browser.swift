import JavaScriptKit

/// Browser Run, formerly Browser Rendering: opens a page in a browser at Cloudflare and answers with what you ask for.
///
/// It needs `compatibility_date` 2026-03-24 or later. The time of the browser costs money, and `Action.json` uses a model of
/// Workers AI, which costs more. Local development uses a browser on your machine for free, unless the binding has
/// `"remote": true`.
///
/// The browser can open every public address. Do not take the URL from a user without checking it, and never put HTML from a
/// user together with cookies or passwords in the options.
public struct Browser {
  let object: JSObject

  /// See [the actions](https://developers.cloudflare.com/browser-run/quick-actions/).
  public enum Action: String, Sendable {
    /// An image, `image/png` by default.
    case screenshot
    case pdf
    /// The HTML after the scripts of the page have run, inside of JSON.
    case content
    case markdown
    case links
    /// The elements that match selectors.
    case scrape
    /// HTML and a screenshot at once.
    case snapshot
    /// Data that a model finds in the page.
    case json
    case accessibilityTree
  }

  /// Runs an action and returns before the body is read. Check the status: an error of the browser is a response too.
  ///
  /// - Parameter options: A JSON object with either `url` or `html`, such as `{"url":"https://example.com/"}`. Build it with a
  ///   JSON encoder when it holds values from a request. The page of each action lists the others.
  public func run(_ action: Action, _ options: String) async throws(WorkersError) -> IncomingResponse {
    // During local development the binding stands for another Worker.
    guard let response = try await object.callRemote("quickAction", [action.rawValue, parseJSON(options)]).object else {
      throw .unexpectedValue("quickAction")
    }
    return try IncomingResponse(response)
  }
}
