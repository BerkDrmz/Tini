import AppKit
import SwiftUI
import YankiCore

/// Yalnızca geliştirme ölçümü içindir ve arayüzden erişilemez: `--snapshot <klasör>` ile başlatılınca
/// sahneleri duvar kâğıdının arkasındaki görünmez bir pencerede sırayla çizer ve her biri hazır olduğunda klasöre bir işaret
/// dosyası bırakır. Kullanıcının ekranına hiçbir şey çizmez; gerçek kilit ekranı testi yerine geçmez.
@MainActor final class SnapshotHarness {
    private let model: AppModel
    private let folder: URL
    private var window: NSWindow?
    private var glowView: BeatGlowNSView?
    private let size = CGSize(width: 1710, height: 1107)

    init(model: AppModel, folder: URL) { self.model = model; self.folder = folder }

    func run() {
        let args = CommandLine.arguments
        func value(_ flag: String) -> String? { args.firstIndex(of: flag).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil } }
        let art = value("--fixture-art").flatMap { NSImage(contentsOfFile: $0) }
        let lrc = value("--fixture-lrc").flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }
        let track = Track(id: "fixture:" + (value("--fixture-title") ?? "x"), title: value("--fixture-title") ?? "", artist: value("--fixture-artist") ?? "", album: value("--fixture-album") ?? "",
                          duration: Double(value("--fixture-duration") ?? "") ?? 240, position: Double(value("--fixture-position") ?? "") ?? 60, playing: true, source: .spotify)
        model.loadFixture(track: track, artwork: art, lyrics: lrc.map { LRCParser.parse($0) } ?? [])
        // Şarkı değişimi provası: ikinci kapak verilirse `lock-turntable-swap` adımında 3 sn sonra şarkı değişir,
        // kapak gerçek kullanımdaki gibi yarım saniye sonra gelir.
        let art2 = value("--fixture-art2").flatMap { NSImage(contentsOfFile: $0) }
        let lines = lrc.map { LRCParser.parse($0) } ?? []
        let next = Track(id: "fixture:next", title: "Sonraki", artist: track.artist, album: "Başka", duration: track.duration, position: 0, playing: true, source: .spotify)
        let host = NSHostingView(rootView: SnapshotStage(model: model, harness: self))
        // Duvar kâğıdının ARKASINDA: WindowServer pencereyi çizer ama kullanıcı görmez.
        let origin = NSScreen.main?.frame.origin ?? .zero
        let window = NSWindow(contentRect: CGRect(origin: origin, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isOpaque = true; window.backgroundColor = .black; window.contentView = host; window.ignoresMouseEvents = true
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.setFrame(CGRect(origin: origin, size: size), display: true)
        window.orderFrontRegardless(); self.window = window
        steps = [
            ("lock-record", { $0.kind = .lock; $0.model.sceneMode = .record }), ("lock-cover", { $0.model.sceneMode = .cover }),
            ("lock-lyrics-lines", { $0.model.lyricStyle = .lines; $0.model.sceneMode = .lyrics }),
            ("lock-lyrics-bigwords", { $0.model.lyricStyle = .bigWords; $0.model.lyricBackground = .cover }),
            ("lock-lyrics-stars", { $0.kind = .lock; $0.model.sceneMode = .lyrics; $0.model.lyricStyle = .stars; $0.model.lyricBackground = .cover }),
            ("lock-lyrics-lens", { $0.kind = .lock; $0.model.sceneMode = .lyrics; $0.model.lyricStyle = .lens; $0.model.lyricBackground = .cover }),
            ("lock-lyrics-terminal", { $0.kind = .lock; $0.model.sceneMode = .lyrics; $0.model.lyricStyle = .terminal; $0.model.lyricBackground = .cover }),
            ("lock-lyrics-cinematic", { $0.kind = .lock; $0.model.sceneMode = .lyrics; $0.model.lyricStyle = .stars; $0.model.lyricBackground = .cinematic }),
            ("lock-turntable-swap", { h in
                h.kind = .lock; h.model.sceneMode = .record; h.model.recordPresentation = .turntable
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { h.model.loadFixture(track: next, artwork: nil, lyrics: lines, loading: true) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { h.model.loadFixture(track: next, artwork: art2, lyrics: lines) }
            }),
            // Bellek provası: `--churn N` kez art arda şarkı değişir (her biri önce kapaksız, 0,4 sn sonra kapaklı).
            // Uzun dinlemede birikebilecek görüntüleri kısa sürede ortaya çıkarmak için.
            ("lock-turntable-churn", { h in
                h.kind = .lock; h.model.sceneMode = .record; h.model.recordPresentation = .turntable
                let count = Int(value("--churn") ?? "") ?? 40
                for i in 0..<count {
                    let t = 1.0 + Double(i) * 1.2
                    let song = Track(id: "fixture:churn-\(i)", title: "Prova \(i)", artist: track.artist, album: "Prova", duration: track.duration, position: 0, playing: true, source: .spotify)
                    DispatchQueue.main.asyncAfter(deadline: .now() + t) { h.model.loadFixture(track: song, artwork: nil, lyrics: lines, loading: true) }
                    DispatchQueue.main.asyncAfter(deadline: .now() + t + 0.4) {
                        h.model.loadFixture(track: song, artwork: i.isMultiple(of: 2) ? art : (art2 ?? art), lyrics: lines)
                        print("CHURN \(i + 1)/\(count)"); fflush(stdout)
                    }
                }
            }),
            ("lock-record-frosted", { $0.model.sceneMode = .record; $0.model.glass = .frosted }), ("lock-record-dark", { $0.model.glass = .dark }),
            ("desk-turntable", { $0.model.glass = .liquid; $0.kind = .desktop; $0.model.desktopStyle = .turntable }),
            ("desk-sleeve", { $0.model.desktopStyle = .sleeve }), ("desk-aura", { $0.model.desktopStyle = .aura }),
            ("lyrics-bigwords", { $0.kind = .lyrics; $0.model.lyricBackground = .black; $0.model.lyricStyle = .bigWords }),
            ("lyrics-lens", { $0.model.lyricStyle = .lens }), ("lyrics-stars", { $0.model.lyricStyle = .stars }),
            ("lyrics-terminal", { $0.model.lyricStyle = .terminal }), ("lyrics-aura", { $0.model.lyricStyle = .bigWords; $0.model.lyricBackground = .aura }),
            ("glow-rim", { $0.kind = .glow; $0.model.glowStyle = .rim }), ("glow-edges", { $0.model.glowStyle = .edges }),
            ("glow-corners", { $0.model.glowStyle = .corners }), ("glow-sides", { $0.model.glowStyle = .sides }),
            ("settings-now", { $0.kind = .settings; $0.model.page = .nowPlaying }), ("settings-lock", { $0.model.page = .lock }),
            ("settings-desktop", { $0.model.page = .desktop }), ("settings-lyrics", { $0.model.page = .lyrics }),
            ("settings-glow", { $0.model.page = .glow }), ("settings-general", { $0.model.page = .general })
        ]
        if let only = value("--only") { steps = steps.filter { $0.0.hasPrefix(only) || $0.0 == "lock-record" && only == "x" } }
        // Hareketi incelemek için: her adımda işaret dosyası silinene kadar beklenir (en çok `--hold` saniye).
        holdTries = Int((Double(value("--hold") ?? "") ?? 8) * 10)
        advance()
    }
    var kind = Kind.lock
    private var holdTries = 80
    enum Kind { case lock, desktop, lyrics, glow, settings }
    private var steps: [(String, (SnapshotHarness) -> Void)] = []
    var onKind: ((Kind) -> Void)?

    private func advance() {
        guard !steps.isEmpty else { print("SNAPSHOT_DONE"); fflush(stdout); NSApp.terminate(nil); return }
        let (name, apply) = steps.removeFirst()
        if name.hasPrefix("lyrics-") { kind = .lyrics } else if name.hasPrefix("desk-") { kind = .desktop } else if name.hasPrefix("glow-") { kind = .glow } else if name.hasPrefix("settings-") { kind = .settings } else { kind = .lock }
        apply(self); onKind?(kind)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.3) { [self] in
            let marker = folder.appendingPathComponent("ready-\(name)-\(window?.windowNumber ?? 0)")
            FileManager.default.createFile(atPath: marker.path, contents: nil)
            // Yakalayan betik işaret dosyasını silince sıradaki sahneye geç.
            poll(marker)
        }
    }
    private func poll(_ marker: URL, tries: Int = 0) {
        if !FileManager.default.fileExists(atPath: marker.path) || tries > holdTries { advance(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [self] in poll(marker, tries: tries + 1) }
    }
}

private struct SnapshotStage: View {
    @ObservedObject var model: AppModel
    let harness: SnapshotHarness
    @State private var kind = SnapshotHarness.Kind.lock
    var body: some View {
        ZStack {
            switch kind {
            case .lock:
                LinearGradient(colors: [Color(red: 0.16, green: 0.24, blue: 0.42), Color(red: 0.42, green: 0.36, blue: 0.4), Color(red: 0.1, green: 0.12, blue: 0.2)], startPoint: .top, endPoint: .bottom)
                LockBackdropScene(model: model)
                PlayerSceneView(model: model)
            case .desktop: DesktopSceneView(model: model)
            case .lyrics: LyricsStage(model: model)
            case .settings:
                Color.black
                SettingsView(model: model).frame(width: 700, height: 746).clipShape(RoundedRectangle(cornerRadius: 14)).position(x: 400, y: 420)
            case .glow:
                Color(red: 0.016, green: 0.012, blue: 0.035)
                // Ana ekranın gerçek çentiği ve kayıtsız tahmini ritim (gerçek kilit paneliyle aynı çizici).
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { _ in
                    let rhythm = model.rhythmSample()
                    BeatGlowPreview(settings: .init(style: model.glowStyle, thickness: model.glowThickness, brightness: model.glowBrightness, colors: model.glowColors, reducedMotion: false,
                                                    notch: NSScreen.main.flatMap(WindowCoordinator.notchRect)),
                                    level: CGFloat(rhythm.level), bass: CGFloat(rhythm.bass), detail: CGFloat(rhythm.detail), phase: CGFloat(rhythm.phase), impact: CGFloat(rhythm.impact))
                }
            }
        }
        .frame(width: 1710, height: 1107).environment(\.colorScheme, .dark)
        .onAppear { kind = harness.kind; harness.onKind = { kind = $0 } }
    }
}
