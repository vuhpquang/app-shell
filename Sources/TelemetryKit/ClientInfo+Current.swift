import AppKit
import Foundation

extension ClientInfo {
    /// The running Mac and app. Nothing here identifies a person: the id is a random install UUID.
    @MainActor
    static func current(installId: String, version: String, build: String) -> ClientInfo {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        var osVersion = "\(os.majorVersion).\(os.minorVersion)"
        if os.patchVersion != 0 { osVersion += ".\(os.patchVersion)" }
        let screen = NSScreen.main.map { "\(Int($0.frame.width))x\(Int($0.frame.height))" }
        return ClientInfo(id: installId, version: version, build: build, os: "macOS", osVersion: osVersion,
                          model: hardwareModel(), arch: architecture, locale: Locale.current.identifier,
                          tz: TimeZone.current.identifier, screen: screen)
    }

    /// `hw.model`, e.g. "Mac16,1".
    static func hardwareModel() -> String {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return "unknown" }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &buffer, &size, nil, 0) == 0 else { return "unknown" }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    static var architecture: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }
}
