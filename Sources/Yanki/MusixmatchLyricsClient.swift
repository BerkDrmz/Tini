import Foundation
import Security
import YankiCore

protocol LyricsAPIKeyStore {
    func read() -> String?
    func save(_ value: String) throws
    func remove() throws
}

struct MusixmatchKeychain: LyricsAPIKeyStore {
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "studio.tini.mac.lyrics.musixmatch", kSecAttrAccount as String: "api-key"]
    }
    func read() -> String? {
        var query = query; query[kSecReturnData as String] = true; query[kSecMatchLimit as String] = kSecMatchLimitOne
        // No permission prompt during ordinary song changes or application startup.
        query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    func save(_ value: String) throws {
        let data = Data(value.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query; item[kSecValueData as String] = data
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw MusixmatchFailure.keychain }
        } else if status != errSecSuccess { throw MusixmatchFailure.keychain }
    }
    func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw MusixmatchFailure.keychain }
    }
}

enum MusixmatchFailure: Error, Equatable {
    case keychain, invalidKey, accessDenied, quota, unavailable, invalidResponse
    var message: String {
        switch self {
        case .keychain: return "Anahtar macOS Anahtar Zinciri’ne kaydedilemedi."
        case .invalidKey: return "Musixmatch anahtarı geçersiz."
        case .accessDenied: return "Anahtarın zamanlı söz erişimi yok veya bu kayıt için gösterim izni verilmiyor."
        case .quota: return "Musixmatch kullanım sınırına ulaşıldı; kaynak geçici olarak bekletiliyor."
        case .unavailable: return "Musixmatch bağlantısı şu anda tamamlanamadı."
        case .invalidResponse: return "Musixmatch geçerli bir zamanlı söz kaydı döndürmedi."
        }
    }
}

struct MusixmatchSyncedLyrics: Sendable {
    let id: Int
    let lrc: String
    let copyright: String
    let sourceURL: URL?
    let trackingURL: URL?
    let duration: Double
}

/// Official API only. Keys stay in Keychain; licensed lyrics are not persisted to disk.
@MainActor final class MusixmatchLyricsClient {
    private struct Envelope<Body: Decodable>: Decodable {
        struct Message: Decodable { let header: Header; let body: Body }
        let message: Message
    }
    private struct HeaderEnvelope: Decodable {
        struct Message: Decodable { let header: Header }
        let message: Message
    }
    private struct Header: Decodable { let status_code: Int }
    private struct SearchBody: Decodable {
        struct Item: Decodable { let track: CatalogTrack }
        let track_list: [Item]
    }
    private struct CatalogTrack: Decodable {
        let track_id: Int
        let track_name: String
        let artist_name: String
        let album_name: String?
        let track_length: Double
        let has_subtitles: Int?
        let restricted: Int?
        let track_share_url: String?
        let track_spotify_id: String?
    }
    private struct SubtitleBody: Decodable {
        struct Subtitle: Decodable {
            let subtitle_id: Int
            let subtitle_body: String
            let subtitle_length: Double
            let restricted: Int?
            let lyrics_copyright: String?
            let pixel_tracking_url: String?
            let region_restriction: Regions?
        }
        let subtitle: Subtitle
    }
    private struct Regions: Decodable { let allowed: [String]; let blocked: [String] }
    private let session: URLSession
    private let store: LyricsAPIKeyStore
    private let country: String
    private var key: String?
    private var blockedUntil = Date.distantPast
    private var lastRequest = Date.distantPast
    private let requestSpacing: Double
    private let redirects = NoLyricsRedirects()
    var configured: Bool { key != nil }

    init(session: URLSession? = nil, store: LyricsAPIKeyStore = MusixmatchKeychain(), country: String = Locale.current.region?.identifier ?? "", requestSpacing: Double = 0.35) {
        self.store = store; self.country = country.uppercased(); self.requestSpacing = requestSpacing
        key = store.read()
        if let session { self.session = session }
        else {
            let config = URLSessionConfiguration.ephemeral
            config.urlCache = nil; config.httpCookieStorage = nil; config.timeoutIntervalForRequest = 10; config.timeoutIntervalForResource = 15
            self.session = URLSession(configuration: config, delegate: redirects, delegateQueue: nil)
        }
    }
    func connect(key value: String) throws {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (8...512).contains(value.utf8.count), !value.contains(where: \.isWhitespace) else { throw MusixmatchFailure.invalidKey }
        try store.save(value); key = value; blockedUntil = .distantPast
    }
    func disconnect() throws { try store.remove(); key = nil; blockedUntil = .distantPast }

    func find(track: Track) async throws -> MusixmatchSyncedLyrics? {
        guard let key else { return nil }
        guard blockedUntil <= Date() else { throw MusixmatchFailure.quota }
        guard track.duration.isFinite, (1...3600).contains(track.duration) else { return nil }
        guard let data = try await request("track.search", query: [
            URLQueryItem(name: "q_track", value: track.title), URLQueryItem(name: "q_artist", value: track.artist),
            URLQueryItem(name: "f_has_subtitle", value: "1"), URLQueryItem(name: "page_size", value: "10"), URLQueryItem(name: "s_track_rating", value: "desc")
        ], key: key) else { return nil }
        let records = try decode(SearchBody.self, data: data).track_list.map(\.track).filter {
            $0.track_id > 0 && ($0.restricted ?? 0) == 0 && $0.has_subtitles == 1 &&
            (LyricsIdentityMatcher.matchesSong(track: track, title: $0.track_name, artist: $0.artist_name) || Self.matchesSpotifyID($0.track_spotify_id, track: track)) &&
            $0.track_length.isFinite && abs($0.track_length - track.duration) <= 2
        }.sorted { abs($0.track_length - track.duration) < abs($1.track_length - track.duration) }
        for record in records.prefix(3) {
            try Task.checkCancellation()
            let subtitleData = try await request("track.subtitle.get", query: [
                URLQueryItem(name: "track_id", value: String(record.track_id)), URLQueryItem(name: "subtitle_format", value: "lrc"),
                URLQueryItem(name: "f_subtitle_length", value: String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), track.duration)),
                URLQueryItem(name: "f_subtitle_length_max_deviation", value: "2")
            ], key: key)
            guard let subtitleData else { continue }
            let subtitle = try decode(SubtitleBody.self, data: subtitleData).subtitle
            guard (subtitle.restricted ?? 0) == 0, allowed(subtitle.region_restriction), subtitle.subtitle_length.isFinite,
                  abs(subtitle.subtitle_length - track.duration) <= 2 else { continue }
            let lines = LRCParser.parse(subtitle.subtitle_body)
            guard !lines.isEmpty, lines.allSatisfy({ $0.time <= track.duration + 2 }) else { continue }
            return MusixmatchSyncedLyrics(id: subtitle.subtitle_id, lrc: subtitle.subtitle_body,
                copyright: subtitle.lyrics_copyright ?? "", sourceURL: Self.musixmatchURL(record.track_share_url),
                trackingURL: Self.musixmatchURL(subtitle.pixel_tracking_url), duration: subtitle.subtitle_length)
        }
        return nil
    }
    func recordView(url: URL) async {
        guard Self.musixmatchURL(url.absoluteString) == url, url.host == "tracking.musixmatch.com" else { return }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        request.setValue("Tini/0.4.8", forHTTPHeaderField: "User-Agent")
        _ = try? await session.data(for: request)
    }
    private func allowed(_ regions: Regions?) -> Bool {
        guard let regions else { return true }
        if regions.blocked.contains(country) { return false }
        if regions.allowed.contains(country) { return true }
        return regions.allowed.contains("XW") && !regions.blocked.contains("XW")
    }
    private func request(_ method: String, query: [URLQueryItem], key: String) async throws -> Data? {
        let delay = requestSpacing - Date().timeIntervalSince(lastRequest)
        if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
        try Task.checkCancellation()
        var url = URLComponents(); url.scheme = "https"; url.host = "api.musixmatch.com"; url.path = "/ws/1.1/" + method
        url.queryItems = query + [URLQueryItem(name: "format", value: "json"), URLQueryItem(name: "apikey", value: key)]
        guard let endpoint = url.url else { throw MusixmatchFailure.invalidResponse }
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Tini/0.4.8", forHTTPHeaderField: "User-Agent")
        lastRequest = Date()
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse, response.url?.host == "api.musixmatch.com", data.count <= 2_000_000 else { throw MusixmatchFailure.invalidResponse }
        if response.statusCode == 429 || response.statusCode == 503 {
            blockedUntil = Date().addingTimeInterval(60); throw MusixmatchFailure.quota
        }
        guard response.statusCode == 200 else { throw MusixmatchFailure.unavailable }
        let header: HeaderEnvelope
        do { header = try JSONDecoder().decode(HeaderEnvelope.self, from: data) }
        catch { throw MusixmatchFailure.invalidResponse }
        switch header.message.header.status_code {
        case 200: return data
        case 404: return nil
        case 401: throw MusixmatchFailure.invalidKey
        case 403: throw MusixmatchFailure.accessDenied
        case 402, 429, 503: blockedUntil = Date().addingTimeInterval(60); throw MusixmatchFailure.quota
        default: throw MusixmatchFailure.unavailable
        }
    }
    private func decode<T: Decodable>(_ type: T.Type, data: Data?) throws -> T {
        guard let data else { throw MusixmatchFailure.invalidResponse }
        do { return try JSONDecoder().decode(Envelope<T>.self, from: data).message.body }
        catch { throw MusixmatchFailure.invalidResponse }
    }
    static func matchesSpotifyID(_ id: String?, track: Track) -> Bool {
        guard track.source == .spotify, let id, id.count == 22, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return false }
        return track.id == "spotify:track:" + id
    }
    static func musixmatchURL(_ value: String?) -> URL? {
        guard let value, var parts = URLComponents(string: value), let host = parts.host?.lowercased(),
              host == "musixmatch.com" || host.hasSuffix(".musixmatch.com"), parts.user == nil, parts.password == nil,
              parts.scheme == "https" || parts.scheme == "http" else { return nil }
        parts.scheme = "https"
        return parts.url
    }
}

private final class NoLyricsRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
