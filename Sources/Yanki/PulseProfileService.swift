import Foundation
import Combine
import CryptoKit
import YankiCore

/// Looks up genre (Apple) and tempo (Deezer) metadata only: the song title and artist are sent.
/// Never downloads previews, artwork, or audio, and never records sound.
@MainActor final class PulseProfileService: ObservableObject {
    @Published private(set) var profile = VisualPulse.Profile.balanced
    /// Deezer kataloğundaki tempo (BPM). Bulunmazsa nil; ışık türe göre tahmin eder.
    @Published private(set) var bpm: Double?
    private(set) var trackID: String?
    private struct Response: Decodable { let results: [Song] }
    private struct Song: Decodable {
        let kind: String?
        let trackName: String?
        let artistName: String?
        let collectionName: String?
        let primaryGenreName: String?
        let trackTimeMillis: Double?
    }
    private struct Cached: Codable { let profile: VisualPulse.Profile; let stored: Date; var bpm: Double? = nil; var tempoChecked: Bool? = nil }
    private struct DeezerSearch: Decodable { let data: [DeezerTrack]? }
    private struct DeezerTrack: Decodable { let id: Int; let title: String?; let title_short: String?; let duration: Double?; let artist: DeezerArtist?; let bpm: Double? }
    private struct DeezerArtist: Decodable { let name: String? }
    private let session: URLSession
    private let cacheURL: URL
    private let lookupEnabled: Bool
    private let tempoLookup: Bool
    private let minimumInterval: TimeInterval
    private var cache: [String: Cached] = [:]
    private var identity: LyricsTrackIdentity?
    private var generation = UUID()
    private var task: Task<Void, Never>?
    private var lastRequest = Date.distantPast
    private var retryAfter = Date.distantPast

    init(session: URLSession? = nil, cacheURL: URL? = nil, lookupEnabled: Bool = true, minimumInterval: TimeInterval = 3.2, tempoLookup: Bool? = nil) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8; config.timeoutIntervalForResource = 12
        self.session = session ?? URLSession(configuration: config)
        self.cacheURL = cacheURL ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Tini/PulseProfiles.json")
        self.lookupEnabled = lookupEnabled; self.minimumInterval = minimumInterval
        // Tempo yalnızca uygulamanın gerçek ağ oturumunda sorulur (enjekte edilen oturumlar tür içindir).
        self.tempoLookup = tempoLookup ?? (session == nil)
        if lookupEnabled, let data = try? Data(contentsOf: self.cacheURL), data.count < 250_000,
           let stored = try? JSONDecoder().decode([String: Cached].self, from: data) {
            cache = stored.filter { Date().timeIntervalSince($0.value.stored) >= 0 && Date().timeIntervalSince($0.value.stored) < 30 * 86_400 }
        }
    }
    deinit { task?.cancel() }
    func cancel() { generation = UUID(); task?.cancel(); task = nil }

    func prepare(for track: Track?) {
        guard identity != track?.lyricsIdentity else { return }
        cancel(); identity = track?.lyricsIdentity; trackID = track?.id; profile = .balanced; bpm = nil
        guard lookupEnabled, let track, track.source != .automatic,
              !track.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !track.artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let key = Self.key(track)
        if let hit = cache[key], Date().timeIntervalSince(hit.stored) < 30 * 86_400 {
            profile = hit.profile; bpm = hit.bpm
            if hit.tempoChecked == true || !tempoLookup { return }
        }
        let token = generation
        let needsGenre = cache[key].map { Date().timeIntervalSince($0.stored) >= 30 * 86_400 } ?? true
        task = Task { [weak self] in
            guard let self else { return }
            if !needsGenre { await lookupTempo(track: track, key: key, token: token); return }
            do {
                // Debounce skips and keep comfortably below Apple's per-minute limit.
                let delay = max(0.35, minimumInterval - Date().timeIntervalSince(lastRequest), retryAfter.timeIntervalSinceNow)
                try await Task.sleep(nanoseconds: UInt64(min(3_600, delay) * 1_000_000_000))
                try Task.checkCancellation()
                var components = URLComponents(string: "https://itunes.apple.com/search")!
                components.queryItems = [URLQueryItem(name: "term", value: track.artist + " " + track.title), URLQueryItem(name: "entity", value: "song"), URLQueryItem(name: "media", value: "music"), URLQueryItem(name: "country", value: "TR"), URLQueryItem(name: "limit", value: "25")]
                guard let url = components.url else { return }
                var request = URLRequest(url: url)
                request.setValue("application/json", forHTTPHeaderField: "Accept")
                request.setValue("Tini/0.4.3", forHTTPHeaderField: "User-Agent")
                lastRequest = Date()
                let (data, response) = try await session.data(for: request)
                try Task.checkCancellation()
                guard generation == token, identity == track.lyricsIdentity,
                      let http = response as? HTTPURLResponse else { return }
                if http.statusCode == 429 {
                    let seconds = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 60
                    retryAfter = Date().addingTimeInterval(seconds.isFinite ? min(3_600, max(60, seconds)) : 60)
                    return
                }
                guard http.statusCode == 200, data.count <= 1_000_000 else { return }
                let songs = try JSONDecoder().decode(Response.self, from: data).results
                let selected = Self.select(songs, for: track)
                profile = selected
                cache[key] = Cached(profile: selected, stored: Date())
                persist()
            } catch { /* Missing metadata or offline: keep the neutral visual profile. */ }
            await lookupTempo(track: track, key: key, token: token)
        }
    }
    private func persist() {
        if cache.count > 512 {
            cache = Dictionary(uniqueKeysWithValues: cache.sorted { $0.value.stored > $1.value.stored }.prefix(512).map { ($0.key, $0.value) })
        }
        if let data = try? JSONEncoder().encode(cache) {
            try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: cacheURL, options: .atomic)
        }
    }
    /// Deezer'ın açık kataloğundan tempo: önce ad + sanatçı ile arar, adı/sanatçısı aynı ve süresi
    /// en yakın (±6 sn) kaydın `bpm` alanını okur. Anahtar veya hesap gerekmez; ses indirilmez.
    private func lookupTempo(track: Track, key: String, token: UUID) async {
        guard lookupEnabled, tempoLookup, generation == token else { return }
        do {
            var components = URLComponents(string: "https://api.deezer.com/search")!
            components.queryItems = [URLQueryItem(name: "q", value: track.artist + " " + track.title), URLQueryItem(name: "limit", value: "15")]
            guard let url = components.url else { return }
            let (data, response) = try await session.data(from: url)
            try Task.checkCancellation()
            guard generation == token, (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 1_000_000 else { return }
            let candidates = (try JSONDecoder().decode(DeezerSearch.self, from: data).data ?? []).filter {
                LyricsIdentityMatcher.matchesSong(track: track, title: $0.title_short ?? $0.title ?? "", artist: $0.artist?.name ?? "")
                    && abs(($0.duration ?? 0) - track.duration) <= 6
            }.sorted { abs(($0.duration ?? 0) - track.duration) < abs(($1.duration ?? 0) - track.duration) }
            var found: Double?
            if let best = candidates.first, let detailURL = URL(string: "https://api.deezer.com/track/\(best.id)") {
                let (detail, detailResponse) = try await session.data(from: detailURL)
                try Task.checkCancellation()
                guard generation == token, (detailResponse as? HTTPURLResponse)?.statusCode == 200, detail.count <= 200_000 else { return }
                if let value = try JSONDecoder().decode(DeezerTrack.self, from: detail).bpm, value.isFinite, value > 30 { found = value }
            }
            guard generation == token else { return }
            bpm = found
            var entry = cache[key] ?? Cached(profile: profile, stored: Date())
            entry.bpm = found; entry.tempoChecked = true
            cache[key] = entry
            persist()
        } catch { /* Offline or catalog unavailable: the light keeps the genre's tempo. */ }
    }
    private static func key(_ track: Track) -> String {
        let fields = [track.title, track.artist, track.album].map(LyricsIdentityMatcher.normalized)
        let data = (try? JSONEncoder().encode(fields)) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    private static func select(_ songs: [Song], for track: Track) -> VisualPulse.Profile {
        let matches = songs.filter {
            $0.kind == "song" && LyricsIdentityMatcher.matchesSong(track: track, title: $0.trackName ?? "", artist: $0.artistName ?? "")
        }.sorted {
            let a = LyricsIdentityMatcher.normalized($0.collectionName ?? "") == LyricsIdentityMatcher.normalized(track.album)
            let b = LyricsIdentityMatcher.normalized($1.collectionName ?? "") == LyricsIdentityMatcher.normalized(track.album)
            if a != b { return a }
            return abs(($0.trackTimeMillis ?? 0) / 1000 - track.duration) < abs(($1.trackTimeMillis ?? 0) / 1000 - track.duration)
        }
        guard !matches.isEmpty else { return .balanced }
        if let exact = matches.map({ VisualPulse.Profile.matching(genre: $0.primaryGenreName ?? "") }).first(where: { $0 != .balanced }) { return exact }
        // Generic catalog labels (e.g. Soundtrack) can use the matched artist's genre
        // from related search results. Never borrow a cover artist's category.
        return songs.filter { $0.kind == "song" && LyricsIdentityMatcher.normalized($0.artistName ?? "") == LyricsIdentityMatcher.normalized(track.artist) }
            .map { VisualPulse.Profile.matching(genre: $0.primaryGenreName ?? "") }.first { $0 != .balanced } ?? .balanced
    }
}
