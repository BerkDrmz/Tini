import AppKit
import Combine
import CoreImage
import SwiftUI
import YankiCore
import UniformTypeIdentifiers

enum AppLog {
    static func write(_ message: String) {
        NSLog("[Tini] %@", message)
        FileHandle.standardError.write(Data("[Tini] \(message)\n".utf8))
    }
}

enum GlassStyle: Int, CaseIterable { case liquid, frosted, dark
    var title: String { ["Sıvı", "Buzlu", "Koyu"][rawValue] }
    var detail: String { ["Şeffaf, kenarlarda kırılan", "Duvar kâğıdı bulanık, açık", "Duvar kâğıdı bulanık, koyu"][rawValue] }
}
enum GlowStyle: Int, CaseIterable { case rim, edges, corners, sides
    var title: String { ["Çizgi", "Kenarlar", "Köşeler", "Yanlar"][rawValue] }
    var detail: String { ["Ekranın çevresinde dolaşan ışık çizgisi", "Her kenar boyunca ışık", "Dört köşeden yayılan ışık", "İki yanda yumuşak çizgiler"][rawValue] }
}
enum DesktopStyle: Int, CaseIterable { case turntable, sleeve, aura, lyrics
    var title: String { ["Pikap", "Kılıf", "Aura", "Sözler"][rawValue] }
    var symbol: String { ["opticaldisc", "square.on.square", "sparkles", "textformat.size"][rawValue] }
}
enum LyricStyle: Int, CaseIterable { case lines, bigWords, lens, stars, terminal
    var title: String { ["Satırlar", "Büyük Sözler", "Mercek", "Yıldızlar", "Terminal"][rawValue] }
    var symbol: String { ["text.alignleft", "textformat.size", "camera.aperture", "sparkles", "terminal.fill"][rawValue] }
}
enum LyricBackground: Int, CaseIterable { case black, white, cover, aura, cinematic
    var title: String { ["Siyah", "Beyaz", "Kapak", "Aura", "Canlı Kapak"][rawValue] }
    var detail: String { ["Düz siyah", "Düz beyaz", "Albüm kapağı, bulanık", "Albümün renklerinde ışık", "Net albüm görseli üzerinde yavaşça dolaşan yumuşak odak"][rawValue] }
}
enum VinylFinish: Int, CaseIterable {
    case classic, album, custom
    var title: String { ["Klasik Siyah", "Albümden", "Özel Renk"][rawValue] }
}
extension RecordPresentation {
    var title: String { ["Plak", "Kılıf", "Pikap"][rawValue] }
    var symbol: String { ["opticaldisc", "square.on.square", "hifispeaker"][rawValue] }
}

@MainActor final class AppModel: ObservableObject {
    // MARK: Çalan şarkı
    @Published private(set) var track: Track? { didSet { readPosition = track?.position ?? 0; cachedWordKey = nil } }
    /// Çalıcıdan son okunan konum. Yalnızca konumu değişen okumalar `track`'i yeniden yayınlamaz
    /// (bütün paneller baştan hesaplanırdı); konum `position(at:)` ile bu değerden ileri sayılır.
    private var readPosition: Double = 0
    @Published private(set) var artwork: NSImage?
    @Published private(set) var artworkMissing = false
    /// Kapak yüklendiğinde bir kez üretilen bulanık arka plan; sahneler bunu yeniden bulanıklaştırmaz.
    @Published private(set) var backdrop: NSImage?
    /// The sharp counterpart of backdrop, retained only as an ambient surface during transitions.
    @Published private(set) var ambientArtwork: NSImage?
    @Published private(set) var palette: [NSColor] = []
    @Published var musicError: String?
    @Published var connected = UserDefaults.standard.object(forKey: "musicConnected") as? Bool ?? false
    @Published var source = MusicSource(rawValue: UserDefaults.standard.string(forKey: "musicSource") ?? "automatic") ?? .automatic {
        didSet { UserDefaults.standard.set(source.rawValue, forKey: "musicSource"); if oldValue != source { setTrack(nil); poll() } }
    }
    @Published private(set) var playerRunning = false
    @Published private(set) var offline = false

    // MARK: Görünüm
    @Published var sceneMode = SceneMode.record
    @Published var locked = false
    @Published var conflictingApp = false
    @Published var lockStatus = "Kilit ekranı bekleniyor"
    @Published var lockVisible = false

    @Published var lockEnabled = Defaults.bool("lockEnabled", true) { didSet { Defaults.set(lockEnabled, "lockEnabled") } }
    @Published var keepAwakeWhilePlaying = Defaults.bool("keepAwakeWhilePlaying", true) { didSet { Defaults.set(keepAwakeWhilePlaying, "keepAwakeWhilePlaying") } }
    @Published var lockShowsRecord = Defaults.bool("lockShowsRecord", true) { didSet { Defaults.set(lockShowsRecord, "lockShowsRecord") } }
    @Published var recordPresentation = RecordPresentation(rawValue: Defaults.int("recordPresentation", 0)) ?? .vinyl { didSet { Defaults.set(recordPresentation.rawValue, "recordPresentation") } }
    @Published var recordSize = min(1.6, max(0.75, Defaults.double("recordSize", 1))) { didSet { Defaults.set(recordSize, "recordSize") } }
    @Published var glass = GlassStyle(rawValue: Defaults.int("glassStyle", 0)) ?? .liquid { didSet { Defaults.set(glass.rawValue, "glassStyle") } }
    @Published var lockSound = Defaults.bool("lockSound", false) { didSet { Defaults.set(lockSound, "lockSound") } }
    @Published var unlockSound = Defaults.bool("unlockSound", false) { didSet { Defaults.set(unlockSound, "unlockSound") } }
    @Published var vinylFinish = VinylFinish(rawValue: Defaults.int("vinylFinish", 0)) ?? .classic { didSet { Defaults.set(vinylFinish.rawValue, "vinylFinish") } }
    @Published var vinylLabelSize = min(0.48, max(0.22, Defaults.double("vinylLabelSize", 0.34))) { didSet { Defaults.set(vinylLabelSize, "vinylLabelSize") } }
    @Published var vinylGrooves = Defaults.bool("vinylGrooves", true) { didSet { Defaults.set(vinylGrooves, "vinylGrooves") } }
    @Published var vinylPeriod = min(8, max(PlatterSpeed.rpm78.period, Defaults.double("vinylPeriod", 1.8))) { didSet { Defaults.set(vinylPeriod, "vinylPeriod") } }
    @Published var vinylHue = min(1, max(0, Defaults.double("vinylHue", 0.62))) { didSet { Defaults.set(vinylHue, "vinylHue") } }

    @Published var glowEnabled = Defaults.bool("glowEnabled", true) { didSet { Defaults.set(glowEnabled, "glowEnabled"); updatePulseProfile() } }
    @Published var glowStyle = GlowStyle(rawValue: Defaults.int("glowKind", 0)) ?? .rim { didSet { Defaults.set(glowStyle.rawValue, "glowKind") } }
    @Published var glowThickness = Defaults.double("glowThickness", 0.35) { didSet { Defaults.set(glowThickness, "glowThickness") } }
    @Published var glowBrightness = Defaults.double("glowBrightness", 0.6) { didSet { Defaults.set(glowBrightness, "glowBrightness") } }
    @Published var glowMotion = GlowMotion(rawValue: Defaults.int("glowMotion", 0)) ?? .pulse { didSet { Defaults.set(glowMotion.rawValue, "glowMotion"); updatePulseProfile() } }
    @Published var glowFromAlbum = Defaults.bool("autoPalette", true) { didSet { Defaults.set(glowFromAlbum, "autoPalette") } }
    @Published var accent = AppModel.savedAccent() {
        didSet {
            if let rgb = accent.usingColorSpace(.sRGB) {
                UserDefaults.standard.set([Double(rgb.redComponent), Double(rgb.greenComponent), Double(rgb.blueComponent)], forKey: "accentColor")
            }
        }
    }

    @Published var desktopEnabled = Defaults.bool("desktopEnabled", false) { didSet { Defaults.set(desktopEnabled, "desktopEnabled") } }
    @Published var desktopStyle = DesktopStyle(rawValue: Defaults.int("deskKind", 0)) ?? .turntable { didSet { Defaults.set(desktopStyle.rawValue, "deskKind") } }
    @Published var miniEnabled = Defaults.bool("miniEnabled", false) { didSet { Defaults.set(miniEnabled, "miniEnabled") } }
    /// Kapalıyken Tını Dock'ta ve ⌘Tab listesinde görünmez; menü çubuğundaki simgeden açılır.
    @Published var showInDock = Defaults.bool(DockPresence.key, true) { didSet { Defaults.set(showInDock, DockPresence.key) } }

    @Published var lyricStyle = LyricStyle(rawValue: Defaults.int("lyricKind", 0)) ?? .lines { didSet { Defaults.set(lyricStyle.rawValue, "lyricKind") } }
    @Published var lyricBackground = LyricBackground(rawValue: Defaults.int("lyricBackground", 2)) ?? .cover { didSet { Defaults.set(lyricBackground.rawValue, "lyricBackground") } }
    @Published var lyricColor = Defaults.int("lyricColor", 1) { didSet { Defaults.set(lyricColor, "lyricColor") } }
    @Published var lyricScatter = Defaults.double("lyricScatter", 0.35) { didSet { Defaults.set(lyricScatter, "lyricScatter") } }
    @Published var lyricTilt = Defaults.double("lyricTilt", 0.25) { didSet { Defaults.set(lyricTilt, "lyricTilt") } }
    @Published var lyricPictures = Defaults.bool("lyricPictures", true) { didSet { Defaults.set(lyricPictures, "lyricPictures") } }
    @Published var lyricCoverInside = Defaults.bool("lyricCoverInside", false) { didSet { Defaults.set(lyricCoverInside, "lyricCoverInside") } }
    @Published var lyricsOpenWhenLocked = Defaults.bool("lyricsOpenWhenLocked", false) { didSet { Defaults.set(lyricsOpenWhenLocked, "lyricsOpenWhenLocked") } }
    @Published var lyricsOnDesktop = Defaults.bool("lyricsOnDesktop", false) { didSet { Defaults.set(lyricsOnDesktop, "lyricsOnDesktop") } }
    @Published var reduceMotion = Defaults.bool("reduceMotion", false) { didSet { Defaults.set(reduceMotion, "reduceMotion") } }

    // MARK: Sözler
    private var cachedWordKey: (revision: String, value: String)?
    private var localTimingID: UInt64 = 0
    @Published var lyrics: [TimedLyric] = [] {
        didSet {
            guard oldValue != lyrics else { return }
            cachedWordKey = nil
            // Equal counts and endpoints do not imply equal timing in the middle.
            localTimingID = ConstellationPlanner.seed(lyrics.map { "\($0.time.bitPattern)|\($0.text)" })
        }
    }
    @Published var lyricsError: String?
    @Published private(set) var localLyricsTrackID: String?

    @Published var page = SettingsPage.nowPlaying

    let lyricsService: LyricsService
    let pulseProfiles: PulseProfileService
    let diary = ListeningDiary()
    let audio = AudioCapture()
    let vocalSync: VocalSyncService
    /// Bluetooth vb. çıkışların sistemce bildirilen gecikmesi; sözler ve tahmini ritim buna göre geciktirilir.
    let outputLatency: OutputLatencyMonitor
    /// Kaynakta zaman olmayan düz metin sözler için satır zamanları tahmin edildi (yalnız ayarlarda belirtilir).
    @Published private(set) var lyricsLinesEstimated = false
    private let service = MusicService()
    private var timer: Timer?
    private var subscriptions = Set<AnyCancellable>()
    private var observers: [NSObjectProtocol] = []
    private var artworkTask: URLSessionDataTask?
    private let artworkSession: URLSession
    private var artworkGeneration = UUID()
    // Replaying a song or moving through an album should not run Core Image
    // again. Never retain full covers here. Spotify artwork URLs identify
    // immutable artwork, while local artwork is matched by live object identity.
    private struct PreparedCover {
        let labelKey: String
        weak var source: NSImage?
        let url: URL?
        let colors: [NSColor]
        let background: NSImage
    }
    private var recentCovers: [PreparedCover] = []
    private var lastRead = Date.distantPast
    private var missingTrackSince: Date?
    private var tickCount = 0
    private static let fallbackAccent = NSColor(srgbRed: 0.96, green: 0.45, blue: 0.55, alpha: 1)

    static let swatches: [NSColor] = [.white, .black, NSColor(srgbRed: 0.96, green: 0.82, blue: 0.42, alpha: 1), NSColor(srgbRed: 0.95, green: 0.58, blue: 0.27, alpha: 1), NSColor(srgbRed: 0.93, green: 0.33, blue: 0.31, alpha: 1), NSColor(srgbRed: 0.94, green: 0.44, blue: 0.71, alpha: 1), NSColor(srgbRed: 0.69, green: 0.52, blue: 0.94, alpha: 1), NSColor(srgbRed: 0.42, green: 0.61, blue: 0.96, alpha: 1), NSColor(srgbRed: 0.44, green: 0.84, blue: 0.80, alpha: 1), NSColor(srgbRed: 0.51, green: 0.86, blue: 0.44, alpha: 1)]

    private static func savedAccent() -> NSColor {
        if let values = UserDefaults.standard.array(forKey: "accentColor") as? [Double], values.count == 3,
           values.allSatisfy({ $0.isFinite && (0...1).contains($0) }) {
            return NSColor(srgbRed: values[0], green: values[1], blue: values[2], alpha: 1)
        }
        return fallbackAccent
    }

    // MARK: Türetilmiş değerler
    var playing: Bool { track?.playing ?? false }
    // A label belongs to a cover. A new track ID on the same album should
    // neither evict that label nor require the artwork to be resampled.
    private var labelKey = ""
    var artworkKey: String { artwork == nil ? "empty" : labelKey }
    var motionReduced: Bool { reduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    var color: Color { Color(nsColor: albumColor) }
    /// Albümden çıkan en canlı renk; kapak yoksa kullanıcının seçtiği renk.
    var albumColor: NSColor { palette.first ?? accent }
    var vinylTint: NSColor? {
        switch vinylFinish {
        case .classic: return nil
        case .album: return albumColor.vinylTint
        case .custom: return NSColor(hue: vinylHue, saturation: 0.7, brightness: 0.58, alpha: 1)
        }
    }
    var glowColors: [NSColor] {
        if glowFromAlbum, palette.count >= 2 { return palette }
        if glowFromAlbum, let only = palette.first { return [only, only.shifted(hue: 0.08), only.shifted(hue: -0.08)] }
        return [accent, accent.shifted(hue: 0.09), accent.shifted(hue: -0.07)]
    }
    var lyricTint: NSColor {
        if lyricColor == 0 { return albumColor.readable(onDark: lyricBackground != .white) }
        return Self.swatches[min(Self.swatches.count - 1, max(0, lyricColor - 1))]
    }
    var plainLyrics: String {
        guard lyricsService.trackID == track?.id, localLyricsTrackID == nil, lyrics.isEmpty || lyricsLinesEstimated else { return "" }
        return lyricsService.plainLyrics
    }
    var lyricsAvailable: Bool { !lyrics.isEmpty || !plainLyrics.isEmpty }
    func lockLayout(in size: CGSize) -> LockSceneLayout {
        LockSceneLayout(screen: size, mode: sceneMode, showsRecord: lockShowsRecord, recordPresentation: recordPresentation, recordSize: recordSize,
                        fullScreenWords: wordStylesFullScreen, wideLyrics: lyricStyle != .lines && !lyrics.isEmpty && !wordStylesFullScreen)
    }
    /// Yıldızlar kilit ekranında tam ekran çizilir (Needle'ın kilit ekranı kaydında bu görünümde kart ve
    /// kapak yoktur, kapak arka plandır). Diğer kelime stillerinde kapak solda kalır, sözler sağdadır.
    var wordStylesFullScreen: Bool { lyricStyle == .stars && !lyrics.isEmpty }
    /// Kaynağın kelime zamanları varsa onlar; yoksa satır zamanından tahmin edilen kelime zamanları
    /// (`estimated: true`). Tahmin, arayüzde "tahmini" diye belirtilir.
    var wordLines: [WordTimedLine] {
        let fromService = lyricsService.trackID == track?.id && lyricsService.lines == lyrics && !lyricsService.wordLines.isEmpty
        return LyricLayoutCache.shared.wordLines(key: wordLinesKey(fromService: fromService)) {
            fromService ? lyricsService.wordLines : WordLyricTiming.linesOnly(lyrics, duration: track?.duration ?? 0).wordLines
        }
    }
    var wordTimesEstimated: Bool { !lyrics.isEmpty && lyricTiming != .actualWords }
    func wordLinesKey(fromService: Bool? = nil) -> String {
        let service = fromService ?? (lyricsService.trackID == track?.id && lyricsService.lines == lyrics && !lyricsService.wordLines.isEmpty)
        let revision = service ? lyricsService.wordTimingRevision : String(localTimingID)
        if let cachedWordKey, cachedWordKey.revision == revision { return cachedWordKey.value }
        let value = "\(track?.id ?? "")|\(track?.title ?? "")|\(track?.artist ?? "")|\(Int(track?.duration ?? 0))|\(lyrics.count)|\(lyrics.first?.time ?? -1)|\(lyrics.last?.time ?? -1)|\(lyrics.last?.text ?? "")|\(revision)"
        cachedWordKey = (revision, value)
        return value
    }
    /// Kelime zamanlarının kaynağı; arayüz tahmini zamanları gerçek eşleme diye sunmaz.
    var lyricTiming: LyricsTimingQuality {
        guard !lyrics.isEmpty, !lyricsLinesEstimated else { return .unsynced }
        if lyricsService.trackID == track?.id, lyricsService.lines == lyrics { return lyricsService.timingQuality }
        return .lineOnly
    }
    func position(at date: Date = Date()) -> Double {
        guard let track else { return 0 }
        guard track.playing else { return readPosition }
        return min(track.duration, readPosition + min(6, max(0, date.timeIntervalSince(lastRead))))
    }
    /// Tahmini ritim ışığının bu anki değeri (ses kaydı yok; tempo + sözlerden).
    func rhythmSample(at date: Date = Date()) -> RhythmSample {
        RhythmPlanCache.shared.plan(for: self).sample(at: position(at: date) - outputLatency.seconds)
    }
    /// Kaynak düz metin verdiyse ve zamanlı sürüm yoksa satırlar şarkı boyunca tahmini zamanla akar.
    private func applyPlainEstimateIfNeeded() {
        guard let track, lyricsService.trackID == track.id, localLyricsTrackID != track.id else { return }
        let plain = lyricsService.plainLyrics
        if !lyricsService.lines.isEmpty || plain.isEmpty {
            if lyricsLinesEstimated { lyricsLinesEstimated = false }
            return
        }
        guard lyrics.isEmpty || lyricsLinesEstimated else { return }
        let shared = lyricsService.estimatedVersionLines.isEmpty ? lyricsService.versionGuide : lyricsService.estimatedVersionLines
        let estimated = shared.isEmpty ? PlainLyricsTiming.estimate(plain, duration: track.duration) : shared
        guard !estimated.isEmpty else { return }
        if lyrics != estimated { lyrics = estimated }
        if !lyricsLinesEstimated { lyricsLinesEstimated = true }
    }
    func lyricPosition(at date: Date = Date()) -> Double {
        // Ses cihazdan çalıcının bildirdiği konumdan bu kadar sonra duyulur.
        let heard = position(at: date) - outputLatency.seconds
        let adjustment = vocalSync.enabled ? vocalSync.adjustment : lyricsService.timingAdjustment
        return min(track?.duration ?? 0, max(0, heard + adjustment))
    }
    var emptyStateTitle: String {
        if !connected { return "Müzik bağlı değil" }
        if let musicError, track == nil { return musicError }
        return playerRunning ? "Çalan şarkı yok" : "Spotify veya Apple Music kapalı"
    }

    init(lyricsService: LyricsService? = nil, pulseProfiles: PulseProfileService? = nil, vocalSync: VocalSyncService? = nil, artworkSession: URLSession = .shared, startPolling: Bool = true) {
        self.vocalSync = vocalSync ?? VocalSyncService()
        // Testlerde (çalıcı okunmazken) gerçek ses cihazının gecikmesi okunmaz.
        self.outputLatency = OutputLatencyMonitor(live: startPolling)
        self.artworkSession = artworkSession
        self.lyricsService = lyricsService ?? LyricsService(unison: UnisonLyricsClient(), lrcmux: LrcmuxLyricsClient())
        self.pulseProfiles = pulseProfiles ?? PulseProfileService()
        self.vocalSync.playerPosition = { [weak self] in self?.position() ?? 0 }
        let feeder = self.vocalSync.feeder
        audio.onPCM = { samples, rate, host in feeder.append(samples, sampleRate: rate, hostTime: host) }
        // The options page observes the decoder directly. Only changes to the
        // display clock or capture state need to invalidate every scene.
        self.vocalSync.$enabled.combineLatest(self.vocalSync.$adjustment, self.vocalSync.$wantsAudio)
            .dropFirst().sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
        self.vocalSync.$timingAudit.dropFirst().sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
        let lyricsService = self.lyricsService
        lyricsService.$lines.sink { [weak self] lines in
            guard let self, self.lyricsService.trackID == self.track?.id, self.localLyricsTrackID != self.track?.id else { return }
            if !lines.isEmpty || !self.lyricsLinesEstimated { self.lyrics = lines }
        }.store(in: &subscriptions)
        lyricsService.$plainLyrics.combineLatest(lyricsService.$lines, lyricsService.$estimatedVersionLines).receive(on: RunLoop.main).sink { [weak self] _ in
            self?.applyPlainEstimateIfNeeded()
        }.store(in: &subscriptions)
        outputLatency.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
        lyricsService.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
        self.pulseProfiles.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
        lyricsService.$onlineEnabled.dropFirst().removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] enabled in
            guard let self, enabled, let track = self.track else { return }
            self.lyricsService.fetch(track: track)
        }.store(in: &subscriptions)
        guard startPolling else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        // Sistem bu uyanmayı diğerleriyle birleştirebilsin (enerji); konum zaten tahminle ilerletilir.
        timer?.tolerance = 0.15
        // Çalıcıların kendi bildirimleri: şarkı ve oynatma durumu değişince beklemeden oku.
        for name in ["com.spotify.client.PlaybackStateChanged", "com.apple.Music.playerInfo"] {
            observers.append(DistributedNotificationCenter.default().addObserver(forName: .init(name), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.pollSoon() }
            })
        }
        if ProcessInfo.processInfo.arguments.contains("--live") { connected = true; UserDefaults.standard.set(true, forKey: "musicConnected") }
        if connected { poll() }
    }

    // MARK: Müzik bağlantısı
    func connect() { connected = true; UserDefaults.standard.set(true, forKey: "musicConnected"); musicError = nil; poll() }
    func disconnect() {
        connected = false; UserDefaults.standard.set(false, forKey: "musicConnected")
        setTrack(nil); musicError = nil
    }
    func closeConflictingPlayer() {
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: "app.needle.mac") { _ = app.terminate() }
    }
    private func pollSoon() {
        poll()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.poll() }
    }
    func poll() {
        guard connected else { return }
        let expected = source
        // `@Published` her atamada yayınlar; aynı değer yeniden atanmaz.
        let running = [MusicSource.spotify, .music].contains { !NSRunningApplication.runningApplications(withBundleIdentifier: $0.bundleID).isEmpty }
        if playerRunning != running { playerRunning = running }
        service.poll(source: source) { [weak self] newTrack, error, sampledAt in
            guard let self, self.connected, self.source == expected, sampledAt >= self.lastRead else { return }
            self.applyPlayerSnapshot(newTrack, error: error, at: sampledAt)
        }
    }
    /// Players can report no item briefly between songs. Keep a bounded transition
    /// instead of tearing down every lock panel on a single empty response.
    func applyPlayerSnapshot(_ newTrack: Track?, error: String? = nil, at date: Date = Date()) {
        if musicError != error { musicError = error }
        if newTrack == nil, track?.playing == true {
            let missingSince = missingTrackSince ?? date
            missingTrackSince = missingSince
            if date.timeIntervalSince(missingSince) < 2 { return }
        }
        missingTrackSince = nil
        if let newTrack, track?.lyricsIdentity == newTrack.lyricsIdentity, abs(newTrack.position - position(at: date)) > 1.5 { vocalSync.stop() }
        // Çalarken her okumada yalnızca konum ilerler. Beklenen yerdeyse (atlama / takılma yok) yayınlamadan
        // güncellenir: kilitte bütün panellerin 3 sn'de bir baştan hesaplanması CPU'yu %3–4'ten %10–13'e çıkarıyordu.
        if let newTrack, let current = track, current.playing, newTrack.playing,
           AppModel.differsOnlyInPosition(newTrack, current), abs(newTrack.position - position(at: date)) < 0.75 {
            readPosition = newTrack.position; lastRead = date
            diary.ingest(track: newTrack)
            return
        }
        lastRead = date
        // Silent reads advance readPosition independently of the last published track.
        // A seek back to that very same snapshot must also reset the clock.
        if let newTrack, newTrack == track, readPosition != newTrack.position {
            objectWillChange.send()
            readPosition = newTrack.position
        }
        setTrack(newTrack)
    }
    static func differsOnlyInPosition(_ a: Track, _ b: Track) -> Bool {
        var a = a; a.position = b.position
        return a == b
    }
    func setTrack(_ newTrack: Track?) {
        let changed = track?.lyricsIdentity != newTrack?.lyricsIdentity
        let artworkChanged = track?.artworkURL != newTrack?.artworkURL
        if track != newTrack { track = newTrack }
        diary.ingest(track: newTrack)
        guard changed else {
            if artworkChanged, let newTrack {
                artworkGeneration = UUID(); artworkTask?.cancel(); loadArtwork(for: newTrack)
            }
            return
        }
        artworkGeneration = UUID()
        vocalSync.stop()
        artworkTask?.cancel(); artwork = nil; artworkMissing = false
        // Keep only the ambient surface until the next cover is processed. Foreground
        // artwork and lyrics must never belong to the previous recording.
        if newTrack == nil { backdrop = nil; ambientArtwork = nil; palette = [] }
        lyrics = []; lyricsError = nil; localLyricsTrackID = nil; lyricsLinesEstimated = false
        lyricsService.prepare(for: newTrack)
        updatePulseProfile()
        guard let newTrack else { return }
        loadArtwork(for: newTrack)
        if lyricsService.onlineEnabled { lyricsService.fetch(track: newTrack) }
    }
    private func updatePulseProfile() {
        pulseProfiles.prepare(for: glowEnabled && glowMotion == .pulse ? track : nil)
    }
    private func tick() {
        tickCount += 1
        // Şarkı ve oynatma değişimleri çalıcının bildirimiyle anında gelir; düzenli okuma yalnızca konumu tazeler.
        let followingLyrics = playing && !lyrics.isEmpty &&
            ((lockVisible && sceneMode == .lyrics) || (desktopEnabled && (desktopStyle == .lyrics || lyricsOnDesktop)))
        if followingLyrics || tickCount % 3 == 0 { poll() }
        if tickCount % 10 == 0 { outputLatency.refresh() }
    }
    func command(_ command: MusicService.Command) {
        guard var current = track else { return }
        // İyimser güncelleme: düğme anında tepki verir, gerçek durum ardından çalıcıdan okunur.
        switch command {
        case .toggle: current.position = position(); current.playing.toggle(); lastRead = Date(); track = current
        case .seek(let value): vocalSync.stop(); current.position = min(current.duration, max(0, value)); lastRead = Date(); track = current
        default: break
        }
        service.send(command, source: current.source) { [weak self] error in self?.musicError = error; self?.pollSoon() }
    }
    func openPlayer(_ source: MusicSource) {
        let id = source == .automatic ? "com.spotify.client" : source.bundleID
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else {
            musicError = "Bu müzik uygulaması yüklü değil."; return
        }
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }
    func cycleScene() {
        withAnimation(SceneMotion.geometry) { sceneMode = sceneMode.next(lyricsAvailable: true) }
    }
    func selectRecord() {
        withAnimation(SceneMotion.geometry) { sceneMode = sceneMode == .record ? .cover : .record }
    }
    func resetSceneForLock() { sceneMode = (lyricsOpenWhenLocked && lyricsAvailable) ? .lyrics : .record }

    // MARK: Sözler
    func importLyrics() {
        let picker = NSOpenPanel(); picker.title = "Şarkı sözü dosyasını seç"
        picker.allowedContentTypes = [UTType(filenameExtension: "lrc") ?? .plainText, .plainText]
        picker.allowsMultipleSelection = false; picker.canChooseDirectories = false
        guard picker.runModal() == .OK, let url = picker.url else { return }
        do {
            let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
            guard bytes.count <= 512_000, let text = String(data: bytes, encoding: .utf8) else { lyricsError = "En fazla 512 KB boyutunda UTF-8 bir LRC dosyası seç."; return }
            let lines = LRCParser.parse(text)
            guard !lines.isEmpty else { lyricsError = "Bu dosyada zaman damgalı şarkı sözü bulunamadı."; return }
            lyrics = lines; lyricsError = nil; localLyricsTrackID = track?.id
            LocalLyricsStore.save(text, for: track)
        } catch { lyricsError = "Şarkı sözü dosyası okunamadı." }
    }
    func applyOnlineLyrics(_ lines: [TimedLyric]) {
        guard lyricsService.trackID == track?.id, lines == lyricsService.lines else { return }
        localLyricsTrackID = nil; lyrics = lines
    }
    func setAccent(_ color: NSColor) { glowFromAlbum = false; accent = color }
    func openPrivacy(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(url) }
    }

    /// Yalnızca `--snapshot` ölçüm düzeneği kullanır; arayüzden erişilemez ve çalıcıya bağlanmaz.
    /// `loading`: gerçek şarkı değişimindeki gibi kapak henüz yüklenmemiş (yok sayılmaz).
    func loadFixture(track: Track, artwork image: NSImage?, lyrics lines: [TimedLyric], loading: Bool = false) {
        artworkGeneration = UUID(); artworkTask?.cancel()
        connected = false; self.track = track; lastRead = Date()
        if loading { artwork = nil; artworkMissing = false } else { finishArtwork(image) }
        lyrics = lines; localLyricsTrackID = track.id
    }

    // MARK: Kapak
    private func loadArtwork(for track: Track) {
        let id = track.id
        let generation = artworkGeneration
        if let stored = LocalLyricsStore.load(for: track) {
            let lines = LRCParser.parse(stored)
            if !lines.isEmpty { lyrics = lines; localLyricsTrackID = id }
        }
        if track.source == .system {
            finishArtwork(SystemMediaService.artwork(for: id))
        } else if track.source == .music {
            service.musicArtwork { [weak self] image in
                guard let self, self.artworkGeneration == generation, self.track?.id == id else { return }
                self.finishArtwork(image)
            }
        } else if let url = URL(string: track.artworkURL), url.scheme == "https", url.user == nil, url.password == nil {
            if let cached = ArtworkCache.load(url: url) { finishArtwork(cached, url: url); return }
            var request = URLRequest(url: url); request.timeoutInterval = 8
            artworkTask = artworkSession.dataTask(with: request) { [weak self] data, response, error in
                let image: NSImage? = {
                    guard let data, data.count <= 8_000_000, (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
                    return NSImage(data: data)
                }()
                if image != nil, let data { ArtworkCache.store(data, url: url) }
                let failedOffline = (error as? URLError).map { [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .dataNotAllowed].contains($0.code) } ?? false
                DispatchQueue.main.async {
                    guard let self, self.artworkGeneration == generation, self.track?.id == id else { return }
                    if (error as? URLError)?.code == .cancelled { return }
                    self.offline = failedOffline
                    self.finishArtwork(image, url: url)
                }
            }
            artworkTask?.resume()
        } else { finishArtwork(nil) }
    }
    private func finishArtwork(_ image: NSImage?, url: URL? = nil) {
        artwork = image; artworkMissing = image == nil
        guard let image else { backdrop = nil; ambientArtwork = nil; palette = []; return }
        let stableURL = url?.host == "i.scdn.co" ? url : nil
        if let i = recentCovers.firstIndex(where: {
            $0.source === image || (stableURL != nil && $0.url == stableURL)
        }) {
            var cover = recentCovers.remove(at: i)
            labelKey = cover.labelKey
            cover.source = image
            recentCovers.insert(cover, at: 0)
            if palette != cover.colors { palette = cover.colors }
            if backdrop !== cover.background { backdrop = cover.background }
            if ambientArtwork !== image { ambientArtwork = image }
            return
        }
        labelKey = artworkGeneration.uuidString
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            backdrop = nil; ambientArtwork = nil; palette = []; return
        }
        let id = track?.id
        let generation = artworkGeneration
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let colors = PaletteExtractor.colors(from: cg)
            let blurred = PaletteExtractor.backdrop(from: cg)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.artworkGeneration == generation, self.track?.id == id else { return }
                if let blurred {
                    self.recentCovers.removeAll { $0.source == nil && $0.url == nil }
                    if self.recentCovers.count == 2 { self.recentCovers.removeLast() }
                    self.recentCovers.insert(PreparedCover(labelKey: self.labelKey, source: image, url: stableURL,
                                                           colors: colors, background: blurred), at: 0)
                }
                self.palette = colors; self.backdrop = blurred; self.ambientArtwork = image
            }
        }
    }
}

enum Defaults {
    static func bool(_ key: String, _ fallback: Bool) -> Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? fallback }
    static func int(_ key: String, _ fallback: Int) -> Int { UserDefaults.standard.object(forKey: key) as? Int ?? fallback }
    static func double(_ key: String, _ fallback: Double) -> Double {
        guard let value = UserDefaults.standard.object(forKey: key) as? Double, value.isFinite else { return fallback }
        return value
    }
    static func set(_ value: Any, _ key: String) { UserDefaults.standard.set(value, forKey: key) }
}

enum SceneMotion {
    /// Referanstaki geçiş eğrisi: 0,8 sn, cubic-bezier(0.32, 0.72, 0, 1).
    static let geometryDuration = 0.8
    static let geometry = Animation.timingCurve(0.32, 0.72, 0, 1, duration: geometryDuration)
    static let fade = Animation.easeInOut(duration: 0.5)
    static let backdrop = Animation.timingCurve(0.45, 0, 0.25, 1, duration: 1.6)
}

extension NSColor {
    func shifted(hue delta: CGFloat) -> NSColor {
        let rgb = usingColorSpace(.sRGB) ?? self
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0
        rgb.getHue(&h, saturation: &s, brightness: &b, alpha: nil)
        var hue = (h + delta).truncatingRemainder(dividingBy: 1); if hue < 0 { hue += 1 }
        return NSColor(hue: hue, saturation: max(0.45, s), brightness: max(0.75, b), alpha: 1)
    }
    /// Metin için: koyu zeminde yeterince açık, açık zeminde yeterince koyu bir ton döndürür.
    func readable(onDark: Bool) -> NSColor {
        let rgb = usingColorSpace(.sRGB) ?? self
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0
        rgb.getHue(&h, saturation: &s, brightness: &b, alpha: nil)
        return onDark ? NSColor(hue: h, saturation: min(s, 0.62), brightness: max(b, 0.86), alpha: 1)
                      : NSColor(hue: h, saturation: max(s, 0.5), brightness: min(b, 0.55), alpha: 1)
    }
}

/// Kapaktan çok renkli palet ve bulanık arka plan üretir. Ana iş parçacığı dışında çalışır.
enum PaletteExtractor {
    static func colors(from image: CGImage) -> [NSColor] {
        let side = 40
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        struct Bucket { var weight: CGFloat = 0, r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0 }
        var buckets = [Bucket](repeating: Bucket(), count: 18)
        var neutral = Bucket()
        for i in stride(from: 0, to: pixels.count, by: 4) where pixels[i + 3] > 128 {
            let r = CGFloat(pixels[i]) / 255, g = CGFloat(pixels[i + 1]) / 255, b = CGFloat(pixels[i + 2]) / 255
            let maxC = max(r, g, b), minC = min(r, g, b), delta = maxC - minC
            let saturation = maxC == 0 ? 0 : delta / maxC
            if saturation < 0.18 || maxC < 0.14 {
                neutral.weight += 1; neutral.r += r; neutral.g += g; neutral.b += b; continue
            }
            var hue: CGFloat
            if maxC == r { hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6) }
            else if maxC == g { hue = (b - r) / delta + 2 } else { hue = (r - g) / delta + 4 }
            hue /= 6; if hue < 0 { hue += 1 }
            let index = min(17, Int(hue * 18)), weight = saturation * (0.35 + maxC)
            buckets[index].weight += weight; buckets[index].r += r * weight; buckets[index].g += g * weight; buckets[index].b += b * weight
        }
        let total = buckets.reduce(0) { $0 + $1.weight }
        var result: [NSColor] = []
        var used: [Int] = []
        for (index, bucket) in buckets.enumerated().sorted(by: { $0.element.weight > $1.element.weight }) {
            guard bucket.weight > max(2, total * 0.05), result.count < 4 else { break }
            // Birbirine çok yakın tonları tek renk say.
            if used.contains(where: { abs($0 - index) <= 1 || abs($0 - index) >= 17 }) { continue }
            used.append(index)
            result.append(vivid(NSColor(srgbRed: bucket.r / bucket.weight, green: bucket.g / bucket.weight, blue: bucket.b / bucket.weight, alpha: 1)))
        }
        if result.isEmpty, neutral.weight > 0 {
            // Siyah-beyaz kapak: nötr ton korunur, ışık beyaza yakın olur.
            let value = max(0.75, (neutral.r + neutral.g + neutral.b) / (3 * neutral.weight))
            result = [NSColor(white: value, alpha: 1), NSColor(white: min(1, value + 0.12), alpha: 1)]
        }
        return result
    }
    private static func vivid(_ color: NSColor) -> NSColor {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0
        color.getHue(&h, saturation: &s, brightness: &b, alpha: nil)
        return NSColor(hue: h, saturation: min(1, max(0.55, s * 1.15)), brightness: min(1, max(0.82, b * 1.2)), alpha: 1)
    }
    private static let ciContext = CIContext(options: [.cacheIntermediates: false])
    static func backdrop(from image: CGImage) -> NSImage? { soften(image, target: 220, radius: 26, saturation: 1.35, brightness: -0.04) }
    private static func soften(_ image: CGImage, target: CGFloat, radius: Double, saturation: Double, brightness: Double) -> NSImage? {
        let source = CIImage(cgImage: image)
        let factor = target / max(source.extent.width, source.extent.height)
        let small = source.transformed(by: CGAffineTransform(scaleX: factor, y: factor))
        let blurred = small.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: saturation, kCIInputBrightnessKey: brightness])
            .cropped(to: small.extent)
        guard let output = ciContext.createCGImage(blurred, from: small.extent) else { return nil }
        return NSImage(cgImage: output, size: NSSize(width: output.width, height: output.height))
    }
}

/// Spotify kapakları için küçük disk önbelleği: internet kesilince son dinlenen kapaklar görünmeye devam eder.
enum ArtworkCache {
    private static let folder: URL = {
        let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("studio.tini.mac/Artwork", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }()
    private static func file(for url: URL) -> URL {
        let name = url.lastPathComponent.filter { $0.isLetter || $0.isNumber }.prefix(64)
        return folder.appendingPathComponent(name.isEmpty ? "cover" : String(name))
    }
    static func load(url: URL) -> NSImage? { NSImage(contentsOf: file(for: url)) }
    static func store(_ data: Data, url: URL) {
        try? data.write(to: file(for: url), options: .atomic)
        // En fazla 200 kapak tut.
        guard let items = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]), items.count > 200 else { return }
        let sorted = items.sorted { (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast < (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        sorted.prefix(items.count - 200).forEach { try? FileManager.default.removeItem(at: $0) }
    }
}

/// Kullanıcının içe aktardığı LRC dosyaları şarkıya bağlı saklanır ve çevrimdışı kullanılır.
enum LocalLyricsStore {
    private static let folder: URL = {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Tini/LocalLyrics", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }()
    private static func file(for track: Track) -> URL {
        let raw = LyricsIdentityMatcher.normalized(track.artist) + "-" + LyricsIdentityMatcher.normalized(track.title)
        let name = raw.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : "-" }.joined().prefix(120)
        return folder.appendingPathComponent(String(name) + ".lrc")
    }
    static func save(_ text: String, for track: Track?) {
        guard let track else { return }
        try? text.write(to: file(for: track), atomically: true, encoding: .utf8)
    }
    static func load(for track: Track) -> String? {
        guard let data = try? Data(contentsOf: file(for: track)), data.count <= 512_000 else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
