import JavaScriptEventLoop
import JavaScriptKit

/// Changes HTML while it passes through, without keeping the page in memory.
///
/// Selectors are those of CSS, with the limits in
/// [the list](https://developers.cloudflare.com/workers/runtime-apis/html-rewriter/#selectors). The handlers run in the order of
/// the page. What a handler gets is valid only until the handler returns. If one throws, the error goes to the log and the page
/// breaks off.
///
/// ```swift
/// let page = try HTMLRewriter()
///   .onElement("a[href]") { link in try link.setAttribute("rel", "nofollow") }
///   .transform(response)
/// ```
public struct HTMLRewriter {
  let object: JSObject

  public init() { object = JSObject.global.HTMLRewriter.function?.new() ?? JSObject() }

  /// Runs `handle` for each element that matches.
  public func onElement(_ selector: String, _ handle: @escaping (HTMLElement) async throws -> Void) throws(WorkersError) -> HTMLRewriter {
    try on(selector, "element") { try await handle(HTMLElement(object: $0)) }
  }

  /// Runs `handle` for the text in each element that matches, or in the whole document without a selector.
  ///
  /// A text can arrive in parts. `HTMLText.isLast` tells when it is complete.
  public func onText(_ selector: String? = nil, _ handle: @escaping (HTMLText) async throws -> Void) throws(WorkersError) -> HTMLRewriter {
    try on(selector, "text") { try await handle(HTMLText($0)) }
  }

  /// Runs `handle` for the comments in each element that matches, or in the whole document without a selector.
  public func onComment(_ selector: String? = nil, _ handle: @escaping (HTMLComment) async throws -> Void) throws(WorkersError) -> HTMLRewriter {
    try on(selector, "comments") { try await handle(HTMLComment(object: $0)) }
  }

  /// Runs `handle` for the end of the document, for example to append to it.
  public func onEnd(_ handle: @escaping (HTMLDocumentEnd) async throws -> Void) throws(WorkersError) -> HTMLRewriter {
    try on(nil, "end") { try await handle(HTMLDocumentEnd(object: $0)) }
  }

  /// The response with the changed body, as a stream. The handlers run while the body is read. Use a rewriter once.
  ///
  /// Throws for a page in UTF-16 or an encoding that the runtime does not know, and for one with `isBodyEncoded`. An `ETag`
  /// stays as it was, so remove it if the result differs from one visitor to another.
  public func transform(_ response: Response) throws(WorkersError) -> Response {
    // The runtime would pass it on unchanged, without calling a handler.
    if response.isBodyEncoded { throw .javaScript(name: "TypeError", message: "HTMLRewriter cannot read an encoded body") }
    var response = response
    if response.stream == nil, response.body.isEmpty {
      // Without any body the runtime calls no handler, not even for the end.
      response.stream = JSObject.global.Response.function!.new(JSUint8Array([UInt8]())).body.object.map { ByteStream($0) }
    }
    guard let transformed = try object.call("transform", [response.validJSObject()]).object else { throw .unexpectedValue("transform") }
    let answer = try IncomingResponse(transformed)
    var headers = answer.headers
    // It is that of the page before the changes.
    headers[.contentLength] = nil
    return Response(status: answer.status, headers: headers, stream: answer.stream)
  }

  private func on(_ selector: String?, _ kind: String, _ handle: @escaping (JSObject) async throws -> Void) throws(WorkersError) -> HTMLRewriter {
    let handlers = JSObject()
    handlers[kind] = .object(handler("HTMLRewriter", handle))
    if let selector {
      _ = try object.call("on", [selector, handlers])
    } else {
      _ = try object.call("onDocument", [handlers])
    }
    return self
  }
}

private func handler(_ name: String, _ handle: @escaping (JSObject) async throws -> Void) -> JSObject {
  JSClosure.async { arguments throws(JSException) -> JSValue in
    do {
      guard let token = arguments.first?.object else { throw WorkersError.unexpectedValue(name) }
      try await handle(token)
    } catch {
      throw report(error, event: name)
    }
    return .undefined
  }
}

/// What to put into a page. A string literal is text.
public enum HTMLContent: Sendable, Equatable, ExpressibleByStringLiteral {
  /// Text whose `<`, `>` and `&` are escaped, so it cannot add elements.
  ///
  /// That is enough between the tags of a page, but not in a `script` or a `style`, where a value can still add code. Put the
  /// value into an attribute such as `data-name` instead, and let the script read it.
  case text(String)
  /// HTML that goes into the page as it is. Never put a value from a request in here.
  case html(String)

  public init(stringLiteral value: String) { self = .text(value) }

  fileprivate var arguments: [any ConvertibleToJSValue] {
    switch self {
    case .text(let text): [text, makeObject(["html": false])]
    case .html(let html): [html, makeObject(["html": true])]
    }
  }
}

/// An element that `HTMLRewriter` found.
public struct HTMLElement {
  let object: JSObject

  public struct Attribute: Sendable, Equatable {
    public let name: String
    public let value: String
  }

  /// In lower case for HTML.
  public var tagName: String {
    get throws(WorkersError) { try object.text("tagName") }
  }

  public func setTagName(_ name: String) throws(WorkersError) {
    try object.setProperty("tagName", name)
  }

  /// In the order of the page, as they are written there, so `&amp;` is not decoded.
  public var attributes: [Attribute] {
    get throws(WorkersError) {
      let list = try JSObject.global.Array.object?.call("from", [object.property("attributes")]) ?? .undefined
      var attributes: [Attribute] = []
      for element in try elements(of: list, in: "attributes") {
        guard let name = element.object?[0].string, let value = element.object?[1].string else { throw .unexpectedValue("attributes") }
        attributes.append(Attribute(name: name, value: value))
      }
      return attributes
    }
  }

  /// As it is written in the page: `&amp;` and `&#58;` are not decoded, but a browser decodes them. So `javascript:` can be
  /// there without being visible. `nil` if there is no such attribute.
  public func attribute(_ name: String) throws(WorkersError) -> String? {
    try object.call("getAttribute", [name]).string
  }

  /// Escapes `&` and `"`, so the browser sees the value as it is here.
  ///
  /// Do not put a value from a user into `style` or an attribute that starts with `on`. In `href` and `src` check that it starts
  /// with `https://`, because `javascript:` runs code.
  public func setAttribute(_ name: String, _ value: String) throws(WorkersError) {
    var escaped = ""
    for character in value.unicodeScalars {
      if character == "&" { escaped += "&amp;" } else { escaped.unicodeScalars.append(character) }
    }
    try setAttribute(name, rawValue: escaped)
  }

  /// For a value that is HTML already, such as one from `attribute`. Only `"` is escaped.
  public func setAttribute(_ name: String, rawValue: String) throws(WorkersError) {
    _ = try object.call("setAttribute", [name, rawValue])
  }

  public func removeAttribute(_ name: String) throws(WorkersError) {
    _ = try object.call("removeAttribute", [name])
  }

  /// Whether an earlier handler removed or replaced it.
  public var isRemoved: Bool {
    get throws(WorkersError) { try object.property("removed").boolean ?? false }
  }

  public func insertBefore(_ content: HTMLContent) throws(WorkersError) { _ = try object.call("before", content.arguments) }
  public func insertAfter(_ content: HTMLContent) throws(WorkersError) { _ = try object.call("after", content.arguments) }
  /// Inserts right after the start tag. Like `append` and `setInnerContent`, it does nothing for an element that has no end tag,
  /// such as `img`.
  public func prepend(_ content: HTMLContent) throws(WorkersError) { _ = try object.call("prepend", content.arguments) }
  /// Inserts right before the end tag. If the page leaves that out, as it may for `p`, the content can go missing.
  public func append(_ content: HTMLContent) throws(WorkersError) { _ = try object.call("append", content.arguments) }
  /// Puts the content in place of the element and all that is in it.
  public func replace(with content: HTMLContent) throws(WorkersError) { _ = try object.call("replace", content.arguments) }
  /// Puts the content in place of what is in the element.
  public func setInnerContent(_ content: HTMLContent) throws(WorkersError) { _ = try object.call("setInnerContent", content.arguments) }
  /// Removes the element and all that is in it.
  public func remove() throws(WorkersError) { _ = try object.call("remove") }
  /// Removes only the tags.
  public func removeAndKeepContent() throws(WorkersError) { _ = try object.call("removeAndKeepContent") }

  /// Runs `handle` at the end tag, after the handlers of what is in the element. Throws for an element that has no end tag,
  /// such as `img`.
  ///
  /// Only the last handler that you set for an element runs. If the page leaves the end tag out, as it may for `p`, it runs at
  /// the end tag of the element around it, or not at all. So compare `HTMLEndTag.name` before you change anything.
  public func onEndTag(_ handle: @escaping (HTMLEndTag) async throws -> Void) throws(WorkersError) {
    _ = try object.call("onEndTag", [handler("HTMLRewriter") { try await handle(HTMLEndTag(object: $0)) }])
  }
}

public struct HTMLEndTag {
  let object: JSObject

  public var name: String {
    get throws(WorkersError) { try object.text("name") }
  }

  public func insertBefore(_ content: HTMLContent) throws(WorkersError) { _ = try object.call("before", content.arguments) }
  public func insertAfter(_ content: HTMLContent) throws(WorkersError) { _ = try object.call("after", content.arguments) }
  /// Removes only this tag.
  public func remove() throws(WorkersError) { _ = try object.call("remove") }
}

/// A part of a text.
public struct HTMLText {
  let object: JSObject
  /// As it is written in the page, so `&amp;` is not decoded, and putting it back with `.text` would escape it twice. Can be
  /// empty in the last part.
  public let text: String
  /// Whether this is the last part of the text.
  public let isLast: Bool

  init(_ object: JSObject) throws(WorkersError) {
    self.object = object
    text = try object.text("text")
    isLast = try object.property("lastInTextNode").boolean ?? false
  }

  public func insertBefore(_ content: HTMLContent) throws(WorkersError) { _ = try object.call("before", content.arguments) }
  public func insertAfter(_ content: HTMLContent) throws(WorkersError) { _ = try object.call("after", content.arguments) }
  public func replace(with content: HTMLContent) throws(WorkersError) { _ = try object.call("replace", content.arguments) }
  public func remove() throws(WorkersError) { _ = try object.call("remove") }
}

public struct HTMLComment {
  let object: JSObject

  public var text: String {
    get throws(WorkersError) { try object.text("text") }
  }

  /// Throws for a text that would end the comment.
  public func setText(_ text: String) throws(WorkersError) {
    try object.setProperty("text", text)
  }

  public func insertBefore(_ content: HTMLContent) throws(WorkersError) { _ = try object.call("before", content.arguments) }
  public func insertAfter(_ content: HTMLContent) throws(WorkersError) { _ = try object.call("after", content.arguments) }
  public func replace(with content: HTMLContent) throws(WorkersError) { _ = try object.call("replace", content.arguments) }
  public func remove() throws(WorkersError) { _ = try object.call("remove") }
}

public struct HTMLDocumentEnd {
  let object: JSObject

  public func append(_ content: HTMLContent) throws(WorkersError) { _ = try object.call("append", content.arguments) }
}

extension JSObject {
  /// Like `property`, for a setter that can refuse the value.
  fileprivate func setProperty(_ name: String, _ value: String) throws(WorkersError) {
    guard let reflect = JSObject.global.Reflect.object else { throw .unexpectedValue("Reflect") }
    _ = try reflect.call("set", [self, name, value])
  }

  fileprivate func text(_ name: String) throws(WorkersError) -> String {
    guard let text = try property(name).string else { throw .unexpectedValue(name) }
    return text
  }
}
