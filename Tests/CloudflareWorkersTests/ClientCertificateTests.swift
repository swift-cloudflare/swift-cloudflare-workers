import JavaScriptKit
import Testing

@testable import CloudflareWorkers

@Suite struct ClientCertificates {
  func status(_ properties: String) -> ClientCertificate.Status? {
    CloudflareProperties(evaluate("{ tlsClientAuth: \(properties) }"))?.clientCertificate?.status
  }

  @Test func tellsTheStatesApart() {
    #expect(status("{ certPresented: '1', certVerified: 'SUCCESS', certRevoked: '0' }") == .verified)
    // 失効した証明書でも、ランタイムは SUCCESS と言う。
    #expect(status("{ certPresented: '1', certVerified: 'SUCCESS', certRevoked: '1' }") == .revoked)
    #expect(status("{ certPresented: '1', certVerified: 'FAILED:certificate has expired', certRevoked: '0' }") == .failed("FAILED:certificate has expired"))
    #expect(status("{ certPresented: '1', certVerified: 'FAILED', certRevoked: '1' }") == .failed("FAILED"))
    #expect(status("{ certPresented: '0', certVerified: 'NONE', certRevoked: '0', certSubjectDNRFC2253: '' }") == nil)
    #expect(status("null") == nil)
    #expect(status("undefined") == nil)
    #expect(CloudflareProperties(evaluate("{}"))?.clientCertificate == nil)
  }

  @Test(arguments: [
    "{}",
    "{ certVerified: 'SUCCESS', certRevoked: '0' }",
    "{ certPresented: 1, certVerified: 'SUCCESS', certRevoked: '0' }",
    "{ certPresented: true, certVerified: true, certRevoked: false }",
    "{ certPresented: '1', certVerified: 'SUCCESS' }",
    "{ certPresented: '1', certVerified: 'SUCCESS', certRevoked: '' }",
    "{ certPresented: '1', certVerified: 'SUCCESS', certRevoked: false }",
    "{ certPresented: '1', certVerified: 'success', certRevoked: '0' }",
    "{ certPresented: '1', certVerified: 'SUCCESS ', certRevoked: '0' }",
    "{ certPresented: '1', certVerified: '', certRevoked: '0' }",
    "{ certPresented: '1', certRevoked: '0' }",
    "{ certPresented: '0', certVerified: 'SUCCESS', certRevoked: '0' }",
    "{ certPresented: '1', certVerified: 'NONE', certRevoked: '0' }",
    "[]",
  ])
  func trustsNothingUnexpected(_ properties: String) {
    // `nil` にすると、証明書のない普通の客と区別できない。
    #expect(status(properties) == .failed("unexpected value"))
  }

  @Test func readsTheCertificate() throws {
    let properties = CloudflareProperties(
      evaluate(
        """
        { tlsClientAuth: { certPresented: '1', certVerified: 'SUCCESS', certRevoked: '0', certSubjectDNRFC2253: 'CN=端末', certIssuerDNRFC2253: 'CN=CA',
          certSerial: '0A', certFingerprintSHA256: 'ab', certSKI: 'S', certIssuerSKI: 'I', certNotBefore: 'Dec 22 19:39:00 2018 GMT', certNotAfter: '' } }
        """))
    var expected = ClientCertificate(status: .verified)
    expected.subject = "CN=端末"
    expected.issuer = "CN=CA"
    expected.serialNumber = "0A"
    expected.fingerprintSHA256 = "ab"
    expected.subjectKeyIdentifier = "S"
    expected.issuerKeyIdentifier = "I"
    expected.notBefore = "Dec 22 19:39:00 2018 GMT"
    #expect(try #require(properties).clientCertificate == expected)
  }

  @Test func tellsAGoodBotFromAnUnknownOne() {
    let bot = CloudflareProperties(evaluate("{ verifiedBotCategory: 'Search Engine Crawler', botManagement: { score: 1, verifiedBot: true } }"))
    #expect(bot?.isVerifiedBot == true)
    #expect(bot?.verifiedBotCategory == "Search Engine Crawler")
    let person = CloudflareProperties(evaluate("{ verifiedBotCategory: '', botManagement: { score: 99, verifiedBot: false } }"))
    #expect(person?.isVerifiedBot == false)
    #expect(person?.verifiedBotCategory == nil)
    let unknown = CloudflareProperties(evaluate("{ botManagement: { verifiedBot: 'true' } }"))
    #expect(unknown?.isVerifiedBot == nil)
  }
}
