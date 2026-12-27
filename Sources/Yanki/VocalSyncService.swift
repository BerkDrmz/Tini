import AppKit
import AVFoundation
import NaturalLanguage
import WhisperKit
import YankiCore

/// Bounded, in-memory, 16 kHz mono audio. Audio never goes to a file or server.
final class VocalAudioFeeder: @unchecked Sendable {
    struct Clock { var origin: TimeInterval?; var seconds = 0.0; var discontinuous = false }
    struct Window: Sendable { let samples: [Float]; let hostTime: TimeInterval; let through: Double }
    private let lock = NSLock()
    private var active = false
    private var clock = Clock()
    private var samples: [Float] = []
    private var writeIndex = 0
    private var available = 0
    private let capacity = 18 * 16_000
    private var lastNonSilentEnd = 0
    private var sourceBuffer: AVAudioPCMBuffer?
    private var targetBuffer: AVAudioPCMBuffer?
    private var generated = 0
    private var converter: AVAudioConverter?
    private var inputRate = 0.0
    func reset(active: Bool) {
        lock.lock(); defer { lock.unlock() }
        self.active = active; clock = Clock(); samples = []; generated = 0; writeIndex = 0; available = 0
        lastNonSilentEnd = 0; converter = nil; inputRate = 0; sourceBuffer = nil; targetBuffer = nil
    }
    func snapshot() -> Clock { lock.lock(); defer { lock.unlock() }; return clock }
    func append(_ input: [Float], sampleRate: Double, hostTime: TimeInterval) {
        lock.lock(); defer { lock.unlock() }
        guard active, sampleRate.isFinite, sampleRate > 0, hostTime.isFinite, !input.isEmpty, !clock.discontinuous else { return }
        if let origin = clock.origin, abs(hostTime - (origin + clock.seconds)) > 0.2 { clock.discontinuous = true; return }
        if clock.origin == nil { clock.origin = hostTime }
        clock.seconds += Double(input.count) / sampleRate
        if sampleRate == 16_000 {
            input.withUnsafeBufferPointer { store($0) }
            return
        }
        if converter == nil || inputRate != sampleRate {
            guard let sourceFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
                  let targetFormat = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1) else { return }
            converter = AVAudioConverter(from: sourceFormat, to: targetFormat)
            converter?.primeMethod = .none; inputRate = sampleRate
            sourceBuffer = nil; targetBuffer = nil
        }
        guard let converter else { return }
        let frames = AVAudioFrameCount(input.count)
        let outFrames = AVAudioFrameCount(ceil(Double(input.count) * 16_000 / sampleRate)) + 64
        if (sourceBuffer?.frameCapacity ?? 0) < frames {
            sourceBuffer = AVAudioPCMBuffer(pcmFormat: converter.inputFormat, frameCapacity: frames)
        }
        if (targetBuffer?.frameCapacity ?? 0) < outFrames {
            targetBuffer = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: outFrames)
        }
        guard let source = sourceBuffer, let target = targetBuffer, let channel = source.floatChannelData?[0] else { return }
        source.frameLength = frames
        target.frameLength = 0
        input.withUnsafeBufferPointer { if let base = $0.baseAddress { channel.update(from: base, count: input.count) } }
        var supplied = false, error: NSError?
        converter.convert(to: target, error: &error) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true; status.pointee = .haveData; return source
        }
        guard error == nil, let data = target.floatChannelData?[0] else { return }
        store(UnsafeBufferPointer(start: data, count: Int(target.frameLength)))
    }
    private func store(_ output: UnsafeBufferPointer<Float>) {
        guard let base = output.baseAddress, !output.isEmpty else { return }
        // Only exact digital silence is skippable. Quiet vocals still count.
        if output.contains(where: { $0 != 0 }) { lastNonSilentEnd = generated + output.count }
        if samples.isEmpty { samples = Array(repeating: 0, count: capacity) }
        samples.withUnsafeMutableBufferPointer { buffer in
            var copied = 0
            while copied < output.count {
                let count = min(output.count - copied, capacity - writeIndex)
                buffer.baseAddress!.advanced(by: writeIndex).update(from: base.advanced(by: copied), count: count)
                writeIndex = (writeIndex + count) % capacity; copied += count
            }
        }
        generated += output.count; available = min(capacity, available + output.count)
    }
    func window(after last: Double, cadence: RecognitionCadence = RecognitionCadence()) -> Window? {
        lock.lock(); defer { lock.unlock() }
        guard active, !clock.discontinuous, let origin = clock.origin, available >= 12 * 16_000,
              clock.seconds - last >= cadence.interval else { return nil }
        let count = min(available, Int(ceil(cadence.windowSeconds(elapsed: clock.seconds - last) * 16_000)))
        guard lastNonSilentEnd > generated - count else { return nil }
        let start = (writeIndex - count + capacity) % capacity
        let first = min(count, capacity - start)
        let output = Array<Float>(unsafeUninitializedCapacity: count) { dst, initialized in
            samples.withUnsafeBufferPointer { src in
                dst.baseAddress!.initialize(from: src.baseAddress!.advanced(by: start), count: first)
                if first < count {
                    dst.baseAddress!.advanced(by: first).initialize(from: src.baseAddress!, count: count - first)
                }
            }
            initialized = count
        }
        return Window(samples: output, hostTime: origin + Double(generated - count) / 16_000, through: clock.seconds)
    }
}

/// The open-source model uses local Core ML inference. Only model/tokenizer files are downloaded.
actor LocalVocalDecoder {
    enum Failure: Error { case busy, notReady }
    static let variant = "openai_whisper-large-v3-v20240930_turbo_632MB"
    private var engine: WhisperKit?
    private var busy = false
    static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Tini/SpeechModels", isDirectory: true)
    }
    func prepare(progress: @escaping @Sendable (Double) -> Void) async throws {
        guard engine == nil else { return }
        let root = Self.root, direct = root.appendingPathComponent(Self.variant, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var folder: URL?
        if FileManager.default.fileExists(atPath: direct.appendingPathComponent(".tini-model-ready").path) { folder = direct }
        let location = root.appendingPathComponent("model-location.txt")
        if folder == nil, let path = try? String(contentsOf: location, encoding: .utf8) {
            let url = URL(fileURLWithPath: path.trimmingCharacters(in: .whitespacesAndNewlines)).standardizedFileURL
            if url.lastPathComponent == Self.variant, url.path.hasPrefix(root.standardizedFileURL.path + "/"), FileManager.default.fileExists(atPath: url.appendingPathComponent(".tini-model-ready").path) { folder = url }
        }
        if folder == nil {
            folder = try await WhisperKit.download(variant: Self.variant, downloadBase: root) { progress($0.fractionCompleted) }
            if let folder {
                try Data().write(to: folder.appendingPathComponent(".tini-model-ready"))
                try folder.path.write(to: location, atomically: true, encoding: .utf8)
            }
        }
        try Task.checkCancellation()
        guard let folder else { throw NSError(domain: "TiniSpeech", code: -1) }
        let config = WhisperKitConfig(model: Self.variant, modelFolder: folder.path, tokenizerFolder: root,
                                      verbose: false, logLevel: .none, prewarm: false, load: true, download: false)
        engine = try await WhisperKit(config)
        // Tokenizer initialization leaves large temporary allocations behind.
        // Trim free pages once on this actor, never in the render or audio callbacks.
        _ = malloc_zone_pressure_relief(nil, 0)
    }
    func releaseEngine() async {
        // A cancelled transcription can still be finishing on this retired decoder.
        // It owns a local reference until it exits.
        if !busy { await engine?.unloadModels() }
        engine = nil
    }
    func transcribe(_ samples: [Float], language: String) async throws -> [RecognizedVocalWord] {
        guard !busy else { throw Failure.busy }
        guard let engine else { throw Failure.notReady }
        busy = true; defer { busy = false }
        try Task.checkCancellation()
        var options = DecodingOptions()
        options.language = language; options.detectLanguage = false; options.wordTimestamps = true
        options.temperatureFallbackCount = 0; options.sampleLength = 224; options.concurrentWorkerCount = 1
        options.skipSpecialTokens = true; options.suppressBlank = true; options.windowClipTime = 0
        let result = try await engine.transcribe(audioArray: samples, decodeOptions: options)
        try Task.checkCancellation()
        var words: [RecognizedVocalWord] = []
        for transcription in result {
            for segment in transcription.segments where segment.noSpeechProb < 0.6 && segment.avgLogprob > -1 && segment.compressionRatio < 2.4 {
                for word in segment.words ?? [] {
                    words.append(RecognizedVocalWord(text: word.word, position: Double(word.start), duration: Double(word.end - word.start), confidence: Double(word.probability)))
                }
            }
        }
        return words
    }
}

/// Keep the check frequency fixed. When multiple matches agree, trim only old
/// audio from the decoder input. The ring retains full context for recovery.
struct RecognitionCadence {
    private var previous: Double?
    let interval = 8.0
    private(set) var compact = false
    func windowSeconds(elapsed: Double) -> Double {
        // A late poll must never leave a gap in the input.
        compact && elapsed <= 10 ? max(9, elapsed) : 18
    }
    mutating func observe(measured: Double?, evidence: Int, report: VocalMatchReport) {
        compact = false
        guard let measured, evidence >= 3, report.ambiguousMatches == 0,
              report.anchors.count >= 2, report.anchors.allSatisfy({ abs($0.adjustment - measured) <= 0.20 }) else {
            previous = nil
            return
        }
        defer { previous = measured }
        if let previous, abs(previous - measured) <= 0.06 { compact = true }
    }
}

@MainActor final class VocalSyncService: ObservableObject {
    @Published var enabled: Bool { didSet { defaults.set(enabled, forKey: "autoLyricSyncEnabled"); if !enabled { stop(status: "Kapalı") } } }
    @Published private(set) var status = "Kapalı"
    @Published private(set) var adjustment = 0.0
    @Published private(set) var calibrated = false
    @Published private(set) var wantsAudio = false
    @Published private(set) var listening = false
    @Published private(set) var recognizedPreview = ""
    @Published private(set) var timingSummary: VocalTimingAudit.Summary?
    @Published private(set) var timingAudit = VocalTimingAudit()
    private(set) var recognizedWords = 0
    private(set) var matchedAnchors = 0
    private(set) var language = ""
    private(set) var lastErrorCode = 0
    private(set) var bestConfidence = 0.0
    private(set) var matchReport = VocalMatchReport()
    var confirmedAnchors: Int { tracker.evidenceCount }
    let feeder = VocalAudioFeeder()
    var playerPosition: () -> Double = { 0 }
    private let defaults: UserDefaults
    private var decoder = LocalVocalDecoder()
    private var idleSince: TimeInterval?
    // Reuse the model through track switches and short pauses. Releasing the
    // entire decoder also releases the tokenizer. No additional polling timer.
    static func shouldReleaseModel(enabled: Bool, idle: TimeInterval) -> Bool {
        !enabled || idle >= 300
    }
    private func checkIdleModel() {
        guard !wantsAudio, modelReady, task == nil, preparation == nil else { idleSince = nil; return }
        let now = ProcessInfo.processInfo.systemUptime
        let start = idleSince ?? now
        idleSince = start
        guard Self.shouldReleaseModel(enabled: enabled, idle: now - start) else { return }
        let retired = decoder
        decoder = LocalVocalDecoder()
        modelReady = false; idleSince = nil
        Task.detached(priority: .utility) { await retired.releaseEngine() }
    }
    private struct Identity: Equatable {
        let track: LyricsTrackIdentity
        let source: String
        let wordTiming: Bool
        let estimatedLines: Bool
        let lines: [WordTimedLine]
    }
    private var identity: Identity?
    private(set) var cadence = RecognitionCadence()
    private(set) var analysisCount = 0
    private(set) var lastWindowSeconds = 0.0
    private var reference = VocalReference(lines: [], wordTiming: false)
    private var tracker = VocalAlignmentTracker()
    private var task: Task<Void, Never>?
    private var preparation: Task<Void, Never>?
    private var modelReady = false
    private var token = UUID()
    private var retryAfter = Date.distantPast
    private var failures = 0
    private var lastPosition: (value: Double, host: TimeInterval)?
    private var lastAnalyzed = 0.0

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults; enabled = defaults.bool(forKey: "autoLyricSyncEnabled")
        if enabled { status = "Şarkı bekleniyor" }
    }
    var adjustmentLabel: String {
        guard calibrated else { return "Güvenilir ses eşleşmesi bekleniyor." }
        let milliseconds = Int((abs(adjustment) * 1000).rounded())
        return milliseconds < 20 ? "Sesle eşleşti · kaynak zamanı" : "Sesle eşleşti · \(milliseconds) ms \(adjustment > 0 ? "önde" : "geride")"
    }
    func retry() { failures = 0; retryAfter = .distantPast; lastErrorCode = 0; cancelSession(); setStatus("Yeniden eşleştiriliyor") }
    func update(track: Track?, lines: [WordTimedLine], wordTiming: Bool, estimatedLines: Bool = false, sourceID: String, position: Double,
                active: Bool, audioRunning: Bool, captureError: String?) {
        guard enabled else { return }
        defer { checkIdleModel() }
        guard let track, track.source != .automatic, !lines.isEmpty else {
            stop(status: track?.playing == true ? "Zamanlı sözler bekleniyor" : "Müzik bekleniyor"); return
        }
        // Array equality takes the fast path for unchanged, shared backing storage.
        let key = Identity(track: track.lyricsIdentity, source: sourceID, wordTiming: wordTiming, estimatedLines: estimatedLines, lines: lines)
        let host = ProcessInfo.processInfo.systemUptime
        if identity != key {
            cancelSession(); tracker.reset(); resetAdjustment(); recognizedWords = 0; matchedAnchors = 0; failures = 0; bestConfidence = 0
            matchReport = VocalMatchReport(); if !recognizedPreview.isEmpty { recognizedPreview = "" }
            identity = key; reference = VocalReference(lines: lines, wordTiming: wordTiming, estimatedLines: estimatedLines)
            language = NLLanguageRecognizer.dominantLanguage(for: lines.map(\.text).joined(separator: " "))?.rawValue ?? "tr"
            lastPosition = nil
        }
        guard reference.hasPhrases else {
            setWantsAudio(false); setStatus("Eşleşebilecek uzunlukta söz yok")
            return
        }
        guard active else {
            if listening || task != nil { cancelSession() }
            lastPosition = nil; setWantsAudio(false)
            setStatus(track.playing ? "Müzik bağlantısı bekleniyor" : "Duraklatıldı")
            return
        }
        if let lastPosition, abs((position - lastPosition.value) - (host - lastPosition.host)) > 1.5 {
            cancelSession(); tracker.reset(); resetAdjustment(); setStatus("Yeni konum dinleniyor")
        }
        lastPosition = (position, host)
        guard failures < 4 else { setWantsAudio(false); return }
        if !wantsAudio { wantsAudio = true }
        if !modelReady && preparation == nil && Date() >= retryAfter {
            setStatus("Yerel ses modeli hazırlanıyor · ilk kurulum yaklaşık 646 MB")
            preparation = Task { [weak self, decoder] in
                do {
                    try await decoder.prepare { [weak self] progress in
                        Task { @MainActor in if let self, self.enabled, self.wantsAudio { self.setStatus("Ses modeli indiriliyor · %\(Int(progress * 100))") } }
                    }
                    guard let self else { return }
                    self.modelReady = true; self.preparation = nil; self.checkIdleModel()
                    if self.enabled && self.wantsAudio { self.setStatus("Ses modeli hazır · şarkı dinleniyor") }
                } catch {
                    guard let self else { return }; self.preparation = nil; self.failures += 1
                    self.retryAfter = Date().addingTimeInterval(10); self.lastErrorCode = (error as NSError).code
                    self.setStatus("Yerel ses modeli hazırlanamadı. İnternet bağlantısını kontrol edip tekrar dene.")
                }
            }
        }
        guard audioRunning else {
            if listening || task != nil { cancelSession() }
            setStatus(captureError ?? "Şarkının ses bağlantısı hazırlanıyor")
            return
        }
        if !listening || feeder.snapshot().discontinuous {
            cancelSession(); feeder.reset(active: true); listening = true
            setStatus(modelReady ? "Şarkı dinleniyor" : "Yerel ses modeli hazırlanıyor")
        }
        guard modelReady, task == nil, position.isFinite, Date() >= retryAfter else { return }
        let clock = feeder.snapshot()
        guard clock.seconds - lastAnalyzed >= cadence.interval, let origin = clock.origin else { return }
        // Bound in playback time, including callback jitter and converter latency.
        let end = position - (host - origin - clock.seconds)
        guard reference.canMatch(window: (end - 18.5)...(end + 0.5)) else {
            cadence = RecognitionCadence()
            return
        }
        guard let window = feeder.window(after: lastAnalyzed, cadence: cadence) else { return }
        lastAnalyzed = window.through
        lastWindowSeconds = Double(window.samples.count) / 16_000
        analysisCount += 1
        // Freeze playback time when the window is taken. A poll or latency
        // spike during decoding must not move every observed word.
        let playbackStart = position - (host - window.hostTime)
        let current = token, language = self.language
        setStatus(calibrated ? "Sesle eşleşme takip ediliyor" : "Şarkı dinleniyor · sözlerle eşleşme aranıyor")
        task = Task { [weak self, decoder] in
            do {
                let words = try await decoder.transcribe(window.samples, language: language)
                guard let self, !Task.isCancelled, self.token == current else { return }
                self.consume(words, playbackStart: playbackStart, position: playbackStart + self.lastWindowSeconds, hostStart: window.hostTime); self.failures = 0; self.task = nil
            } catch {
                guard let self, !Task.isCancelled, self.token == current else { return }
                self.cadence = RecognitionCadence()
                if let failure = error as? LocalVocalDecoder.Failure, case .busy = failure {
                    self.task = nil; self.lastAnalyzed = max(0, window.through - 8)
                    self.retryAfter = Date().addingTimeInterval(1); return
                }
                self.lastErrorCode = (error as NSError).code; self.failures += 1; self.task = nil
                self.retryAfter = Date().addingTimeInterval(2)
                if self.failures >= 4 { self.setStatus("Ses analizi tamamlanamadı. Tekrar dene.") }
            }
        }
    }
    func consume(_ segments: [RecognizedVocalWord], origin: TimeInterval) {
        let host = ProcessInfo.processInfo.systemUptime, position = playerPosition()
        consume(segments, playbackStart: position - (host - origin), position: position, hostStart: origin)
    }
    private func consume(_ segments: [RecognizedVocalWord], playbackStart: Double, position: Double, hostStart: Double) {
        recognizedWords = max(recognizedWords, segments.count); bestConfidence = max(bestConfidence, segments.map(\.confidence).max() ?? 0)
        let preview = segments.prefix(8).map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        if preview != recognizedPreview { recognizedPreview = preview }
        let observations = segments.map { RecognizedVocalWord(text: $0.text, position: playbackStart + $0.position, duration: $0.duration, confidence: $0.confidence) }
        matchReport = reference.match(in: observations, near: tracker.adjustment)
        let report = timingAudit.compare(matchReport.auditAnchors, playbackStart: playbackStart, hostStart: hostStart)
        if report != timingSummary { timingSummary = report }
        let anchors = matchReport.anchors
        matchedAnchors = anchors.count
        let measured = tracker.ingest(anchors, currentPosition: position, estimatedLines: identity?.estimatedLines == true)
        cadence.observe(measured: measured, evidence: tracker.evidenceCount, report: matchReport)
        if let measured {
            if adjustment != measured { adjustment = measured }
            if !calibrated { calibrated = true }
            setStatus("Sesle eşleşme takip ediliyor")
        }
    }
    private func setWantsAudio(_ value: Bool) { if wantsAudio != value { wantsAudio = value } }
    private func setStatus(_ value: String) { if status != value { status = value } }
    private func resetAdjustment() { if adjustment != 0 { adjustment = 0 }; if calibrated { calibrated = false } }
    private func cancelSession() {
        cadence = RecognitionCadence(); token = UUID(); task?.cancel(); task = nil
        feeder.reset(active: false); lastAnalyzed = 0; lastWindowSeconds = 0
        if listening { listening = false }
        timingAudit = VocalTimingAudit()
        if timingSummary != nil { timingSummary = nil }
    }
    func stop(status: String = "Müzik bekleniyor") {
        if identity != nil || listening || task != nil {
            cancelSession()
            reference = VocalReference(lines: [], wordTiming: false)
        }
        tracker.reset(); resetAdjustment(); identity = nil; lastPosition = nil
        matchReport = VocalMatchReport(); if !recognizedPreview.isEmpty { recognizedPreview = "" }
        setWantsAudio(false); setStatus(status)
        if !enabled { checkIdleModel() }
    }
}
