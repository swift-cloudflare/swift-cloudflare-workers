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

let package = Package(
  name: "Basic",
  platforms: [.macOS(.v15)],
  dependencies: [
    .package(name: "swift-cloudflare-workers", path: "../.."),
    .package(url: "https://github.com/swiftwasm/JavaScriptKit.git", from: "0.65.0"),
  ],
  targets: [
    .executableTarget(
      name: "App",
      dependencies: [
        .product(name: "CloudflareWorkers", package: "swift-cloudflare-workers")
      ],
      swiftSettings: settings
    )
  ]
)
