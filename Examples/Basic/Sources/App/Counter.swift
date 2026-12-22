import CloudflareWorkers

struct Refused: Error {}

final class Counter: DurableObject {
  private let storage: DurableObjectStorage

  init(storage: DurableObjectStorage, env: Env) {
    self.storage = storage
  }

  func fetch(_ request: Request) async throws -> Response {
    switch (request.method, request.path) {
    case (.post, "/count"):
      return Response("\(try add(1))")
    case (.post, "/count/later"):
      try await storage.setAlarm(atMilliseconds: 1)
      return Response(status: .accepted)
    case (.post, "/count/fail"):
      return try storage.transaction {
        _ = try add(100)
        throw Refused()
      }
    default:
      return Response("\(try count())")
    }
  }

  func alarm() async throws {
    _ = try add(1000)
  }

  private func count() throws -> Int {
    try storage.json("count").flatMap { Int($0) } ?? 0
  }

  private func add(_ amount: Int) throws -> Int {
    let next = try count() + amount
    try storage.putJSON("count", "\(next)")
    return next
  }
}
