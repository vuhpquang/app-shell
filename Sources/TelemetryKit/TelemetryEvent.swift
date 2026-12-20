import Foundation

/// One property value: a string, a whole number, a number or a flag (Pulse accepts nothing else).
public enum TelemetryValue: Sendable, Equatable, Codable, ExpressibleByStringLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByFloatLiteral, ExpressibleByBooleanLiteral {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)

    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int) { self = .int(value) }
    public init(floatLiteral value: Double) { self = .double(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Int.self) { self = .int(v) }
        else if let v = try? c.decode(Double.self) { self = .double(v) }
        else { self = .string(try c.decode(String.self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case let .string(v): try c.encode(v)
        case let .int(v): try c.encode(v)
        case let .double(v): try c.encode(v)
        case let .bool(v): try c.encode(v)
        }
    }
}

/// An event waiting in the queue. `id` only lives in the queue file (to remove exactly what was sent);
/// it is never part of the payload.
struct TelemetryEvent: Codable, Equatable, Sendable {
    var id: UUID
    var name: String
    var at: Date
    var props: [String: TelemetryValue]?

    init(id: UUID = UUID(), name: String, at: Date, props: [String: TelemetryValue]? = nil) {
        self.id = id
        self.name = name
        self.at = at
        self.props = props?.isEmpty == true ? nil : props
    }
}

/// Facts about the install sent with every batch (Pulse spec "Wire format" → `client`).
struct ClientInfo: Codable, Equatable, Sendable {
    var id: String
    var version: String
    var build: String
    var os: String
    var osVersion: String
    var model: String
    var arch: String
    var locale: String
    var tz: String
    var screen: String?
}

/// `POST /e` body: `{source, client, events: [{name, at, props}]}`.
struct TelemetryPayload: Encodable {
    struct Event: Encodable {
        var name: String
        var at: Date
        var props: [String: TelemetryValue]?
    }

    var source: String
    var client: ClientInfo
    var events: [Event]

    init(source: String, client: ClientInfo, events: [TelemetryEvent]) {
        self.source = source
        self.client = client
        self.events = events.map { Event(name: $0.name, at: $0.at, props: $0.props) }
    }
}

enum TelemetryCoding {
    /// ISO 8601 in UTC with milliseconds: `2026-12-20T06:00:00.000Z`.
    static func string(from date: Date) -> String {
        Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(date)
    }

    static func date(from string: String) -> Date? {
        try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(string)
    }

    static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .custom { date, encoder in
            var c = encoder.singleValueContainer()
            try c.encode(string(from: date))
        }
        return e
    }

    static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let c = try decoder.singleValueContainer()
            let s = try c.decode(String.self)
            guard let date = date(from: s) else {
                throw DecodingError.dataCorruptedError(in: c, debugDescription: "Not an ISO 8601 date: \(s)")
            }
            return date
        }
        return d
    }
}
