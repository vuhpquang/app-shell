import Combine
import Foundation

/// Where an app keeps "Share anonymous usage data". Apps with their own preferences model may pass an
/// adapter; everyone else uses `UserDefaultsTelemetrySettings`.
@MainActor
public protocol TelemetrySettings: AnyObject {
    var isEnabled: Bool { get set }
    /// Fires after the value changed.
    var changes: AnyPublisher<Void, Never> { get }
}

/// The switch in UserDefaults: `appShell.telemetry.enabled`, on by default (owner decision, Pulse spec).
@MainActor
public final class UserDefaultsTelemetrySettings: TelemetrySettings, ObservableObject {
    nonisolated public static let enabledKey = "appShell.telemetry.enabled"

    private let defaults: UserDefaults
    private let key: String
    private let subject = PassthroughSubject<Void, Never>()

    public init(defaults: UserDefaults = .standard, key: String = "appShell.telemetry.enabled",
                enabledDefault: Bool = true) {
        self.defaults = defaults
        self.key = key
        defaults.register(defaults: [key: enabledDefault])
    }

    public var isEnabled: Bool {
        get { defaults.bool(forKey: key) }
        set { objectWillChange.send(); defaults.set(newValue, forKey: key); subject.send() }
    }

    public var changes: AnyPublisher<Void, Never> { subject.eraseToAnyPublisher() }
}
