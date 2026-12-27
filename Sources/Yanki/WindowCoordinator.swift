import AppKit
import Combine
import QuartzCore
import SwiftUI
import YankiCore

/// Klavye odağı almayan, etkinleşmeyen panel. Kilit ekranında parola alanının odağını bozmaz.
final class PassivePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The desktop-only diagnostic scene can receive focus for native pointer tests.
/// Real lock panels remain nonactivating and can never become key.
private final class StagingPlayerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Oynatıcının durduğu bant: ekranın orta bölümü. Saat (üst) ve parola / Touch ID (alt) alanlarına girmez.
enum PlayerBand {
    static func frame(in screen: CGRect) -> CGRect {
        // Üstten ölçülen oranlar: 0,235 … 0,83 (referans penceresi 264…879 / 1107, ipucu satırı dahil).
        let top = screen.height * 0.235, bottom = screen.height * 0.83
        let inset = screen.width * 0.076
        return CGRect(x: screen.minX + inset, y: screen.maxY - bottom, width: screen.width - inset * 2, height: bottom - top)
    }
    /// Bandın sol üst köşesinin, ekranın sol üst köşesine göre konumu (üst-orijinli).
    static func origin(in screen: CGSize) -> CGPoint { CGPoint(x: screen.width * 0.076, y: screen.height * 0.235) }
    static func scenePoint(local: CGPoint, bandHeight: CGFloat, flipped: Bool, screen: CGSize) -> CGPoint {
        let origin = origin(in: screen)
        return CGPoint(x: local.x + origin.x, y: (flipped ? local.y : bandHeight - local.y) + origin.y)
    }
}

/// Kart, kapak, plak ve elle gezilen söz sütunu dışındaki bant fareyi yakalamaz.
@MainActor private final class PlayerHostingView: NSHostingView<AnyView> {
    weak var model: AppModel?
    var screenSize = CGSize.zero
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let model else { return nil }
        let local = superview.map { convert(point, from: $0) } ?? point
        let layout = model.lockLayout(in: screenSize)
        let scenePoint = PlayerBand.scenePoint(local: local, bandHeight: bounds.height, flipped: isFlipped, screen: screenSize)
        guard layout.isInteractive(scenePoint, lyricsInteractive: model.sceneMode == .lyrics || (!model.plainLyrics.isEmpty && model.lyrics.isEmpty) || model.lyricsService.attributionID != nil || model.lyricsService.unisonCredit != nil || model.lyricsService.lrcmuxSourceName != nil) else { return nil }
        return super.hitTest(point)
    }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Oynatıcı sahnesini tam ekran koordinatlarında çizip yalnızca bant bölümünü gösterir.
struct BandedPlayerScene: View {
    @ObservedObject var model: AppModel
    let screen: CGSize
    var body: some View {
        let origin = PlayerBand.origin(in: screen)
        PlayerSceneView(model: model).frame(width: screen.width, height: screen.height)
            .offset(x: -origin.x, y: -origin.y)
            .frame(width: screen.width - origin.x * 2, height: screen.height * (0.83 - 0.235), alignment: .topLeading)
            .clipped().environment(\.colorScheme, .dark)
    }
}

/// Kilit ekranının arkasındaki katman: albüm arka planı ve saat. Fare almaz.
struct LockBackdropScene: View {
    var frameMonitor: StarFrameMonitor? = nil
    var pulseClock: StarPulseClock? = nil
    @ObservedObject var model: AppModel
    var body: some View {
        GeometryReader { g in
            let scale = LockSceneLayout(screen: g.size, mode: .record).scale
            let wordsFull = model.sceneMode == .lyrics && model.wordStylesFullScreen
            ZStack {
                if model.sceneMode == .lyrics && model.lyricBackground != .cover {
                    LyricsBackground(model: model, coverDim: 0.58, fullScreen: wordsFull).frame(width: g.size.width, height: g.size.height).transition(.opacity)
                } else {
                    // Tam ekran kelime stillerinde kapak, Needle kaydındaki gibi parlak kalır.
                    AlbumBackdrop(image: model.backdrop, dim: model.sceneMode == .lyrics ? (wordsFull ? 0.34 : 0.58) : 0.24, fadeBottom: false,
                                  tint: model.color, animated: !model.motionReduced)
                }
                if wordsFull {
                    // Saat (üst %25) ve parola alanı (alt %18) dışında kalan bant.
                    LyricsStage(model: model, embeddedBackground: false, band: 0.27...0.77, showsFooter: false, frameMonitor: frameMonitor, pulseClock: pulseClock)
                        .frame(width: g.size.width, height: g.size.height)
                        .transition(.opacity.animation(.easeInOut(duration: 0.5).delay(0.2)))
                }
                SceneClock(scale: scale, onLight: model.sceneMode == .lyrics && model.lyricBackground == .white)
                    .position(x: g.size.width / 2, y: g.size.height * 0.185)
                    .id(model.sceneMode).zIndex(2)
                    .transaction { $0.animation = nil }
            }.frame(width: g.size.width, height: g.size.height).clipped()
            .animation(model.motionReduced ? nil : SceneMotion.backdrop, value: model.sceneMode)
        }.ignoresSafeArea().environment(\.colorScheme, .dark).allowsHitTesting(false)
    }
}

@MainActor final class WindowCoordinator {
    private struct LockSet { var backdrop: NSPanel; var player: NSPanel; var glow: NSPanel?; var glowView: BeatGlowNSView? }
    private let model: AppModel
    private let bridge = LockScreenBridge()
    private var frameMonitor: StarFrameMonitor?
    private var lockSets: [LockSet] = []
    private var stageSets: [LockSet] = []
    /// Her ışık görünümünün ait olduğu ekran (çentik ölçüsü için).
    private var glowScreens: [ObjectIdentifier: NSScreen] = [:]
    private var desktopPanels: [NSPanel] = []
    private var deckPanels: [NSPanel] = []
    private var mini: NSPanel?
    private var subscriptions = Set<AnyCancellable>()
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var pollTimer: Timer?
    private var steadyTicker: FrameTicker?
    private let pulseClock = StarPulseClock()
    private var previouslyLocked = false
    private var lockTransitions = 0
    private var lockCounter = 0
    private var lastRuntimeWrite = Date.distantPast
    private let sleepGuard = PlaybackSleepGuard()
    private var systemSleeping = false
    private var displaySleeping = false
    private var envelope = BeatEnvelope()
    private var lastGlowPush = Date.distantPast
    private var glowMode: GlowPlaybackMode {
        GlowPlaybackMode(enabled: model.glowEnabled, playing: model.playing, locked: model.locked || staging, motion: model.glowMotion, audioRunning: model.audio.running)
    }
    var staging = false { didSet { reconcile() } }

    init(model: AppModel) {
        self.model = model
        model.objectWillChange.debounce(for: .milliseconds(40), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.reconcile() }.store(in: &subscriptions)
        model.audio.$levels.sink { [weak self] levels in self?.pushLevels(levels) }.store(in: &subscriptions)
        model.audio.$running.removeDuplicates().sink { [weak self] _ in DispatchQueue.main.async { self?.reconcile() } }.store(in: &subscriptions)

        let distributed = DistributedNotificationCenter.default()
        for name in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] {
            observers.append((distributed, distributed.addObserver(forName: .init(name), object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated { AppLog.write("notification: \(note.name.rawValue)"); self?.reconcile() }
            }))
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            observers.append((workspace, workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.systemSleeping = false; self?.displaySleeping = false
                    self?.model.poll()
                    // Uyanınca WindowServer alanları yeniden kurabildiği için kaplamalar birkaç kez yeniden yerleştirilir.
                    for delay in [0.15, 0.6, 1.4, 2.5] { DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self?.lockCounter = 0; self?.reconcile() } }
                }
            }))
        }
        observers.append((workspace, workspace.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.displaySleeping = true; self?.reconcile(); AppLog.write("screens-did-sleep") }
        }))
        observers.append((workspace, workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.systemSleeping = true; self?.sleepGuard.stop() }
        }))
        let center = NotificationCenter.default
        observers.append((center, center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.rebuild() } }))
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.reconcile() } }
        pollTimer?.tolerance = 0.3
        pollTimer?.tolerance = 0.3
        reconcile()
    }

    // MARK: Panel üretimi
    private func panel(frame: CGRect, title: String, level: Int, interactive: Bool, stagedInteractive: Bool = false) -> NSPanel {
        let panel: NSPanel = stagedInteractive
            ? StagingPlayerPanel(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            : PassivePanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = title; panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: level); panel.hidesOnDeactivate = false; panel.isReleasedWhenClosed = false
        panel.isMovable = false; panel.animationBehavior = .none; panel.isExcludedFromWindowsMenu = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        // Etkileşimli panellerde bu özelliğe hiç dokunulmaz: saydam pikseller tıklamayı alttaki pencereye bırakır.
        if !interactive { panel.ignoresMouseEvents = true }
        return panel
    }
    /// Finder keeps the rest of the desktop. Only the three physical buttons
    /// have small nonactivating pointer targets, and only in turntable mode.
    private func updateDeckPanels(visible: Bool) {
        guard visible else {
            if !deckPanels.isEmpty {
                deckPanels.forEach { $0.orderOut(nil); $0.close() }
                deckPanels.removeAll()
            }
            return
        }
        guard deckPanels.isEmpty else { return }
        for screen in NSScreen.screens {
            let deck = DesktopSceneLayout(screen: screen.frame.size).deck
            for control in DeckControl.allCases {
                let area = control.frame(in: deck)
                let frame = CGRect(x: screen.frame.minX + area.minX, y: screen.frame.maxY - area.maxY,
                                   width: area.width, height: area.height)
                let window = panel(frame: frame, title: "Tını · Pikap", level: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1, interactive: true)
                window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
                window.contentView = NSHostingView(rootView: DeckButton(model: model, control: control))
                window.orderFrontRegardless()
                deckPanels.append(window)
            }
        }
    }

    private func glowSettings(for screen: NSScreen? = nil) -> BeatGlowNSView.Settings {
        BeatGlowNSView.Settings(style: model.glowStyle, thickness: model.glowThickness, brightness: model.glowBrightness, colors: model.glowColors, reducedMotion: model.motionReduced,
                                cornerRadius: 0, notch: screen.flatMap(Self.notchRect))
    }
    /// Ekranın kamera çentiği (varsa), ışık panelinin koordinatlarında (y aşağı doğru).
    static func notchRect(for screen: NSScreen) -> CGRect? {
        let top = screen.safeAreaInsets.top
        guard top > 0, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea else { return nil }
        let global = left.minX >= screen.frame.minX - 0.5 && right.maxX <= screen.frame.maxX + 0.5
        let originX = global ? screen.frame.minX : 0
        let minX = left.maxX - originX, maxX = right.minX - originX
        guard maxX - minX > 20, maxX - minX < screen.frame.width / 2 else { return nil }
        return CGRect(x: minX, y: 0, width: maxX - minX, height: top)
    }
    private func makeLockSet(for screen: NSScreen, staged: Bool) -> LockSet {
        let base = staged ? Int(CGWindowLevelForKey(.floatingWindow)) : 999
        let backdrop = panel(frame: screen.frame, title: "Tını · Kilit arka planı", level: base, interactive: false)
        let monitor = !staged && frameMonitor == nil ? StarFrameMonitor() : nil
        if let monitor { frameMonitor = monitor }
        backdrop.contentView = NSHostingView(rootView: LockBackdropScene(frameMonitor: monitor, pulseClock: pulseClock, model: model))
        let band = PlayerBand.frame(in: screen.frame)
        let player = panel(frame: band, title: "Tını · Kilit çaları", level: base + 1, interactive: true, stagedInteractive: staged)
        let host = PlayerHostingView(rootView: AnyView(BandedPlayerScene(model: model, screen: screen.frame.size)))
        host.model = model; host.screenSize = screen.frame.size
        player.contentView = host
        var set = LockSet(backdrop: backdrop, player: player)
        // Keep a hidden glow layer ready so enabling lights while the lock scene is
        // already visible also works, without rebuilding the interactive player.
        let glow = panel(frame: screen.frame, title: "Tını · Kilit ışıkları", level: base + 2, interactive: false)
        let view = BeatGlowNSView(frame: CGRect(origin: .zero, size: screen.frame.size)); view.configure(glowSettings(for: screen))
        glowScreens[ObjectIdentifier(view)] = screen
        view.setLevel(envelope.level, presence: envelope.presence)
        glow.alphaValue = glowMode != .hidden ? 1 : 0
        glow.contentView = view; set.glow = glow; set.glowView = view
        for window in [backdrop, player, set.glow].compactMap({ $0 }) where !staged { window.canBecomeVisibleWithoutLogin = true }
        return set
    }
    private func close(_ sets: inout [LockSet]) {
        for set in sets { if let view = set.glowView { glowScreens[ObjectIdentifier(view)] = nil } }
        for set in sets { [set.backdrop, set.player, set.glow].compactMap { $0 }.forEach { $0.orderOut(nil); $0.close() } }
        sets = []
    }
    private func show(_ sets: [LockSet]) {
        for set in sets { [set.backdrop, set.player, set.glow].compactMap { $0 }.filter { !$0.isVisible }.forEach { $0.orderFrontRegardless() } }
    }

    // MARK: Durum uzlaştırma
    func reconcile() {
        let locked = LockScreenBridge.sessionIsLocked
        let conflict = !NSRunningApplication.runningApplications(withBundleIdentifier: "app.needle.mac").isEmpty
        if model.locked != locked { model.locked = locked; AppLog.write("session-locked: \(locked)") }
        if model.conflictingApp != conflict { model.conflictingApp = conflict }
        let hasTrack = model.track != nil
        sleepGuard.update(playing: model.connected && model.playing && model.track?.id != Track.demo.id && !systemSleeping,
                          enabled: model.keepAwakeWhilePlaying,
                          lockVisible: locked && model.lockEnabled && bridge.available && !conflict && !displaySleeping)

        if locked != previouslyLocked {
            previouslyLocked = locked
            if locked {
                lockTransitions += 1; model.resetSceneForLock()
                if model.lockSound { NSSound(named: "Tink")?.play() }
            } else {
                if model.unlockSound { NSSound(named: "Pop")?.play() }
                if model.sceneMode != .record { model.sceneMode = .record }
            }
            clearLock()
        }
        updateAudioCapture()

        // Needle açıkken iki uygulamanın kaplamaları üst üste binmesin diye Tını bekler.
        if conflict {
            updateDeckPanels(visible: false)
            clearLock(); close(&stageSets); updateSteadyTimer(active: false); desktopPanels.forEach { $0.orderOut(nil) }; mini?.orderOut(nil)
            setStatus("Needle açık: üst üste binmemek için Tını bekliyor", visible: false)
            writeRuntimeState(locked: locked, conflict: true); return
        }

        // Kenar ışıkları yalnızca kilit sahnesinde oluşturulur.
        updateSteadyTimer(active: glowMode == .steady || glowMode == .pulse)

        // Masaüstü sahnesi
        updateDeckPanels(visible: model.desktopEnabled && model.desktopStyle == .turntable && !locked && hasTrack)
        if model.desktopEnabled && !locked && hasTrack {
            if desktopPanels.isEmpty {
                desktopPanels = NSScreen.screens.map { screen in
                    let window = panel(frame: screen.frame, title: "Tını · Masaüstü", level: Int(CGWindowLevelForKey(.desktopWindow)) + 1, interactive: false)
                    window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
                    window.contentView = NSHostingView(rootView: DesktopSceneView(model: model))
                    return window
                }
            }
            desktopPanels.filter { !$0.isVisible }.forEach { $0.orderFrontRegardless() }
        } else if !desktopPanels.isEmpty { desktopPanels.forEach { $0.orderOut(nil); $0.close() }; desktopPanels = [] }

        // Küçük oynatma kartı
        if model.miniEnabled && !locked {
            if mini == nil, let screen = NSScreen.main {
                let frame = CGRect(x: screen.visibleFrame.maxX - 350, y: screen.visibleFrame.minY + 30, width: 323, height: 140)
                let window = panel(frame: frame, title: "Tını · Mini çalar", level: Int(CGWindowLevelForKey(.floatingWindow)), interactive: true)
                window.isMovable = true; window.isMovableByWindowBackground = true
                window.contentView = NSHostingView(rootView: MiniPlayerView(model: model))
                window.setFrameAutosaveName("TiniMiniPlayer")
                mini = window
            }
            if mini?.isVisible != true { mini?.orderFrontRegardless() }
        } else { mini?.orderOut(nil) }

        // Sahne önizlemesi (yalnızca geliştirme ve ölçüm için; gerçek kilit testi yerine geçmez)
        if staging && !locked {
            let created = stageSets.isEmpty
            if stageSets.isEmpty { stageSets = NSScreen.main.map { [makeLockSet(for: $0, staged: true)] } ?? [] }
            for set in stageSets {
                set.glow?.alphaValue = glowMode != .hidden ? 1 : 0
                set.glowView?.configure(glowSettings(for: set.glowView.flatMap { glowScreens[ObjectIdentifier($0)] }))
            }
            show(stageSets)
            if created { stageSets.first?.player.makeKeyAndOrderFront(nil) }
        } else if !stageSets.isEmpty { close(&stageSets) }

        // Gerçek kilit ekranı
        let wantsPlayer = model.lockEnabled && hasTrack
        let wantsGlow = glowMode != .hidden
        if locked && bridge.available && (wantsPlayer || wantsGlow) {
            var changed = false
            if lockSets.isEmpty { lockSets = NSScreen.screens.map { makeLockSet(for: $0, staged: false) }; changed = true }
            for set in lockSets {
                set.player.alphaValue = wantsPlayer ? 1 : 0; set.backdrop.alphaValue = wantsPlayer ? 1 : 0
                set.glowView?.configure(glowSettings(for: set.glowView.flatMap { glowScreens[ObjectIdentifier($0)] }))
                set.glow?.alphaValue = wantsGlow ? 1 : 0
            }
            show(lockSets); lockCounter += 1
            if changed || lockCounter % 4 == 1 {
                let windows = lockSets.flatMap { [$0.backdrop, $0.player, $0.glow].compactMap { $0 } }
                let adopted = bridge.present(windows)
                setStatus(adopted ? "Kilit ekranında gösteriliyor" : "Kilit ekranı alanı açılamadı", visible: adopted)
            }
        } else if !lockSets.isEmpty { clearLock() }
        if !locked {
            setStatus(!bridge.available ? "Bu macOS sürümünde kilit ekranı desteklenmiyor" : model.lockEnabled ? "Hazır: müzik çalarken Mac kilitlenince görünür" : "Kapalı", visible: false)
        } else if !bridge.available {
            setStatus("Bu macOS sürümünde kilit ekranı desteklenmiyor", visible: false)
        }
        writeRuntimeState(locked: locked, conflict: false)
    }
    private func setStatus(_ text: String, visible: Bool) {
        if model.lockStatus != text { model.lockStatus = text }
        if model.lockVisible != visible { model.lockVisible = visible }
    }

    // MARK: Ses ve ışık
    private func updateAudioCapture() {
        model.vocalSync.update(track: model.track, lines: model.wordLines, wordTiming: model.lyricTiming == .actualWords,
                               estimatedLines: model.lyricsLinesEstimated,
                               sourceID: model.lyricsService.originURL?.absoluteString ?? "local", position: model.position(),
                               active: model.connected && model.playing && !model.conflictingApp,
                               audioRunning: model.audio.running, captureError: model.audio.error)
        let vocal = model.vocalSync.wantsAudio
        let needsSpectrum = model.connected && model.glowEnabled && model.playing && model.glowMotion == .audio && !model.conflictingApp
        model.audio.setSpectrumEnabled(needsSpectrum)
        let needed = vocal || needsSpectrum
        let bundleID = model.track?.source.bundleID
        let canStart: Bool
        if #available(macOS 14.2, *) { canStart = true } // Audio-only taps have their own system permission.
        else { canStart = vocal || CGPreflightScreenCaptureAccess() }
        if needed, model.audio.running || model.audio.starting, model.audio.capturedBundleID != bundleID { model.audio.stop() }
        if needed, !model.audio.running, !model.audio.starting, canStart, model.audio.error == nil { model.audio.start(bundleID: bundleID) }
        if !needed, model.audio.running || model.audio.starting { model.audio.stop() }
    }
    private func pushLevels(_ levels: AudioLevels) {
        guard model.glowEnabled, model.playing, model.glowMotion == .audio, model.audio.running else { return }
        envelope.update(levels)
        applyGlow()
    }
    private func applyGlow() {
        let level = envelope.level, presence = envelope.presence
        for set in lockSets.isEmpty ? stageSets : lockSets {
            set.glowView?.setLevel(level, presence: presence, bass: envelope.bass, detail: envelope.detail, phase: envelope.phase, impact: envelope.impact)
        }
    }
    private func updateSteadyTimer(active: Bool) {
        // Tahmini ritimde vuruşlar keskin görünsün diye saniyede 30 kez; sabit ışıkta 10 kez yeterli.
        // Ekran yenilemesine bağlı: bağımsız bir zamanlayıcı yenilemeyle kayarak kilitte ≈20 sn'lik CPU dalgası
        // yaratıyordu; ekran uyurken de hiç çalışmaz.
        let rate: Float = glowMode == .pulse ? 30 : 10
        if let ticker = steadyTicker, !active || ticker.rate != rate { ticker.invalidate(); steadyTicker = nil }
        if active, steadyTicker == nil {
            steadyTicker = FrameTicker(rate: rate, screen: NSScreen.main ?? NSScreen.screens.first) { [weak self] in
                guard let self else { return }
                if self.glowMode == .pulse {
                    let now = Date()
                    if self.model.sceneMode == .lyrics && self.model.wordStylesFullScreen {
                        self.pulseClock.tick(at: now)
                    }
                    self.envelope.estimated(self.model.rhythmSample(at: now), playing: self.model.playing)
                } else { self.envelope.steady(playing: self.model.playing) }
                self.applyGlow()
            }
        }
    }

    // MARK: Tanılama
    private func writeRuntimeState(locked: Bool, conflict: Bool) {
        guard Date().timeIntervalSince(lastRuntimeWrite) >= 0.8 else { return }
        lastRuntimeWrite = Date()
        let lockWindows = lockSets.flatMap { [$0.backdrop, $0.player, $0.glow].compactMap { $0 } }
        let timing = model.vocalSync.timingSummary
        let state: [String: Any] = [
            "onsetSampleCount": timing?.count ?? 0,
            "onsetMedianMs": timing?.medianMS as Any? ?? NSNull(),
            "onsetMeanAbsoluteMs": timing?.meanAbsoluteMS as Any? ?? NSNull(),
            "onsetP95Ms": timing?.p95MS as Any? ?? NSNull(),
            "version": AppInfo.version, "timestamp": Date().timeIntervalSince1970, "locked": locked, "conflict": conflict,
            "liveTrack": model.track != nil, "title": model.track?.title ?? "", "artist": model.track?.artist ?? "",
            "position": model.position(), "duration": model.track?.duration ?? 0,
            "playing": model.track?.playing ?? false, "source": model.track?.source.rawValue ?? "none",
            "artwork": model.artwork != nil, "palette": model.palette.count, "lyricsLines": model.lyrics.count,
            "systemAudio": model.audio.running, "glowLevel": Double(envelope.level), "glowPresence": Double(envelope.presence),
            "glowPhase": Double(envelope.phase), "glowImpact": Double(envelope.impact), "glowBeats": envelope.beatCount,
            "lyricBackground": model.lyricBackground.rawValue,
            "lyricsStatus": model.lyricsService.status.rawValue, "lyricsTiming": model.lyricTiming.rawValue,
            "lyricTimingAdjustment": model.lyricsService.timingAdjustment,
            "autoLyricSync": model.vocalSync.enabled, "vocalSyncStatus": model.vocalSync.status,
            "vocalSyncWindow": model.vocalSync.lastWindowSeconds,
            "vocalSyncAnalyses": model.vocalSync.analysisCount, "vocalSyncInterval": model.vocalSync.cadence.interval,
            "vocalSyncListening": model.vocalSync.listening, "vocalSyncCalibrated": model.vocalSync.calibrated,
            "vocalSyncAdjustment": model.vocalSync.adjustment, "vocalSyncWords": model.vocalSync.recognizedWords,
            "vocalSyncAnchors": model.vocalSync.matchedAnchors, "vocalSyncLanguage": model.vocalSync.language,
            "vocalSyncConfirmedAnchors": model.vocalSync.confirmedAnchors, "vocalSyncBestConfidence": model.vocalSync.bestConfidence,
            "vocalSyncAudioSeconds": model.vocalSync.feeder.snapshot().seconds, "vocalSyncAudioGap": model.vocalSync.feeder.snapshot().discontinuous,
            "vocalSyncTextMatches": model.vocalSync.matchReport.textMatches, "vocalSyncNearbyMatches": model.vocalSync.matchReport.nearbyMatches,
            "vocalSyncConfidentMatches": model.vocalSync.matchReport.confidentMatches, "vocalSyncTimedMatches": model.vocalSync.matchReport.timedMatches,
            "vocalSyncAmbiguousMatches": model.vocalSync.matchReport.ambiguousMatches,
            "vocalSyncErrorCode": model.vocalSync.lastErrorCode, "audioCaptureBundle": model.audio.capturedBundleID ?? "system",
            "preventIdleSystemSleep": sleepGuard.preventingSystemSleep, "preventIdleDisplaySleep": sleepGuard.preventingDisplaySleep,
            "lyricsOrigin": model.lyricsService.origin ?? "", "musixmatchConfigured": model.lyricsService.musixmatchConfigured, "plainLyricsAvailable": !model.plainLyrics.isEmpty,
            "starFrames": frameMonitor?.snapshot() ?? [:], "lyricStyle": model.lyricStyle.rawValue,
            "sceneMode": model.sceneMode.rawValue, "lockWindows": lockWindows.map { $0.windowNumber }, "lockAdopted": model.lockVisible,
            "lockTransitions": lockTransitions, "desktopPanels": desktopPanels.count, "glowPanels": 0,
            "glowMode": glowMode.rawValue, "glowColorSource": model.glowFromAlbum ? "album" : "manual",
            "pulseProfile": model.pulseProfiles.profile.rawValue,
            "recordPresentation": model.recordPresentation.rawValue, "recordSize": model.recordSize,
            "musicError": model.musicError ?? ""
        ]
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Tini", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: state, options: [.sortedKeys]).write(to: folder.appendingPathComponent("runtime-status.json"), options: .atomic)
        } catch { /* Tanılama yazımı oynatmayı asla kesmemeli. */ }
    }
    private func clearLock() { frameMonitor = nil; close(&lockSets); bridge.teardown(); lockCounter = 0 }
    private func rebuild() {
        updateDeckPanels(visible: false)
        clearLock(); close(&stageSets)
        desktopPanels.forEach { $0.orderOut(nil); $0.close() }; desktopPanels = []
        reconcile()
    }
    func shutdown() {
        updateDeckPanels(visible: false)
        model.vocalSync.stop()
        sleepGuard.stop()
        pollTimer?.invalidate(); steadyTicker?.invalidate(); clearLock(); close(&stageSets)
        desktopPanels.forEach { $0.close() }; mini?.close()
        observers.forEach { $0.0.removeObserver($0.1) }
    }
}

/// Masaüstünde sürüklenebilen küçük oynatma kartı; konumu saklanır.
struct MiniPlayerView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        ZStack {
            WindowDragHandle()
            card
        }
    }
    private var card: some View {
        PlayerCard(model: model, scale: 1, slot: 54, radius: 22, slotContent: AnyView(
            ArtworkView(image: model.artwork, missing: model.artworkMissing).clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .id(model.track?.id).transition(.opacity)))
            .animation(.easeInOut(duration: 0.4), value: model.track?.id)
    }
}

/// Kartın boş bölgelerinden tutup pencereyi sürüklemeyi sağlar; yeni konum otomatik saklanır.
struct WindowDragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Handle() }
    func updateNSView(_ view: NSView, context: Context) {}
    final class Handle: NSView {
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
}

/// Ekran yenilemesiyle aynı hizada çalışan kare sayacı (macOS 14 `NSScreen.displayLink`); ekran yoksa zamanlayıcıya düşer.
/// Bağlantı hedefini tutar: işi bitince `invalidate()` çağrılmalıdır.
@MainActor final class FrameTicker: NSObject {
    let rate: Float
    private var link: CADisplayLink?
    private var timer: Timer?
    private let action: @MainActor () -> Void

    init(rate: Float, screen: NSScreen?, action: @escaping @MainActor () -> Void) {
        self.rate = rate; self.action = action
        super.init()
        if let screen {
            let link = screen.displayLink(target: self, selector: #selector(step(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: rate == 30 ? rate : rate * 0.8, maximum: rate, preferred: rate)
            link.add(to: .main, forMode: .common); self.link = link
        } else {
            let timer = Timer(timeInterval: 1 / Double(rate), repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.action() } }
            RunLoop.main.add(timer, forMode: .common); self.timer = timer
        }
    }
    @objc private func step(_ link: CADisplayLink) { action() }
    func invalidate() { link?.invalidate(); link = nil; timer?.invalidate(); timer = nil }
}
