import Foundation
import CryptoKit
import YankiCore

struct LrcmuxSyncedLyrics: Sendable {
    let parsed: ParsedWordLyrics
    let sourceName: String
    let sourceURL: URL
}
enum LrcmuxLookupFailure: Error { case rateLimited, unavailable, invalidResponse }

/// Anonymous public API. Recording identity and original millisecond timestamps are validated locally.
@MainActor final class LrcmuxLyricsClient {
    private struct Record: Codable, Sendable {
        struct TrackInfo: Codable, Sendable {
            let title: String; let artist: String; let album: String; let duration: Double
        }
        struct Meta: Codable, Sendable {
            struct Source: Codable, Sendable { let id: String; let name: String }
            let level: String; let source: Source?; let instrumental: Bool?
        }
        struct Line: Codable, Sendable { let text: String; let start: Double?; let end: Double? }
        let track: TrackInfo; let meta: Meta; let lines: [Line]?
    }
    private struct Cached: Codable { let stored: Date; let record: Record }
    private let session: URLSession
    private let cacheRoot: URL
    private let spacing: Double
    private var lastRequest = Date.distantPast
    private var retryUntil = Date.distantPast
    private var misses: [String: Date] = [:]

    init(session: URLSession? = nil, cacheRoot: URL? = nil, spacing: Double = 0.4) {
        if let session { self.session = session }
        else {
            let config = URLSessionConfiguration.ephemeral
            config.httpCookieStorage = nil; config.urlCache = nil
            config.timeoutIntervalForRequest = 8; config.timeoutIntervalForResource = 12
            self.session = URLSession(configuration: config)
        }
        self.cacheRoot = cacheRoot ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Tini/Lrcmux", isDirectory: true)
        self.spacing = spacing
    }

    func find(track: Track, refresh: Bool = false) async throws -> LrcmuxSyncedLyrics? {
        guard track.duration.isFinite, (1...3600).contains(track.duration),
              !LyricsIdentityMatcher.normalized(track.title).isEmpty, !LyricsIdentityMatcher.normalized(track.artist).isEmpty else { return nil }
        let key = cacheKey(track)
        if !refresh {
            if let cached = read(key), let result = Self.resolve(cached, track: track) { try Task.checkCancellation(); return result }
            if let until = misses[key], until > Date() { return nil }
        }
        guard retryUntil <= Date() else { throw LrcmuxLookupFailure.rateLimited }
        let delay = spacing - Date().timeIntervalSince(lastRequest)
        if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
        try Task.checkCancellation()
        var url = URLComponents(); url.scheme = "https"; url.host = "api.lrcmux.dev"; url.path = "/get"
        url.queryItems = [URLQueryItem(name: "title", value: track.title), URLQueryItem(name: "artist", value: track.artist),
                          URLQueryItem(name: "album", value: track.album), URLQueryItem(name: "duration", value: String(Int(track.duration.rounded()))),
                          URLQueryItem(name: "level", value: "line"), URLQueryItem(name: "strict", value: "true"),
                          URLQueryItem(name: "format", value: "json"), URLQueryItem(name: "sources", value: "deezer,ytmusic")]
        var request = URLRequest(url: url.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.setValue("Tini/0.4.14 (personal macOS client; https://lrcmux.dev)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        lastRequest = Date()
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse, response.url?.scheme == "https", response.url?.host == "api.lrcmux.dev", data.count <= 2_000_000 else { throw LrcmuxLookupFailure.invalidResponse }
        if response.statusCode == 429 || response.statusCode == 503 {
            let wait = Double(response.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 60
            retryUntil = Date().addingTimeInterval(min(86_400, max(1, wait.isFinite ? wait : 60)))
            throw LrcmuxLookupFailure.rateLimited
        }
        if response.statusCode == 404 { rememberMiss(key); return nil }
        guard response.statusCode == 200 else { throw LrcmuxLookupFailure.unavailable }
        guard let record = try? JSONDecoder().decode(Record.self, from: data) else { throw LrcmuxLookupFailure.invalidResponse }
        guard let result = Self.resolve(record, track: track) else { rememberMiss(key); return nil }
        write(record, key: key)
        return result
    }

    private nonisolated static func resolve(_ record: Record, track: Track) -> LrcmuxSyncedLyrics? {
        // Query duration is a search hint, not proof: the service may return the longer album recording.
        guard record.track.duration.isFinite, abs(record.track.duration - track.duration) <= 2,
              LyricsIdentityMatcher.matchesSong(track: track, title: record.track.title, artist: record.track.artist),
              track.album.isEmpty || LyricsIdentityMatcher.normalized(record.track.album) == LyricsIdentityMatcher.normalized(track.album),
              record.meta.level == "line", record.meta.instrumental != true,
              let source = record.meta.source, ["deezer", "ytmusic"].contains(source.id),
              let lines = record.lines, !lines.isEmpty, lines.count <= 5_000,
              lines.contains(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { return nil }
        var wordLines: [WordTimedLine] = []
        var previous = -Double.infinity
        for line in lines {
            guard line.text.count <= 10_000, let start = line.start, let end = line.end,
                  start.isFinite, end.isFinite, start >= 0, start >= previous, end > start,
                  end <= record.track.duration * 1000 + 2_000 else { return nil }
            previous = start
            wordLines.append(WordTimedLine(text: line.text, start: start / 1000, end: end / 1000, words: []))
        }
        let name = source.id == "deezer" ? "Deezer" : "YouTube Music"
        let url = URL(string: source.id == "deezer" ? "https://www.deezer.com/" : "https://music.youtube.com/")!
        return LrcmuxSyncedLyrics(parsed: ParsedWordLyrics(wordLines: wordLines), sourceName: name, sourceURL: url)
    }
    private func rememberMiss(_ key: String) {
        if misses.count >= 128 { misses.removeAll() }
        misses[key] = Date().addingTimeInterval(600)
    }
    private func cacheKey(_ track: Track) -> String {
        let key = [track.title, track.artist, track.album, String(track.duration)].joined(separator: "\n")
        return SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private func read(_ key: String) -> Record? {
        let file = cacheRoot.appendingPathComponent(key + ".json")
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 2_000_000,
              let data = try? Data(contentsOf: file), let cache = try? JSONDecoder().decode(Cached.self, from: data),
              (0..<(7 * 86_400)).contains(Date().timeIntervalSince(cache.stored)) else { return nil }
        return cache.record
    }
    private func write(_ record: Record, key: String) {
        guard let data = try? JSONEncoder().encode(Cached(stored: Date(), record: record)), data.count <= 2_000_000 else { return }
        try? FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
        try? data.write(to: cacheRoot.appendingPathComponent(key + ".json"), options: .atomic)
    }
}
