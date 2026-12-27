import CoreAudio
import Foundation
import YankiCore

/// Sistemin bildirdiği ses çıkış gecikmesi (Bluetooth hoparlör/kulaklıkta belirgin). Çalıcının konumu
/// sesin cihazdan çıkışından bu kadar öndedir; sözler ve tahmini ritim bu kadar geriden izlenir.
/// Ses kaydedilmez: yalnızca Core Audio'nun cihaz özellikleri okunur.
@MainActor final class OutputLatencyMonitor: ObservableObject {
    @Published private(set) var seconds: Double = 0
    @Published private(set) var deviceName = ""
    private var listener: AudioObjectPropertyListenerBlock?

    init(live: Bool = true) {
        guard live else { return }
        refresh()
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in self?.refresh() }
        }
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, block) == noErr { listener = block }
    }

    var label: String {
        guard !deviceName.isEmpty else { return "Ses çıkışı okunamadı; gecikme telafisi yok." }
        return "\(deviceName) · \(Int((seconds * 1000).rounded())) ms gecikme telafi ediliyor"
    }

    func refresh() {
        guard let device = Self.value(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, AudioObjectID(0)), device != 0 else {
            if seconds != 0 { seconds = 0 }; if !deviceName.isEmpty { deviceName = "" }; return
        }
        let output = kAudioDevicePropertyScopeOutput
        let rate = Self.value(device, kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, Float64(0)) ?? 0
        let frames = [
            Self.value(device, kAudioDevicePropertyLatency, output, UInt32(0)) ?? 0,
            Self.value(device, kAudioDevicePropertySafetyOffset, output, UInt32(0)) ?? 0,
            Self.value(device, kAudioDevicePropertyBufferFrameSize, kAudioObjectPropertyScopeGlobal, UInt32(0)) ?? 0,
            Self.firstStream(of: device).flatMap { Self.value($0, kAudioStreamPropertyLatency, kAudioObjectPropertyScopeGlobal, UInt32(0)) } ?? 0,
        ].reduce(0) { $0 + Double($1) }
        // Makul olmayan değerler (sürücü hatası) yok sayılır; en çok yarım saniye telafi edilir.
        let value = rate > 1000 ? min(0.5, max(0, frames / rate)) : 0
        if abs(value - seconds) > 0.0005 { seconds = value }
        let name = Self.name(of: device)
        if name != deviceName { deviceName = name }
    }

    private static func value<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope, _ initial: T) -> T? {
        var result = initial, size = UInt32(MemoryLayout<T>.size)
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &result) == noErr ? result : nil
    }
    private static func firstStream(of device: AudioObjectID) -> AudioStreamID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size >= UInt32(MemoryLayout<AudioStreamID>.size) else { return nil }
        var streams = [AudioStreamID](repeating: 0, count: Int(size) / MemoryLayout<AudioStreamID>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &streams) == noErr else { return nil }
        return streams.first
    }
    private static func name(of device: AudioObjectID) -> String {
        var address = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &name) == noErr, let value = name?.takeRetainedValue() else { return "" }
        return value as String
    }
}

/// Tahmini ritim planı önbelleği: şarkı, sözler, tempo veya tür değişince yeniden kurulur.
@MainActor final class RhythmPlanCache {
    static let shared = RhythmPlanCache()
    // Aynı dizinin karşılaştırması sabit maliyetli. Her vuruşta metin anahtarı üretme.
    private struct Key: Equatable {
        let id, artist, title: String
        let duration: Double
        let lines: [TimedLyric]
        let bpm: Double?
        let profile: VisualPulse.Profile
    }
    private var cached: (key: Key, plan: RhythmPlan)?

    func plan(for model: AppModel) -> RhythmPlan {
        let track = model.track
        let key = Key(id: track?.id ?? "", artist: track?.artist ?? "", title: track?.title ?? "",
                      duration: track?.duration ?? 0, lines: model.lyrics, bpm: model.pulseProfiles.bpm,
                      profile: model.pulseProfiles.profile)
        if let cached, cached.key == key { return cached.plan }
        let plan = RhythmPlan.make(catalogBPM: key.bpm, profile: key.profile, identity: key.artist + " / " + key.title,
                                   lines: key.lines, duration: key.duration)
        cached = (key, plan)
        return plan
    }
}
