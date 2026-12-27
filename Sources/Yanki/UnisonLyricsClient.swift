import Foundation
import CryptoKit
import YankiCore

struct UnisonLyricsCredit: Equatable, Sendable {
    let sourceURL: URL
    let submitter: String
    let submitterURL: URL
}
enum UnisonLookupFailure: Error { case rateLimited, unavailable, invalidResponse }

struct UnisonSyncedLyrics: Sendable {
    let id: Int
    let parsed: ParsedWordLyrics
    let credit: UnisonLyricsCredit
}

/// Public, key-free community API. Only original timestamps from a matching recording are accepted.
@MainActor final class UnisonLyricsClient {
    private struct Envelope: Codable { let success: Bool; let data: Record? }
    private struct Record: Codable, Sendable {
        struct Submitter: Codable, Sendable { let keyId: String; let displayName: String }
        let id: Int
        let videoId: String
        let song: String
        let artist: String
        let album: String?
        let duration: Double?
        let format: String
        let syncType: String
        let lyrics: String
        let hidden: Bool?
        let matchedBy: String?
        let submitter: Submitter?
    }
    private struct Cached: Codable { let stored: Date; let record: Record }
    private let session: URLSession
    private let cacheRoot: URL
    private var retryUntil = Date.distantPast
    private var lastRequest = Date.distantPast
    private var misses: [String: Date] = [:]
    private let spacing: Double
    init(session: URLSession? = nil, cacheRoot: URL? = nil, spacing: Double = 0.35) {
        if let session { self.session = session }
        else {
            let config = URLSessionConfiguration.ephemeral
            config.httpCookieStorage = nil; config.urlCache = nil
            config.timeoutIntervalForRequest = 8; config.timeoutIntervalForResource = 12
            self.session = URLSession(configuration: config)
        }
        self.cacheRoot = cacheRoot ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Tini/Unison", isDirectory: true)
        self.spacing = spacing
    }
    func find(track: Track, refresh: Bool = false) async throws -> UnisonSyncedLyrics? {
        guard track.duration.isFinite, (1...3600).contains(track.duration), !track.title.isEmpty, !track.artist.isEmpty else { return nil }
        let key = cacheKey(track)
        if !refresh {
            if let cached = read(key) {
                let parsed = await Task.detached(priority: .userInitiated) { Self.resolve(cached, track: track) }.value
                try Task.checkCancellation()
                if let parsed { return parsed }
            }
            if let until = misses[key], until > Date() { return nil }
        }
        guard retryUntil <= Date() else { throw UnisonLookupFailure.rateLimited }
        let delay = spacing - Date().timeIntervalSince(lastRequest)
        if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
        try Task.checkCancellation()
        var url = URLComponents(); url.scheme = "https"; url.host = "unison.betterlyrics.org"; url.path = "/lyrics"
        url.queryItems = [URLQueryItem(name: "song", value: track.title), URLQueryItem(name: "artist", value: track.artist), URLQueryItem(name: "album", value: track.album), URLQueryItem(name: "duration", value: String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), track.duration))]
        var request = URLRequest(url: url.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.setValue("Tini/0.4.14", forHTTPHeaderField: "User-Agent"); request.setValue("application/json", forHTTPHeaderField: "Accept")
        lastRequest = Date()
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse, response.url?.scheme == "https", response.url?.host == "unison.betterlyrics.org", data.count <= 2_000_000 else { throw UnisonLookupFailure.invalidResponse }
        if response.statusCode == 429 || response.statusCode == 503 {
            let wait = Double(response.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 60
            retryUntil = Date().addingTimeInterval(min(86_400, max(1, wait.isFinite ? wait : 60))); throw UnisonLookupFailure.rateLimited
        }
        if response.statusCode == 404 {
            if misses.count >= 128 { misses.removeAll() }
            misses[key] = Date().addingTimeInterval(600); return nil
        }
        guard response.statusCode == 200 else { throw UnisonLookupFailure.unavailable }
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data) else { throw UnisonLookupFailure.invalidResponse }
        guard envelope.success, let record = envelope.data else { return nil }
        let resolved = await Task.detached(priority: .userInitiated) { Self.resolve(record, track: track) }.value
        try Task.checkCancellation()
        guard let resolved else { return nil }
        write(record, key: key)
        return resolved
    }
    private nonisolated static func resolve(_ record: Record, track: Track) -> UnisonSyncedLyrics? {
        let artist = LyricsIdentityMatcher.normalized(record.artist)
        let queryArtist = LyricsIdentityMatcher.normalized(track.artist)
        let leadArtist = record.artist.components(separatedBy: ",").first.map(LyricsIdentityMatcher.normalized)
        guard record.hidden != true, record.matchedBy != "linked_video", record.id > 0,
              LyricsIdentityMatcher.normalized(record.song) == LyricsIdentityMatcher.normalized(track.title),
              !queryArtist.isEmpty, artist == queryArtist || leadArtist == queryArtist,
              record.videoId.count == 11, record.videoId.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }),
              let submitter = record.submitter, !submitter.displayName.isEmpty, submitter.keyId.count == 64,
              submitter.keyId.allSatisfy({ $0.isHexDigit }) else { return nil }
        let parsed: ParsedWordLyrics
        let sourceDuration: Double
        if record.format == "ttml", ["richsync", "synced", "line", "line-synced"].contains(record.syncType) {
            guard let document = try? TTMLLyricsParser.parse(record.lyrics) else { return nil }
            parsed = document.lyrics; sourceDuration = document.duration
        } else if record.format == "lrc", record.syncType != "unsynced", let duration = record.duration {
            sourceDuration = duration; parsed = WordLyricTiming.linesOnly(LRCParser.parse(record.lyrics), duration: duration)
        } else { return nil }
        guard sourceDuration.isFinite, abs(sourceDuration - track.duration) <= 2, !parsed.lines.isEmpty,
              parsed.wordLines.allSatisfy({ $0.start >= 0 && $0.end <= track.duration + 2 }) else { return nil }
        return UnisonSyncedLyrics(id: record.id, parsed: parsed, credit: UnisonLyricsCredit(
            sourceURL: URL(string: "https://unison.betterlyrics.org/song/" + record.videoId)!, submitter: submitter.displayName,
            submitterURL: URL(string: "https://unison.betterlyrics.org/curator/" + submitter.keyId)!))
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
