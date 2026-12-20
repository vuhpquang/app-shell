import Foundation

/// Network seam of `Telemetry` (a fake in tests).
public protocol TelemetryTransport: Sendable {
    /// POSTs `body` (JSON) and returns the HTTP status code. Throws on network errors.
    func post(_ body: Data, to endpoint: URL, userAgent: String, timeout: TimeInterval) async throws -> Int
}

public struct URLSessionTelemetryTransport: TelemetryTransport {
    public init() {}

    public func post(_ body: Data, to endpoint: URL, userAgent: String, timeout: TimeInterval) async throws -> Int {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Pulse drops requests whose user agent looks like a bot (a bare "Name/1.0" does).
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = timeout
        request.httpShouldHandleCookies = false
        let (_, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return http.statusCode
    }
}

/// "Now", injectable so tests control time (backoff, daily cap, event timestamps).
public protocol TelemetryClock: Sendable {
    var now: Date { get }
}

public struct SystemTelemetryClock: TelemetryClock {
    public init() {}
    public var now: Date { Date() }
}
