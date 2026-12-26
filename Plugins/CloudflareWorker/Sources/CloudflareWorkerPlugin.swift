import Foundation
import PackagePlugin

/// Puts what `swift package js` built into `worker/generated`, together with the JavaScript of this library.
///
/// `worker.js` comes from the same checkout as the Swift code, so the two always fit.
@main
struct CloudflareWorkerPlugin: CommandPlugin {
  func performCommand(context: PluginContext, arguments: [String]) throws {
    var extractor = ArgumentExtractor(arguments)
    let products = extractor.extractOption(named: "product")
    guard products.count == 1, extractor.remainingArguments.isEmpty else {
      throw Failure("Usage: swift package --allow-writing-to-package-directory cloudflare-worker --product <product>")
    }
    guard let library = find("swift-cloudflare-workers", in: context.package) else {
      throw Failure("This package does not depend on swift-cloudflare-workers.")
    }

    let built = context.pluginWorkDirectoryURL.appending(path: "../../PackageToJS/outputs/Package").standardizedFileURL
    let sources = [
      "App.wasm": built.appending(path: "\(products[0]).wasm"),
      "instantiate.js": built.appending(path: "instantiate.js"),
      "runtime.js": built.appending(path: "runtime.js"),
      "worker.js": library.directoryURL.appending(path: "Plugins/CloudflareWorker/worker.js"),
    ]
    for source in sources.values where !FileManager.default.fileExists(atPath: source.path) {
      throw Failure("\(source.path) is missing. Run `swift package js --product \(products[0])` first.")
    }

    let output = context.package.directoryURL.appending(path: "worker/generated")
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    for (name, source) in sources {
      try Data(contentsOf: source).write(to: output.appending(path: name), options: .atomic)
    }
  }

  private func find(_ name: String, in package: Package) -> Package? {
    if package.displayName == name { return package }
    for dependency in package.dependencies {
      if let found = find(name, in: dependency.package) { return found }
    }
    return nil
  }
}

struct Failure: Error, CustomStringConvertible {
  let description: String

  init(_ description: String) { self.description = description }
}
