import AppKit
import AVFoundation
import CoreAudio
import SwiftUI
import YankiCore

/// A private per-player tap, never the default device. No effect until explicitly enabled.
@MainActor final class AudioEqualizer: ObservableObject {
    static let shared = AudioEqualizer()
    @Published private(set) var enabled = false
    @Published private(set) var error: String?
    @Published private(set) var status = "Ekolayzır kapalı"
    @Published var gains: [Double] = Array(repeating: 0, count: 5)
    private var pipeline: EqualizerPipeline?
    private var watchdog: Timer?
    let frequencies: [Float] = [65, 250, 1000, 4000, 12000]
    func setGain(_ value: Double, band: Int) {
        guard value.isFinite, gains.indices.contains(band) else { return }
        gains[band] = min(12, max(-12, value)); pipeline?.setGains(gains)
    }
    func start(source: MusicSource) {
        guard !enabled else { return }
        guard #available(macOS 14.2, *) else { error = "Ekolayzır macOS 14.2 veya üzerini gerektirir."; return }
        guard source == .spotify || source == .music,
              let process = NSRunningApplication.runningApplications(withBundleIdentifier: source.bundleID).first else { error = "Önce Spotify veya Apple Music’te bir şarkı çal."; return }
        do {
            let pipeline = EqualizerPipeline()
            try pipeline.start(pid: process.processIdentifier, gains: gains)
            self.pipeline = pipeline; enabled = true; error = nil
            status = "\(source.name) akışı bekleniyor · deneysel"
            watchdog = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let pipeline = self.pipeline else { return }
                    if pipeline.outputFailed { self.stop(); self.error = "Ses yolu durduğu için ekolayzır kapatıldı; özgün ses geri yüklendi." }
                    else if pipeline.hasRendered { self.status = "\(source.name) · 5 bant etkin · deneysel" }
                }
            }
        } catch { pipeline?.stop(); pipeline = nil; self.error = "Ekolayzır açılamadı: \(error.localizedDescription)" }
    }
    func stop() { watchdog?.invalidate(); watchdog = nil; pipeline?.stop(); pipeline = nil; enabled = false; status = "Ekolayzır kapalı" }
}

/// Capture and playback are owned by one serial queue; queued buffers are bounded.
private final class EqualizerPipeline: @unchecked Sendable {
    private let queue = DispatchQueue(label: "studio.tini.eq")
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let equalizer = AVAudioUnitEQ(numberOfBands: 5)
    private var tap: AudioObjectID = 0
    private var aggregate: AudioObjectID = 0
    private var proc: AudioDeviceIOProcID?
    private var description: CATapDescription?
    private var format: AVAudioFormat?
    private var queued = 0
    private var active = false
    private var switched = false
    private var outputDevice: AudioObjectID = 0
    private var started = Date()
    private var lastRender = Date.distantPast
    var hasRendered: Bool { queue.sync { switched } }
    var outputFailed: Bool {
        queue.sync {
            guard active else { return true }
            var current: AudioObjectID = 0
            var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
            var size = UInt32(MemoryLayout<AudioObjectID>.size)
            _ = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &current)
            return !engine.isRunning || current != outputDevice || Date().timeIntervalSince(lastRender == .distantPast ? started : lastRender) > 4
        }
    }
    @available(macOS 14.2, *) func start(pid: pid_t, gains: [Double]) throws {
        do {
            var processID: AudioObjectID = 0, pid = pid
            var size = UInt32(MemoryLayout<AudioObjectID>.size)
            var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
            try check(AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &processID))
            guard processID != 0 else { throw failure("Çalıcının ses süreci bulunamadı.") }
            let desc = CATapDescription(stereoMixdownOfProcesses: [processID])
            desc.name = "Tını Ekolayzır"; desc.isPrivate = true; desc.muteBehavior = .unmuted
            try check(AudioHardwareCreateProcessTap(desc, &tap)); description = desc
            var asbd = AudioStreamBasicDescription()
            address.mSelector = kAudioTapPropertyFormat; size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            try check(AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &asbd))
            guard let inputFormat = AVAudioFormat(streamDescription: &asbd), inputFormat.commonFormat == .pcmFormatFloat32,
                  inputFormat.channelCount == 2 else { throw failure("Bu ses biçimi desteklenmiyor.") }
            format = inputFormat
            let composition: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Tını EQ", kAudioAggregateDeviceUIDKey: "studio.tini.eq." + UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: true, kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: desc.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]]
            ]
            try check(AudioHardwareCreateAggregateDevice(composition as CFDictionary, &aggregate))
            address.mSelector = kAudioHardwarePropertyDefaultOutputDevice; size = UInt32(MemoryLayout<AudioObjectID>.size)
            try check(AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &outputDevice))
            engine.attach(player); engine.attach(equalizer)
            engine.connect(player, to: equalizer, format: inputFormat)
            engine.connect(equalizer, to: engine.mainMixerNode, format: inputFormat)
            let frequencies: [Float] = [65, 250, 1000, 4000, min(12000, Float(inputFormat.sampleRate * 0.4))]
            for i in 0..<5 {
                equalizer.bands[i].filterType = .parametric; equalizer.bands[i].frequency = frequencies[i]
                equalizer.bands[i].bandwidth = 1.4; equalizer.bands[i].bypass = false
                equalizer.bands[i].gain = Float(gains[i])
            }
            // Fixed headroom limits clipping with boosted bands.
            equalizer.globalGain = -12
            try engine.start(); player.play(); active = true; started = Date()
            try check(AudioDeviceCreateIOProcIDWithBlock(&proc, aggregate, queue) { [weak self] _, input, _, _, _ in
                self?.consume(input)
            })
            try check(AudioDeviceStart(aggregate, proc))
        } catch { stop(); throw error }
    }
    func setGains(_ values: [Double]) { queue.async { [self] in for i in 0..<min(5, values.count) { equalizer.bands[i].gain = Float(values[i]) } } }
    private func consume(_ input: UnsafePointer<AudioBufferList>) {
        guard active, queued < 16, let format,
              let borrowed = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: input), borrowed.frameLength > 0,
              let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: borrowed.frameLength) else { return }
        copy.frameLength = borrowed.frameLength
        let from = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let to = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        guard from.count == to.count else { return }
        for i in from.indices {
            guard let source = from[i].mData, let destination = to[i].mData, from[i].mDataByteSize <= to[i].mDataByteSize else { return }
            memcpy(destination, source, Int(from[i].mDataByteSize))
        }
        queued += 1
        player.scheduleBuffer(copy, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            self?.queue.async { [weak self] in
                guard let self, self.active else { return }
                self.queued = max(0, self.queued - 1); self.lastRender = Date()
                if !self.switched, let description = self.description {
                    description.muteBehavior = .mutedWhenTapped
                    var ref = Unmanaged.passUnretained(description).toOpaque()
                    var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyDescription, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
                    let result = AudioObjectSetPropertyData(self.tap, &address, 0, nil, UInt32(MemoryLayout<UnsafeMutableRawPointer>.size), &ref)
                    if result == noErr { self.switched = true }
                    else { self.active = false }
                }
            }
        }
    }
    func stop() {
        // Destroying the tap always releases its per-process mute, including failed setup.
        if let proc, aggregate != 0 { AudioDeviceStop(aggregate, proc); AudioDeviceDestroyIOProcID(aggregate, proc) }
        proc = nil
        queue.sync { active = false; player.stop(); engine.stop() }
        if aggregate != 0 { AudioHardwareDestroyAggregateDevice(aggregate); aggregate = 0 }
        if #available(macOS 14.2, *), tap != 0 { AudioHardwareDestroyProcessTap(tap); tap = 0 }
        description = nil
    }
    private func check(_ code: OSStatus) throws { if code != noErr { throw failure("Core Audio \(code)") } }
    private func failure(_ message: String) -> NSError { NSError(domain: "Tini.Equalizer", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}

struct EqualizerView: View {
    @StateObject private var eq = AudioEqualizer.shared
    let source: MusicSource?
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Eyebrow(text: "Çalıcı ekolayzırı · deneysel")
            Text("Yalnızca seçili Spotify veya Music sesini 5 banttan geçirir. Çıkış değişirse veya ses yolu durursa kapanır; yaklaşık 12 dB güvenlik payı nedeniyle başlangıçta daha kısık duyulabilir.").font(.system(size: 10)).foregroundStyle(Theme.muted).lineSpacing(3)
            ForEach(0..<5) { i in
                HStack {
                    Text(["Sub", "Alt", "Orta", "Vokal", "Tiz"][i]).font(.system(size: 10)).frame(width: 34, alignment: .leading)
                    Slider(value: Binding(get: { eq.gains[i] }, set: { eq.setGain($0, band: i) }), in: -12...12).controlSize(.mini).accessibilityLabel("Ekolayzır bant \(i + 1)")
                    Text(String(format: "%+.0f", eq.gains[i])).font(.system(size: 9, design: .monospaced)).frame(width: 25)
                }
            }
            Button(eq.enabled ? "Ekolayzırı kapat" : "Gerçek çalıcı sesinde etkinleştir") { eq.enabled ? eq.stop() : eq.start(source: source ?? .automatic) }.buttonStyle(PillButton())
            Text(eq.status).font(.system(size: 10)).foregroundStyle(Theme.muted)
            if let error = eq.error { NoticeView(text: error) }
        }
    }
}
