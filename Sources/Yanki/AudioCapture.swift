import AppKit
import AVFoundation
import ScreenCaptureKit
import YankiCore

@MainActor final class AudioCapture: NSObject, ObservableObject, SCStreamDelegate {
    @Published private(set) var levels = AudioLevels.silence
    @Published private(set) var running = false
    @Published private(set) var starting = false
    @Published private(set) var error: String?
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "studio.yanki.audio", qos: .userInteractive)
    private var sink: AudioSampleSink?
    private var generation = 0
    private var lastFrame = Date.distantPast
    private var decayTimer: Timer?
    private var nativeTap: AnyObject?
    private var spectrumEnabled = true
    func setSpectrumEnabled(_ enabled: Bool) {
        guard spectrumEnabled != enabled else { return }
        spectrumEnabled = enabled
        if #available(macOS 14.2, *) { (nativeTap as? CoreAudioCapture)?.setSpectrumEnabled(enabled) }
        if let sink {
            // The output queue posts results asynchronously and never waits on the main actor.
            queue.sync { sink.setSpectrumEnabled(enabled) }
            updateDecayTimer()
        }
        if !enabled { levels = .silence }
    }
    private(set) var capturedBundleID: String?
    var onPCM: (([Float], Double, TimeInterval) -> Void)?
    func retry() { error = nil }

    @MainActor func start(bundleID: String? = nil) {
        guard !starting, !running else { return }
        generation += 1; let request = generation
        starting = true; error = nil
        capturedBundleID = bundleID
        if #available(macOS 14.2, *) {
            do {
                let tap = CoreAudioCapture(onPCM: onPCM, spectrumEnabled: spectrumEnabled) { [weak self] result in
                    DispatchQueue.main.async {
                        guard let self, self.running, self.spectrumEnabled, self.generation == request else { return }
                        self.lastFrame = Date(); self.levels = result
                    }
                }
                try tap.start(bundleID: bundleID)
                nativeTap = tap; starting = false; running = true
            } catch {
                starting = false; running = false
                self.error = "Sistem sesi bağlantısı kurulamadı (\((error as NSError).code)). Gizlilik ve Güvenlik → Ekran ve Sistem Sesi Kaydı → Yalnızca Sistem Sesi Kaydı bölümünde Tını’ya izin verip tekrar dene."
            }
            return
        }
        Task { @MainActor [self] in
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard request == generation else { return }
                guard let display = content.displays.first else { throw CaptureError.noDisplay }
                let ownApp = content.applications.filter { $0.bundleIdentifier == Bundle.main.bundleIdentifier }
                let filter: SCContentFilter
                if let bundleID {
                    let apps = content.applications.filter { $0.bundleIdentifier == bundleID }
                    guard !apps.isEmpty else { throw CaptureError.noPlayer }
                    filter = SCContentFilter(display: display, including: apps, exceptingWindows: [])
                } else { filter = SCContentFilter(display: display, excludingApplications: ownApp, exceptingWindows: []) }
                let config = SCStreamConfiguration()
                config.width = 2; config.height = 2
                config.minimumFrameInterval = CMTime(value: 1, timescale: 5)
                config.queueDepth = 3; config.showsCursor = false
                config.capturesAudio = true; config.excludesCurrentProcessAudio = true
                config.sampleRate = 48_000; config.channelCount = 2
                if #available(macOS 15, *) { config.captureMicrophone = false }
                let capture = SCStream(filter: filter, configuration: config, delegate: self)
                let output = AudioSampleSink(onPCM: onPCM, spectrumEnabled: spectrumEnabled) { [weak self, weak capture] result in
                    DispatchQueue.main.async {
                        guard let self, self.running, self.spectrumEnabled, self.stream === capture else { return }
                        self.lastFrame = Date(); self.levels = result
                    }
                }
                sink = output
                try capture.addStreamOutput(output, type: .audio, sampleHandlerQueue: queue)
                // Discard low-rate video frames; only audio is analyzed or retained.
                try capture.addStreamOutput(output, type: .screen, sampleHandlerQueue: queue)
                stream = capture
                try await capture.startCapture()
                guard request == generation else { try? await capture.stopCapture(); return }
                starting = false; running = true
                updateDecayTimer()
            } catch {
                guard request == generation else { return }
                stream = nil; sink = nil; starting = false; running = false
                let failure = error as NSError
                if failure.code == -3801 {
                    self.error = "Ses erişimi kapalı. Sistem Ayarları → Gizlilik ve Güvenlik → Ekran ve Sistem Sesi Kaydı bölümünde Tını’ya izin verip tekrar dene."
                } else {
                    self.error = "Ses bağlantısı kurulamadı (\(failure.code)): \(failure.localizedDescription)"
                }
                AppLog.write("audio-start-failed: \(failure.domain) \(failure.code): \(failure.localizedDescription)")
            }
        }
    }

    private func updateDecayTimer() {
        decayTimer?.invalidate(); decayTimer = nil
        guard spectrumEnabled, running, stream != nil else { return }
        decayTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, Date().timeIntervalSince(self.lastFrame) > 0.25 else { return }
                self.levels = .silence
            }
        }
    }

    @MainActor func stop() {
        generation += 1
        if #available(macOS 14.2, *) { (nativeTap as? CoreAudioCapture)?.stop() }
        nativeTap = nil
        let old = stream; stream = nil; sink = nil; running = false; starting = false
        decayTimer?.invalidate(); decayTimer = nil; levels = .silence
        Task { try? await old?.stopCapture() }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        let stoppedID = ObjectIdentifier(stream)
        DispatchQueue.main.async { [weak self] in
            guard let self, let current = self.stream, ObjectIdentifier(current) == stoppedID else { return }
            self.running = false; self.starting = false; self.stream = nil; self.sink = nil
            self.levels = .silence; self.decayTimer?.invalidate()
            self.error = "Ses bağlantısı kesildi. Işıkları yeniden başlatabilirsin."
            AppLog.write("audio-stopped: \(error.localizedDescription)")
        }
    }
    private enum CaptureError: Error { case noDisplay, noPlayer }
}

/// SCStream dispatches both outputs on one serial queue; only this sink owns the DSP state.
private final class AudioSampleSink: NSObject, SCStreamOutput {
    private var analyzer: SpectrumAnalyzer?
    private let onLevels: (AudioLevels) -> Void
    private let onPCM: (([Float], Double, TimeInterval) -> Void)?
    init(onPCM: (([Float], Double, TimeInterval) -> Void)?, spectrumEnabled: Bool, onLevels: @escaping (AudioLevels) -> Void) {
        self.onPCM = onPCM; self.onLevels = onLevels
        analyzer = spectrumEnabled ? SpectrumAnalyzer() : nil
    }
    func setSpectrumEnabled(_ enabled: Bool) { analyzer = enabled ? SpectrumAnalyzer() : nil }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, buffer.isValid,
              let desc = CMSampleBufferGetFormatDescription(buffer),
              let format = AVAudioFormat(cmAudioFormatDescription: desc) as AVAudioFormat? else { return }
        let list = AudioBufferList.allocate(maximumBuffers: Int(format.channelCount))
        defer { free(list.unsafeMutablePointer) }
        var block: CMBlockBuffer?
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(buffer, bufferListSizeNeededOut: nil, bufferListOut: list.unsafeMutablePointer, bufferListSize: AudioBufferList.sizeInBytes(maximumBuffers: Int(format.channelCount)), blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: UInt32(kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment), blockBufferOut: &block)
        guard status == noErr, let pcm = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: list.unsafePointer), let channels = pcm.floatChannelData else { return }
        defer { withExtendedLifetime(block) {} }
        let count = Int(pcm.frameLength)
        guard count > 0 else { return }
        var mono = [Float](repeating: 0, count: count)
        let channelCount = Int(format.channelCount)
        for frame in 0..<count {
            for channel in 0..<channelCount {
                mono[frame] += format.isInterleaved ? channels[0][frame * channelCount + channel] : channels[channel][frame]
            }
            mono[frame] /= Float(channelCount)
        }
        let received = ProcessInfo.processInfo.systemUptime
        let timestamp = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(buffer))
        let captureTime = timestamp.isFinite && abs(received - timestamp) < 2 ? timestamp : received - Double(count) / format.sampleRate
        onPCM?(mono, format.sampleRate, captureTime)
        guard let result = analyzer?.process(mono, sampleRate: format.sampleRate) else { return }
        onLevels(result)
    }

}
