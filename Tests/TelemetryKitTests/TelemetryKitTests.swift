import Combine
import Foundation
import XCTest
@testable import TelemetryKit

/// Records every POST and answers with scripted statuses (or a network error for nil).
final class FakeTransport: TelemetryTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _bodies: [Data] = []
    private var _agents: [String] = []
    private var script: [Int?]
    let fallback: Int?

    init(_ script: [Int?] = [], fallback: Int? = 202) {
        self.script = script
        self.fallback = fallback
    }

    var bodies: [Data] { lock.lock(); defer { lock.unlock() }; return _bodies }
    var agents: [String] { lock.lock(); defer { lock.unlock() }; return _agents }

    func post(_ body: Data, to endpoint: URL, userAgent: String, timeout: TimeInterval) async throws -> Int {
        let status: Int? = lock.withLock {
            _bodies.append(body)
            _agents.append(userAgent)
            return script.isEmpty ? fallback : script.removeFirst()
        }
        guard let status else { throw URLError(.notConnectedToInternet) }
        return status
    }

    func events(in request: Int) throws -> [[String: Any]] {
        let json = try JSONSerialization.jsonObject(with: bodies[request]) as! [String: Any]
        return json["events"] as! [[String: Any]]
    }
}

final class FakeClock: TelemetryClock, @unchecked Sendable {
    private let lock = NSLock()
    private var _now: Date
    init(_ now: Date) { _now = now }
    var now: Date { lock.lock(); defer { lock.unlock() }; return _now }
    func advance(_ seconds: TimeInterval) { lock.lock(); _now += seconds; lock.unlock() }
}

@MainActor
final class TelemetryTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite: String!
    private var dir: URL!
    private var problems: [String] = []
    /// 2026-12-20T06:00:00Z
    private let start = Date(timeIntervalSince1970: 1_797_746_400)
    private lazy var clock = FakeClock(start)

    override func setUp() async throws {
        suite = "appshell-telemetry-\(UUID())"
        defaults = UserDefaults(suiteName: suite)!
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("telemetry-\(UUID())")
        problems = []
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: dir)
    }

    private var file: TelemetryQueueFile { TelemetryQueueFile(url: dir.appendingPathComponent("telemetry-queue.json")) }

    private let client = ClientInfo(id: "x", version: "1.8.0", build: "57", os: "macOS", osVersion: "26.2",
                                    model: "Mac16,1", arch: "arm64", locale: "vi_VN", tz: "Asia/Ho_Chi_Minh",
                                    screen: "1512x982")

    private func make(version: String = "1.8.0", transport: TelemetryTransport = FakeTransport(),
                      settings: TelemetrySettings? = nil, delivery: Telemetry.Delivery = .send) -> Telemetry {
        let client = client
        return Telemetry(source: "launch-app", version: version, build: "57", appName: "LaunchApp",
                         settings: settings ?? UserDefaultsTelemetrySettings(defaults: defaults),
                         endpoint: URL(string: "https://pulse.example/e")!, transport: transport, clock: clock,
                         defaults: defaults, queueFile: file, delivery: delivery, schedules: false,
                         reportInvalid: { [weak self] in self?.problems.append($0) },
                         makeClient: { id in var c = client; c.id = id; return c })
    }

    // MARK: Validation

    func testNamesAndKeysFollowTheSpec() {
        XCTAssertTrue(TelemetryValidation.isValidName("feature_opened"))
        XCTAssertTrue(TelemetryValidation.isValidName("a1"))
        XCTAssertFalse(TelemetryValidation.isValidName("a"))
        XCTAssertFalse(TelemetryValidation.isValidName("Feature"))
        XCTAssertFalse(TelemetryValidation.isValidName("1abc"))
        XCTAssertFalse(TelemetryValidation.isValidName("has-dash"))
        XCTAssertFalse(TelemetryValidation.isValidName("a" + String(repeating: "b", count: 48)))
        XCTAssertTrue(TelemetryValidation.isValidName("a" + String(repeating: "b", count: 47)))
        XCTAssertTrue(TelemetryValidation.isValidKey("feature"))
        XCTAssertTrue(TelemetryValidation.isValidKey("F"))
        XCTAssertTrue(TelemetryValidation.isValidKey("camelCase_2"))
        XCTAssertFalse(TelemetryValidation.isValidKey("_x"))
        XCTAssertFalse(TelemetryValidation.isValidKey("a.b"))
        XCTAssertFalse(TelemetryValidation.isValidKey(String(repeating: "k", count: 33)))
        XCTAssertTrue(TelemetryValidation.isValidSource("zentask-macos"))
        XCTAssertFalse(TelemetryValidation.isValidSource("ZenTask"))
    }

    func testInvalidEventIsDroppedAndReported() {
        let t = make()
        let before = t.queue.count
        t.track("Bad Name")
        XCTAssertEqual(t.queue.count, before)
        XCTAssertEqual(problems.count, 1)
    }

    func testPropsAreCleaned() {
        var props: [String: TelemetryValue] = ["bad key": "x", "nan": .double(.nan), "aLong": .string(String(repeating: "x", count: 250)), "dNan": .double(.infinity)]
        for i in 0..<20 { props[String(format: "k%02d", i)] = .int(i) }
        let checked = TelemetryValidation.check(name: "feature_opened", props: props)
        let kept = checked.props!
        XCTAssertEqual(kept.count, 16)
        XCTAssertNil(kept["bad key"])
        XCTAssertNil(kept["nan"])
        XCTAssertNil(kept["dNan"]); XCTAssertEqual(kept["aLong"], .string(String(repeating: "x", count: 200)))
        XCTAssertFalse(checked.problems.isEmpty)
    }

    // MARK: Launch / update

    func testFirstRunRecordsOnlyLaunch() {
        let t = make()
        XCTAssertEqual(t.queue.map(\.name), ["app_launched"])
        XCTAssertEqual(defaults.string(forKey: Telemetry.lastVersionKey), "1.8.0")
    }

    func testVersionChangeRecordsAppUpdated() async {
        let first = make(version: "1.7.0")
        first.stop()
        await first.waitForSaves()
        let t = make(version: "1.8.0")
        XCTAssertEqual(t.queue.map(\.name), ["app_launched", "app_launched", "app_updated"])
        XCTAssertEqual(t.queue.last?.props, ["from": "1.7.0", "to": "1.8.0"])
        t.stop()
        await t.waitForSaves()
        let same = make(version: "1.8.0")
        XCTAssertEqual(same.queue.filter { $0.name == "app_updated" }.count, 1)
    }

    // MARK: Caps and queue

    func testDailyCap() {
        let t = make()   // app_launched = 1
        for _ in 0..<600 { t.track("feature_opened", ["feature": "folders"]) }
        XCTAssertEqual(t.queue.count, Telemetry.maxPerDay)
        clock.advance(24 * 3600)
        t.track("feature_opened")
        XCTAssertEqual(t.queue.count, Telemetry.maxPerDay + 1)
    }

    func testQueueKeepsNewest1000() {
        let t = make()
        for day in 0..<3 {
            for i in 0..<450 { t.track("feature_opened", ["i": .int(day * 1000 + i)]) }
            clock.advance(24 * 3600)
        }
        XCTAssertEqual(t.queue.count, Telemetry.maxQueue)
        XCTAssertEqual(t.queue.last?.props?["i"], .int(2449))
        XCTAssertNotEqual(t.queue.first?.name, "app_launched")
    }

    func testQueueSurvivesRestart() async {
        let t = make()
        t.track("feature_opened", ["feature": "folders", "count": 3, "ratio": 0.5, "on": true])
        t.stop()
        await t.waitForSaves()
        let loaded = file.load()
        XCTAssertEqual(loaded, t.queue)
        let again = make()
        XCTAssertEqual(Array(again.queue.prefix(2)), t.queue)
        XCTAssertEqual(again.queue[1].props, ["feature": "folders", "count": 3, "ratio": 0.5, "on": true])
    }

    // MARK: Sending

    func testBatchesOf100() async throws {
        let transport = FakeTransport()
        let t = make(transport: transport)
        for i in 0..<249 { t.track("feature_opened", ["i": .int(i)]) }   // + app_launched = 250
        await t.flush()
        XCTAssertEqual(transport.bodies.count, 3)
        XCTAssertEqual(try transport.events(in: 0).count, 100)
        XCTAssertEqual(try transport.events(in: 1).count, 100)
        XCTAssertEqual(try transport.events(in: 2).count, 50)
        XCTAssertTrue(t.queue.isEmpty)
        await t.waitForSaves()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.url.path))
    }

    func testNetworkFailureBacksOff() async {
        let transport = FakeTransport([nil, 503, 429, 202])
        let t = make(transport: transport)
        await t.flush()
        XCTAssertEqual(transport.bodies.count, 1)
        XCTAssertEqual(t.queue.count, 1)
        XCTAssertEqual(t.retryDelay, 60)
        XCTAssertEqual(t.nextAttempt, start.addingTimeInterval(60))

        clock.advance(30)
        await t.flush()   // still backing off
        XCTAssertEqual(transport.bodies.count, 1)

        clock.advance(30)
        await t.flush()   // 503
        XCTAssertEqual(transport.bodies.count, 2)
        XCTAssertEqual(t.retryDelay, 120)

        clock.advance(120)
        await t.flush()   // 429
        XCTAssertEqual(t.retryDelay, 240)
        XCTAssertEqual(t.queue.count, 1)

        clock.advance(240)
        await t.flush()   // 202
        XCTAssertEqual(transport.bodies.count, 4)
        XCTAssertTrue(t.queue.isEmpty)
        XCTAssertEqual(t.retryDelay, 0)
        XCTAssertNil(t.nextAttempt)
    }

    func testBackoffCapsAtSixHours() async {
        let transport = FakeTransport(fallback: nil)
        let t = make(transport: transport)
        for _ in 0..<12 {
            await t.flush()
            clock.advance(t.retryDelay)
        }
        XCTAssertEqual(t.retryDelay, 6 * 3600)
    }

    func testClientErrorDropsOnlyThatBatch() async {
        let transport = FakeTransport([400, 202])
        let t = make(transport: transport)
        for i in 0..<149 { t.track("feature_opened", ["i": .int(i)]) }
        await t.flush()
        XCTAssertEqual(transport.bodies.count, 2)
        XCTAssertTrue(t.queue.isEmpty)
        XCTAssertNil(t.nextAttempt)
    }

    func testFlushesAtMostEveryMinute() async {
        let transport = FakeTransport()
        let t = make(transport: transport)
        await t.flush()
        t.track("feature_opened")
        clock.advance(30)
        await t.flush()
        XCTAssertEqual(transport.bodies.count, 1)
        clock.advance(30)
        await t.flush()
        XCTAssertEqual(transport.bodies.count, 2)
    }

    func testDiscardModeQueuesNothing() async {
        let transport = FakeTransport()
        let t = make(transport: transport, delivery: .discard)
        t.track("feature_opened")
        XCTAssertTrue(t.queue.isEmpty)
        await t.flush()
        XCTAssertTrue(transport.bodies.isEmpty)
    }

    func testQuitSavesAndSendsOneBatch() async {
        let transport = FakeTransport()
        let t = make(transport: transport)
        t.track("feature_opened")
        t.applicationWillTerminate()
        XCTAssertEqual(transport.bodies.count, 1)
        XCTAssertTrue(t.queue.isEmpty)
        XCTAssertTrue(file.load().isEmpty)
    }

    func testQuitOfflineKeepsTheQueueOnDisk() {
        let t = make(transport: FakeTransport(fallback: nil))
        t.track("feature_opened")
        t.applicationWillTerminate()
        XCTAssertEqual(file.load().map(\.name), ["app_launched", "feature_opened"])
    }

    // MARK: Off switch

    func testDisabledQueuesNothingAndClearsTheQueue() async {
        let settings = UserDefaultsTelemetrySettings(defaults: defaults)
        XCTAssertTrue(settings.isEnabled, "on by default")
        let t = make(settings: settings)
        t.track("feature_opened")
        await t.waitForSaves()
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.url.path))

        settings.isEnabled = false
        try? await Task.sleep(nanoseconds: 50_000_000)   // the change arrives on the main queue
        XCTAssertTrue(t.queue.isEmpty)
        await t.waitForSaves()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.url.path))

        t.track("feature_opened")
        XCTAssertTrue(t.queue.isEmpty)
        let transport = FakeTransport()
        let off = make(transport: transport, settings: settings)
        XCTAssertTrue(off.queue.isEmpty, "a disabled launch records nothing")
        await off.flush()
        XCTAssertTrue(transport.bodies.isEmpty)
        XCTAssertEqual(defaults.bool(forKey: UserDefaultsTelemetrySettings.enabledKey), false)
    }

    // MARK: Wire format

    func testPayloadMatchesTheSpec() throws {
        let t = make()
        clock.advance(0.25)
        t.track("feature_opened", ["feature": "folders"])
        let data = try t.payload(t.queue)
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        XCTAssertEqual(Set(json.keys), ["source", "client", "events"])
        XCTAssertEqual(json["source"] as? String, "launch-app")

        let client = json["client"] as! [String: Any]
        XCTAssertEqual(Set(client.keys), ["id", "version", "build", "os", "osVersion", "model", "arch", "locale", "tz", "screen"])
        let id = client["id"] as! String
        XCTAssertNotNil(UUID(uuidString: id))
        XCTAssertEqual(id, defaults.string(forKey: Telemetry.installIdKey), "the install id is kept")
        XCTAssertEqual(client["os"] as? String, "macOS")
        XCTAssertEqual(client["version"] as? String, "1.8.0")
        XCTAssertEqual(client["build"] as? String, "57")

        let events = json["events"] as! [[String: Any]]
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(Set(events[0].keys), ["name", "at"])
        XCTAssertEqual(events[0]["name"] as? String, "app_launched")
        XCTAssertEqual(events[0]["at"] as? String, "2026-12-20T06:00:00.000Z")
        XCTAssertEqual(Set(events[1].keys), ["name", "at", "props"])
        XCTAssertEqual(events[1]["at"] as? String, "2026-12-20T06:00:00.250Z")
        XCTAssertEqual(events[1]["props"] as? [String: String], ["feature": "folders"])
    }

    func testInstallIdIsStable() {
        let t = make()
        XCTAssertEqual(t.installId, t.installId)
        XCTAssertEqual(make().installId, t.installId)
    }

    func testUserAgentIsNotABareProductToken() {
        let ua = make().userAgent
        XCTAssertTrue(ua.hasPrefix("LaunchApp/1.8.0 (Macintosh; macOS "), ua)
        XCTAssertTrue(ua.hasSuffix(" TelemetryKit/1"), ua)
    }

    func testRealClientInfo() {
        let info = ClientInfo.current(installId: "id", version: "1", build: "2")
        XCTAssertEqual(info.os, "macOS")
        XCTAssertTrue(info.model.hasPrefix("Mac") || info.model.contains(","), info.model)
        XCTAssertFalse(info.arch.isEmpty)
        XCTAssertFalse(info.tz.isEmpty)
    }

    func testValueLiteralsAndCoding() throws {
        let props: [String: TelemetryValue] = ["s": "a", "i": 3, "d": 1.5, "b": false]
        let data = try JSONEncoder().encode(props)
        XCTAssertEqual(try JSONDecoder().decode([String: TelemetryValue].self, from: data), props)
    }
}
