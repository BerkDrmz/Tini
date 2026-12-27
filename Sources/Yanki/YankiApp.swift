import AppKit
import Combine
import SwiftUI
import YankiCore

@main @MainActor struct YankiApplication {
    static func main() {
        AppPreferences.migrate()
        let app = NSApplication.shared
        if CommandLine.arguments.contains("--prepare-vocal-model") {
            app.setActivationPolicy(.prohibited)
            Task {
                do {
                    try await LocalVocalDecoder().prepare { _ in }
                    print("{\"modelReady\":true,\"engine\":\"WhisperKit large-v3-turbo\",\"localOnly\":true}"); fflush(stdout)
                } catch {
                    print("{\"modelReady\":false,\"errorCode\":\((error as NSError).code)}"); fflush(stdout)
                }
                NSApp.terminate(nil)
            }
            app.run(); return
        }
        if CommandLine.arguments.contains("--probe-lrcmux") {
            app.setActivationPolicy(.prohibited)
            func value(_ name: String) -> String? {
                CommandLine.arguments.firstIndex(of: name).flatMap { CommandLine.arguments.indices.contains($0 + 1) ? CommandLine.arguments[$0 + 1] : nil }
            }
            let track = Track(id: "lrcmux-probe", title: value("--fixture-title") ?? "", artist: value("--fixture-artist") ?? "", album: value("--fixture-album") ?? "", duration: Double(value("--fixture-duration") ?? "") ?? 0, position: 0, playing: false, source: .spotify)
            Task {
                var report: [String: Any] = ["provider": "LRCMux", "requiresKey": false, "found": false]
                do {
                    if let result = try await LrcmuxLyricsClient().find(track: track, refresh: true) {
                        report["found"] = true; report["lines"] = result.parsed.lines.count
                        report["timing"] = result.parsed.timingQuality.rawValue
                        report["firstTime"] = result.parsed.lines.first?.time
                        report["lastTime"] = result.parsed.lines.last?.time
                        report["source"] = result.sourceName
                        report["sourceURL"] = result.sourceURL.absoluteString
                    }
                } catch { report["error"] = "Free source lookup did not complete" }
                if let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]), let text = String(data: data, encoding: .utf8) { print(text); fflush(stdout) }
                NSApp.terminate(nil)
            }
            app.run(); return
        }
        if CommandLine.arguments.contains("--probe-unison") {
            app.setActivationPolicy(.prohibited)
            func value(_ name: String) -> String? {
                CommandLine.arguments.firstIndex(of: name).flatMap { CommandLine.arguments.indices.contains($0 + 1) ? CommandLine.arguments[$0 + 1] : nil }
            }
            let track = Track(id: "unison-probe", title: value("--fixture-title") ?? "", artist: value("--fixture-artist") ?? "", album: value("--fixture-album") ?? "", duration: Double(value("--fixture-duration") ?? "") ?? 0, position: 0, playing: false, source: .spotify)
            Task {
                var report: [String: Any] = ["provider": "Unison", "requiresKey": false, "found": false]
                do {
                    if let result = try await UnisonLyricsClient().find(track: track, refresh: true) {
                        report["found"] = true; report["lines"] = result.parsed.lines.count
                        report["words"] = result.parsed.wordLines.flatMap(\.words).count
                        report["timing"] = result.parsed.timingQuality.rawValue
                        report["firstTime"] = result.parsed.lines.first?.time
                        report["lastTime"] = result.parsed.lines.last?.time
                        report["sourceURL"] = result.credit.sourceURL.absoluteString
                    }
                } catch { report["error"] = "Free source lookup did not complete" }
                if let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]), let text = String(data: data, encoding: .utf8) { print(text); fflush(stdout) }
                NSApp.terminate(nil)
            }
            app.run(); return
        }
        if CommandLine.arguments.contains("--diagnostics") {
            let bridge = LockScreenBridge()
            let data: [String: Any] = [
                "app": "Tını", "version": AppInfo.version, "system": ProcessInfo.processInfo.operatingSystemVersionString,
                "lockBridge": bridge.diagnostics(),
                "lockSpaceCreation": CommandLine.arguments.contains("--probe-lock") ? bridge.probe() : false,
                "screenAudioPermission": CGPreflightScreenCaptureAccess(),
                "spotifyInstalled": NSWorkspace.shared.urlForApplication(withBundleIdentifier: MusicSource.spotify.bundleID) != nil,
                "musicInstalled": NSWorkspace.shared.urlForApplication(withBundleIdentifier: MusicSource.music.bundleID) != nil
            ]
            if let json = try? JSONSerialization.data(withJSONObject: data, options: [.prettyPrinted, .sortedKeys]), let text = String(data: json, encoding: .utf8) { print(text) }
            bridge.teardown(); return
        }
        if let bundleID = Bundle.main.bundleIdentifier,
           let existing = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
            existing.activate(options: [.activateAllWindows]); return
        }
        app.setActivationPolicy(DockPresence.policy(showInDock: Defaults.bool(DockPresence.key, true)))
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var model: AppModel!
    private var windows: WindowCoordinator!
    private var mainWindow: NSWindow!
    private var statusItem: NSStatusItem!
    private var harness: SnapshotHarness?
    private var dockWatch: AnyCancellable?

    func applicationDidFinishLaunching(_ notification: Notification) {
        model = AppModel(); buildMenu()
        if let index = CommandLine.arguments.firstIndex(of: "--snapshot"), CommandLine.arguments.indices.contains(index + 1) {
            NSApp.setActivationPolicy(.accessory)
            harness = SnapshotHarness(model: model, folder: URL(fileURLWithPath: CommandLine.arguments[index + 1], isDirectory: true)); harness?.run(); return
        }
        mainWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 746), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        mainWindow.title = "Tını"; mainWindow.titleVisibility = .hidden; mainWindow.titlebarAppearsTransparent = true
        mainWindow.isReleasedWhenClosed = false; mainWindow.isMovableByWindowBackground = true
        mainWindow.contentMinSize = NSSize(width: 682, height: 620)
        mainWindow.backgroundColor = NSColor(Theme.paper)
        mainWindow.appearance = NSAppearance(named: .darkAqua)
        mainWindow.contentView = NSHostingView(rootView: SettingsView(model: model).ignoresSafeArea())
        mainWindow.delegate = self; mainWindow.setFrameAutosaveName("TiniSettingsWindow")
        mainWindow.center()
        if !CommandLine.arguments.contains("--background") { showWindow() }
        windows = WindowCoordinator(model: model)
        if CommandLine.arguments.contains("--live") { model.connect() }
        // Yalnızca ölçüm ve geliştirme için: kilit sahnesini masaüstünde gösterir. Gerçek kilit testi değildir.
        if CommandLine.arguments.contains("--stage-lock") { windows.staging = true }
        if let index = CommandLine.arguments.firstIndex(of: "--stage-mode"), CommandLine.arguments.indices.contains(index + 1), let raw = Int(CommandLine.arguments[index + 1]), let mode = SceneMode(rawValue: raw) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [model] in model?.sceneMode = mode }
        }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "opticaldisc", accessibilityDescription: "Tını")
        let menu = NSMenu()
        menu.addItem(item("Ayarlar…", #selector(showWindow), key: ""))
        menu.addItem(.separator())
        menu.addItem(item("Oynat / duraklat", #selector(togglePlayback), key: ""))
        menu.addItem(item("Önceki şarkı", #selector(previousTrack), key: ""))
        menu.addItem(item("Sonraki şarkı", #selector(nextTrack), key: ""))
        menu.addItem(.separator())
        menu.addItem(item("Mini çalar", #selector(toggleMini), key: ""))
        menu.addItem(.separator())
        menu.addItem(item("Tını’dan çık", #selector(quit), key: "q"))
        statusItem.menu = menu
        dockWatch = model.$showInDock.dropFirst().removeDuplicates().sink { [weak self] show in self?.applyDockPresence(show) }
        AppLog.write("app-launched")
    }
    private func item(_ title: String, _ action: Selector, key: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key); item.target = self; return item
    }
    private func buildMenu() {
        let bar = NSMenu()
        let root = NSMenuItem(title: "Tını", action: nil, keyEquivalent: ""); let appMenu = NSMenu(title: "Tını")
        let about = NSMenuItem(title: "Tını Hakkında", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        about.target = NSApplication.shared; appMenu.addItem(about)
        appMenu.addItem(.separator()); appMenu.addItem(item("Tını’yı gizle", #selector(hide), key: "h"))
        appMenu.addItem(.separator()); appMenu.addItem(item("Tını’dan çık", #selector(quit), key: "q"))
        root.submenu = appMenu; bar.addItem(root)
        let windowItem = NSMenuItem(title: "Pencere", action: nil, keyEquivalent: "")
        let menu = NSMenu(title: "Pencere")
        menu.addItem(item("Ayarlar", #selector(showWindow), key: ","))
        menu.addItem(item("Mini çalar", #selector(toggleMini), key: "m"))
        menu.addItem(item("Pencereyi kapat", #selector(closeWindow), key: "w"))
        windowItem.submenu = menu; bar.addItem(windowItem)
        NSApplication.shared.mainMenu = bar
    }
    /// Dock simgesini açıp kapatır. Politika değişince macOS uygulamayı geri plana atabildiği için
    /// açık olan ayarlar penceresi yeniden öne getirilir.
    private func applyDockPresence(_ show: Bool) {
        let wasVisible = mainWindow?.isVisible == true
        NSApp.setActivationPolicy(DockPresence.policy(showInDock: show))
        AppLog.write("dock-presence: \(show)")
        guard wasVisible else { return }
        DispatchQueue.main.async { [weak self] in self?.showWindow() }
    }
    @objc func showWindow() { mainWindow?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true) }
    @objc private func togglePlayback() { model.command(.toggle) }
    @objc private func nextTrack() { model.command(.next) }
    @objc private func previousTrack() { model.command(.previous) }
    @objc private func toggleMini() { model.miniEnabled.toggle() }
    @objc private func hide() { NSApp.hide(nil) }
    @objc private func closeWindow() { NSApp.keyWindow?.performClose(nil) }
    @objc private func quit() { NSApp.terminate(nil) }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { showWindow(); enforceDockPresence(); return true }
    func applicationDidBecomeActive(_ notification: Notification) { enforceDockPresence() }
    /// Paket `LSUIElement` olarak işaretli; Dock simgesini yalnızca bu tercih belirler. Finder / Spotlight ile yeniden
    /// açma gibi durumlarda sistem politikayı değiştirirse istenen duruma geri döndürülür.
    private func enforceDockPresence() {
        guard let model, harness == nil else { return }
        let wanted = DockPresence.policy(showInDock: model.showInDock)
        if NSApp.activationPolicy() != wanted { NSApp.setActivationPolicy(wanted) }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) { model.audio.stop(); model.diary.finish(); model.lyricsService.cancel(); model.pulseProfiles.cancel(); windows?.shutdown(); SystemAudioControls.shared.shutdown(); AudioEqualizer.shared.stop() }
}

/// Dock'ta görünme tercihi. Paket `LSUIElement` olduğundan açılışta `.regular` istenmezse Dock simgesi çıkmaz.
/// Menü çubuğu simgesi her durumda kalır; Tını'ya her zaman oradan ulaşılır.
enum DockPresence {
    static let key = "showInDock"
    static func policy(showInDock: Bool) -> NSApplication.ActivationPolicy { showInDock ? .regular : .accessory }
}
