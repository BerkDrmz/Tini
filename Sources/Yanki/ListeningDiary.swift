import Foundation
import Combine
import YankiCore

struct ListeningEntry: Codable, Identifiable, Equatable {
    var id: String
    var day: Date
    var trackID: String
    var title: String
    var artist: String
    var source: String
    var seconds: TimeInterval
    var lastPlayed: Date
}

/// Listening history stays in this app's local Application Support directory.
/// An interrupted callback or a sleeping Mac cannot accrue a long block of listening time.
@MainActor final class ListeningDiary: ObservableObject {
    @Published var enabled: Bool {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "listeningDiaryEnabled")
            previous = nil
        }
    }
    @Published private(set) var entries: [ListeningEntry] = []
    @Published private(set) var error: String?
    private var previous: (track: Track, date: Date)?
    private var pendingSeconds: TimeInterval = 0
    private var lastSave = Date.distantPast
    private let fileURL: URL?
    private let storageQueue = DispatchQueue(label: "studio.tini.diary.storage", qos: .utility)

    init(fileURL: URL? = nil) {
        enabled = UserDefaults.standard.object(forKey: "listeningDiaryEnabled") as? Bool ?? true
        self.fileURL = fileURL ?? Self.defaultURL()
        guard let url = self.fileURL, FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            let data = try Data(contentsOf: url)
            guard data.count <= 12_000_000 else { throw DiaryError.invalidFile }
            let decoded = try JSONDecoder().decode([ListeningEntry].self, from: data)
            entries = decoded.filter { $0.seconds.isFinite && $0.seconds >= 0 }.sorted { $0.lastPlayed > $1.lastPlayed }
        } catch { self.error = "Dinleme günlüğü okunamadı. Mevcut dosya değiştirilmedi." }
    }

    var todaySeconds: TimeInterval {
        let start = Calendar.current.startOfDay(for: Date())
        return entries.lazy.filter { $0.day >= start }.reduce(0) { $0 + $1.seconds }
    }
    var weekSeconds: TimeInterval {
        let start = Calendar.current.dateInterval(of: .weekOfYear, for: Date())?.start ?? Calendar.current.startOfDay(for: Date())
        return entries.lazy.filter { $0.day >= start }.reduce(0) { $0 + $1.seconds }
    }
    var distinctTracksThisWeek: Int {
        let start = Calendar.current.dateInterval(of: .weekOfYear, for: Date())?.start ?? Date()
        return Set(entries.filter { $0.day >= start }.map(\.trackID)).count
    }

    func ingest(track: Track?, at date: Date = Date()) {
        guard enabled else { previous = nil; return }
        defer {
            previous = track.map { ($0, date) }
        }
        guard let current = track, current.id != Track.demo.id,
              let previous, previous.track.playing, current.playing,
              previous.track.id == current.id else {
            if pendingSeconds > 0 { flush() }
            return
        }
        let elapsed = date.timeIntervalSince(previous.date)
        let positionDelta = current.position - previous.track.position
        guard elapsed > 0, elapsed <= 5, positionDelta >= -0.5, positionDelta <= elapsed + 2 else {
            if pendingSeconds > 0 { flush() }
            return
        }
        add(seconds: elapsed, track: current, from: previous.date, to: date)
        pendingSeconds += elapsed
        if pendingSeconds >= 10 || date.timeIntervalSince(lastSave) >= 30 { flush() }
    }

    private func add(seconds: TimeInterval, track: Track, from start: Date, to end: Date) {
        var cursor = start
        while cursor < end {
            let day = Calendar.current.startOfDay(for: cursor)
            let nextDay = Calendar.current.date(byAdding: .day, value: 1, to: day) ?? end
            let segmentEnd = min(end, nextDay)
            let segment = segmentEnd.timeIntervalSince(cursor)
            guard segment > 0 else { break }
            if let index = entries.firstIndex(where: { $0.day == day && $0.trackID == track.id }) {
                entries[index].seconds += segment
                entries[index].lastPlayed = end
            } else {
                entries.append(ListeningEntry(id: UUID().uuidString, day: day, trackID: track.id, title: track.title, artist: track.artist, source: track.source.name, seconds: segment, lastPlayed: end))
            }
            cursor = segmentEnd
        }
        entries.sort { $0.lastPlayed > $1.lastPlayed }
        if entries.count > 30_000 { entries = Array(entries.prefix(30_000)) }
    }

    func flush() {
        guard let fileURL, pendingSeconds > 0 else { return }
        do {
            let data = try JSONEncoder().encode(entries)
            pendingSeconds = 0; lastSave = Date()
            storageQueue.async { [weak self] in
                do {
                    try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try data.write(to: fileURL, options: .atomic)
                } catch {
                    DispatchQueue.main.async { self?.error = "Dinleme günlüğü bu Mac’e kaydedilemedi." }
                }
            }
        } catch { self.error = "Dinleme günlüğü kaydedilemedi." }
    }

    /// Call during normal app termination so a final asynchronous write can finish.
    func finish() { flush(); storageQueue.sync {} }

    /// Clearing keeps a recoverable local copy; no permanent history purge is performed.
    func clearWithBackup() {
        guard let fileURL else { return }
        previous = nil
        let snapshot = entries
        do {
            let backupDirectory = fileURL.deletingLastPathComponent().appendingPathComponent("DiaryBackups", isDirectory: true)
            try FileManager.default.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
            let backup = backupDirectory.appendingPathComponent("diary-\(UUID().uuidString).json")
            try JSONEncoder().encode(snapshot).write(to: backup, options: .atomic)
            entries = []; pendingSeconds = 1; flush()
            error = nil
        } catch { self.error = "Günlük yedeklenemediği için temizlenmedi." }
    }

    static func durationText(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite else { return "0 sn" }
        let value = Int(min(Double(Int.max / 2), max(0, seconds)))
        if value < 60 { return "\(value) sn" }
        if value < 3600 { return "\(value / 60) dk" }
        return "\(value / 3600) sa \((value % 3600) / 60) dk"
    }

    private static func defaultURL() -> URL? {
        try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("Tini", isDirectory: true).appendingPathComponent("listening-diary.json")
    }
    private enum DiaryError: Error { case invalidFile }
}
