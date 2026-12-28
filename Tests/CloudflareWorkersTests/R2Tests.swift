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
  let replacer = evaluate("(key, value) => value instanceof Headers ? [...value] : ArrayBuffer.isView(value) ? [...value] : value instanceof ArrayBuffer ? { buffer: [...new Uint8Array(value)] } : value")
  return JSObject.global.JSON.object?.stringify?(bucket.object["log"], replacer).string
}

@Suite struct R2 {
  @Test func readsAnObjectWithoutMetadata() async throws {
    let object = try await makeR2("({ \(r2Object) })").head("a")
    #expect(
      object
        == R2Object(
          key: "a", version: "v", size: 3, etag: "e", httpETag: "\"e\"", uploadedMilliseconds: 5, httpMetadata: R2HTTPMetadata(),
          customMetadata: [:], range: nil, checksums: R2Checksums(), storageClass: nil, encryptionKeyMD5: nil))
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

  // 引数の渡し漏れは、鍵とクラスを無視するローカルのバケットでは分からない。
  @Test func sendsEveryOptionFromEveryPut() async throws {
    let plain = try makeR2("({ \(r2Object) })")
    let bucket = plain.encrypted(with: try R2EncryptionKey([UInt8](repeating: 7, count: 32)))
    let (sum, type, custom) = (R2Checksum.sha256([1]), R2HTTPMetadata(contentType: "t"), ["k": "v"])
    let stream = ByteStream(evaluate("{ toJSON: () => 'stream' }"))
    let entries = try #require(bucket.object["log"].object)
    func options(_ index: Int) -> String? { JSObject.global.JSON.object?.stringify?(entries[index].object![3], evaluate("(k, v) => v instanceof ArrayBuffer ? [...new Uint8Array(v)].join('') : v")).string }

    try await bucket.put("a", [1], httpMetadata: type, customMetadata: custom, checksum: sum, storageClass: .infrequentAccess)
    try await bucket.put("a", "a", httpMetadata: type, customMetadata: custom, checksum: sum, storageClass: .infrequentAccess)
    try await bucket.put("a", stream, httpMetadata: type, customMetadata: custom, checksum: sum, storageClass: .infrequentAccess)
    let key = String(repeating: "7", count: 32)
    let start = #"{"httpMetadata":{"contentType":"t"},"customMetadata":{"k":"v"},"#
    let end = #""storageClass":"InfrequentAccess","ssecKey":"\#(key)","sha256":"1"}"#
    for index in 0..<3 { #expect(options(index) == start + end) }

    let condition = R2Condition.etagMatches("e")
    _ = try await bucket.put("a", [1], httpMetadata: type, customMetadata: custom, checksum: sum, storageClass: .infrequentAccess, onlyIf: condition)
    _ = try await bucket.put("a", "a", httpMetadata: type, customMetadata: custom, checksum: sum, storageClass: .infrequentAccess, onlyIf: condition)
    _ = try await bucket.put("a", stream, httpMetadata: type, customMetadata: custom, checksum: sum, storageClass: .infrequentAccess, onlyIf: condition)
    for index in 3..<6 { #expect(options(index) == start + #""onlyIf":{"etagMatches":"e"},"# + end) }

    // 元のバケットは鍵を使わないまま。
    try await plain.put("a", "")
    #expect(options(6) == #"{"httpMetadata":{},"customMetadata":{}}"#)
  }

  @Test(arguments: [("md5", R2Checksum.md5([1])), ("sha1", .sha1([1])), ("sha256", .sha256([1])), ("sha384", .sha384([1])), ("sha512", .sha512([1]))])
  func namesTheChecksum(name: String, checksum: R2Checksum) async throws {
    let bucket = try makeR2("({ \(r2Object) })")
    try await bucket.put("a", "", checksum: checksum)
    #expect(log(bucket) == #"[["put","a","",{"httpMetadata":{},"customMetadata":{},"\#(name)":{"buffer":[1]}}]]"#)
  }

  @Test func readsWithTheKey() async throws {
    let bucket = try makeR2("null").encrypted(with: R2EncryptionKey([UInt8](repeating: 7, count: 32)))
    _ = try await bucket.get("a")
    _ = try await bucket.get("a", range: .suffix(1), onlyIf: .etagMatches("e"))
    let key = #""ssecKey":{"buffer":[\#([String](repeating: "7", count: 32).joined(separator: ","))]}"#
    #expect(log(bucket) == #"[["get","a",{\#(key)}],["get","a",{"range":{"suffix":1},"onlyIf":{"etagMatches":"e"},\#(key)}]]"#)
  }

  @Test func readsChecksumsClassesAndTheHashOfTheKey() async throws {
    let answer = "({ \(r2Object), checksums: { md5: new Uint8Array([1, 255]).buffer, sha512: new Uint8Array([2]).buffer }, storageClass: 'Standard', ssecKeyMd5: 'ab' })"
    let object = try await makeR2(answer).head("a")
    #expect(object?.checksums == R2Checksums(md5: [1, 255], sha512: [2]))
    #expect(object?.storageClass == .standard)
    #expect(object?.encryptionKeyMD5 == "ab")
    // wrangler dev は空の文字列を返す。
    #expect(try await makeR2("({ \(r2Object), checksums: {}, storageClass: '' })").head("a")?.storageClass == nil)
  }

  // nil にすると、鍵を忘れたのと同じになり、暗号化せずに保存してしまう。
  @Test func refusesAKeyThatIsNoKey() throws {
    let key = try R2EncryptionKey(hex: String(repeating: "0fA9", count: 16))
    #expect(key.bytes == (0..<16).flatMap { _ in [0x0f, 0xa9] as [UInt8] })
    let digits = String(repeating: "0", count: 63)
    for hex in ["", digits, digits + "g", digits + "0\n", digits + "é", " " + digits, "0x" + digits] {
      #expect(throws: WorkersError.self) { _ = try R2EncryptionKey(hex: hex) }
    }
    for count in [0, 16, 31, 33, 64] { #expect(throws: WorkersError.self) { _ = try R2EncryptionKey([UInt8](repeating: 1, count: count)) } }
  }

  @Test func neverPrintsAKey() throws {
    let key = try R2EncryptionKey([UInt8](repeating: 171, count: 32))
    var dumped = ""
    dump(key, to: &dumped)
    dump([key], to: &dumped)
    let upload = try R2MultipartUpload(evaluate("{ key: 'a', uploadId: 'u' }").jsValue, encryptionKey: key)
    let bucket = try makeR2("null").encrypted(with: key)
    for text in ["\(key)", String(reflecting: key), "\([key])", "\(Optional(key) as Any)", "\(upload)", "\(bucket)", dumped] {
      #expect(text.contains("R2EncryptionKey"))
      #expect(!text.contains("171"))
    }
    do {
      _ = try R2EncryptionKey(hex: "secret")
    } catch {
      #expect(!"\(error)".contains("secret"))
    }
  }

  @Test func encryptsEveryPart() async throws {
    let bucket = evaluate("""
      { log: [], upload(key) { return { key, uploadId: "u", uploadPart: async (n, b, o) => { this.log.push([n, o]); return { etag: "e" }; } }; },
        async createMultipartUpload(key, options) { this.log.push(options); return this.upload(key); }, resumeMultipartUpload(key) { return this.upload(key); } }
      """)
    let r2 = R2Bucket(object: bucket)
    let key = try R2EncryptionKey([UInt8](repeating: 7, count: 32))
    let sent = #"{"buffer":[\#([String](repeating: "7", count: 32).joined(separator: ","))]}"#
    let encrypted = r2.encrypted(with: key)
    _ = try await encrypted.createMultipartUpload("a", storageClass: .standard).uploadPart(1, [1])
    _ = try await encrypted.resumeMultipartUpload("a", id: "u").uploadPart(2, [1])
    _ = try await encrypted.resumeMultipartUpload("a", id: "u").uploadPart(3, ByteStream(JSObject()))
    _ = try await r2.resumeMultipartUpload("a", id: "u").uploadPart(4, [1])
    #expect(
      log(r2) == #"[{"httpMetadata":{},"customMetadata":{},"storageClass":"Standard","ssecKey":\#(sent)},[1,{"ssecKey":\#(sent)}],[2,{"ssecKey":\#(sent)}],[3,{"ssecKey":\#(sent)}],[4,{}]]"#)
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
    let multipart = try R2MultipartUpload(evaluate(upload).jsValue, encryptionKey: nil)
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
