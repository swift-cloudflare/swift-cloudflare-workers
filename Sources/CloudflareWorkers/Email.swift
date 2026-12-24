public import HTTPTypes
import JavaScriptEventLoop
import JavaScriptKit

/// An email that arrived at an address of Email Routing.
///
/// Anybody can write any sender into an email, so do not trust `from` or the headers. In particular do not look for
/// `dmarc=pass` in `headers`: the sender can add an `Authentication-Results` header too, and `headers` joins them. To check the
/// sender, parse `content()` and use only the first such header, which must start with `mx.cloudflare.net`.
public struct IncomingEmail {
  let object: JSObject
  /// The sender of the envelope. It can differ from the `From` header.
  public let from: String
  /// The recipient of the envelope.
  public let to: String
  public let headers: HTTPFields
  /// The size of the whole email in bytes.
  public let size: Int64

  init(_ object: JSObject) throws(WorkersError) {
    guard let from = object["from"].string, let to = object["to"].string, let headers = object["headers"].object,
      let size = object["rawSize"].integer
    else { throw .unexpectedValue("IncomingEmail") }
    self.object = object
    self.from = from
    self.to = to
    self.headers = try HTTPFields(headers)
    self.size = size
  }

  /// Reads the whole email in MIME format, with the headers. Call it once. Throws `.bodyTooLarge` for one longer than
  /// `maximumSize` bytes.
  public func content(maximumSize: Int? = nil) async throws(WorkersError) -> [UInt8] {
    if let maximumSize, size > maximumSize { throw .bodyTooLarge(limit: maximumSize) }
    guard let stream = object["raw"].object else { throw .unexpectedValue("IncomingEmail") }
    return try await readStream(stream, limit: maximumSize)
  }

  /// The whole email in MIME format, in parts. Use it instead of `content`.
  public var stream: ByteStream {
    get throws(WorkersError) {
      guard let stream = object["raw"].object else { throw .unexpectedValue("IncomingEmail") }
      return ByteStream(stream)
    }
  }

  /// Refuses the email. The sending server tells the sender the reason.
  public func reject(_ reason: String) throws(WorkersError) {
    _ = try object.call("setReject", [reason])
  }

  /// Sends the email on to an address that you verified in Email Routing.
  ///
  /// `headers` are added to the email. The runtime leaves out those whose names do not start with `X-`.
  public func forward(to address: String, headers: HTTPFields = [:]) async throws(WorkersError) {
    _ = try await object.callAsync("forward", [address, headers.jsHeaders()])
  }

  /// Answers the sender, once for each email. The domain of `message.from` must be the one the email arrived at, and the email
  /// must have a `Message-ID` header and pass DMARC.
  public func reply(_ message: EmailMessage) async throws(WorkersError) {
    _ = try await sendEmail(message.jsObject(), with: object, "reply")
  }
}

/// Sends emails.
public struct EmailSender {
  let object: JSObject

  /// Returns the ID of the email, if the runtime gives one. Throws `.email` with a code that tells whether it helps to try
  /// again. See [the list](https://developers.cloudflare.com/email-service/api/send-emails/workers-api/).
  @discardableResult
  public func send(
    _ message: EmailMessage, to recipients: [EmailAddress], cc: [EmailAddress] = [], bcc: [EmailAddress] = []
  ) async throws(WorkersError) -> String? {
    let email = message.jsObject()
    email["to"] = .object(jsArray(recipients))
    if !cc.isEmpty { email["cc"] = .object(jsArray(cc)) }
    if !bcc.isEmpty { email["bcc"] = .object(jsArray(bcc)) }
    return try await sendEmail(email, with: object, "send").object?["messageId"].string
  }

  private func jsArray(_ addresses: [EmailAddress]) -> JSObject {
    let array = JSObject.global.Array.function!.new()
    for (index, address) in addresses.enumerated() { array[index] = address.jsValue }
    return array
  }
}

private func sendEmail(_ email: JSObject, with object: JSObject, _ method: String) async throws(WorkersError) -> JSValue {
  // A line break would start another header, such as `Bcc`.
  guard let subject = email["subject"].string, !subject.utf8.contains(10), !subject.utf8.contains(13) else {
    throw .email(code: "E_INVALID_SUBJECT", message: "The subject contains a line break")
  }
  // `callAsync` keeps only the name and the message of an error.
  guard let function = object[method].function else { throw .unexpectedValue(method) }
  let thrown: JSValue
  do {
    let returned = try function.throws(this: object, arguments: [email])
    guard let promise = JSPromise(from: returned) else { return returned }
    switch await promise.outcome() {
    case .fulfilled(let value): return value
    case .rejected(let error): thrown = error
    }
  } catch {
    thrown = (error as? JSException)?.thrownValue ?? .undefined
  }
  if let code = thrown.object?["code"].string { throw .email(code: code, message: thrown.object?["message"].string ?? "") }
  throw WorkersError(thrown)
}

/// An email to send or to answer with.
public struct EmailMessage: Sendable, Equatable {
  public var from: EmailAddress
  public var subject: String
  public var text: String?
  /// Escape what comes from a user before you put it in here.
  public var html: String?
  public var replyTo: EmailAddress?
  public var headers: [String: String]
  public var attachments: [Attachment]

  public init(
    from: EmailAddress, subject: String, text: String? = nil, html: String? = nil, replyTo: EmailAddress? = nil,
    headers: [String: String] = [:], attachments: [Attachment] = []
  ) {
    self.from = from
    self.subject = subject
    self.text = text
    self.html = html
    self.replyTo = replyTo
    self.headers = headers
    self.attachments = attachments
  }

  public struct Attachment: Sendable, Equatable {
    public var filename: String
    public var contentType: String
    public var content: [UInt8]
    /// Set it to show the attachment inside `html`, as `<img src="cid:…">`.
    public var contentID: String?

    public init(filename: String, contentType: String, content: [UInt8], contentID: String? = nil) {
      self.filename = filename
      self.contentType = contentType
      self.content = content
      self.contentID = contentID
    }
  }

  func jsObject() -> JSObject {
    let headers = JSObject()
    for (name, value) in self.headers { headers[name] = value.jsValue }
    let attachments = JSObject.global.Array.function!.new()
    for (index, attachment) in self.attachments.enumerated() {
      attachments[index] = .object(
        makeObject([
          "filename": attachment.filename, "type": attachment.contentType, "content": JSUint8Array(attachment.content).jsValue,
          "disposition": attachment.contentID == nil ? "attachment" : "inline", "contentId": attachment.contentID,
        ]))
    }
    return makeObject([
      "from": from.jsValue, "subject": subject, "text": text, "html": html, "replyTo": replyTo?.jsValue,
      "headers": self.headers.isEmpty ? nil : headers, "attachments": self.attachments.isEmpty ? nil : attachments,
    ])
  }
}

/// An address, with a name to show if there is one.
public struct EmailAddress: Sendable, Equatable, ExpressibleByStringLiteral {
  public var email: String
  public var name: String?

  public init(_ email: String, name: String? = nil) {
    self.email = email
    self.name = name
  }

  public init(stringLiteral value: String) { self.init(value) }

  var jsValue: JSValue {
    guard let name else { return email.jsValue }
    return .object(makeObject(["email": email, "name": name]))
  }
}
