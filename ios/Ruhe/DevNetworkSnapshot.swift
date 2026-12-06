import Foundation

struct DevNetworkDocument: Hashable {
    let view: ObjectIdentifier
    let revision: UUID
    let address: URL
    let origin: WebsiteOrigin
}

struct BrowserProtectionLog {
    static let eventLimit = 100

    struct Event {
        enum Reason { case blockedSite, externalApp, redirect, calendar, popup }

        let reason: Reason
        let origin: String?
    }

    private(set) var count = 0
    private(set) var events = [Event]()

    mutating func record(_ reason: Event.Reason, _ url: URL?) {
        count += 1
        guard events.count < Self.eventLimit else { return }
        let origin = url.flatMap(DevResource.address).flatMap { WebsiteOrigin(URL(string: $0)) }
        events.append(Event(reason: reason, origin: origin?.address))
    }
}

struct DevNetworkSnapshot: Decodable {
    struct Navigation: Decodable {
        let firstByte: Int?
        let firstContentfulPaint: Int?
        let contentReady: Int?
        let load: Int?

        fileprivate var valid: Bool {
            [firstByte, firstContentfulPaint, contentReady, load].compactMap { $0 }.allSatisfy(DevResource.validTime)
        }
    }

    private let origin: String
    let navigation: Navigation
    let document: DevResource?
    let resources: [DevResource]
    let limited: Bool
    let bufferFull: Bool?

    static func read(_ json: String, origin: WebsiteOrigin) -> Self? {
        guard json.utf8.count <= 2_000_000,
              let snapshot = try? JSONDecoder().decode(Self.self, from: Data(json.utf8)),
              snapshot.origin == origin.address, snapshot.navigation.valid, snapshot.resources.count <= 1000 else { return nil }
        if let document = snapshot.document, WebsiteOrigin(URL(string: document.url)) != origin { return nil }
        return snapshot
    }
}

struct DevResource: Decodable, Identifiable {
    let id = UUID()
    let url: String
    let initiator: String
    let start: Int
    let duration: Int
    let status: Int?
    let bytes: Int?
    let protocolName: String
    let receive: Int?

    private enum CodingKeys: String, CodingKey {
        case url, initiator, start, duration, status, bytes, receive
        case protocolName = "protocol"
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let rawURL = try values.decode(String.self, forKey: .url)
        guard rawURL.utf8.count <= 4096, let candidate = URL(string: rawURL), let cleaned = Self.address(candidate) else {
            throw DecodingError.dataCorruptedError(forKey: .url, in: values, debugDescription: "Invalid resource address")
        }
        url = cleaned
        start = try values.decode(Int.self, forKey: .start)
        duration = try values.decode(Int.self, forKey: .duration)
        guard Self.validTime(start), Self.validTime(duration) else {
            throw DecodingError.dataCorruptedError(forKey: .duration, in: values, debugDescription: "Invalid resource timing")
        }
        initiator = Self.label(try values.decode(String.self, forKey: .initiator))
        protocolName = Self.label(try values.decode(String.self, forKey: .protocolName))
        status = try values.decodeIfPresent(Int.self, forKey: .status).flatMap { (100...599).contains($0) ? $0 : nil }
        bytes = try values.decodeIfPresent(Int.self, forKey: .bytes).flatMap { (0...9_007_199_254_740_991).contains($0) ? $0 : nil }
        receive = try values.decodeIfPresent(Int.self, forKey: .receive).flatMap { Self.validTime($0) ? $0 : nil }
    }

    static func address(_ candidate: URL) -> String? {
        guard var parts = URLComponents(url: candidate, resolvingAgainstBaseURL: true) else { return nil }
        parts.user = nil
        parts.password = nil
        parts.query = nil
        parts.fragment = nil
        guard let url = BrowserLink.webURL(parts.url), url.absoluteString.utf8.count <= 4096 else { return nil }
        return url.absoluteString
    }

    fileprivate static func validTime(_ value: Int) -> Bool { (0...604_800_000).contains(value) }

    private static func label(_ value: String) -> String {
        let bytes = value.utf8
        return bytes.count <= 24 && bytes.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 47, 95].contains($0)
        } ? value : ""
    }
}
