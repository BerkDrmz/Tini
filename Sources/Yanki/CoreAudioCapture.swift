import AppKit
import AVFoundation
import CoreAudio
import YankiCore

/// Audio-only process tap. It never requests, receives or stores screen frames.
@available(macOS 14.2, *) final class CoreAudioCapture {
    private var tap: AudioObjectID = 0
    private var device: AudioObjectID = 0
    private var io: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "studio.tini.process-audio", qos: .userInteractive)
    private var analyzer: SpectrumAnalyzer?
    private var mono: [Float] = []
    private let onPCM: (([Float], Double, TimeInterval) -> Void)?
    private let onLevels: (AudioLevels) -> Void
    private var format = AudioStreamBasicDescription()
    init(onPCM: (([Float], Double, TimeInterval) -> Void)?, spectrumEnabled: Bool, onLevels: @escaping (AudioLevels) -> Void) {
        self.onPCM = onPCM; self.onLevels = onLevels
        analyzer = spectrumEnabled ? SpectrumAnalyzer() : nil
    }
    func setSpectrumEnabled(_ enabled: Bool) {
        // Never change the FFT state while its queue is consuming an audio packet.
        queue.async { [weak self] in self?.analyzer = enabled ? SpectrumAnalyzer() : nil }
    }
    func start(bundleID: String?) throws {
        do {
            let description: CATapDescription
            if let bundleID {
                let processes = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).compactMap { Self.processObject($0.processIdentifier) }
                guard !processes.isEmpty else { throw NSError(domain: "TiniAudio", code: -1) }
                description = CATapDescription(stereoMixdownOfProcesses: processes)
            } else {
                description = CATapDescription(stereoGlobalTapButExcludeProcesses: Self.processObject(getpid()).map { [$0] } ?? [])
            }
            description.name = "Tini local music analysis"; description.uuid = UUID()
            description.isPrivate = true; description.muteBehavior = .unmuted
            try check(AudioHardwareCreateProcessTap(description, &tap))
            var property = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            try check(AudioObjectGetPropertyData(tap, &property, 0, nil, &size, &format))
            guard format.mSampleRate > 0, format.mBitsPerChannel == 32, format.mFormatFlags & kAudioFormatFlagIsFloat != 0 else {
                throw NSError(domain: "TiniAudio", code: -2)
            }
            let composition: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Tini local music analysis",
                kAudioAggregateDeviceUIDKey: "studio.tini.audio." + UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]]
            ]
            try check(AudioHardwareCreateAggregateDevice(composition as CFDictionary, &device))
            try check(AudioDeviceCreateIOProcIDWithBlock(&io, device, queue) { [weak self] _, input, time, _, _ in
                self?.consume(input, time: time.pointee)
            })
            try check(AudioDeviceStart(device, io))
        } catch { stop(); throw error }
    }
    private static func processObject(_ pid: pid_t) -> AudioObjectID? {
        var pid = pid, object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var property = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &property, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }
    private func consume(_ input: UnsafePointer<AudioBufferList>, time: AudioTimeStamp) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        var channels = 0, count = Int.max
        for buffer in buffers {
            let width = Int(buffer.mNumberChannels)
            channels += width
            count = min(count, Int(buffer.mDataByteSize) / MemoryLayout<Float>.size / max(1, width))
        }
        guard channels > 0, count > 0 else { return }
        if mono.count != count { mono = Array(repeating: 0, count: count) }
        if buffers.count == 1, channels <= 2 {
            guard let data = buffers[0].mData?.assumingMemoryBound(to: Float.self) else { return }
            mono.withUnsafeMutableBufferPointer { output in
                if channels == 1 {
                    output.baseAddress!.update(from: data, count: count)
                } else {
                    Self.mixStereo(data, into: output)
                }
            }
        } else {
            mono.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
            for buffer in buffers {
                guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { return }
                let width = Int(buffer.mNumberChannels)
                for frame in 0..<count { for channel in 0..<width { mono[frame] += data[frame * width + channel] / Float(channels) } }
            }
        }
        let host = time.mFlags.contains(.hostTimeValid) ? AVAudioTime.seconds(forHostTime: time.mHostTime) : ProcessInfo.processInfo.systemUptime - Double(count) / format.mSampleRate
        onPCM?(mono, format.mSampleRate, host)
        if let levels = analyzer?.process(mono, sampleRate: format.mSampleRate) { onLevels(levels) }
    }
    // Interleaved stereo can overwrite each sample in one pass. Keep the
    // original order of operations so recognition and FFT input are identical.
    static func mixStereo(_ data: UnsafePointer<Float>, into output: UnsafeMutableBufferPointer<Float>) {
        for i in output.indices { output[i] = data[2 * i] * 0.5 + data[2 * i + 1] * 0.5 }
    }
    private func check(_ status: OSStatus) throws {
        if status != noErr { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
    func stop() {
        if device != 0, let io { AudioDeviceStop(device, io); AudioDeviceDestroyIOProcID(device, io) }
        io = nil
        if device != 0 { AudioHardwareDestroyAggregateDevice(device); device = 0 }
        if tap != 0 { AudioHardwareDestroyProcessTap(tap); tap = 0 }
    }
    deinit { stop() }
}
