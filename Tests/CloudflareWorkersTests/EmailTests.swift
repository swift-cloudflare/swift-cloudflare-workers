import HTTPTypes
import JavaScriptEventLoop
import JavaScriptKit
import Testing

@testable import CloudflareWorkers

struct Mailing: Worker {
  func fetch(_ request: Request, env: Env, context: ExecutionContext) async throws -> Response { Response("") }

  func email(_ email: IncomingEmail, env: Env, context: ExecutionContext) async throws {
    if email.from == "bad@a.test" { return try email.reject("no") }
    try await email.forward(to: "me@b.test", headers: [HTTPField.Name("X-Size")!: "\(email.size)"])
    try await email.reply(EmailMessage(from: "bot@b.test", subject: "Re", text: "ok"))
  }

  func tail(_ events: [TailEvent], env: Env, context: ExecutionContext) async throws {
    for event in events { try await env.kv("KV").put(event.outcome, "\(event.logs.count) \(event.request?.status ?? 0)") }
  }
}

func incomingEmail(from: String = "x@a.test", raw: String = "new Response('Subject: s\\r\\n\\r\\n値').body") -> JSObject {
  evaluate("""
    { from: "\(from)", to: "y@b.test", headers: new Headers({ subject: "s" }), rawSize: 19, raw: \(raw), log: [],
      setReject(r) { this.log.push("reject " + r); }, async forward(to, h) { this.log.push("forward " + to + " " + JSON.stringify([...h])); },
      async reply(m) { this.log.push("reply " + JSON.stringify(m)); }, summary() { return this.log.join("|"); } }
    """)
}

@Suite struct Emails {
  @Test func readsAnEmail() async throws {
    let email = try IncomingEmail(incomingEmail())
    #expect((email.from, email.to, email.size) == ("x@a.test", "y@b.test", 19))
    #expect(email.headers[HTTPField.Name("Subject")!] == "s")
    #expect(String(decoding: try await email.content(), as: UTF8.self).hasSuffix("値"))
    await #expect(throws: WorkersError.bodyTooLarge(limit: 18)) { _ = try await IncomingEmail(incomingEmail()).content(maximumSize: 18) }
    // rawSize が実際より小さくても、上限を超えて読まない。
    await #expect(throws: WorkersError.bodyTooLarge(limit: 20)) {
      _ = try await IncomingEmail(incomingEmail(raw: "new Response('x'.repeat(100)).body")).content(maximumSize: 20)
    }
    #expect(throws: WorkersError.unexpectedValue("IncomingEmail")) { _ = try IncomingEmail(evaluate("{ from: 'a' }")) }
    // 一度読んだストリームを渡すと、JavaScript の例外が出る。受け止めないと Worker が固まる。
    let read = try IncomingEmail(incomingEmail())
    _ = try await read.content()
    await #expect(throws: WorkersError.self) { _ = try await read.content() }
  }

  @Test func forwardsAnswersAndRejects() async throws {
    let good = incomingEmail()
    _ = try await deliver(Mailing(), "email", good)
    #expect(good.summary!().string == #"forward me@b.test [["x-size","19"]]|reply {"from":"bot@b.test","subject":"Re","text":"ok"}"#)
    let bad = incomingEmail(from: "bad@a.test")
    _ = try await deliver(Mailing(), "email", bad)
    #expect(bad.summary!().string == "reject no")
    await #expect(throws: JSException.self) { _ = try await deliver(FetchOnly(), "email", incomingEmail()) }
  }

  @Test func tellsWhyAnEmailWasNotSent() async throws {
    let sender = EmailSender(object: evaluate("{ async send() { throw Object.assign(new Error('slow down'), { code: 'E_RATE_LIMIT_EXCEEDED' }); } }"))
    var message = EmailMessage(from: "a@b.test", subject: "s")
    await #expect(throws: WorkersError.email(code: "E_RATE_LIMIT_EXCEEDED", message: "slow down")) { try await sender.send(message, to: ["c@d.test"]) }
    message.subject = "s\r\nBcc: x@y.test"
    await #expect(throws: WorkersError.email(code: "E_INVALID_SUBJECT", message: "The subject contains a line break")) {
      try await sender.send(message, to: ["c@d.test"])
    }
  }

  @Test func sendsAnEmail() async throws {
    let env = Env(object: evaluate("{ MAIL: { async send(m) { this.sent = JSON.stringify(m, (k, v) => ArrayBuffer.isView(v) ? [...v] : v); return { messageId: '7' }; } } }"))
    let sender = try env.email("MAIL")
    var message = EmailMessage(from: EmailAddress("a@b.test", name: "名"), subject: "s", html: "<p>", headers: ["X-A": "1"])
    message.attachments = [.init(filename: "f", contentType: "image/png", content: [1, 2], contentID: "c")]
    #expect(try await sender.send(message, to: ["c@d.test", EmailAddress("e@f.test", name: "e")], bcc: ["g@h.test"]) == "7")
    #expect(
      sender.object.sent.string
        == #"{"from":{"email":"a@b.test","name":"名"},"subject":"s","html":"<p>","headers":{"X-A":"1"},"#
        + #""attachments":[{"filename":"f","type":"image/png","content":[1,2],"disposition":"inline","contentId":"c"}],"#
        + #""to":["c@d.test",{"email":"e@f.test","name":"e"}],"bcc":["g@h.test"]}"#)
  }
}

@Suite struct Tails {
  @Test func readsWhatARunDid() async throws {
    let item = """
      { outcome: "exception", scriptName: "w", eventTimestamp: 1800000000001, cpuTime: 1.5, wallTime: 20,
        event: { request: { method: "GET", url: "https://a.test/" }, response: { status: 500 } },
        logs: [{ level: "log", message: ["値", { a: 1 }], timestamp: 2 }], exceptions: [{ name: "Error", message: "m", timestamp: 3 }] }
      """
    let event = try TailEvent(evaluate(item))
    #expect(event.outcome == "exception")
    #expect(event.scriptName == "w")
    #expect(event.timestampMilliseconds == 1_800_000_000_001)
    #expect(event.request == .init(method: "GET", url: "https://a.test/", status: 500))
    #expect(event.logs == [.init(level: "log", message: #"["値",{"a":1}]"#, timestampMilliseconds: 2)])
    #expect(event.exceptions == [.init(name: "Error", message: "m", stack: nil, timestampMilliseconds: 3)])
    #expect(try event.json().contains(#""outcome":"exception""#))

    let env = evaluate("{ KV: \(memoryKV) }")
    _ = try await deliver(Mailing(), "tail", evaluate("[\(item), { outcome: 'ok', event: null, logs: [], exceptions: [] }]"), env: env)
    #expect(try await Env(object: env).kv("KV").get(["exception", "ok"]) == ["1 500", "0 0"])
    #expect(throws: WorkersError.unexpectedValue("TailEvent")) { _ = try TailEvent(JSObject()) }
  }
}
