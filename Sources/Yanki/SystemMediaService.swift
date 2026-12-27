import AppKit
import YankiCore

/// Safari ve diğer uygulamalarda oynayan medya için sistem "Şimdi Çalıyor" bilgisi.
/// macOS bu bilgiyi yalnızca Apple imzalı süreçlere verdiği için okuma ve komutlar sistemin kendi
/// `osascript` aracı üzerinden yapılır. Belgelenmemiş MediaRemote arayüzü yalnızca bu dosyada kullanılır;
/// arayüz bulunamazsa özellik sessizce kapalı kalır. Sayfa içeriğine JavaScript çalıştırılmaz.
enum SystemMediaService {
    private static let lock = NSLock()
    private static var artworkStore: (id: String, image: NSImage)?
    static func artwork(for trackID: String) -> NSImage? { lock.lock(); defer { lock.unlock() }; return artworkStore?.id == trackID ? artworkStore?.image : nil }

    private static let reader = #"""
    ObjC.import('Foundation');
    function run() {
        try {
            var framework = $.NSBundle.bundleWithPath('/System/Library/PrivateFrameworks/MediaRemote.framework');
            if (!framework.load) return '{}';
            var request = $.NSClassFromString('MRNowPlayingRequest');
            if (!request) return '{}';
            var item = request.localNowPlayingItem;
            if (!item || item.isNil()) return '{}';
            var info = item.nowPlayingInfo;
            function value(name) {
                var result = info.objectForKey('kMRMediaRemoteNowPlayingInfo' + name);
                return result && !result.isNil() ? ObjC.unwrap(result) : null;
            }
            var out = {title: value('Title'), artist: value('Artist'), album: value('Album'), duration: value('Duration'), position: value('ElapsedTime'), playing: !!request.localIsPlaying};
            var stamp = info.objectForKey('kMRMediaRemoteNowPlayingInfoTimestamp');
            if (stamp && !stamp.isNil()) out.age = -stamp.timeIntervalSinceNow;
            try { var path = request.localNowPlayingPlayerPath; if (path && !path.isNil() && path.client && !path.client.isNil()) out.client = ObjC.unwrap(path.client.bundleIdentifier); } catch (_) {}
            try {
                var art = info.objectForKey('kMRMediaRemoteNowPlayingInfoArtworkData');
                if (art && !art.isNil() && art.length < 700000) out.artwork = ObjC.unwrap(art.base64EncodedStringWithOptions(0));
            } catch (_) {}
            return JSON.stringify(out);
        } catch (_) { return '{}'; }
    }
    """#
    private static let commander = #"""
    ObjC.import('Foundation');
    function run(argv) {
        try {
            var framework = $.NSBundle.bundleWithPath('/System/Library/PrivateFrameworks/MediaRemote.framework');
            if (!framework.load) return 'unavailable';
            if (argv[0] === 'seek') {
                ObjC.bindFunction('MRMediaRemoteSetElapsedTime', ['void', ['double']]);
                $.MRMediaRemoteSetElapsedTime(parseFloat(argv[1])); return 'ok';
            }
            ObjC.bindFunction('MRMediaRemoteSendCommand', ['bool', ['int', 'id']]);
            return $.MRMediaRemoteSendCommand(parseInt(argv[0]), $()) ? 'ok' : 'refused';
        } catch (e) { return 'unavailable'; }
    }
    """#

    private static func run(_ script: String, arguments: [String] = [], limit: Int) -> Data? {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-l", "JavaScript", "-e", script] + arguments
        process.standardOutput = pipe; process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 4, execute: deadline)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit(); deadline.cancel()
        guard process.terminationStatus == 0, data.count <= limit else { return nil }
        return data
    }

    /// excluding: zaten kendi arayüzünden okunan çalıcılar (Spotify, Music) burada yeniden sayılmaz.
    static func read(excluding: Set<String> = []) -> (Track?, String?) {
        guard let data = run(reader, limit: 1_200_000),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let title = json["title"] as? String, !title.isEmpty else {
            return (nil, "Tarayıcıda oynayan medya bulunamadı. Safari’de bir video veya şarkı başlat.")
        }
        let client = json["client"] as? String ?? ""
        if excluding.contains(client) { return (nil, nil) }
        let artist = json["artist"] as? String ?? ""
        let playing = json["playing"] as? Bool ?? false
        var position = (json["position"] as? NSNumber)?.doubleValue ?? 0
        if playing, let age = (json["age"] as? NSNumber)?.doubleValue, age > 0, age < 36_000 { position += age }
        let id = "system:" + client + ":" + title + ":" + artist
        if let encoded = json["artwork"] as? String, let bytes = Data(base64Encoded: encoded), let image = NSImage(data: bytes) {
            lock.lock(); artworkStore = (id, image); lock.unlock()
        }
        let fallback = NSRunningApplication.runningApplications(withBundleIdentifier: client).first?.localizedName ?? "Tarayıcı"
        return (Track(id: id, title: title, artist: artist.isEmpty ? fallback : artist, album: json["album"] as? String ?? "", duration: (json["duration"] as? NSNumber)?.doubleValue ?? 0, position: position, playing: playing, source: .system), nil)
    }

    /// MediaRemote komut numaraları: 2 oynat/duraklat, 4 sonraki, 5 önceki.
    static func send(_ command: MusicService.Command) -> String? {
        let arguments: [String]
        switch command {
        case .toggle: arguments = ["2"]
        case .next: arguments = ["4"]
        case .previous: arguments = ["5"]
        case .seek(let position): arguments = ["seek", String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), max(0, position))]
        }
        let reply = run(commander, arguments: arguments, limit: 64).flatMap { String(data: $0, encoding: .utf8) }?.trimmingCharacters(in: .whitespacesAndNewlines)
        switch reply {
        case "ok": return nil
        case "refused": return "Tarayıcı bu komutu kabul etmedi."
        default: return "Bu macOS sürümünde tarayıcı medyası denetlenemiyor."
        }
    }
}
