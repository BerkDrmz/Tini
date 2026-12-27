import Accelerate
import Foundation

public struct AudioLevels: Sendable {
    public var bands: [Float]
    public var energy: Float
    public var bass: Float
    public init(bands: [Float], energy: Float, bass: Float) { self.bands = bands; self.energy = energy; self.bass = bass }
    public static let silence = AudioLevels(bands: Array(repeating: 0, count: 24), energy: 0, bass: 0)
}

/// One instance belongs to one audio queue. A Hann window suppresses FFT leakage.
public final class SpectrumAnalyzer {
    public let size = 2048
    private let log2Size: vDSP_Length = 11
    private let fft: FFTSetup
    private var pending: [Float] = []
    private var window = [Float](repeating: 0, count: 2048)
    private var smoothed = [Float](repeating: 0, count: 24)

    public init() {
        fft = vDSP_create_fftsetup(log2Size, FFTRadix(kFFTRadix2))!
        vDSP_hann_window(&window, vDSP_Length(size), Int32(vDSP_HANN_NORM))
    }
    deinit { vDSP_destroy_fftsetup(fft) }

    public func process(_ samples: [Float], sampleRate: Double) -> AudioLevels? {
        guard sampleRate.isFinite, sampleRate > 0 else { return nil }
        pending.append(contentsOf: samples.map { $0.isFinite ? $0 : 0 })
        guard pending.count >= size else { return nil }
        // Keep the newest block when the capture callback supplies a large buffer.
        var input = Array(pending.suffix(size)); pending.removeAll(keepingCapacity: true)
        var rms: Float = 0
        vDSP_rmsqv(input, 1, &rms, vDSP_Length(size))
        vDSP_vmul(input, 1, window, 1, &input, 1, vDSP_Length(size))
        var real = [Float](repeating: 0, count: size / 2)
        var imag = real
        var powers = real
        real.withUnsafeMutableBufferPointer { r in
            imag.withUnsafeMutableBufferPointer { i in
                var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                input.withUnsafeBytes { bytes in
                    vDSP_ctoz(bytes.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(size / 2))
                }
                vDSP_fft_zrip(fft, &split, 1, log2Size, FFTDirection(FFT_FORWARD))
                // Packed DC/Nyquist are not ordinary complex bins.
                split.realp[0] = 0; split.imagp[0] = 0
                vDSP_zvmags(&split, 1, &powers, 1, vDSP_Length(size / 2))
            }
        }
        let upper = min(16_000, sampleRate * 0.45)
        for band in 0..<24 {
            let lowHz = 40 * pow(upper / 40, Double(band) / 24)
            let highHz = 40 * pow(upper / 40, Double(band + 1) / 24)
            let low = min(size / 2 - 1, max(1, Int(lowHz * Double(size) / sampleRate)))
            let high = min(size / 2, max(low + 1, Int(highHz * Double(size) / sampleRate)))
            let peak = sqrt(powers[low..<high].max() ?? 0) / Float(size)
            let db = 20 * log10(max(peak, 0.00001))
            let value = min(1, max(0, (db + 65) / 60))
            let rate: Float = value > smoothed[band] ? 0.72 : 0.22
            smoothed[band] += (value - smoothed[band]) * rate
        }
        return AudioLevels(bands: smoothed, energy: min(1, rms * 5), bass: smoothed.prefix(6).reduce(0, +) / 6)
    }
}
