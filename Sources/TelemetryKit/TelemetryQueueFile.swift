import Foundation

/// The queue on disk: a JSON array of events. Loading tolerates a missing or damaged file (starts empty).
struct TelemetryQueueFile: Sendable {
    let url: URL

    /// `~/Library/Application Support/<folder>/telemetry-queue.json`.
    static func standard(folder: String) -> TelemetryQueueFile {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return TelemetryQueueFile(url: base.appendingPathComponent(folder, isDirectory: true)
            .appendingPathComponent("telemetry-queue.json"))
    }

    func load() -> [TelemetryEvent] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? TelemetryCoding.decoder().decode([TelemetryEvent].self, from: data)) ?? []
    }

    func save(_ events: [TelemetryEvent]) {
        if events.isEmpty { delete(); return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try TelemetryCoding.encoder().encode(events).write(to: url, options: .atomic)
        } catch {
            // Best effort: the events are still in memory and are saved again on the next change.
        }
    }

    func delete() {
        try? FileManager.default.removeItem(at: url)
    }
}
