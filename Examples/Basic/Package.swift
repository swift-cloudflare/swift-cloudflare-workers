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

let isEmbedded = Context.environment["SWIFT_SDK"]?.hasSuffix("-embedded") == true

// Without Embedded Swift the queries need Foundation, which would make the example eight times as large.
let queries: [Target.Dependency] =
  isEmbedded
  ? [
    .product(name: "CloudflareWorkersStructuredQueries", package: "swift-cloudflare-workers"),
    .product(name: "StructuredQueriesSQLite", package: "swift-structured-queries"),
  ] : []

let package = Package(
  name: "Basic",
  platforms: [.macOS(.v15)],
  dependencies: [
    .package(name: "swift-cloudflare-workers", path: "../..", traits: ["StructuredQueries"]),
    .package(url: "https://github.com/swiftwasm/JavaScriptKit.git", branch: "main"),
    .package(url: "https://github.com/swift-cloudflare/swift-structured-queries.git", branch: "main"),
  ],
  targets: [
    .executableTarget(
      name: "App",
      dependencies: [
        .product(name: "CloudflareWorkers", package: "swift-cloudflare-workers"),
        .product(name: "JavaScriptKit", package: "JavaScriptKit"),
      ] + queries,
      swiftSettings: settings,
      linkerSettings: isEmbedded ? [.linkedLibrary("swiftUnicodeDataTables")] : []
    )
  ]
)
