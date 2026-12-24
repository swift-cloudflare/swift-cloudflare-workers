import HTTPTypes
import JavaScriptEventLoop
import JavaScriptKit
import Testing

@testable import CloudflareWorkers

/// Records the arguments of each call and answers with `answer`. The example checks the behavior on a local bucket.
func makeR2(_ answer: String) throws -> R2Bucket {
  let bucket = """
    (() => {
      const log = [];
      const call = (name) => async (...values) => { log.push([name, ...values]); return \(answer); };
      return { log, head: call("head"), get: call("get"), put: call("put"), delete: call("delete"), list: call("list"), createMultipartUpload() {}, resumeMultipartUpload() { return null; } };
    })()
    """
  return try Env(object: evaluate("{ FILES: \(bucket) }")).r2("FILES")
}

let r2Object = #"key: "a", version: "v", size: 3, etag: "e", httpEtag: "\"e\"", uploaded: new Date(5)"#

func log(_ bucket: R2Bucket) -> String? {
  let replacer = evaluate("(key, value) => value instanceof Headers ? [...value] : ArrayBuffer.isView(value) ? [...value] : value")
  return JSObject.global.JSON.object?.stringify?(bucket.object["log"], replacer).string
}

@Suite struct R2 {
  @Test func readsAnObjectWithoutMetadata() async throws {
    let object = try await makeR2("({ \(r2Object) })").head("a")
    #expect(
      object
        == R2Object(
          key: "a", version: "v", size: 3, etag: "e", httpETag: "\"e\"", uploadedMilliseconds: 5, httpMetadata: R2HTTPMetadata(),
          customMetadata: [:], range: nil))
  }

  // Int が 32 ビットの Wasm でも、2 GB を超えるオブジェクトの大きさと範囲を失わない。
  @Test func readsSizesBeyond32Bits() async throws {
    let object = try await makeR2("({ \(r2Object), size: 2 ** 40, range: { offset: 2 ** 39, length: 2 ** 39 } })").head("a")
    #expect(object?.size == 1 << 40)
    #expect(object?.range == (1 << 39)..<(1 << 40))
  }

  @Test(arguments: [
    "undefined", "({})", "({ \(r2Object), size: NaN })", "({ \(r2Object), uploaded: 5 })", "({ \(r2Object), key: undefined })",
    "({ \(r2Object), uploaded: new Date(NaN) })",
  ])
  func refusesAnObjectThatIsNotAsDocumented(answer: String) async throws {
    let bucket = try makeR2(answer)
    await #expect(throws: WorkersError.unexpectedValue("R2Object")) { _ = try await bucket.head("a") }
    await #expect(throws: WorkersError.unexpectedValue("R2Object")) { _ = try await bucket.get("a") }
    await #expect(throws: WorkersError.unexpectedValue("R2Object")) { try await bucket.put("a", "") }
  }

  @Test(arguments: ["{ offset: -1, length: 1 }", "{ offset: 1, length: -1 }", "{ offset: 2 ** 62, length: 2 ** 62 }", "{ suffix: 1 }"])
  func ignoresARangeThatIsNotAsDocumented(range: String) async throws {
    #expect(try await makeR2("({ \(r2Object), range: \(range) })").head("a")?.range == nil)
  }

  @Test func refusesAnswersThatOnlyAConditionCanCause() async throws {
    await #expect(throws: WorkersError.unexpectedValue("get")) { _ = try await makeR2("({ \(r2Object) })").get("a") }
    await #expect(throws: WorkersError.unexpectedValue("put")) { try await makeR2("null").put("a", "") }
  }

  @Test func sendsRangesAndConditions() async throws {
    let bucket = try makeR2("null")
    _ = try await bucket.get("a", range: .offset(1 << 40, length: 2), onlyIf: .uploadedAfter(milliseconds: 5))
    _ = try await bucket.get("a", range: .headers([.range: "bytes=1-2"]))
    _ = try await bucket.put("a", [1, 255], httpMetadata: R2HTTPMetadata(contentType: "t"), customMetadata: ["k": "v"], onlyIf: .etagDoesNotMatch("*"))
    #expect(
      log(bucket) == #"[["get","a",{"range":{"offset":1099511627776,"length":2},"onlyIf":{"uploadedAfter":"1970-01-01T00:00:00.005Z"}}],"#
        + #"["get","a",{"range":[["range","bytes=1-2"]]}],"#
        + #"["put","a",[1,255],{"httpMetadata":{"contentType":"t"},"customMetadata":{"k":"v"},"onlyIf":{"etagDoesNotMatch":"*"}}]]"#)
  }

  // 素のオブジェクトへの代入では __proto__ が黙って消える。
  @Test func refusesMetadataThatJavaScriptWouldDrop() async throws {
    let bucket = try makeR2("null")
    await #expect(throws: WorkersError.unexpectedValue("__proto__")) { try await bucket.put("a", "", customMetadata: ["__proto__": "x"]) }
    #expect(log(bucket) == "[]")
  }

  @Test func readsNoBodyThatIsLongerThanTheLimit() async throws {
    let body = "({ \(r2Object), body: { cancel() { globalThis.r2Cancelled = true; } }, async arrayBuffer() { throw new Error('read'); } })"
    let object = try #require(try await makeR2(body).get("a"))
    await #expect(throws: WorkersError.bodyTooLarge(limit: 2)) { _ = try await object.body(maximumSize: 2) }
    #expect(JSObject.global.r2Cancelled.boolean == true)
  }

  // cursor がないのに続きがあると言われたとき、最後のページと取り違えない。
  @Test func refusesAPageWithoutACursorToTheNext() async throws {
    let bucket = try makeR2("({ objects: [], truncated: true })")
    await #expect(throws: WorkersError.unexpectedValue("list")) { _ = try await bucket.list() }
    #expect(try await makeR2("({ objects: [], truncated: false, cursor: 'x' })").list() == R2List(objects: [], prefixes: [], cursor: nil))
  }

  @Test func storesAnObjectInParts() async throws {
    let upload = "{ key: 'a', uploadId: 'u', log: [], async uploadPart(n, b) { this.log.push([n, [...b]]); return { partNumber: n, etag: 'e' + n }; }, async complete(p) { this.log.push(p); return { \(r2Object) }; }, async abort() { this.log.push('abort'); } }"
    let multipart = try R2MultipartUpload(evaluate(upload).jsValue)
    #expect((multipart.key, multipart.id) == ("a", "u"))
    let part = try await multipart.uploadPart(2, [1])
    #expect(part == R2UploadedPart(number: 2, etag: "e2"))
    #expect(try await multipart.complete([part]).key == "a")
    try await multipart.abort()
    #expect(JSObject.global.JSON.object?.stringify?(multipart.object["log"]).string == #"[[2,[1]],[{"partNumber":2,"etag":"e2"}],"abort"]"#)
    let bucket = try makeR2("null")
    #expect(throws: WorkersError.unexpectedValue("R2MultipartUpload")) { _ = try bucket.resumeMultipartUpload("a", id: "u") }
  }

  @Test func asksNothingToDeleteNoKeys() async throws {
    let bucket = try makeR2("undefined")
    try await bucket.delete([])
    #expect(log(bucket) == "[]")
  }

  @Test func namesTheMissingBinding() {
    #expect(throws: WorkersError.missingBinding("KV")) { _ = try Env(object: evaluate("{ KV: \(memoryKV) }")).r2("KV") }
  }
}
