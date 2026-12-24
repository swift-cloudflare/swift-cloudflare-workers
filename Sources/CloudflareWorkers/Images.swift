import JavaScriptKit

/// Cloudflare Images: changes images whose bytes you have.
///
/// Above a free amount, each combination of an image and its options costs money, once in a calendar month. See
/// [the prices](https://developers.cloudflare.com/images/pricing/). Local development is free, unless the binding has
/// `"remote": true`.
///
/// The images that Cloudflare Images stores are not covered.
///
/// ```swift
/// let image = try await env.images("IMAGES").input(stream).resized(width: 800).output("image/webp")
/// return Response(headers: [.contentType: image.contentType], stream: image.stream)
/// ```
public struct Images {
  let object: JSObject

  public struct Info: Sendable, Equatable {
    /// Such as `image/png`.
    public let format: String
    /// In bytes. `nil` for SVG, as are the others.
    public let fileSize: Int64?
    public let width: Int?
    public let height: Int?
  }

  /// Reads what an image is, which is free. Throws `.javaScript` for what is no image.
  public func info(_ image: ByteStream) async throws(WorkersError) -> Info {
    guard let info = try await object.callAsync("info", [image.object]).object, let format = info["format"].string else {
      throw .unexpectedValue("info")
    }
    return Info(
      format: format, fileSize: info["fileSize"].integer, width: info["width"].integer.flatMap { Int(exactly: $0) },
      height: info["height"].integer.flatMap { Int(exactly: $0) })
  }

  /// Starts with an image of up to 20 MB.
  public func input(_ image: ByteStream) -> ImageTransformer {
    ImageTransformer { [object] () throws(WorkersError) in try object.call("input", [image.object]) }
  }

  /// Starts with a text, drawn on nothing, to put it on an image with `ImageTransformer.draw`.
  ///
  /// - Parameter options: `font`, `color` and `size` as a JSON object. See
  ///   [the list](https://developers.cloudflare.com/images/optimization/binding/#textcontent-options).
  public func text(_ content: String, options: String) throws(WorkersError) -> ImageTransformer {
    let options = try parseJSON(options)
    return ImageTransformer { [object] () throws(WorkersError) in try object.call("text", [content, options]) }
  }
}

/// The steps from one image to another. They run in the order you add them, when you call `output`.
///
/// The image comes from a stream, so it can be used once, in one `output` or one `draw`. For two sizes of an image split the
/// stream with `ByteStream.tee`.
public struct ImageTransformer {
  private let start: () throws(WorkersError) -> JSValue
  private var steps: [Step] = []

  private enum Step {
    case transform(JSValue)
    case draw(ImageTransformer, JSValue)
  }

  init(_ start: @escaping () throws(WorkersError) -> JSValue) { self.start = start }

  /// The runtime changes its transformer in place, so it is made only when the steps are complete.
  private func jsObject() throws(WorkersError) -> JSObject {
    var transformer = try start()
    for step in steps {
      guard let object = transformer.object else { throw .unexpectedValue("ImageTransformer") }
      switch step {
      case .transform(let options): transformer = try object.call("transform", [options])
      case .draw(let image, let options): transformer = try object.call("draw", [try image.jsObject(), options])
      }
    }
    guard let object = transformer.object else { throw .unexpectedValue("ImageTransformer") }
    return object
  }

  private func adding(_ step: Step) -> ImageTransformer {
    var copy = self
    copy.steps.append(step)
    return copy
  }

  public enum Fit: String, Sendable {
    /// Shrinks the image to fit, and never enlarges it.
    case scaleDown = "scale-down"
    /// Shrinks or enlarges the image to fit.
    case contain
    /// Fills the size and cuts off what is too much.
    case cover
    /// Like `cover`, but never enlarges it.
    case crop
    /// Like `scaleDown`, and fills the rest with the background.
    case pad
  }

  public func resized(width: Int? = nil, height: Int? = nil, fit: Fit? = nil) -> ImageTransformer {
    adding(.transform(makeObject(["width": width, "height": height, "fit": fit?.rawValue]).jsValue))
  }

  /// - Parameter options: A JSON object, such as `{"rotate":90,"blur":10}`. See
  ///   [the list](https://developers.cloudflare.com/images/optimization/features/).
  public func transformed(_ options: String) throws(WorkersError) -> ImageTransformer {
    adding(.transform(try parseJSON(options)))
  }

  /// Puts another image on this one, such as a watermark.
  ///
  /// - Parameter options: A JSON object, such as `{"bottom":5,"right":5,"opacity":0.5}`. See
  ///   [the list](https://developers.cloudflare.com/images/optimization/draw-overlays/).
  public func draw(_ image: ImageTransformer, options: String = "{}") throws(WorkersError) -> ImageTransformer {
    adding(.draw(image, try parseJSON(options)))
  }

  /// Runs the steps.
  ///
  /// - Parameters:
  ///   - format: `image/jpeg`, `image/png`, `image/gif`, `image/webp`, `image/avif`, `rgb` or `rgba`.
  ///   - quality: From 1 to 100, for the formats that lose details.
  ///   - background: A color of CSS for what is transparent.
  public func output(_ format: String, quality: Int? = nil, background: String? = nil) async throws(WorkersError) -> TransformedImage {
    let options = makeObject(["format": format, "quality": quality, "background": background])
    guard let result = try await jsObject().callAsync("output", [options]).object, let type = try result.call("contentType").string,
      let stream = try result.call("image").object
    else { throw .unexpectedValue("output") }
    return TransformedImage(contentType: type, stream: ByteStream(stream))
  }
}

public struct TransformedImage {
  public let contentType: String
  public let stream: ByteStream
}
