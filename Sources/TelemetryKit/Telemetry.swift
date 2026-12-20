import AppKit
import AppShellCore
import Combine
import Foundation

/// Anonymous usage events to Pulse (`pulse.vuhpquang.com`): app launches, updates, features opened.
///
/// - `configure` once at launch (it records `app_launched`, and `app_updated` when the version changed
///   since the last launch). Then `Telemetry.shared?.track("feature_opened", ["feature": "folders"])`.
/// - Events wait in a queue file (`Application Support/<bundle id>/telemetry-queue.json`, ≤ 1000, oldest
///   dropped first; ≤ 500 events per install per calendar day) and are sent 10 s after launch, then
///   hourly and at quit, ≤ 100 per request. 2xx removes them; a 4xx other than 429 drops the batch (bad
///   data never retries forever); network errors, 5xx and 429 keep them and back off 1 min → 6 h.
/// - Off ("Share anonymous usage data" = `TelemetrySettings.isEnabled` false): nothing is queued and the
///   queue is deleted. Errors are never shown; nothing blocks the main thread except a ≤ 2 s best-effort
///   send while the app quits.
/// - DEBUG builds send nothing unless `APPSHELL_TELEMETRY_SEND=1`; `APPSHELL_TELEMETRY_LOG=1` prints the
///   payloads instead of sending them.
@MainActor
public final class Telemetry {
    public internal(set) static var shared: Telemetry?

    enum Delivery: Equatable { case send, log, discard }

    nonisolated static let installIdKey = "appShell.telemetry.installId"
    nonisolated static let lastVersionKey = "appShell.telemetry.lastVersion"
    nonisolated static let dayKey = "appShell.telemetry.day"
    nonisolated static let dayCountKey = "appShell.telemetry.dayCount"

    nonisolated static let maxQueue = 1000
    nonisolated static let maxPerDay = 500
    nonisolated static let batchSize = 100
    nonisolated static let minFlushInterval: TimeInterval = 60
    nonisolated static let firstFlushDelay: TimeInterval = 10
    nonisolated static let flushInterval: TimeInterval = 3600
    nonisolated static let firstRetryDelay: TimeInterval = 60
    nonisolated static let maxRetryDelay: TimeInterval = 6 * 3600
    nonisolated static let requestTimeout: TimeInterval = 20
    nonisolated static let quitTimeout: TimeInterval = 2

    public let source: String
    public let endpoint: URL
    public let settings: TelemetrySettings
    /// The running app version (CFBundleShortVersionString).
    public let version: String

    let build: String
    let appName: String
    let transport: TelemetryTransport
    let clock: TelemetryClock
    let defaults: UserDefaults
    let queueFile: TelemetryQueueFile
    let delivery: Delivery
    let makeClient: @MainActor (_ installId: String) -> ClientInfo
    /// Called for every rule a `track` call broke (the event or prop is dropped). DEBUG: assertionFailure.
    var reportInvalid: (String) -> Void = { message in
        #if DEBUG
        assertionFailure("TelemetryKit: \(message)")
        #endif
    }

    private(set) var queue: [TelemetryEvent]
    private(set) var retryDelay: TimeInterval = 0
    private(set) var nextAttempt: Date?
    private(set) var lastFlush: Date?
    private(set) var isFlushing = false

    private let io = DispatchQueue(label: "app-shell.telemetry.io", qos: .utility)
    private var settingsSubscription: AnyCancellable?
    private var timer: Timer?
    private var startTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var terminateObserver: NSObjectProtocol?
    private let schedules: Bool

    // MARK: - Setup

    /// Sets `Telemetry.shared` and records `app_launched` (and `app_updated` after an update).
    /// `source` is the app's App Depot registry slug ("launch-app", "padlet", "zentask-macos", …).
    @discardableResult
    public static func configure(source: String, identity: AppIdentity? = nil,
                                 endpoint: URL = URL(string: "https://pulse.vuhpquang.com/e")!,
                                 settings: TelemetrySettings = UserDefaultsTelemetrySettings(),
                                 transport: TelemetryTransport = URLSessionTelemetryTransport()) -> Telemetry {
        let info = identity.map { Bundle(url: $0.bundleURL)?.infoDictionary ?? [:] } ?? Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "0.0.0"
        let build = info["CFBundleVersion"] as? String ?? "0"
        let name = identity?.name ?? info["CFBundleName"] as? String ?? source
        let bundleId = identity?.bundleIdentifier ?? Bundle.main.bundleIdentifier ?? source
        shared?.stop()
        let telemetry = Telemetry(source: source, version: version, build: build, appName: name,
                                  settings: settings, endpoint: endpoint, transport: transport,
                                  queueFile: .standard(folder: bundleId), delivery: deliveryFromEnvironment(),
                                  schedules: true)
        shared = telemetry
        return telemetry
    }

    static func deliveryFromEnvironment() -> Delivery {
        #if DEBUG
        let env = ProcessInfo.processInfo.environment
        if env["APPSHELL_TELEMETRY_LOG"] == "1" { return .log }
        if env["APPSHELL_TELEMETRY_SEND"] == "1" { return .send }
        return .discard
        #else
        return .send
        #endif
    }

    init(source: String, version: String, build: String, appName: String,
         settings: TelemetrySettings, endpoint: URL, transport: TelemetryTransport,
         clock: TelemetryClock = SystemTelemetryClock(), defaults: UserDefaults = .standard,
         queueFile: TelemetryQueueFile, delivery: Delivery, schedules: Bool,
         reportInvalid: ((String) -> Void)? = nil,
         makeClient: (@MainActor (String) -> ClientInfo)? = nil) {
        self.source = source
        self.version = version
        self.build = build
        self.appName = appName
        self.settings = settings
        self.endpoint = endpoint
        self.transport = transport
        self.clock = clock
        self.defaults = defaults
        self.queueFile = queueFile
        self.delivery = delivery
        self.schedules = schedules
        self.makeClient = makeClient ?? { id in ClientInfo.current(installId: id, version: version, build: build) }
        if let reportInvalid { self.reportInvalid = reportInvalid }
        queue = settings.isEnabled ? queueFile.load() : []
        if !settings.isEnabled { queueFile.delete() }
        if !TelemetryValidation.isValidSource(source) { self.reportInvalid("invalid source \"\(source)\"") }

        settingsSubscription = settings.changes
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in MainActor.assumeIsolated { self?.settingsChanged() } }

        recordLaunch()
        if schedules { startSchedule() }
    }

    /// `app_launched`, preceded by nothing on the first run; `app_updated {from, to}` when the version
    /// differs from the one seen at the previous launch.
    private func recordLaunch() {
        let last = defaults.string(forKey: Self.lastVersionKey)
        defaults.set(version, forKey: Self.lastVersionKey)
        track("app_launched")
        if let last, last != version { trackUpdate(from: last, to: version) }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        startTask?.cancel()
        retryTask?.cancel()
        settingsSubscription = nil
        if let terminateObserver { NotificationCenter.default.removeObserver(terminateObserver) }
        terminateObserver = nil
    }

    private func startSchedule() {
        startTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.firstFlushDelay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.flush()
        }
        timer = Timer.scheduledTimer(withTimeInterval: Self.flushInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.flush() }
            }
        }
        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applicationWillTerminate() }
        }
    }

    private func settingsChanged() {
        guard !settings.isEnabled else { return }
        queue.removeAll()
        retryTask?.cancel()
        retryDelay = 0
        nextAttempt = nil
        persist()
    }

    // MARK: - Recording

    public var isEnabled: Bool { settings.isEnabled }

    /// Queues one event. `name` matches `^[a-z][a-z0-9_]{1,47}$` and prop keys `^[a-zA-Z][a-zA-Z0-9_]{0,31}$`;
    /// anything else is dropped. At most 16 props; strings are cut to 200 characters.
    public func track(_ name: String, _ props: [String: TelemetryValue] = [:]) {
        guard settings.isEnabled else { return }
        let checked = TelemetryValidation.check(name: name, props: props)
        checked.problems.forEach(reportInvalid)
        guard let props = checked.props, delivery != .discard, takeDailySlot() else { return }
        let event = TelemetryEvent(name: name, at: clock.now, props: props)
        if delivery == .log { print("[telemetry] queued \(name) \(props)") }
        queue.append(event)
        if queue.count > Self.maxQueue { queue.removeFirst(queue.count - Self.maxQueue) }
        persist()
    }

    /// `app_updated {from, to}`. `configure` already records it after an update; call this only for an
    /// update the app detects some other way.
    public func trackUpdate(from: String, to: String) {
        track("app_updated", ["from": .string(from), "to": .string(to)])
    }

    /// ≤ 500 events per install per calendar day (local time).
    private func takeDailySlot() -> Bool {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: clock.now)
        let day = String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        var count = defaults.string(forKey: Self.dayKey) == day ? defaults.integer(forKey: Self.dayCountKey) : 0
        guard count < Self.maxPerDay else { return false }
        count += 1
        defaults.set(day, forKey: Self.dayKey)
        defaults.set(count, forKey: Self.dayCountKey)
        return true
    }

    /// A random UUID made on first use; never a hardware id.
    var installId: String {
        if let id = defaults.string(forKey: Self.installIdKey), UUID(uuidString: id) != nil { return id }
        let id = UUID().uuidString.lowercased()
        defaults.set(id, forKey: Self.installIdKey)
        return id
    }

    /// Pulse drops bare "Name/1.0" agents as bots, so this one says what it is.
    var userAgent: String {
        let name = appName.filter { !$0.isWhitespace && $0 != "/" }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return "\(name.isEmpty ? source : name)/\(version) (Macintosh; macOS \(os.majorVersion).\(os.minorVersion); "
            + "\(ClientInfo.architecture)) TelemetryKit/1"
    }

    // MARK: - Persistence

    /// Writes the current queue off the main thread; writes stay in order.
    private func persist() {
        let snapshot = queue
        let file = queueFile
        io.async { file.save(snapshot) }
    }

    /// Waits until every queued write reached the disk (tests).
    func waitForSaves() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            io.async { done.resume() }
        }
    }

    // MARK: - Sending

    func payload(_ events: [TelemetryEvent]) throws -> Data {
        try TelemetryCoding.encoder().encode(
            TelemetryPayload(source: source, client: makeClient(installId), events: events))
    }

    /// Sends the queue now, unless it was sent less than 60 s ago or a retry is still backing off.
    public func flush() async {
        guard settings.isEnabled, delivery != .discard, !isFlushing, !queue.isEmpty else { return }
        let now = clock.now
        if let nextAttempt, now < nextAttempt { return }
        if let lastFlush, now.timeIntervalSince(lastFlush) < Self.minFlushInterval { return }
        isFlushing = true
        defer { isFlushing = false }
        lastFlush = now

        while settings.isEnabled {
            let batch = Array(queue.prefix(Self.batchSize))
            guard !batch.isEmpty else { break }
            guard let body = try? payload(batch) else { remove(batch); continue }
            if delivery == .log {
                print("[telemetry] POST \(endpoint.absoluteString)\n\(String(decoding: body, as: UTF8.self))")
                remove(batch)
                continue
            }
            let status: Int
            do {
                status = try await transport.post(body, to: endpoint, userAgent: userAgent, timeout: Self.requestTimeout)
            } catch {
                backOff()
                break
            }
            if Self.isDone(status) {
                remove(batch)
                if (200..<300).contains(status) {
                    retryDelay = 0
                    nextAttempt = nil
                }
            } else {
                backOff()
                break
            }
        }
        persist()
    }

    /// 2xx = delivered; 4xx except 429 = the server will never take it (dropped). Anything else retries.
    nonisolated static func isDone(_ status: Int) -> Bool {
        (200..<300).contains(status) || ((400..<500).contains(status) && status != 429)
    }

    private func remove(_ batch: [TelemetryEvent]) {
        let ids = Set(batch.map(\.id))
        queue.removeAll { ids.contains($0.id) }
    }

    private func backOff() {
        retryDelay = retryDelay == 0 ? Self.firstRetryDelay : min(retryDelay * 2, Self.maxRetryDelay)
        nextAttempt = clock.now.addingTimeInterval(retryDelay)
        guard schedules else { return }
        retryTask?.cancel()
        let delay = retryDelay + 1
        retryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.flush()
        }
    }

    /// The app is quitting: save the queue now, then try one batch for at most 2 s.
    func applicationWillTerminate() {
        stop()
        io.sync { queueFile.save(queue) }
        guard settings.isEnabled, delivery == .send, !isFlushing, !queue.isEmpty else { return }
        if let nextAttempt, clock.now < nextAttempt { return }
        let batch = Array(queue.prefix(Self.batchSize))
        guard let body = try? payload(batch),
              let status = Self.postWaiting(transport, body, endpoint, userAgent, timeout: Self.quitTimeout),
              Self.isDone(status) else { return }
        remove(batch)
        io.sync { queueFile.save(queue) }
    }

    /// Runs the POST off the main actor and waits for it at most `timeout` (quit only).
    nonisolated static func postWaiting(_ transport: TelemetryTransport, _ body: Data, _ endpoint: URL,
                                        _ userAgent: String, timeout: TimeInterval) -> Int? {
        let done = DispatchSemaphore(value: 0)
        let result = StatusBox()
        Task.detached {
            result.set(try? await transport.post(body, to: endpoint, userAgent: userAgent, timeout: timeout))
            done.signal()
        }
        _ = done.wait(timeout: .now() + timeout)
        return result.get()
    }
}

private final class StatusBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int?
    func set(_ v: Int?) { lock.lock(); value = v; lock.unlock() }
    func get() -> Int? { lock.lock(); defer { lock.unlock() }; return value }
}
