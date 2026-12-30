import JavaScriptKit

/// The certificate that the client of a request presented, for mTLS.
///
/// Presenting one proves nothing: anybody can make a certificate that says anything. Look at `status` first, and trust the
/// other values only if it is `verified`. A Worker that calls yours through a binding can write whatever it likes here.
///
/// The subject can hold the name or the address of a person, so think before you log it.
public struct ClientCertificate: Sendable, Equatable {
  public enum Status: Sendable, Equatable {
    /// It comes from a certificate authority that your account trusts, and is in its period.
    ///
    /// Every certificate of that authority gets here, also one made for another domain of the account. Compare
    /// `fingerprintSHA256` to tell which client it is.
    ///
    /// Cloudflare knows about revocation only for the authority that it manages. A certificate that your own authority revoked
    /// still gets here, so keep a list of the fingerprints you allow.
    case verified
    /// It would be `verified`, but was revoked. The runtime reports such a certificate as a success. Only for the authority that
    /// Cloudflare manages.
    case revoked
    /// With the reason of the runtime, such as `FAILED:certificate has expired`. The words can change.
    case failed(String)
  }

  public var status: Status
  /// Whom it is for, in the format of RFC 2253.
  ///
  /// It does not tell clients apart: every certificate whose key Cloudflare made has `CN=Cloudflare,C=US`, and another
  /// authority can use the same text.
  public var subject: String?
  /// Who signed it, in the format of RFC 2253.
  public var issuer: String?
  public var serialNumber: String?
  /// 64 digits of lowercase hexadecimal without colons.
  public var fingerprintSHA256: String?
  /// The documentation shows this with and without colons. Look at a real one before you compare it.
  public var subjectKeyIdentifier: String?
  /// The documentation shows this with and without colons. Look at a real one before you compare it.
  public var issuerKeyIdentifier: String?
  /// Such as `Dec 22 19:39:00 2018 GMT`.
  public var notBefore: String?
  /// Such as `Dec 22 19:39:00 2018 GMT`.
  public var notAfter: String?

  /// Knows only the status. Set what a test of your Worker needs.
  public init(status: Status) { self.status = status }

  /// `nil` if the client presented none.
  init?(_ object: JSObject?) {
    guard let object else { return nil }
    let presented = object["certPresented"].string
    let verification = object["certVerified"].string
    if presented == "0", verification == "NONE" { return nil }
    status =
      switch (presented, verification, object["certRevoked"].string) {
      case ("1", "SUCCESS", "0"): .verified
      case ("1", "SUCCESS", "1"): .revoked
      case ("1", let reason?, _) where reason.hasPrefix("FAILED"): .failed(reason)
      default: .failed("unexpected value")
      }
    // The runtime gives an empty text for what it does not know.
    func text(_ name: String) -> String? { object[name].string.flatMap { $0.isEmpty ? nil : $0 } }
    subject = text("certSubjectDNRFC2253")
    issuer = text("certIssuerDNRFC2253")
    serialNumber = text("certSerial")
    fingerprintSHA256 = text("certFingerprintSHA256")
    subjectKeyIdentifier = text("certSKI")
    issuerKeyIdentifier = text("certIssuerSKI")
    notBefore = text("certNotBefore")
    notAfter = text("certNotAfter")
  }
}
