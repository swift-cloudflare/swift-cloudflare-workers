extension KVNamespace {
  /// The `binding` of a KV namespace in `wrangler.jsonc`. Add your own as static members to write `env.kv(.cache)`.
  public struct Name: ExpressibleByStringLiteral, Equatable, Sendable {
    public let rawValue: String

    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
  }
}

extension Queue {
  /// The `binding` of a queue producer in `wrangler.jsonc`. Add your own as static members to write `env.queue(.jobs)`.
  public struct Name: ExpressibleByStringLiteral, Equatable, Sendable {
    public let rawValue: String

    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
  }
}

extension Fetcher {
  /// The `binding` of a service in `wrangler.jsonc`. Add your own as static members to write `env.service(.api)`.
  public struct Name: ExpressibleByStringLiteral, Equatable, Sendable {
    public let rawValue: String

    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
  }
}

extension RateLimiter {
  /// The `name` of a rate limit in `wrangler.jsonc`. Add your own as static members to write `env.rateLimiter(.login)`.
  public struct Name: ExpressibleByStringLiteral, Equatable, Sendable {
    public let rawValue: String

    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
  }
}

extension DurableObjectNamespace {
  /// The `name` of a Durable Object in `wrangler.jsonc`. Add your own as static members to write `env.durableObjects(.counters)`.
  public struct Name: ExpressibleByStringLiteral, Equatable, Sendable {
    public let rawValue: String

    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
  }
}

extension D1Database {
  /// The `binding` of a D1 database in `wrangler.jsonc`. Add your own as static members to write `env.d1(.main)`.
  public struct Name: ExpressibleByStringLiteral, Equatable, Sendable {
    public let rawValue: String

    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
  }
}

extension R2Bucket {
  /// The `binding` of an R2 bucket in `wrangler.jsonc`. Add your own as static members to write `env.r2(.uploads)`.
  public struct Name: ExpressibleByStringLiteral, Equatable, Sendable {
    public let rawValue: String

    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
  }
}

extension AnalyticsDataset {
  /// The `binding` of an Analytics Engine dataset in `wrangler.jsonc`. Add your own as static members to write `env.analytics(.requests)`.
  public struct Name: ExpressibleByStringLiteral, Equatable, Sendable {
    public let rawValue: String

    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
  }
}

extension Pipeline {
  /// The `binding` of a pipeline in `wrangler.jsonc`. Add your own as static members to write `env.pipeline(.events)`.
  public struct Name: ExpressibleByStringLiteral, Equatable, Sendable {
    public let rawValue: String

    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
  }
}

extension DispatchNamespace {
  /// The `binding` of a dispatch namespace in `wrangler.jsonc`. Add your own as static members to write `env.dispatchNamespace(.customers)`.
  public struct Name: ExpressibleByStringLiteral, Equatable, Sendable {
    public let rawValue: String

    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
  }
}

extension EmailSender {
  /// The `name` of an entry of `send_email` in `wrangler.jsonc`. Add your own as static members to write `env.email(.mail)`.
  public struct Name: ExpressibleByStringLiteral, Equatable, Sendable {
    public let rawValue: String

    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
  }
}

extension VectorIndex {
  /// The `binding` of a Vectorize index in `wrangler.jsonc`. Add your own as static members to write `env.vectorIndex(.articles)`.
  public struct Name: ExpressibleByStringLiteral, Equatable, Sendable {
    public let rawValue: String

    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
  }
}

extension WorkflowBinding {
  /// The `binding` of a workflow in `wrangler.jsonc`. Add your own as static members to write `env.workflow(.signup)`.
  public struct Name: ExpressibleByStringLiteral, Equatable, Sendable {
    public let rawValue: String

    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
  }
}
