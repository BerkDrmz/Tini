import XCTest
import AppKit
import QuartzCore
import YankiCore
@testable import Yanki

@MainActor final class VinylAndGlowTests: XCTestCase {
    func testCaptureFreePulseDoesNotRequireAudioRunning() {
        XCTAssertEqual(GlowMotion(rawValue: 0), .pulse)
        for running in [true, false] {
            XCTAssertEqual(GlowPlaybackMode(enabled: true, playing: true, locked: true, motion: .pulse, audioRunning: running), .pulse)
        }
        var envelope = BeatEnvelope()
        envelope.pulse(position: 0, identity: "track A")
        let attack = envelope.level
        envelope.pulse(position: 60 / VisualPulse.tempo(for: "track A") * 0.4, identity: "track A")
        XCTAssertGreaterThan(attack, envelope.level)
        XCTAssertGreaterThan(envelope.presence, 0)
    }
    func testAudioTransientsPulseButSustainedToneDoesNotRetrigger() {
        var envelope = BeatEnvelope()
        let sustained = AudioLevels(bands: Array(repeating: 0.55, count: 24), energy: 0.6, bass: 0.55)
        envelope.update(sustained, at: 0)
        let peak = envelope.level
        for i in 1...90 { envelope.update(sustained, at: Double(i) / 30) }
        XCTAssertEqual(envelope.beatCount, 1)
        XCTAssertLessThan(envelope.level, peak + 0.1)
        let baseline = envelope.level
        for i in 91...105 { envelope.update(.silence, at: Double(i) / 30) }
        envelope.update(sustained, at: 106.0 / 30)
        XCTAssertEqual(envelope.beatCount, 2)
        XCTAssertGreaterThan(envelope.impact, 0.8)
        XCTAssertGreaterThan(envelope.level, baseline * 0.7)
    }
    func testSilenceFadesOutAndStopsAudioDrivenTravel() {
        var envelope = BeatEnvelope()
        for i in 0..<30 { envelope.update(AudioLevels(bands: Array(repeating: 0.7, count: 24), energy: 0.6, bass: 0.7), at: Double(i) / 30) }
        let phase = envelope.phase
        for i in 30..<240 { envelope.update(.silence, at: Double(i) / 30) }
        XCTAssertEqual(envelope.phase, phase)
        XCTAssertEqual(envelope.presence, 0)
        XCTAssertEqual(envelope.level, 0)
    }
    func testHighFrequencyPercussionDrivesDetailWithoutInventingBass() {
        var envelope = BeatEnvelope()
        let cymbal = AudioLevels(bands: Array(repeating: 0, count: 14) + Array(repeating: 0.9, count: 10), energy: 0.3, bass: 0)
        for i in 0..<15 { envelope.update(cymbal, at: Double(i) / 30) }
        XCTAssertGreaterThan(envelope.detail, 0.8)
        XCTAssertEqual(envelope.bass, 0)
        XCTAssertEqual(envelope.beatCount, 1)
        XCTAssertGreaterThan(envelope.phase, 0)
    }
    func testCompactMaskPreservesEveryCompositedPixel() throws {
        let bounds = CGRect(x: 0, y: 0, width: 319, height: 69)
        func context() throws -> CGContext {
            try XCTUnwrap(CGContext(data: nil, width: 319, height: 69, bitsPerComponent: 8, bytesPerRow: 319 * 4,
                                    space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
        }
        func pixels(_ image: CGImage) throws -> Data {
            let layer = CALayer(), mask = CALayer()
            layer.frame = bounds; mask.frame = bounds
            mask.contents = image; layer.mask = mask
            layer.backgroundColor = NSColor.orange.cgColor
            let output = try context()
            layer.render(in: output)
            return Data(bytes: try XCTUnwrap(output.data), count: output.height * output.bytesPerRow)
        }
        let rgba = try context()
        rgba.setFillColor(gray: 1, alpha: 0.47)
        rgba.addPath(CGPath(roundedRect: bounds, cornerWidth: 33.5, cornerHeight: 33.5, transform: nil))
        rgba.fillPath()
        let compact = try XCTUnwrap(BeatGlowNSView.compactRimMask(rgba))
        XCTAssertEqual(compact.bitsPerPixel, 8)
        let before = try pixels(XCTUnwrap(rgba.makeImage()))
        XCTAssertTrue(before.contains { $0 != 0 })
        XCTAssertEqual(before, try pixels(compact))
    }

    func testRimOnlyCoversEdgeTilesAndReusesMasksOnBeats() throws {
        let view = BeatGlowNSView(frame: CGRect(x: 0, y: 0, width: 1512, height: 982))
        var settings = BeatGlowNSView.Settings(notch: CGRect(x: 670, y: 0, width: 172, height: 30))
        view.configure(settings)
        view.layoutSubtreeIfNeeded()
        view.setLevel(0.1, presence: 1)
        let root = try XCTUnwrap(view.layer?.sublayers?.first)
        let tiles = try XCTUnwrap(root.sublayers)
        XCTAssertEqual(tiles.count, 8)
        let masks = tiles.compactMap { $0.mask }
        XCTAssertEqual(masks.count, 8)
        XCTAssertTrue(masks.allSatisfy { $0.contents != nil })
        let images = masks.map { $0.contents as! CGImage }
        XCTAssertTrue(images.allSatisfy { $0.bitsPerPixel == 8 })
        let bytes = images.reduce(0) { $0 + $1.bytesPerRow * $1.height }
        let original = images.reduce(0) { $0 + $1.width * $1.height * 4 }
        XCTAssertLessThan(bytes, original / 3)
        print("Rim masks (bytes): RGBA minimum \(original), compact \(bytes)")
        XCTAssertTrue(tiles.allSatisfy { !$0.frame.contains(CGPoint(x: 756, y: 491)) })
        let spill = try XCTUnwrap(tiles.first { $0.name == "rim.spill" })
        let idle = spill.opacity
        let samples = tiles.map(\.contentsRect)
        view.setLevel(1, presence: 1, bass: 1, detail: 1, phase: 0.32, impact: 1)
        XCTAssertGreaterThan(spill.opacity, idle)
        XCTAssertNotEqual(tiles.map(\.contentsRect), samples)
        for phase in stride(from: CGFloat(0), through: 1, by: 0.025) {
            view.setLevel(1, presence: 1, phase: phase)
            XCTAssertTrue(tiles.allSatisfy { CGRect(x: 0, y: 0, width: 1, height: 1).contains($0.contentsRect) })
        }
        view.setLevel(1, presence: 1, phase: 1)
        XCTAssertEqual(tiles.map(\.contentsRect), samples)
        settings.brightness = 0.3
        view.configure(settings)
        XCTAssertEqual(root.sublayers?.compactMap { $0.mask }, masks)
        view.setLevel(0, presence: 0)
        XCTAssertEqual(root.opacity, 0)
    }

    func testAirRimHasNoFractionalTileSeams() throws {
        let view = BeatGlowNSView(frame: CGRect(x: 0, y: 0, width: 1710, height: 1107))
        let notch = CGRect(x: 762.5, y: 0, width: 185, height: 33.5)
        view.configure(.init(thickness: 0.42, notch: notch))
        view.layoutSubtreeIfNeeded()
        let tiles = try XCTUnwrap(view.layer?.sublayers?.first?.sublayers)
        for kind in ["rim.filament", "rim.spill"] {
            let edges = tiles.filter { $0.name == kind }
            XCTAssertEqual(edges.count, 4)
            guard edges.count == 4 else { continue }
            XCTAssertTrue(edges.allSatisfy { $0.frame == $0.frame.integral })
            for index in [1, 3] {
                XCTAssertEqual(edges[0].frame.maxY, edges[index].frame.minY)
                XCTAssertEqual(edges[2].frame.minY, edges[index].frame.maxY)
            }
        }
    }

    func testReducedMotionStopsRimAndResizingRestoresTheCurrentFrame() throws {
        let view = BeatGlowNSView(frame: CGRect(x: 0, y: 0, width: 1000, height: 650))
        view.configure(.init(reducedMotion: true))
        view.layoutSubtreeIfNeeded()
        view.setLevel(1, presence: 1, bass: 1, detail: 1, phase: 0.25, impact: 1)
        let root = try XCTUnwrap(view.layer?.sublayers?.first)
        let tiles = try XCTUnwrap(root.sublayers)
        XCTAssertFalse(tiles.isEmpty)
        let samples = tiles.map(\.contentsRect), brightness = tiles.map(\.opacity)
        view.setLevel(1, presence: 1, phase: 0.75)
        XCTAssertEqual(tiles.map(\.contentsRect), samples)
        XCTAssertEqual(tiles.map(\.opacity), brightness)
        XCTAssertTrue(tiles.allSatisfy { ($0.animationKeys() ?? []).isEmpty })
        view.setFrameSize(NSSize(width: 400, height: 240))
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(root.frame, view.bounds)
        XCTAssertEqual(root.opacity, 1)
        XCTAssertTrue(try XCTUnwrap(root.sublayers).allSatisfy { $0.opacity > 0 && $0.contentsRect.width * $0.contentsRect.height < 0.5 })
    }
    func testVisualPulseIsStableBoundedAndVariesWithSong() {
        XCTAssertEqual(VisualPulse.tempo(for: "song"), VisualPulse.tempo(for: "song"))
        let tempos = (0..<10).map { VisualPulse.tempo(for: "song \($0)") }
        XCTAssertGreaterThan(Set(tempos).count, 1)
        for tempo in tempos {
            XCTAssertTrue((80...140).contains(tempo))
            for time in stride(from: 0.0, to: 10, by: 0.1) {
                XCTAssertTrue((0...1).contains(VisualPulse.level(at: time, tempo: tempo)))
            }
        }
        XCTAssertEqual(VisualPulse.level(at: .nan, tempo: 100), 0)
    }
    func testVinylCustomizationInvalidatesBitmapCache() throws {
        let base = try XCTUnwrap(VinylRenderer.surface(pixels: 128))
        let cached = try XCTUnwrap(VinylRenderer.surface(pixels: 128))
        XCTAssertTrue(base === cached)
        for image in [
            VinylRenderer.surface(tint: .red, pixels: 128),
            VinylRenderer.surface(pixels: 128, labelRatio: 0.48),
            VinylRenderer.surface(pixels: 128, grooves: false)
        ] {
            let variant = try XCTUnwrap(image)
            XCTAssertFalse(base === variant)
            XCTAssertNotEqual(base.dataProvider?.data as Data?, variant.dataProvider?.data as Data?)
        }
    }
    func testVinylCacheStaysBoundedAcrossManySongs() throws {
        // Kapaksız plaklar şarkıdan bağımsız: hepsi aynı görüntüyü paylaşır.
        let emptyA = try XCTUnwrap(VinylRenderer.label(nil, key: "song-a:empty", pixels: 96))
        let emptyB = try XCTUnwrap(VinylRenderer.label(nil, key: "song-b:empty", pixels: 96))
        XCTAssertTrue(emptyA === emptyB)
        // Uzun dinleme: eski şarkıların plakları önbellekten düşer, bellek birikmez.
        let label = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in NSColor.orange.setFill(); rect.fill(); return true }
        let first = try XCTUnwrap(VinylRenderer.label(label, key: "song-0:art", pixels: 96))
        XCTAssertTrue(first === VinylRenderer.label(label, key: "song-0:art", pixels: 96))
        for i in 1...(VinylRenderer.cacheLimit * 3) { _ = VinylRenderer.label(label, key: "song-\(i):art", pixels: 96) }
        XCTAssertFalse(first === VinylRenderer.label(label, key: "song-0:art", pixels: 96))
    }
    func testGlowTickerFollowsDisplayRefreshAtRequestedRate() throws {
        let screen = try XCTUnwrap(NSScreen.main, "ekran yok")
        var ticks = 0
        let ticker = FrameTicker(rate: 30, screen: screen) { ticks += 1 }
        let end = Date().addingTimeInterval(1)
        while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        ticker.invalidate()
        XCTAssertTrue((20...36).contains(ticks), "1 sn'de \(ticks) kare")
        let after = ticks
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(ticks, after, "durdurulunca kare gelmemeli")
    }
    func testRotationSpeedChangesWhilePlayingAndReducedMotionPauses() throws {
        let view = SpinningDiscNSView(frame: CGRect(x: 0, y: 0, width: 128, height: 128))
        view.update(image: nil, playing: true, period: 3.6, allowsMotion: true)
        let layer = try XCTUnwrap(view.layer?.sublayers?.first)
        XCTAssertEqual(layer.animation(forKey: "spin")?.duration, 3.6)
        view.update(image: nil, playing: true, period: 1.8, allowsMotion: true)
        XCTAssertEqual(layer.animation(forKey: "spin")?.duration, 1.8)
        view.update(image: nil, playing: true, period: 1.8, allowsMotion: false)
        XCTAssertEqual(layer.speed, 0)
    }

    func testRimKeepsDarkAlbumReflectionVisibleWithoutFlatteningBeats() throws {
        let view = BeatGlowNSView(frame: CGRect(x: 0, y: 0, width: 1512, height: 982))
        view.configure(.init(thickness: 0.64, brightness: 0.835, colors: [.black]))
        view.layoutSubtreeIfNeeded()
        view.setLevel(0.22, presence: 1, bass: 0.18)
        let spill = try XCTUnwrap(view.layer?.sublayers?.first?.sublayers?.first { $0.name == "rim.spill" })
        let idle = spill.opacity
        XCTAssertGreaterThan(idle, 0.60)
        let bitmap = NSBitmapImageRep(cgImage: spill.contents as! CGImage)
        let color = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 4, y: 0)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(color.brightnessComponent, 0.7)
        view.setLevel(0.95, presence: 1, bass: 0.8, impact: 0.85)
        XCTAssertGreaterThan(spill.opacity, idle + 0.15)
        view.setLevel(0, presence: 0)
        XCTAssertEqual(view.layer?.sublayers?.first?.opacity, 0)
    }
}
