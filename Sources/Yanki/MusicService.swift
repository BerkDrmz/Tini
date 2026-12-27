import AppKit
import YankiCore

/// Apple events run on a serial queue so a stalled player never blocks the UI.
final class MusicService {
    enum Command { case toggle, next, previous, seek(Double) }
    private let queue = DispatchQueue(label: "studio.yanki.music", qos: .userInitiated)
    private var busy = false

    private var systemTick = 0
    func poll(source: MusicSource, completion: @escaping (Track?, String?, Date) -> Void) {
        guard !busy else { return }; busy = true
        let candidates = (source == .automatic ? [MusicSource.spotify, .music] : [source]).filter { source in
            source == .system || NSRunningApplication.runningApplications(withBundleIdentifier: source.bundleID).isEmpty == false
        }
        // Otomatik kipte Safari yalnızca Spotify ve Music çalmıyorken ve her üç okumadan birinde sorulur.
        systemTick += 1
        let safariRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari").isEmpty
        let trySystem = source == .automatic && safariRunning && (systemTick % 3 == 0 || lastWasSystem)
        queue.async {
            var selected: Track?; var message: String?
            var sampledAt = Date()
            for candidate in candidates {
                let (track, error) = Self.read(candidate)
                if let error { message = error }
                if let track, selected == nil || track.playing { selected = track; sampledAt = Date() }
                if track?.playing == true { break }
            }
            var fromSystem = false
            if trySystem, selected?.playing != true {
                let (track, _) = SystemMediaService.read(excluding: ["com.spotify.client", "com.apple.Music"])
                if let track, track.playing || selected == nil { selected = track; sampledAt = Date(); fromSystem = true }
            }
            DispatchQueue.main.async { self.busy = false; self.lastWasSystem = fromSystem; completion(selected, selected == nil ? message : nil, sampledAt) }
        }
    }
    private var lastWasSystem = false

    func send(_ command: Command, source: MusicSource, completion: @escaping (String?) -> Void) {
        guard source != .automatic else { return }
        if source == .system {
            queue.async { let error = SystemMediaService.send(command); DispatchQueue.main.async { completion(error) } }
            return
        }
        let statement: String
        switch command {
        case .toggle: statement = "playpause"
        case .next: statement = "next track"
        case .previous: statement = "previous track"
        case .seek(let position):
            guard position.isFinite else { return }
            statement = "set player position to \(String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), max(0, position)))"
        }
        queue.async {
            let (_, error) = Self.execute("with timeout of 3 seconds\ntell application id \"\(source.bundleID)\" to \(statement)\nend timeout")
            DispatchQueue.main.async { completion(error) }
        }
    }

    func musicArtwork(completion: @escaping (NSImage?) -> Void) {
        queue.async {
            let (result, _) = Self.execute("with timeout of 3 seconds\ntell application id \"com.apple.Music\" to get raw data of artwork 1 of current track\nend timeout")
            let image = result.flatMap { NSImage(data: $0.data) }
            DispatchQueue.main.async { completion(image) }
        }
    }

    private static func read(_ source: MusicSource) -> (Track?, String?) {
        if source == .system { return SystemMediaService.read() }
        let code: String
        if source == .spotify {
            code = """
            with timeout of 3 seconds
            tell application id "com.spotify.client"
                if player state is stopped then return {}
                set t to current track
                set itemID to id of t
                set coverURL to artwork url of t
                return {(player state as text), name of t, artist of t, album of t, (duration of t) / 1000, player position, coverURL, itemID}
            end tell
            end timeout
            """
        } else {
            code = """
            with timeout of 3 seconds
            tell application id "com.apple.Music"
                if player state is stopped then return {}
                set t to current track
                set itemID to (persistent ID of t as text)
                return {(player state as text), name of t, artist of t, album of t, duration of t, player position, "", itemID}
            end tell
            end timeout
            """
        }
        let (result, error) = execute(code, cacheKey: source.rawValue)
        guard let list = result else { return (nil, error) }
        return (MusicSnapshotDecoder.decode(list, source: source), error)
    }

    private static var compiled: [String: NSAppleScript] = [:]
    /// Okuma betikleri bir kez derlenir; yalnızca MusicService'in seri kuyruğundan çağrılır.
    private static func execute(_ code: String, cacheKey: String? = nil) -> (NSAppleEventDescriptor?, String?) {
        var error: NSDictionary?
        let script: NSAppleScript?
        if let cacheKey, let cached = compiled[cacheKey] { script = cached }
        else { script = NSAppleScript(source: code); if let cacheKey, let script { compiled[cacheKey] = script } }
        let result = script?.executeAndReturnError(&error)
        guard let error else { return (result, nil) }
        let code = error[NSAppleScript.errorNumber] as? Int ?? 0
        if code == -1743 { return (nil, "Müzik erişimi reddedildi. Sistem Ayarları → Gizlilik ve Güvenlik → Otomasyon bölümünde Tını’ya izin ver.") }
        if code == -600 || code == -609 { return (nil, nil) }   // çalıcı kapanırken: hata değil, boş durum
        if code == -1712 { return (nil, "Müzik uygulaması yanıt vermedi. Birazdan yeniden denenecek.") }
        return (nil, "Müzik bilgisi okunamadı (\(code)). Çalıcıda bir şarkı açıp yeniden dene.")
    }
}
