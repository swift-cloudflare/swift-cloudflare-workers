import JavaScriptEventLoop
import JavaScriptKit
import Testing

@testable import CloudflareWorkers

@Suite struct Models {
  @Test func readsJSONAndFiles() async throws {
    let run = "async run(m, i, o) { this.sent = JSON.stringify([m, i, o]); return i.file ? new Response(new Uint8Array([1, 255])).body : { response: '値' }; }"
    let ai = try Env(object: evaluate("{ AI: { \(run) } }")).ai("AI")
    #expect(try await ai.run("@cf/a", #"{"prompt":"p"}"#, gateway: #"{"id":"g"}"#) == .json(#"{"response":"値"}"#))
    #expect(ai.object.sent.string == #"["@cf/a",{"prompt":"p"},{"gateway":{"id":"g"}}]"#)
    #expect(try await ai.run("@cf/a", #"{"file":1}"#) == .bytes([1, 255]))
    await #expect(throws: WorkersError.self) { _ = try await ai.run("@cf/a", "{") }
    let failing = AI(object: evaluate("{ async run() { const e = new Error('m'); e.name = 'InferenceUpstreamError'; throw e; } }"))
    await #expect(throws: WorkersError.javaScript(name: "InferenceUpstreamError", message: "m")) { _ = try await failing.run("@cf/a", "{}") }
  }
}

@Suite struct Vectors {
  let index = VectorIndex(object: evaluate("""
    { sent: [], async upsert(v) { this.sent.push(v); return { mutationId: "m" }; }, async deleteByIds(v) { this.sent.push(v); return {}; },
      async getByIds() { return [{ id: "a", values: new Float32Array([0.5, 1]), metadata: null }]; },
      async query(v, o) { this.sent.push([v, o]); return { count: 1, matches: [{ id: "a", score: 0.9, metadata: { l: "ja" } }] }; } }
    """))

  var sent: String? { JSObject.global.JSON.object?.stringify?(index.object["sent"]).string }

  @Test func writesVectors() async throws {
    #expect(try await index.upsert([.init(id: "a", values: [0.5, 1], namespace: "n", metadata: #"{"l":"ja"}"#), .init(id: "b", values: [])]) == "m")
    #expect(sent == #"[[{"id":"a","values":[0.5,1],"namespace":"n","metadata":{"l":"ja"}},{"id":"b","values":[]}]]"#)
    await #expect(throws: WorkersError.unexpectedValue("deleteByIds")) { try await index.delete(["a"]) }
    #expect(sent?.hasSuffix(#",["a"]]"#) == true)

    let other = VectorIndex(object: evaluate("{ async insert(v) { this.sent = JSON.stringify(v); return { mutationId: 'i' }; }, async deleteByIds(v) { return { mutationId: v.join() }; } }"))
    #expect(try await other.insert([.init(id: "a", values: [1])]) == "i")
    #expect(other.object.sent.string == #"[{"id":"a","values":[1]}]"#)
    #expect(try await other.delete(["a", "b"]) == "a,b")
  }

  // JSON にすると null になり、ベクトルが壊れたまま保存される。
  @Test func refusesNumbersThatJSONCannotHold() async throws {
    for number in [Double.nan, .infinity] {
      await #expect(throws: WorkersError.unsupportedNumber) { try await index.upsert([.init(id: "a", values: [number])]) }
      await #expect(throws: WorkersError.unsupportedNumber) { _ = try await index.query([number]) }
    }
  }

  // 空や欠けたベクトルとして返すと、呼び出し側は「ない」と判断して先へ進んでしまう。
  @Test func throwsForUnexpectedAnswers() async throws {
    let answers = ["5", "{ error: 'x' }", "[null]", "[{ id: 'a' }]", "[{ id: 'a', values: { length: -1 } }]", "[{ id: 'a', values: { length: 1e10 } }]", "[{ id: 'a', values: [1, null] }]"]
    for answer in answers {
      let index = VectorIndex(object: evaluate("{ async getByIds() { return \(answer); }, async query() { return { matches: \(answer) }; } }"))
      await #expect(throws: WorkersError.unexpectedValue("getByIds")) { _ = try await index.vectors(["a"]) }
      await #expect(throws: WorkersError.unexpectedValue("query")) { _ = try await index.query([1]) }
    }
  }

  @Test func readsMatchesAndVectors() async throws {
    let matches = try await index.query([1, 2], limit: 3, filter: #"{"l":"ja"}"#, metadata: .all)
    #expect(matches == [.init(id: "a", score: 0.9, namespace: nil, values: nil, metadata: #"{"l":"ja"}"#)])
    #expect(sent == #"[[[1,2],{"topK":3,"filter":{"l":"ja"},"returnValues":false,"returnMetadata":"all"}]]"#)
    #expect(try await index.vectors(["a"]) == [.init(id: "a", values: [0.5, 1])])

    let full = VectorIndex(object: evaluate("{ async query(v, o) { this.sent = JSON.stringify(o); return { matches: [{ id: 'a', score: 1, values: [2, 3], namespace: 'n' }] }; } }"))
    #expect(try await full.query([1], namespace: "n", returnsValues: true) == [.init(id: "a", score: 1, namespace: "n", values: [2, 3], metadata: nil)])
    #expect(full.object.sent.string == #"{"topK":5,"namespace":"n","returnValues":true,"returnMetadata":"none"}"#)
  }
}
