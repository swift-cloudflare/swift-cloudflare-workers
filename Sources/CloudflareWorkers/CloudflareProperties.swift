import JavaScriptKit

/// What Cloudflare knows about the client of a request.
///
/// The place comes from the IP address and can be wrong or missing. Do not use it to identify a person.
public struct CloudflareProperties: Sendable, Equatable {
  /// The Cloudflare location that got the request, such as `NRT`.
  public var colo: String?
  /// Two letters such as `JP`, or `T1` for Tor.
  public var country: String?
  public var continent: String?
  public var region: String?
  public var regionCode: String?
  public var city: String?
  public var postalCode: String?
  /// Such as `Asia/Tokyo`.
  public var timezone: String?
  public var latitude: Double?
  public var longitude: Double?
  public var isEUCountry = false
  /// The number of the network the client is in.
  public var asn: Int64?
  public var asOrganization: String?
  /// Such as `HTTP/3`.
  public var httpProtocol: String?
  /// The `Accept-Encoding` that the client sent. In `Request.headers` it is always the one of Cloudflare, `br, gzip`.
  public var clientAcceptEncoding: String?
  /// Such as `TLSv1.3`.
  public var tlsVersion: String?
  /// From 1, surely a bot, to 99, surely a person. Only with Bot Management.
  public var botScore: Int?
  /// Whether it is a bot that Cloudflare knows, such as a search engine. It tells who runs the bot, not who uses it, so let
  /// nobody in because of it. Only with Bot Management.
  public var isVerifiedBot: Bool?
  /// What such a bot is for, such as `Search Engine Crawler`. Only with Bot Management.
  public var verifiedBotCategory: String?
  /// `nil` if the client presented none. Being there does not mean that it is valid: look at its `status`.
  public var clientCertificate: ClientCertificate?

  /// Knows nothing. Set what a test of your Worker needs.
  public init() {}

  init?(_ object: JSObject?) {
    guard let object else { return nil }
    colo = object["colo"].string
    country = object["country"].string
    continent = object["continent"].string
    region = object["region"].string
    regionCode = object["regionCode"].string
    city = object["city"].string
    postalCode = object["postalCode"].string
    timezone = object["timezone"].string
    latitude = object["latitude"].string.flatMap { Double($0) }
    longitude = object["longitude"].string.flatMap { Double($0) }
    isEUCountry = object["isEUCountry"].string == "1"
    asn = object["asn"].integer
    asOrganization = object["asOrganization"].string
    httpProtocol = object["httpProtocol"].string
    clientAcceptEncoding = object["clientAcceptEncoding"].string
    tlsVersion = object["tlsVersion"].string
    let bot = object["botManagement"].object
    botScore = bot?["score"].integer.flatMap { Int(exactly: $0) }
    isVerifiedBot = bot?["verifiedBot"].boolean
    verifiedBotCategory = object["verifiedBotCategory"].string.flatMap { $0.isEmpty ? nil : $0 }
    clientCertificate = ClientCertificate(object["tlsClientAuth"].object)
  }
}
