import Foundation

/// The Pulse wire rules, checked before an event is queued so bad data never reaches the server.
enum TelemetryValidation {
    static let maxProps = 16
    static let maxString = 200

    /// `^[a-z][a-z0-9_]{1,47}$`
    static func isValidName(_ name: String) -> Bool {
        let chars = Array(name.unicodeScalars)
        guard (2...48).contains(chars.count), isLower(chars[0]) else { return false }
        return chars.dropFirst().allSatisfy { isLower($0) || isDigit($0) || $0 == "_" }
    }

    /// `^[a-zA-Z][a-zA-Z0-9_]{0,31}$`
    static func isValidKey(_ key: String) -> Bool {
        let chars = Array(key.unicodeScalars)
        guard (1...32).contains(chars.count), isLetter(chars[0]) else { return false }
        return chars.dropFirst().allSatisfy { isLetter($0) || isDigit($0) || $0 == "_" }
    }

    /// An App Depot registry slug: `^[a-z][a-z0-9-]{0,39}$`.
    static func isValidSource(_ source: String) -> Bool {
        let chars = Array(source.unicodeScalars)
        guard (1...40).contains(chars.count), isLower(chars[0]) else { return false }
        return chars.dropFirst().allSatisfy { isLower($0) || isDigit($0) || $0 == "-" }
    }

    struct Result: Equatable {
        /// nil = the event is dropped (bad name).
        var props: [String: TelemetryValue]?
        var problems: [String]
    }

    /// Bad name → dropped. Bad keys, non-finite numbers and keys beyond 16 (by sorted key) are dropped;
    /// strings are cut to 200 characters.
    static func check(name: String, props: [String: TelemetryValue]) -> Result {
        guard isValidName(name) else {
            return Result(props: nil, problems: ["invalid event name \"\(name)\""])
        }
        var problems: [String] = []
        var kept: [String: TelemetryValue] = [:]
        for key in props.keys.sorted() {
            guard isValidKey(key) else { problems.append("invalid prop key \"\(key)\" in \(name)"); continue }
            guard kept.count < maxProps else { problems.append("more than \(maxProps) props in \(name)"); break }
            switch props[key]! {
            case let .string(s):
                kept[key] = .string(s.count > maxString ? String(s.prefix(maxString)) : s)
            case let .double(d) where !d.isFinite:
                problems.append("non-finite number for \"\(key)\" in \(name)")
            case let value:
                kept[key] = value
            }
        }
        return Result(props: kept, problems: problems)
    }

    private static func isLower(_ c: Unicode.Scalar) -> Bool { ("a"..."z").contains(c) }
    private static func isLetter(_ c: Unicode.Scalar) -> Bool { isLower(c) || ("A"..."Z").contains(c) }
    private static func isDigit(_ c: Unicode.Scalar) -> Bool { ("0"..."9").contains(c) }
}
