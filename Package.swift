// swift-tools-version:6.4

import PackageDescription

let settings: [SwiftSetting] = [
  .enableUpcomingFeature("ExistentialAny"),
  .enableUpcomingFeature("InternalImportsByDefault"),
  .enableUpcomingFeature("MemberImportVisibility"),
  .enableUpcomingFeature("InferIsolatedConformances"),
  .enableUpcomingFeature("ImmutableWeakCaptures"),
  .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
  .defaultIsolation(nil),
  .strictMemorySafety(),
  .treatAllWarnings(as: .error),
]

// `withTaskGroup` in Embedded Swift 6.4 needs a function of `c++abi`, which the SDK does not link (#116). It is here so that
// the packages that use this one need no setting. Swift 6.5 does not need it.
#if compiler(>=6.5)
  let linkerSettings: [LinkerSetting] = []
#else
  let linkerSettings: [LinkerSetting] = [.linkedLibrary("c++abi", .when(platforms: [.wasi]))]
#endif

let package = Package(
  name: "swift-cloudflare-workers",
  platforms: [.macOS(.v15)],
  products: [
    .library(name: "CloudflareWorkers", targets: ["CloudflareWorkers"]),
    .library(name: "CloudflareWorkersStructuredQueries", targets: ["CloudflareWorkersStructuredQueries"]),
    .plugin(name: "CloudflareWorker", targets: ["CloudflareWorker"]),
  ],
  traits: [
    .trait(
      name: "StructuredQueries",
      description: "Runs the queries of swift-structured-queries on D1. It needs Foundation, so it does not build with Embedded Swift."
    )
  ],
  dependencies: [
    // SwiftPM refuses a tagged version of this package while it depends on a branch, so go back to a release before the next tag.
    // 0.65.0 cuts strings at the first NUL, never frees a `JSClosure`, and does not build with Embedded Swift 6.4.
    .package(url: "https://github.com/swiftwasm/JavaScriptKit.git", branch: "main"),
    .package(url: "https://github.com/apple/swift-http-types.git", from: "1.9.0", traits: []),
    // The fork is for Embedded Swift support, which https://github.com/zunda-pixel/swift-structured-queries/pull/1 adds.
    .package(url: "https://github.com/zunda-pixel/swift-structured-queries.git", branch: "main"),
  ],
  targets: [
    .target(
      name: "CloudflareWorkers",
      dependencies: [
        .product(name: "HTTPTypes", package: "swift-http-types"),
        .product(name: "JavaScriptEventLoop", package: "JavaScriptKit"),
        .product(name: "JavaScriptKit", package: "JavaScriptKit"),
      ],
      swiftSettings: settings,
      linkerSettings: linkerSettings
    ),
    // Empty unless the trait is on.
    .target(
      name: "CloudflareWorkersStructuredQueries",
      dependencies: [
        .target(name: "CloudflareWorkers"),
        .product(name: "JavaScriptKit", package: "JavaScriptKit"),
        .product(
          name: "StructuredQueriesCore", package: "swift-structured-queries", condition: .when(traits: ["StructuredQueries"])),
      ],
      swiftSettings: settings
    ),
    .plugin(
      name: "CloudflareWorker",
      capability: .command(
        intent: .custom(verb: "cloudflare-worker", description: "Put a built Worker and its JavaScript into worker/generated"),
        permissions: [.writeToPackageDirectory(reason: "Write the files that wrangler needs to worker/generated")]
      ),
      path: "Plugins/CloudflareWorker/Sources"
    ),
    .testTarget(
      name: "CloudflareWorkersStructuredQueriesTests",
      dependencies: [
        .target(name: "CloudflareWorkers"),
        .target(name: "CloudflareWorkersStructuredQueries"),
        .product(name: "JavaScriptEventLoopTestSupport", package: "JavaScriptKit"),
        .product(name: "JavaScriptKit", package: "JavaScriptKit"),
        .product(name: "StructuredQueries", package: "swift-structured-queries", condition: .when(traits: ["StructuredQueries"])),
      ],
      swiftSettings: settings
    ),
    .testTarget(
      name: "CloudflareWorkersTests",
      dependencies: [
        .target(name: "CloudflareWorkers"),
        .product(name: "HTTPTypes", package: "swift-http-types"),
        .product(name: "JavaScriptEventLoopTestSupport", package: "JavaScriptKit"),
        .product(name: "JavaScriptKit", package: "JavaScriptKit"),
      ],
      swiftSettings: settings
    ),
  ]
)
