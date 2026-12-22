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
  name: "swift-cloudflare-workers",
  platforms: [.macOS(.v15)],
  products: [
    .library(name: "CloudflareWorkers", targets: ["CloudflareWorkers"])
  ],
  dependencies: [
    // 0.65.0 cuts strings at the first NUL. A tagged version of this package needs the release after it.
    .package(url: "https://github.com/swiftwasm/JavaScriptKit.git", branch: "main"),
    .package(url: "https://github.com/apple/swift-http-types.git", from: "1.9.0", traits: []),
  ],
  targets: [
    .target(
      name: "CloudflareWorkers",
      dependencies: [
        .product(name: "HTTPTypes", package: "swift-http-types"),
        .product(name: "JavaScriptEventLoop", package: "JavaScriptKit"),
        .product(name: "JavaScriptKit", package: "JavaScriptKit"),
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
