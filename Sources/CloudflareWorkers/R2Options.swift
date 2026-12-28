import JavaScriptKit

/// A checksum of the bytes of an object, as `R2Bucket.put` takes it. There is one at a time, because R2 accepts no more.
public enum R2Checksum: Sendable, Equatable {
  case md5([UInt8])
  case sha1([UInt8])
  case sha256([UInt8])
  case sha384([UInt8])
  case sha512([UInt8])
}

/// The checksums that R2 stored with an object.
public struct R2Checksums: Sendable, Equatable {
  /// R2 makes this one itself, except for an object that was stored in parts.
  public var md5: [UInt8]?
  // The others are there only if they were given to `put`.
  public var sha1: [UInt8]?
  public var sha256: [UInt8]?
  public var sha384: [UInt8]?
  public var sha512: [UInt8]?
}

/// How R2 stores an object and what that costs. See
/// [the classes](https://developers.cloudflare.com/r2/buckets/storage-classes/).
public struct R2StorageClass: Sendable, Equatable {
  public let rawValue: String

  public init(_ rawValue: String) { self.rawValue = rawValue }

  public static let standard = R2StorageClass("Standard")
  /// Cheaper to keep and dearer to read. You pay for at least 30 days, even if you delete the object before.
  public static let infrequentAccess = R2StorageClass("InfrequentAccess")
}

/// A key of your own for `R2Bucket.encrypted(with:)`. R2 does not keep it.
///
/// Whoever loses the key loses the objects. Keep it in a secret, not in the code. Printing this value does not show the key.
public struct R2EncryptionKey: Sendable {
  let bytes: [UInt8]

  /// Throws `TypeError` as `.javaScript` unless there are 32 bytes. Use random ones, not a password.
  public init(_ bytes: [UInt8]) throws(WorkersError) {
    guard bytes.count == 32 else { throw Self.invalid }
    self.bytes = bytes
  }

  /// Takes 64 hexadecimal digits, such as those of `openssl rand -hex 32`. Throws `TypeError` as `.javaScript` for anything
  /// else, also for a line break at the end.
  public init(hex: String) throws(WorkersError) {
    let digits = Array(hex.utf8)
    guard digits.count == 64 else { throw Self.invalid }
    var bytes: [UInt8] = []
    for index in stride(from: 0, to: 64, by: 2) {
      guard let high = Self.value(of: digits[index]), let low = Self.value(of: digits[index + 1]) else { throw Self.invalid }
      bytes.append(high << 4 | low)
    }
    self.bytes = bytes
  }

  // It does not say what was wrong with the key, because errors go to the log.
  private static let invalid = WorkersError.javaScript(name: "TypeError", message: "A key for R2 has 32 bytes, or 64 hexadecimal digits")

  private static func value(of digit: UInt8) -> UInt8? {
    switch digit {
    case UInt8(ascii: "0")...UInt8(ascii: "9"): digit - UInt8(ascii: "0")
    case UInt8(ascii: "a")...UInt8(ascii: "f"): digit - UInt8(ascii: "a") + 10
    case UInt8(ascii: "A")...UInt8(ascii: "F"): digit - UInt8(ascii: "A") + 10
    default: nil
    }
  }
}

extension R2EncryptionKey: CustomStringConvertible, CustomDebugStringConvertible {
  public var description: String { "R2EncryptionKey" }
  public var debugDescription: String { description }
}

#if !hasFeature(Embedded)
// For `dump`, and for a value that contains a key.
extension R2EncryptionKey: CustomReflectable {
  public var customMirror: Mirror { Mirror(self, children: []) }
}
#endif

/// What `put` and `createMultipartUpload` take besides the body.
struct R2StoreOptions {
  var httpMetadata: R2HTTPMetadata
  var customMetadata: [String: String]
  var checksum: R2Checksum?
  var storageClass: R2StorageClass?
  var condition: R2Condition?
}

extension R2Checksums {
  init(_ object: JSObject?) {
    func bytes(_ name: String) -> [UInt8]? {
      guard let buffer = object?[name], buffer.object != nil else { return nil }
      return copyBytes(buffer)
    }
    self.init(md5: bytes("md5"), sha1: bytes("sha1"), sha256: bytes("sha256"), sha384: bytes("sha384"), sha512: bytes("sha512"))
  }
}

extension R2Checksum {
  var option: (name: String, bytes: [UInt8]) {
    switch self {
    case .md5(let bytes): ("md5", bytes)
    case .sha1(let bytes): ("sha1", bytes)
    case .sha256(let bytes): ("sha256", bytes)
    case .sha384(let bytes): ("sha384", bytes)
    case .sha512(let bytes): ("sha512", bytes)
    }
  }
}

extension R2EncryptionKey {
  var jsValue: JSValue { makeBuffer(bytes) }
}

/// An `ArrayBuffer` with a copy of the bytes.
func makeBuffer(_ bytes: [UInt8]) -> JSValue { JSUint8Array(bytes).jsObject["buffer"] }
