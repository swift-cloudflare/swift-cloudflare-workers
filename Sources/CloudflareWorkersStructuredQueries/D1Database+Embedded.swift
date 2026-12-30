#if StructuredQueries && hasFeature(Embedded)
public import CloudflareWorkers
public import StructuredQueriesCore

// Embedded Swift cannot call the requirements of a protocol on the elements of a parameter pack, so there is one method for
// each number of columns and of tables, up to those that the fork of swift-structured-queries supports.

extension D1Database {
  public nonisolated(nonsending) func fetchAll<
    V1: QueryRepresentable, V2: QueryRepresentable
  >(
    _ query: some StructuredQueriesCore.Statement<(V1, V2)>
  ) async throws -> [(V1.QueryOutput, V2.QueryOutput)] {
    try await decode(query.query) { decoder in try decoder.decodeColumns((V1, V2).self) }
  }

  public nonisolated(nonsending) func fetchAll<
    V1: QueryRepresentable, V2: QueryRepresentable, V3: QueryRepresentable
  >(
    _ query: some StructuredQueriesCore.Statement<(V1, V2, V3)>
  ) async throws -> [(V1.QueryOutput, V2.QueryOutput, V3.QueryOutput)] {
    try await decode(query.query) { decoder in try decoder.decodeColumns((V1, V2, V3).self) }
  }

  public nonisolated(nonsending) func fetchAll<
    V1: QueryRepresentable, V2: QueryRepresentable, V3: QueryRepresentable, V4: QueryRepresentable
  >(
    _ query: some StructuredQueriesCore.Statement<(V1, V2, V3, V4)>
  ) async throws -> [(V1.QueryOutput, V2.QueryOutput, V3.QueryOutput, V4.QueryOutput)] {
    try await decode(query.query) { decoder in try decoder.decodeColumns((V1, V2, V3, V4).self) }
  }

  public nonisolated(nonsending) func fetchAll<
    V1: QueryRepresentable, V2: QueryRepresentable, V3: QueryRepresentable, V4: QueryRepresentable, V5: QueryRepresentable
  >(
    _ query: some StructuredQueriesCore.Statement<(V1, V2, V3, V4, V5)>
  ) async throws -> [(V1.QueryOutput, V2.QueryOutput, V3.QueryOutput, V4.QueryOutput, V5.QueryOutput)] {
    try await decode(query.query) { decoder in try decoder.decodeColumns((V1, V2, V3, V4, V5).self) }
  }

  public nonisolated(nonsending) func fetchAll<
    V1: QueryRepresentable, V2: QueryRepresentable, V3: QueryRepresentable, V4: QueryRepresentable, V5: QueryRepresentable, V6: QueryRepresentable
  >(
    _ query: some StructuredQueriesCore.Statement<(V1, V2, V3, V4, V5, V6)>
  ) async throws -> [(V1.QueryOutput, V2.QueryOutput, V3.QueryOutput, V4.QueryOutput, V5.QueryOutput, V6.QueryOutput)] {
    try await decode(query.query) { decoder in try decoder.decodeColumns((V1, V2, V3, V4, V5, V6).self) }
  }

  public nonisolated(nonsending) func fetchAll<
    V1: QueryRepresentable, V2: QueryRepresentable, V3: QueryRepresentable, V4: QueryRepresentable, V5: QueryRepresentable, V6: QueryRepresentable, V7: QueryRepresentable
  >(
    _ query: some StructuredQueriesCore.Statement<(V1, V2, V3, V4, V5, V6, V7)>
  ) async throws -> [(V1.QueryOutput, V2.QueryOutput, V3.QueryOutput, V4.QueryOutput, V5.QueryOutput, V6.QueryOutput, V7.QueryOutput)] {
    try await decode(query.query) { decoder in try decoder.decodeColumns((V1, V2, V3, V4, V5, V6, V7).self) }
  }

  public nonisolated(nonsending) func fetchAll<
    V1: QueryRepresentable, V2: QueryRepresentable, V3: QueryRepresentable, V4: QueryRepresentable, V5: QueryRepresentable, V6: QueryRepresentable, V7: QueryRepresentable, V8: QueryRepresentable
  >(
    _ query: some StructuredQueriesCore.Statement<(V1, V2, V3, V4, V5, V6, V7, V8)>
  ) async throws -> [(V1.QueryOutput, V2.QueryOutput, V3.QueryOutput, V4.QueryOutput, V5.QueryOutput, V6.QueryOutput, V7.QueryOutput, V8.QueryOutput)] {
    try await decode(query.query) { decoder in try decoder.decodeColumns((V1, V2, V3, V4, V5, V6, V7, V8).self) }
  }

  public nonisolated(nonsending) func fetchAll<
    V1: QueryRepresentable, V2: QueryRepresentable, V3: QueryRepresentable, V4: QueryRepresentable, V5: QueryRepresentable, V6: QueryRepresentable, V7: QueryRepresentable, V8: QueryRepresentable, V9: QueryRepresentable
  >(
    _ query: some StructuredQueriesCore.Statement<(V1, V2, V3, V4, V5, V6, V7, V8, V9)>
  ) async throws -> [(V1.QueryOutput, V2.QueryOutput, V3.QueryOutput, V4.QueryOutput, V5.QueryOutput, V6.QueryOutput, V7.QueryOutput, V8.QueryOutput, V9.QueryOutput)] {
    try await decode(query.query) { decoder in try decoder.decodeColumns((V1, V2, V3, V4, V5, V6, V7, V8, V9).self) }
  }

  public nonisolated(nonsending) func fetchAll<
    V1: QueryRepresentable, V2: QueryRepresentable, V3: QueryRepresentable, V4: QueryRepresentable, V5: QueryRepresentable, V6: QueryRepresentable, V7: QueryRepresentable, V8: QueryRepresentable, V9: QueryRepresentable, V10: QueryRepresentable
  >(
    _ query: some StructuredQueriesCore.Statement<(V1, V2, V3, V4, V5, V6, V7, V8, V9, V10)>
  ) async throws -> [(V1.QueryOutput, V2.QueryOutput, V3.QueryOutput, V4.QueryOutput, V5.QueryOutput, V6.QueryOutput, V7.QueryOutput, V8.QueryOutput, V9.QueryOutput, V10.QueryOutput)] {
    try await decode(query.query) { decoder in try decoder.decodeColumns((V1, V2, V3, V4, V5, V6, V7, V8, V9, V10).self) }
  }

  public nonisolated(nonsending) func fetchAll<
    From: Table, J1: Table
  >(
    _ query: Select<(), From, J1>
  ) async throws -> [(From.QueryOutput, J1.QueryOutput)] {
    try await decode(query.selectStar().query) { decoder in try decoder.decodeColumns((From, J1).self) }
  }

  public nonisolated(nonsending) func fetchAll<
    From: Table, J1: Table, J2: Table
  >(
    _ query: Select<(), From, (J1, J2)>
  ) async throws -> [(From.QueryOutput, J1.QueryOutput, J2.QueryOutput)] {
    try await decode(query.selectStar().query) { decoder in try decoder.decodeColumns((From, J1, J2).self) }
  }

  public nonisolated(nonsending) func fetchAll<
    From: Table, J1: Table, J2: Table, J3: Table
  >(
    _ query: Select<(), From, (J1, J2, J3)>
  ) async throws -> [(From.QueryOutput, J1.QueryOutput, J2.QueryOutput, J3.QueryOutput)] {
    try await decode(query.selectStar().query) { decoder in try decoder.decodeColumns((From, J1, J2, J3).self) }
  }

  public nonisolated(nonsending) func fetchAll<
    From: Table, J1: Table, J2: Table, J3: Table, J4: Table
  >(
    _ query: Select<(), From, (J1, J2, J3, J4)>
  ) async throws -> [(From.QueryOutput, J1.QueryOutput, J2.QueryOutput, J3.QueryOutput, J4.QueryOutput)] {
    try await decode(query.selectStar().query) { decoder in try decoder.decodeColumns((From, J1, J2, J3, J4).self) }
  }
}
#endif
