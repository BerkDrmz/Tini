import AppKit
import AVFoundation
import CoreGraphics
import SwiftUI

/// Counts only event times. Character strings, text fields, and key contents are never read.
@MainActor final class TypingCompanion: ObservableObject {
    @Published private(set) var enabled = false
    @Published private(set) var globalEnabled = false
    @Published private(set) var approximateWordsPerMinute = 0
    @Published private(set) var keyCount = 0
    @Published private(set) var error: String?
    @Published var soundsEnabled = false
    @Published var volume = 0.12
    @Published var soundStyle = 0
    private var localMonitor: Any?
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var times: [Date] = []
    private var firstEvent: Date?
    private var timer: Timer?
    private let click = TypingClickSound()

    func startLocal() {
        guard !enabled else { return }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let keyCode = event.keyCode
            let shortcut = !event.modifierFlags.intersection([.command, .control]).isEmpty
            let repeated = event.isARepeat
            MainActor.assumeIsolated { self?.record(keyCode: keyCode, shortcut: shortcut, repeated: repeated) }
            return event
        }
        guard localMonitor != nil else { error = "Tını içindeki tuş sayacı başlatılamadı."; return }
        enabled = true; error = nil
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.updateRate(at: Date()) } }
    }

    /// Called only by the explicit "other apps" action in the UI.
    func enableOtherApplications() {
        if !enabled { startLocal() }
        guard enabled, !globalEnabled else { return }
        guard CGPreflightListenEventAccess() || CGRequestListenEventAccess() else {
            error = "Diğer uygulamalarda sayım için macOS Girdi İzleme izni gerekiyor. İzni verdikten sonra bu düğmeye yeniden bas."; return
        }
        let callback: CGEventTapCallBack = { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let model = Unmanaged<TypingCompanion>.fromOpaque(context).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                Task { @MainActor [weak model] in
                    if let tap = model?.eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
                }
            } else if type == .keyDown {
                // Deliberately never request .keyboardEventUnicodeString or NSEvent.characters.
                let code = UInt16(clamping: event.getIntegerValueField(.keyboardEventKeycode))
                let shortcut = event.flags.contains(.maskCommand) || event.flags.contains(.maskControl)
                let repeated = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
                Task { @MainActor [weak model] in
                    guard !NSApp.isActive else { return } // local monitor handles this app; avoid double counts.
                    model?.record(keyCode: code, shortcut: shortcut, repeated: repeated)
                }
            }
            return Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: CGEventMask(1) << CGEventType.keyDown.rawValue, callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            error = "Tuş sayacı diğer uygulamalara bağlanamadı. Girdi İzleme iznini kontrol edip Tını’yı yeniden aç."; return
        }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap); error = "Tuş sayacı başlatılamadı."; return
        }
        eventTap = tap; runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        globalEnabled = true; error = nil
    }

    func stop() {
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }; localMonitor = nil
        if let eventTap { CGEvent.tapEnable(tap: eventTap, enable: false); CFMachPortInvalidate(eventTap) }; eventTap = nil
        if let runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes) }; runLoopSource = nil
        timer?.invalidate(); timer = nil; enabled = false; globalEnabled = false
        approximateWordsPerMinute = 0; times = []; firstEvent = nil; click.stop()
    }
    func resetCount() { keyCount = 0; times = []; firstEvent = nil; approximateWordsPerMinute = 0 }
    private func record(keyCode: UInt16, shortcut: Bool, repeated: Bool) {
        guard enabled, !LockScreenBridge.sessionIsLocked, !shortcut, !repeated, Self.printingKeys.contains(keyCode) else { return }
        let date = Date(); if firstEvent == nil { firstEvent = date }
        keyCount += 1; times.append(date)
        if times.count > 5000 { times.removeFirst(times.count - 5000) }
        updateRate(at: date)
        if soundsEnabled { click.play(style: soundStyle, volume: Float(min(0.6, max(0, volume)))) }
    }
    private func updateRate(at now: Date) {
        times.removeAll { now.timeIntervalSince($0) > 60 }
        guard !times.isEmpty, let firstEvent else { approximateWordsPerMinute = 0; return }
        let interval = min(60, max(5, now.timeIntervalSince(firstEvent)))
        approximateWordsPerMinute = Int((Double(times.count) / 5) * 60 / interval)
    }
    private static let printingKeys: Set<UInt16> = Set(0...50).subtracting([36, 48]).union([65, 67, 69, 75, 78, 81, 82, 83, 84, 85, 86, 87, 88, 89, 91, 92])
}

@MainActor private final class TypingClickSound {
    private var players: [Int: [AVAudioPlayer]] = [:]
    private var voiceIndex = 0
    func play(style: Int, volume: Float) {
        let style = min(2, max(0, style))
        if players[style] == nil {
            let data = Self.wave(style: style)
            players[style] = (0..<4).compactMap { _ in
                guard let player = try? AVAudioPlayer(data: data) else { return nil }
                player.prepareToPlay(); return player
            }
        }
        guard let voices = players[style], !voices.isEmpty else { return }
        let player = voices[voiceIndex % voices.count]; voiceIndex += 1
        player.currentTime = 0; player.volume = volume; player.play()
    }
    func stop() { players.values.flatMap { $0 }.forEach { $0.stop() } }
    private static func wave(style: Int) -> Data {
        let rate = 44_100, count = style == 2 ? 1323 : 882
        var pcm = Data(); var seed: UInt32 = 0x6A09E667
        for i in 0..<count {
            let t = Double(i) / Double(rate)
            seed = 1664525 &* seed &+ 1013904223
            let noise = Double(Int32(bitPattern: seed)) / Double(Int32.max)
            let decay = exp(-t * [280.0, 190.0, 150.0][style])
            let tone = sin(2 * .pi * [1800.0, 1100.0, 700.0][style] * t)
            let value = Int16(max(-32767, min(32767, (noise * 0.18 + tone * 0.12) * decay * 32767))).littleEndian
            withUnsafeBytes(of: value) { pcm.append(contentsOf: $0) }
        }
        var result = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) { var little = value.littleEndian; withUnsafeBytes(of: &little) { result.append(contentsOf: $0) } }
        append(UInt32(36 + pcm.count)); result.append(Data("WAVEfmt ".utf8)); append(UInt32(16))
        append(UInt16(1)); append(UInt16(1)); append(UInt32(rate)); append(UInt32(rate * 2)); append(UInt16(2)); append(UInt16(16))
        result.append(Data("data".utf8)); append(UInt32(pcm.count)); result.append(pcm)
        return result
    }
}

struct TypingCompanionView: View {
    @StateObject private var model = TypingCompanion()
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Label("Yazı arkadaşı", systemImage: "keyboard").font(.system(size: 12, weight: .semibold))
                Spacer()
                Toggle("Tuş sayacı", isOn: Binding(get: { model.enabled }, set: { $0 ? model.startLocal() : model.stop() })).labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text("\(model.approximateWordsPerMinute)").font(.system(size: 30, weight: .light, design: .rounded)).monospacedDigit()
                Text("yaklaşık kelime / dk").font(.system(size: 10)).foregroundStyle(Theme.muted)
            }
            Text(model.globalEnabled ? "Diğer uygulamalardaki tuş vuruşları da sayılıyor." : "Açıldığında önce yalnızca Tını içindeki tuş vuruşları sayılır.")
                .font(.system(size: 10)).foregroundStyle(Theme.muted).lineSpacing(3)
            if model.enabled && !model.globalEnabled {
                Button("Diğer uygulamalarda da say") { model.enableOtherApplications() }.buttonStyle(PillButton())
            }
            Toggle("Özgün tuş sesleri", isOn: $model.soundsEnabled).font(.system(size: 11)).toggleStyle(.switch).controlSize(.small).disabled(!model.enabled)
            if model.soundsEnabled {
                Picker("Tuş sesi", selection: $model.soundStyle) { Text("Yumuşak").tag(0); Text("Mekanik").tag(1); Text("Tok").tag(2) }.pickerStyle(.segmented).labelsHidden()
                HStack { Text("Ses düzeyi").font(.system(size: 10)); Slider(value: $model.volume, in: 0...0.6).controlSize(.mini).accessibilityLabel("Tuş sesi düzeyi") }
            }
            Text("Harfler, yazılan metin ve parolalar okunmaz veya kaydedilmez. Hız, beş vuruş ≈ bir kelime hesabıyla tahmin edilir.")
                .font(.system(size: 10)).foregroundStyle(Theme.muted).lineSpacing(3)
            if let error = model.error { Text(error).font(.system(size: 10)).foregroundStyle(Theme.orange).lineSpacing(3) }
            HStack {
                Text("\(model.keyCount) vuruş").font(.system(size: 10)).foregroundStyle(Theme.muted).monospacedDigit()
                Spacer()
                Button("Sıfırla") { model.resetCount() }.font(.system(size: 10)).buttonStyle(.plain).foregroundStyle(Theme.muted)
            }
        }.foregroundStyle(Theme.ink).onDisappear { model.stop() }
    }
}
