import JavaScriptEventLoop
import JavaScriptKit
import Testing

@testable import CloudflareWorkers

/// ランタイムと同じところで投げる。
let fakeContainer = """
  (() => {
    let finish;
    return {
      log: [], running: false, images: { base: 'registry/base@sha256:1' },
      start(options) {
        if (this.running) throw new Error('start() cannot be called on a container that is already running.');
        this.running = true;
        this.log.push(options);
        this.exit = new Promise((resolve, reject) => { finish = { resolve, reject }; });
        this.exit.catch(() => {});
      },
      async monitor() { if (!this.exit) throw new Error('monitor() cannot be called on a container that is not running.'); await this.exit; },
      end(code) {
        this.running = false;
        code === 0 ? finish.resolve() : finish.reject(Object.assign(new Error('Container exited with unexpected exit code: ' + code), { exitCode: code }));
      },
      break() { this.running = false; finish.reject(new Error('no such image')); },
      async destroy() { if (this.running) this.end(137); },
      signal(number) {
        if (!this.running) throw new Error('signal() cannot be called on a container that is not running.');
        this.log.push(number);
        this.end(128 + number);
      },
      async setInactivityTimeout(milliseconds) { this.log.push(milliseconds); },
      getTcpPort(port) {
        if (!(port > 0 && port < 65536)) throw new TypeError('Invalid port number: ' + port);
        return { async fetch(request) { return new Response(port + ' ' + request.method + ' ' + request.url); } };
      },
    };
  })()
  """

@Suite struct Containers {
  let container = Container(object: evaluate(fakeContainer))

  var log: String? { JSObject.global.JSON.object?.stringify?(container.object["log"]).string }

  @Test func startsWithTheOptions() throws {
    #expect(try !container.isRunning)
    try container.start()
    #expect(try container.isRunning)
    #expect(log == #"[{"env":{},"enableInternet":false}]"#)
    #expect(throws: WorkersError.javaScript(name: "Error", message: "start() cannot be called on a container that is already running.")) {
      try container.start()
    }
  }

  @Test func startsAnImage() throws {
    try container.start(
      image: container.image(named: "base"), instance: "basic", entrypoint: ["sh", "-c", "値"], environment: ["A": "1 2"], allowsInternet: true)
    #expect(
      log == #"[{"image":"registry/base@sha256:1","instance":"basic","entrypoint":["sh","-c","値"],"env":{"A":"1 2"},"enableInternet":true}]"#)
    #expect(throws: WorkersError.missingBinding("none")) { _ = try container.image(named: "none") }
  }

  @Test func keepsEveryVariable() throws {
    #expect(throws: WorkersError.unexpectedValue("__proto__")) { try container.start(environment: ["__proto__": "a"]) }
    #expect(try !container.isRunning)
    try container.start(environment: ["constructor": "a"])
    #expect(log == #"[{"env":{"constructor":"a"},"enableInternet":false}]"#)
  }

  @Test func staysForAWhile() async throws {
    try await container.setInactivityTimeout(.seconds(90))
    #expect(log == "[90000]")
  }

  @Test func tellsHowItEnded() async throws {
    try container.start()
    _ = container.object.end!(0)
    #expect(try await container.waitUntilExit() == 0)
    try container.start()
    _ = container.object.end!(3)
    #expect(try await container.waitUntilExit() == 3)
    try container.start()
    try container.signal(15)
    #expect(try await container.waitUntilExit() == 143)
    try container.start()
    try await container.destroy()
    _ = try await container.waitUntilExit()
    #expect(try !container.isRunning)
    try await container.destroy()
  }

  // 終了コードのないエラーを 0 や別のコードにすると、起動の失敗に気づけない。
  @Test func failsWhenItDidNotRun() async throws {
    await #expect(throws: WorkersError.self) { _ = try await container.waitUntilExit() }
    #expect(throws: WorkersError.self) { try container.signal(15) }
    try container.start()
    _ = container.object["break"].function!(this: container.object)
    await #expect(throws: WorkersError.javaScript(name: "Error", message: "no such image")) { _ = try await container.waitUntilExit() }
    let odd = Container(object: evaluate("{ running: 'yes', async monitor() { throw Object.assign(new Error('odd'), { exitCode: 'x' }); } }"))
    #expect(throws: WorkersError.unexpectedValue("running")) { _ = try odd.isRunning }
    await #expect(throws: WorkersError.javaScript(name: "Error", message: "odd")) { _ = try await odd.waitUntilExit() }
  }

  @Test func sendsRequestsToAPort() async throws {
    let response = try await container.port(8080).fetch(Request(method: .post, url: "http://container/a"))
    #expect(response.text == "8080 POST http://container/a")
    #expect(throws: WorkersError.javaScript(name: "TypeError", message: "Invalid port number: 0")) { _ = try container.port(0) }
  }

  @Test func throwsWithoutAContainer() throws {
    let transact = evaluate("() => {}")
    for state in ["{ storage: {} }", "{ storage: {}, container: null }", "{ storage: {}, container: undefined }"] {
      let state = try DurableObjectState(object: evaluate(state), transact: transact)
      #expect(throws: WorkersError.missingBinding("container")) { _ = try state.container }
    }
    #expect(try DurableObjectState(object: evaluate("{ storage: {}, container: { running: true } }"), transact: transact).container.isRunning)
  }
}
