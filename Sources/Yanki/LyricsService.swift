import Foundation
import Combine
import CryptoKit
import YankiCore

enum LyricsLookupStatus: String {
    case disabled, idle, loading, ready, notFound, instrumental, unsynced, rateLimited, failed
    var label: String {
        switch self {
        case .disabled: return "Çevrimiçi söz arama kapalı"
        case .idle: return "Bir şarkının sözlerini ara"
        case .loading: return "Şarkı sözleri aranıyor…"
        case .ready: return "Zamanlanmış sözler hazır"
        case .notFound: return "Bu kayda uyan söz bulunamadı"
        case .instrumental: return "Kaynak bu kaydı enstrümantal olarak işaretliyor"
        case .unsynced: return "Senkron söz bulunamadı · metin hazır"
        case .rateLimited: return "Kaynak yeniden denemeden önce beklenmesini istiyor"
        case .failed: return "Şarkı sözü bağlantısı kurulamadı"
        }
    }
}

/// Online lyrics requests are opt-in. Constructing this object performs no request.
/// Call prepare(for:) on song changes, then fetch(track:) only when onlineEnabled.
@MainActor final class LyricsService: ObservableObject {
    @Published var onlineEnabled: Bool {
        didSet {
            defaults.set(onlineEnabled, forKey: "onlineLyricsEnabled")
            if !onlineEnabled { cancel(); status = .disabled }
        }
    }
    let unison: UnisonLyricsClient?
    let lrcmux: LrcmuxLyricsClient?
    @Published private(set) var lrcmuxSourceName: String?
    @Published private(set) var unisonCredit: UnisonLyricsCredit?
    @Published private(set) var unisonStatus = "Ücretsiz zamanlı söz kaynağı · anahtar gerekmez."
    private var hasAlternateSource: Bool { lrcmux != nil || unison != nil || musixmatch?.configured == true }
    let musixmatch: MusixmatchLyricsClient?
    @Published private(set) var musixmatchConfigured = false
    @Published private(set) var musixmatchStatus = "Bağlı değil · zamanlı söz erişimi olan API anahtarı gerekli."
    @Published private(set) var copyright = ""
    @Published private(set) var attributionID: Int?
    private var trackingURL: URL?
    private var currentTrack: Track?
    @Published private(set) var lines: [TimedLyric] = []
    private(set) var wordTimingRevision = ""
    @Published private(set) var wordLines: [WordTimedLine] = [] {
        didSet {
            guard oldValue != wordLines else { return }
            // Same line starts can conceal an entirely new set of word boundaries.
            var hash = SHA256()
            func append(_ text: String, _ start: Double, _ end: Double) {
                hash.update(data: Data(text.utf8))
                withUnsafeBytes(of: start.bitPattern.littleEndian) { hash.update(bufferPointer: $0) }
                withUnsafeBytes(of: end.bitPattern.littleEndian) { hash.update(bufferPointer: $0) }
            }
            for line in wordLines {
                append(line.text, line.start, line.end)
                for word in line.words { append(word.text, word.start, word.end) }
            }
            wordTimingRevision = hash.finalize().prefix(12).map { String(format: "%02x", $0) }.joined()
        }
    }
    @Published private(set) var plainLyrics = ""
    @Published private(set) var estimatedVersionLines: [TimedLyric] = []
    // Provisional structure of one nearby version, never persisted as consensus or source timing.
    private(set) var versionGuide: [TimedLyric] = []
    private var searchEstimate: [TimedLyric] = []
    @Published private(set) var status: LyricsLookupStatus = .idle
    @Published private(set) var error: String?
    @Published private(set) var warning: String?
    @Published private(set) var origin: String?
    @Published private(set) var originURL: URL?
    @Published private(set) var timingQuality = LyricsTimingQuality.unsynced
    /// User calibration affects only the display clock; provider timestamps remain untouched.
    @Published private(set) var timingAdjustment: Double = 0
    var canAdjustTiming: Bool {
        guard let currentTrack else { return false }
        return currentTrack.id != Track.demo.id && currentTrack.source != .automatic && currentTrack.duration > 0
    }
    var timingAdjustmentLabel: String {
        let milliseconds = Int((abs(timingAdjustment) * 1000).rounded())
        return milliseconds == 0 ? "Kaynak zamanı" : "\(milliseconds) ms \(timingAdjustment > 0 ? "önde" : "geride")"
    }
    @Published private(set) var trackID: String?
    var isLoading: Bool { status == .loading }

    private struct Record: Codable, Sendable {
        let id: Int
        let trackName: String
        let artistName: String
        let albumName: String?
        let duration: Double
        let instrumental: Bool
        let hasWordSync: Bool?
        let plainLyrics: String?
        let syncedLyrics: String?
        let lyricsfile: String?
    }
    private struct CachedRecord: Codable { let stored: Date; let record: Record; let albumChecked: Bool?; let estimate: [TimedLyric]? }
    private struct DecodedLyrics: Sendable { let parsed: ParsedWordLyrics?; let warning: String?; var estimate: [TimedLyric] = []; var guide: [TimedLyric] = [] }
    private struct ResolvedRecord { let record: Record; let decoded: DecodedLyrics; let stored: Date; let identity: LyricsTrackIdentity }
    private var resolvedCache: [String: ResolvedRecord] = [:]
    private enum FetchFailure: Error { case invalidResponse, status(Int), rateLimit(Date) }
    private let session: URLSession
    private let defaults: UserDefaults
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private var preparedIdentity: LyricsTrackIdentity?
    private var lastRequest = Date.distantPast
    private var retryUntil: Date {
        get { Date(timeIntervalSince1970: defaults.double(forKey: "lyricsRetryUntil")) }
        set { defaults.set(newValue.timeIntervalSince1970, forKey: "lyricsRetryUntil") }
    }
    private let cacheRoot: URL

    init(session: URLSession? = nil, cacheRoot: URL? = nil, defaults: UserDefaults = .standard, musixmatch: MusixmatchLyricsClient? = nil, unison: UnisonLyricsClient? = nil, lrcmux: LrcmuxLyricsClient? = nil) {
        self.defaults = defaults
        onlineEnabled = defaults.bool(forKey: "onlineLyricsEnabled")
        self.unison = unison
        self.lrcmux = lrcmux
        self.musixmatch = musixmatch
        musixmatchConfigured = musixmatch?.configured == true
        if musixmatch?.configured == true { musixmatchStatus = "Anahtar kayıtlı · zamanlı söz erişimi sorguda doğrulanır." }
        defaults.set(false, forKey: "estimatedLyricsFlowEnabled")
        if let session { self.session = session }
        else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 12; config.timeoutIntervalForResource = 20
            config.httpMaximumConnectionsPerHost = 1
            self.session = URLSession(configuration: config)
        }
        self.cacheRoot = cacheRoot ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Tini/Lyrics", isDirectory: true)
        if !onlineEnabled { status = .disabled }
    }
    deinit { task?.cancel() }

    /// Invalidates in-flight results without sending the new song anywhere.
    func prepare(for track: Track?) {
        currentTrack = track
        guard preparedIdentity != track?.lyricsIdentity else { return }
        cancel(); trackID = track?.id; preparedIdentity = track?.lyricsIdentity
        let saved = track.map { defaults.double(forKey: timingAdjustmentKey(for: $0)) } ?? 0
        timingAdjustment = saved.isFinite && abs(saved) <= 5 ? (saved * 10).rounded() / 10 : 0
        lines = []; wordLines = []; plainLyrics = ""; estimatedVersionLines = []; versionGuide = []; origin = nil; originURL = nil
        copyright = ""; attributionID = nil; trackingURL = nil; unisonCredit = nil; lrcmuxSourceName = nil
        error = nil; warning = nil; timingQuality = .unsynced
        unisonStatus = "Ücretsiz zamanlı söz kaynağı · anahtar gerekmez."
        status = onlineEnabled ? .idle : .disabled
    }
    func cancel() {
        generation = UUID(); task?.cancel(); task = nil
        if status == .loading { status = onlineEnabled ? .idle : .disabled }
    }

    func setTimingAdjustment(_ seconds: Double) {
        guard canAdjustTiming, let currentTrack, seconds.isFinite else { return }
        let value = (min(5, max(-5, seconds)) * 10).rounded() / 10
        let key = timingAdjustmentKey(for: currentTrack)
        if value == 0 { defaults.removeObject(forKey: key) }
        else { defaults.set(value, forKey: key) }
        timingAdjustment = value
    }
    private func timingAdjustmentKey(for track: Track) -> String {
        let signature = [track.source.rawValue, track.id, LyricsIdentityMatcher.normalized(track.title),
                         LyricsIdentityMatcher.normalized(track.artist), LyricsIdentityMatcher.normalized(track.album),
                         String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), track.duration)].joined(separator: "\n")
        return "lyricTimingAdjustment." + SHA256.hash(data: Data(signature.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Sends title, artist, album and duration to configured lyric sources after user opt-in.
    func fetch(track: Track, refresh: Bool = false) {
        prepare(for: track)
        cancel(); error = nil; warning = nil; searchEstimate = []
        guard onlineEnabled else { status = .disabled; return }
        guard track.id != Track.demo.id, track.source != .automatic,
              !track.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !track.artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              track.duration.isFinite, (1...3600).contains(track.duration) else {
            status = .notFound; error = "Söz aramak için gerçek şarkının adı, sanatçısı ve süresi gerekli."; return
        }
        let token = generation, key = Self.cacheKey(for: track)
        // A revisit must not spend another run-loop turn waiting on the network.
        if !refresh, let cached = resolvedCache[key], cached.identity == track.lyricsIdentity, Date().timeIntervalSince(cached.stored) < 30 * 86_400 {
            publish(cached.record, decoded: cached.decoded, track: track, fromCache: true)
            if cached.decoded.parsed != nil || !hasAlternateSource { return }
        }
        let disk = refresh ? nil : readCache(key: key)
        let cached = disk.flatMap { entry -> Record? in
            let record = entry.record
            return Self.matches(record, track: track) || Self.hasMatchingText(record, track: track) ? record : nil
        }
        // Keep offline timing available while upgrading older cross-album choices once.
        let recheck = disk?.albumChecked != true && cached.map {
            Self.needsAlbumCheck($0, track: track) && Self.matches($0, track: track)
        } == true
        if let cached, !recheck, Self.matches(cached, track: track), cached.lyricsfile?.isEmpty != false {
            let decoded = Self.decode(cached, track: track)
            remember(cached, decoded: decoded, key: key, track: track)
            publish(cached, decoded: decoded, track: track, fromCache: true)
            if decoded.parsed != nil || !hasAlternateSource { return }
        }
        if let cached, !Self.text(cached).isEmpty {
            // On a cold start, display cached LRC/text before decoding optional detailed word timings.
            let matched = Self.matches(cached, track: track)
            let lrc = matched ? LRCParser.parse(cached.syncedLyrics ?? "") : []
            let parsed = lrc.isEmpty ? nil : WordLyricTiming.linesOnly(lrc, duration: cached.duration)
            publish(cached, decoded: DecodedLyrics(parsed: parsed, warning: matched ? nil : Self.durationMismatchWarning), track: track, fromCache: true)
        } else { status = .loading }
        task = Task { [weak self] in
            guard let self else { return }
            do {
                // A configured licensed source is tried before un-timed fallback records.
                if let musixmatch, musixmatch.configured {
                    do {
                        if let found = try await musixmatch.find(track: track) {
                            guard generation == token, !Task.isCancelled, trackID == track.id else { return }
                            publish(found, track: track)
                            musixmatchStatus = "Bağlı · bu şarkının kaynak zamanları yüklendi."
                            return
                        }
                        guard generation == token, !Task.isCancelled else { return }
                        musixmatchStatus = "Bu sürüme uyan zamanlı kayıt yok; LRCLIB kontrol ediliyor."
                    } catch is CancellationError { return }
                    catch {
                        guard generation == token, !Task.isCancelled else { return }
                        musixmatchStatus = (error as? MusixmatchFailure)?.message ?? MusixmatchFailure.unavailable.message
                    }
                }
                let record: Record
                if let cached {
                    record = cached
                } else {
                    guard retryUntil <= Date() else { throw FetchFailure.rateLimit(retryUntil) }
                    guard let found = try await find(track: track, onPartial: { [weak self] record in
                        guard let self, generation == token, !Task.isCancelled, trackID == track.id else { return }
                        // Useful text is visible while an exact timed version is still being checked.
                        publish(record, decoded: DecodedLyrics(parsed: nil, warning: Self.matches(record, track: track) ? nil : Self.durationMismatchWarning), track: track, fromCache: false)
                        writeCache(record, key: key)
                    }) else {
                        guard generation == token, !Task.isCancelled else { return }
                        if await lookupAlternateSources(track: track, token: token, refresh: refresh) { return }
                        guard generation == token, !Task.isCancelled else { return }
                        status = .notFound; return
                    }
                    record = found
                    writeCache(record, key: key)
                }
                try Task.checkCancellation()
                let saved = disk?.estimate ?? searchEstimate
                let root = cacheRoot
                let decoded = await Task.detached(priority: .userInitiated) {
                    var result = Self.decode(record, track: track)
                    if result.parsed == nil, !record.instrumental, track.source == .spotify {
                        let plain = Self.text(record)
                        if Self.validEstimate(saved, plain: plain, duration: track.duration) {
                            result.estimate = saved
                        } else if !Self.matches(record, track: track) {
                            let neighbors = Self.nearbyVersions(track: track, root: root)
                            result.estimate = Self.sharedEstimate(neighbors, track: track, plain: plain)
                        }
                    }
                    return result
                }.value
                guard generation == token, !Task.isCancelled, trackID == track.id else { return }
                if !decoded.estimate.isEmpty, disk?.estimate == nil {
                    writeCache(record, key: key, estimate: decoded.estimate)
                }
                remember(record, decoded: decoded, key: key, track: track)
                publish(record, decoded: decoded, track: track, fromCache: cached != nil)
                if recheck, decoded.parsed != nil, retryUntil <= Date() {
                    // A failed refresh must never replace usable words with an error or plain text.
                    do {
                        guard let best = try await find(track: track, fallback: record, onPartial: { _ in }),
                              generation == token, !Task.isCancelled, trackID == track.id else { return }
                        let upgrade = await Task.detached(priority: .userInitiated) { Self.decode(best, track: track) }.value
                        guard generation == token, !Task.isCancelled, trackID == track.id, upgrade.parsed != nil else { return }
                        writeCache(best, key: key)
                        if best.id != record.id || upgrade.parsed?.wordLines != decoded.parsed?.wordLines {
                            remember(best, decoded: upgrade, key: key, track: track)
                            publish(best, decoded: upgrade, track: track, fromCache: false)
                        }
                    } catch FetchFailure.rateLimit(let until) { retryUntil = until }
                    catch { return }
                }
                if decoded.parsed == nil, !record.instrumental { _ = await lookupAlternateSources(track: track, token: token, refresh: refresh) }
            } catch is CancellationError {
                // A cancelled request never replaces the next song's state.
            } catch {
                guard generation == token, !Task.isCancelled else { return }
                if case FetchFailure.rateLimit(let until) = error { retryUntil = until }
                if await lookupAlternateSources(track: track, token: token, refresh: refresh) { return }
                guard generation == token, !Task.isCancelled else { return }
                // A failed timed upgrade must not hide text already found for this song.
                if !plainLyrics.isEmpty || !lines.isEmpty {
                    warning = [warning, "Zamanlı sürüm kontrolü tamamlanamadı; bulunan sözler gösteriliyor."].compactMap { $0 }.joined(separator: " ")
                    return
                }
                switch error {
                case FetchFailure.rateLimit(let until):
                    status = .rateLimited
                    self.error = "Yaklaşık \(max(1, Int(ceil(until.timeIntervalSinceNow)))) saniye sonra tekrar deneyebilirsin."
                case FetchFailure.status(let code):
                    status = .failed; self.error = "Söz kaynağı yanıt vermedi (HTTP \(code))."
                case FetchFailure.invalidResponse:
                    status = .failed; self.error = "Söz kaynağından beklenmeyen bir yanıt geldi."
                default:
                    status = .failed; self.error = "İnternet bağlantısını kontrol edip yeniden dene."
                }
            }
        }
    }

    private func lookupAlternateSources(track: Track, token: UUID, refresh: Bool) async -> Bool {
        if let lrcmux, onlineEnabled, generation == token, !Task.isCancelled {
            do {
                if let found = try await lrcmux.find(track: track, refresh: refresh) {
                    guard onlineEnabled, generation == token, !Task.isCancelled, trackID == track.id else { return false }
                    origin = "LRCMux · \(found.sourceName)"; originURL = found.sourceURL
                    lrcmuxSourceName = found.sourceName; unisonCredit = nil
                    copyright = ""; attributionID = nil; trackingURL = nil
                    plainLyrics = ""; error = nil; warning = nil
                    lines = found.parsed.lines; wordLines = found.parsed.wordLines
                    timingQuality = found.parsed.timingQuality; status = .ready
                    return true
                }
            } catch is CancellationError { return false }
            catch { /* An unavailable fallback must not hide primary lyrics or block Unison. */ }
        }
        guard onlineEnabled, generation == token, !Task.isCancelled else { return false }
        return await lookupUnison(track: track, token: token, refresh: refresh)
    }
    private func lookupUnison(track: Track, token: UUID, refresh: Bool) async -> Bool {
        guard let unison, onlineEnabled, generation == token, !Task.isCancelled else { return false }
        unisonStatus = "Bu şarkının kaynak zamanları Unison’da aranıyor…"
        do {
            let found = try await unison.find(track: track, refresh: refresh)
            guard generation == token, !Task.isCancelled, trackID == track.id else { return false }
            guard let found else { unisonStatus = "Unison’da bu sürüme uyan zamanlı kayıt bulunamadı."; return false }
            origin = "Unison #\(found.id)"; originURL = found.credit.sourceURL
            copyright = ""; attributionID = nil; trackingURL = nil; unisonCredit = found.credit; lrcmuxSourceName = nil
            plainLyrics = ""; error = nil; warning = nil
            lines = found.parsed.lines; wordLines = found.parsed.wordLines; timingQuality = found.parsed.timingQuality
            status = .ready; unisonStatus = "Unison’dan kaynak zamanları yüklendi."
            return true
        } catch is CancellationError { return false }
        catch UnisonLookupFailure.rateLimited {
            guard generation == token, !Task.isCancelled else { return false }
            unisonStatus = "Unison bir süre beklenmesini istiyor; bulunan diğer sözler korunuyor."
            return false
        } catch {
            guard generation == token, !Task.isCancelled else { return false }
            unisonStatus = "Unison’a şu anda ulaşılamadı; bulunan diğer sözler korunuyor."
            return false
        }
    }

    private func publish(_ record: Record, decoded: DecodedLyrics, track: Track, fromCache: Bool) {
        origin = fromCache ? "Yerel önbellek · LRCLIB #\(record.id)" : "LRCLIB #\(record.id)"
        originURL = URL(string: "https://lrclib.net/api/get/\(record.id)")
        let durationWarning = Self.matches(record, track: track) && abs(record.duration - track.duration) > 2
            ? "Kaynak ile çalıcı arasında küçük bir süre farkı var; söz zamanları kaynaktan korunuyor." : nil
        warning = [decoded.warning, durationWarning].compactMap { $0 }.joined(separator: " ")
        if warning?.isEmpty == true { warning = nil }
        versionGuide = decoded.estimate.isEmpty ? decoded.guide : []
        estimatedVersionLines = decoded.estimate
        plainLyrics = Self.text(record)
        let parsed = decoded.parsed
        lines = parsed?.lines ?? []; wordLines = parsed?.wordLines ?? []
        timingQuality = parsed?.timingQuality ?? .unsynced
        copyright = ""; attributionID = nil; trackingURL = nil; unisonCredit = nil; lrcmuxSourceName = nil
        status = record.instrumental ? .instrumental : !lines.isEmpty ? .ready : !plainLyrics.isEmpty ? .unsynced : .notFound
    }
    private func publish(_ result: MusixmatchSyncedLyrics, track: Track) {
        let parsed = WordLyricTiming.linesOnly(LRCParser.parse(result.lrc), duration: track.duration)
        origin = "Musixmatch #\(result.id)"; originURL = result.sourceURL
        copyright = result.copyright; attributionID = result.id; trackingURL = result.trackingURL
        unisonCredit = nil; lrcmuxSourceName = nil
        plainLyrics = ""; warning = nil; error = nil
        lines = parsed.lines; wordLines = parsed.wordLines; timingQuality = .lineOnly; status = .ready
    }
    func connectMusixmatch(key: String) {
        guard let musixmatch else { return }
        do {
            try musixmatch.connect(key: key); musixmatchConfigured = true
            musixmatchStatus = onlineEnabled ? "Anahtar kaydedildi; zamanlı söz erişimi kontrol ediliyor." : "Anahtar kaydedildi; arama için çevrimiçi sözleri aç."
            resolvedCache.removeAll()
            if let currentTrack, onlineEnabled { fetch(track: currentTrack, refresh: true) }
        } catch { musixmatchStatus = (error as? MusixmatchFailure)?.message ?? MusixmatchFailure.keychain.message }
    }
    func disconnectMusixmatch() {
        guard let musixmatch else { return }
        do {
            try musixmatch.disconnect(); musixmatchConfigured = false
            cancel()
            if attributionID != nil {
                lines = []; wordLines = []; plainLyrics = ""; copyright = ""
                attributionID = nil; trackingURL = nil; origin = nil; originURL = nil; timingQuality = .unsynced
            }
            musixmatchStatus = "Bağlı değil · zamanlı söz erişimi olan API anahtarı gerekli."
            if let currentTrack, onlineEnabled { fetch(track: currentTrack, refresh: true) }
        } catch { musixmatchStatus = MusixmatchFailure.keychain.message }
    }
    func recordLyricsView() async {
        guard let url = trackingURL, let musixmatch else { return }
        await musixmatch.recordView(url: url)
    }

    private func remember(_ record: Record, decoded: DecodedLyrics, key: String, track: Track) {
        if resolvedCache.count >= 32, let oldest = resolvedCache.min(by: { $0.value.stored < $1.value.stored })?.key {
            resolvedCache.removeValue(forKey: oldest)
        }
        resolvedCache[key] = ResolvedRecord(record: record, decoded: decoded, stored: Date(), identity: track.lyricsIdentity)
    }
    private nonisolated static let durationMismatchWarning = "Kaydın süresi farklı. Satır geçişleri tahminidir."
    private nonisolated static func decode(_ record: Record, track: Track) -> DecodedLyrics {
        if matches(record, track: track) { return decode(record) }
        var result = DecodedLyrics(parsed: nil, warning: durationMismatchWarning)
        // DJ transitions can trim the outro. Keep the gaps between verses rather
        // than redistributing every line by syllable count. Never import word times.
        guard hasMatchingText(record, track: track), !needsAlbumCheck(record, track: track),
              abs(record.duration - track.duration) <= min(54, track.duration * 0.20),
              let source = decode(record).parsed?.lines,
              validEstimate(source, plain: text(record), duration: record.duration),
              let last = source.last, last.time > 0, track.duration >= 20 else { return result }
        let cut = record.duration - track.duration
        if abs(cut) > min(18, track.duration * 0.10) {
            // A short vocal passage surrounded by long instrumentals must not
            // expand to fill an entire mix. Split unknown edge trims evenly.
            guard cut > 0, let first = source.first, first.time > cut,
                  record.duration - last.time > cut, last.time - first.time < track.duration * 0.5
            else { return result }
            result.guide = source.map { TimedLyric(time: $0.time - cut / 2, text: $0.text) }
            return result
        }
        let scale = min(1, (track.duration - 1.5) / last.time)
        result.guide = source.map { TimedLyric(time: $0.time * scale, text: $0.text) }
        return result
    }
    private nonisolated static func needsAlbumCheck(_ record: Record, track: Track) -> Bool {
        let album = LyricsIdentityMatcher.normalized(track.album)
        return !album.isEmpty && album != LyricsIdentityMatcher.normalized(record.albumName ?? "")
    }
    private func find(track: Track, fallback: Record? = nil, onPartial: (Record) -> Void) async throws -> Record? {
        let signature = [URLQueryItem(name: "track_name", value: track.title), URLQueryItem(name: "artist_name", value: track.artist), URLQueryItem(name: "album_name", value: track.album), URLQueryItem(name: "duration", value: String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), track.duration))]
        var candidate: Record? = fallback
        var searchFailure: Error?
        // Search commonly finds usable nearby recordings in one request; an exact signature often returns 404.
        do {
            let (data, code) = try await request(path: "/api/search", query: Array(signature.prefix(2)))
            guard code == 200 else { throw FetchFailure.status(code) }
            let records = try JSONDecoder().decode([Record].self, from: data)
            let selection = await Task.detached(priority: .userInitiated) { () -> (Record?, [TimedLyric]) in
                let best = Self.bestRecord(records + [fallback].compactMap { $0 }, track: track)
                guard track.source == .spotify, let best, !Self.matches(best, track: track) else { return (best, []) }
                return (best, Self.sharedEstimate(records, track: track, plain: Self.text(best)))
            }.value
            try Task.checkCancellation()
            candidate = selection.0
            searchEstimate = selection.1
            if let candidate {
                if Self.matches(candidate, track: track), Self.hasTimedLyrics(candidate) || candidate.instrumental {
                    if !Self.needsAlbumCheck(candidate, track: track) { return candidate }
                } else { onPartial(candidate) }
            }
        } catch is CancellationError { throw CancellationError() }
        catch FetchFailure.rateLimit(let until) { throw FetchFailure.rateLimit(until) }
        catch { searchFailure = error }
        do {
            let (data, code) = try await request(path: "/api/get", query: signature)
            if code == 200 {
                let exact = try JSONDecoder().decode(Record.self, from: data)
                let options = [exact] + [candidate].compactMap { $0 }
                return await Task.detached(priority: .userInitiated) { Self.bestRecord(options, track: track) }.value
            }
            guard code == 404 else { throw FetchFailure.status(code) }
            if let searchFailure, candidate == nil || fallback != nil { throw searchFailure }
            return candidate
        } catch is CancellationError { throw CancellationError() }
        catch {
            // Keep a usable search result if the album endpoint is temporarily unavailable.
            guard fallback == nil, let candidate, Self.matches(candidate, track: track),
                  Self.hasTimedLyrics(candidate) else { throw error }
            if case FetchFailure.rateLimit(let until) = error { retryUntil = until }
            return candidate
        }
    }
    private nonisolated static func bestRecord(_ records: [Record], track: Track) -> Record? {
        records.filter { matches($0, track: track) || hasMatchingText($0, track: track) }.map { record in
            (record: record, matched: matches(record, track: track), timed: hasTimedLyrics(record),
             otherAlbum: needsAlbumCheck(record, track: track), delta: abs(record.duration - track.duration))
        }.sorted {
            if $0.matched != $1.matched { return $0.matched }
            if $0.timed != $1.timed { return $0.timed }
            if $0.otherAlbum != $1.otherAlbum { return !$0.otherAlbum }
            if ($0.delta <= 1) != ($1.delta <= 1) { return $0.delta <= 1 }
            if ($0.record.hasWordSync ?? false) != ($1.record.hasWordSync ?? false) { return $0.record.hasWordSync == true }
            return $0.delta < $1.delta
        }.first?.record
    }
    private func request(path: String, query: [URLQueryItem]) async throws -> (Data, Int) {
        let wait = 0.35 - Date().timeIntervalSince(lastRequest)
        if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        try Task.checkCancellation()
        var url = URLComponents(); url.scheme = "https"; url.host = "lrclib.net"; url.path = path; url.queryItems = query
        guard let endpoint = url.url else { throw FetchFailure.invalidResponse }
        var request = URLRequest(url: endpoint); request.timeoutInterval = 12
        request.setValue("Tini/0.4.14 (local macOS client; https://lrclib.net/docs)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        lastRequest = Date()
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse else { throw FetchFailure.invalidResponse }
        if response.statusCode == 429 || response.statusCode == 503 {
            let base = Self.retryDate(response.value(forHTTPHeaderField: "Retry-After"))
            let delay = max(1, base.timeIntervalSinceNow)
            throw FetchFailure.rateLimit(base.addingTimeInterval(Double.random(in: 0...(delay * 0.2))))
        }
        guard data.count <= 2_000_000 else { throw FetchFailure.invalidResponse }
        if response.statusCode == 200 {
            guard (response.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased().contains("json") else { throw FetchFailure.invalidResponse }
        }
        return (data, response.statusCode)
    }
    private nonisolated static func matches(_ record: Record, track: Track) -> Bool {
        LyricsIdentityMatcher.matches(track: track, title: record.trackName, artist: record.artistName, duration: record.duration, album: record.albumName)
    }
    private nonisolated static func hasTimedLyrics(_ record: Record) -> Bool {
        !(decode(record).parsed?.lines.isEmpty ?? true)
    }
    private nonisolated static func text(_ record: Record) -> String {
        let plain = record.plainLyrics?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !plain.isEmpty { return plain }
        return LRCParser.parse(record.syncedLyrics ?? "").map(\.text).joined(separator: "\n")
    }
    private nonisolated static func hasMatchingText(_ record: Record, track: Track) -> Bool {
        !record.instrumental && LyricsIdentityMatcher.matchesSong(track: track, title: record.trackName, artist: record.artistName) && !text(record).isEmpty
    }
    private nonisolated static func decode(_ record: Record) -> DecodedLyrics {
        if record.instrumental { return DecodedLyrics(parsed: nil, warning: nil) }
        var warning: String?
        if let yaml = record.lyricsfile, !yaml.isEmpty {
            do {
                let parsed = try LyricsfileParser.parse(yaml, duration: record.duration)
                if !parsed.lines.isEmpty { return DecodedLyrics(parsed: parsed, warning: nil) }
            } catch {
                warning = "Kaynağın ayrıntılı zamanları okunamadı; varsa LRC satır zamanları kullanıldı."
            }
        }
        if let lrc = record.syncedLyrics {
            let lines = LRCParser.parse(lrc)
            if !lines.isEmpty { return DecodedLyrics(parsed: WordLyricTiming.linesOnly(lines, duration: record.duration), warning: warning) }
        }
        return DecodedLyrics(parsed: nil, warning: warning)
    }
    private static func retryDate(_ value: String?) -> Date {
        if let value, let seconds = Double(value), seconds.isFinite { return Date().addingTimeInterval(max(1, min(seconds, 86_400))) }
        if let value {
            let format = DateFormatter(); format.locale = Locale(identifier: "en_US_POSIX"); format.timeZone = TimeZone(secondsFromGMT: 0); format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            if let date = format.date(from: value) { return max(Date().addingTimeInterval(1), date) }
        }
        return Date().addingTimeInterval(60)
    }
    // Some shortened Spotify plays keep the vocal portion but trim the outro.
    // Use agreement between versions as a *line estimate* only. Never stretch words.
    private nonisolated static func validEstimate(_ lines: [TimedLyric], plain: String, duration: Double) -> Bool {
        guard lines.count >= 8, let last = lines.last, last.time < duration,
              lines.allSatisfy({ $0.time.isFinite && $0.time >= 0 }),
              zip(lines, lines.dropFirst()).allSatisfy({ $0.time < $1.time }) else { return false }
        return LyricsIdentityMatcher.normalized(lines.map(\.text).joined(separator: " ")) == LyricsIdentityMatcher.normalized(plain)
    }

    private nonisolated static func sharedEstimate(_ records: [Record], track: Track, plain: String) -> [TimedLyric] {
        var seen = Set<Int>()
        var choices: [[TimedLyric]] = []
        let candidates = records.filter {
            !$0.instrumental && $0.duration > track.duration && $0.duration - track.duration <= min(32, track.duration * 0.2)
            && LyricsIdentityMatcher.matchesSong(track: track, title: $0.trackName, artist: $0.artistName)
        }.sorted { $0.duration < $1.duration }
        for record in candidates where seen.insert(record.id).inserted {
            guard let lines = decode(record).parsed?.lines, validEstimate(lines, plain: plain, duration: track.duration) else { continue }
            for reference in choices where reference.count == lines.count {
                let pairs = zip(reference, lines)
                guard pairs.allSatisfy({ $0.text == $1.text }),
                      pairs.filter({ abs($0.time - $1.time) <= 1 }).count * 5 >= lines.count * 4 else { continue }
                return pairs.map { TimedLyric(time: ($0.time + $1.time) * 0.5, text: $0.text) }
            }
            choices.append(lines)
            if choices.count == 6 { break }
        }
        return []
    }

    // Probe only the matching title/artist/album keys off the main thread.
    private nonisolated static func nearbyVersions(track: Track, root: URL) -> [Record] {
        guard (20...3600).contains(track.duration) else { return [] }
        var query = track
        var result: [Record] = []
        for delta in 1...Int(min(32, ceil(track.duration * 0.2))) {
            query.duration = track.duration.rounded() + Double(delta)
            let file = root.appendingPathComponent(cacheKey(for: query) + ".json")
            guard let data = try? Data(contentsOf: file, options: .mappedIfSafe), data.count <= 2_000_000,
                  let entry = try? JSONDecoder().decode(CachedRecord.self, from: data),
                  (0..<(30 * 86_400)).contains(Date().timeIntervalSince(entry.stored)) else { continue }
            result.append(entry.record)
        }
        return result
    }
    private nonisolated static func cacheKey(for track: Track) -> String {
        let signature = [LyricsIdentityMatcher.normalized(track.title), LyricsIdentityMatcher.normalized(track.artist), LyricsIdentityMatcher.normalized(track.album), String(Int(track.duration.rounded()))].joined(separator: "\n")
        return SHA256.hash(data: Data(signature.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private func readCache(key: String) -> CachedRecord? {
        let file = cacheRoot.appendingPathComponent(key + ".json")
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 2_000_000,
              let data = try? Data(contentsOf: file), let cached = try? JSONDecoder().decode(CachedRecord.self, from: data),
              Date().timeIntervalSince(cached.stored) >= 0, Date().timeIntervalSince(cached.stored) < 30 * 86_400 else { return nil }
        return cached
    }
    private func writeCache(_ record: Record, key: String, estimate: [TimedLyric]? = nil) {
        guard let data = try? JSONEncoder().encode(CachedRecord(stored: Date(), record: record, albumChecked: true, estimate: estimate)), data.count <= 2_000_000 else { return }
        try? FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
        try? data.write(to: cacheRoot.appendingPathComponent(key + ".json"), options: .atomic)
    }
}
