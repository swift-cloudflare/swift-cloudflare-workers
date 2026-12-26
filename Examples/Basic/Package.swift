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

let package = Package(
  name: "Basic",
  platforms: [.macOS(.v15)],
  dependencies: [
    .package(name: "swift-cloudflare-workers", path: "../.."),
    // Embedded Swift needs commits that no release has yet.
    .package(url: "https://github.com/swiftwasm/JavaScriptKit.git", branch: "main"),
  ],
  targets: [
    .executableTarget(
      name: "App",
      dependencies: [
        .product(name: "CloudflareWorkers", package: "swift-cloudflare-workers"),
        .product(name: "JavaScriptKit", package: "JavaScriptKit"),
      ],
      swiftSettings: settings,
      linkerSettings: isEmbedded ? [.linkedLibrary("swiftUnicodeDataTables")] : []
    )
  ]
)
