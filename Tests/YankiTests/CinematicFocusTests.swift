import XCTest
import AppKit
import QuartzCore
@testable import Yanki

/// Canlı Kapak: net kapağın üzerinde gezinen bulanık lekeler kapağın tamamında dolaşmalı (Yıldızlar'da da).
@MainActor final class CinematicFocusTests: XCTestCase {
    private func image(width: Int, height: Int) -> NSImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.8, green: 0.3, blue: 0.2, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return NSImage(cgImage: ctx.makeImage()!, size: NSSize(width: width, height: height))
    }
    private func layers(_ view: CinematicArtworkNSView) throws -> (cover: CALayer, soft: CALayer, bands: [CALayer]) {
        let cover = try XCTUnwrap(view.layer?.sublayers?[1])
        let soft = try XCTUnwrap(cover.sublayers?[1])
        return (cover, soft, try XCTUnwrap(soft.mask?.sublayers))
    }
    private func assertPathsSpan(_ bands: [CALayer], width: CGFloat, height: CGFloat, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(bands.count, 3, file: file, line: line)
        for band in bands {
            let path = try XCTUnwrap(band.animation(forKey: "focus") as? CAKeyframeAnimation, "leke hareket etmiyor", file: file, line: line)
            let points = (path.values as? [NSValue] ?? []).map(\.pointValue)
            let xs = points.map(\.x), ys = points.map(\.y)
            // Yol kapağın ortasından iki yana ve yukarı-aşağı yayılır (≈ %14–86); bir köşede takılı kalmaz.
            XCTAssertLessThan(xs.min() ?? .infinity, width * 0.3, file: file, line: line)
            XCTAssertGreaterThan(xs.max() ?? 0, width * 0.7, file: file, line: line)
            XCTAssertLessThan(ys.min() ?? .infinity, height * 0.3, file: file, line: line)
            XCTAssertGreaterThan(ys.max() ?? 0, height * 0.7, file: file, line: line)
        }
    }

    func testFocusPathFollowsSizeChanges() throws {
        let view = CinematicArtworkNSView(frame: CGRect(x: 0, y: 0, width: 300, height: 200))
        view.update(image: image(width: 400, height: 400), blurred: image(width: 40, height: 40), moving: true)
        view.layout()
        view.setFrameSize(NSSize(width: 1600, height: 1000))
        view.layout()
        let (_, soft, bands) = try layers(view)
        try assertPathsSpan(bands, width: soft.bounds.width, height: soft.bounds.height)
    }

    func testStarsFullScreenSpotsWanderOverFittedCoverAfterArtworkArrives() throws {
        // Kilit ekranındaki gibi: önce boş görünüm, sonra sığdırma, en son (gecikmeli) geniş bir kapak.
        let view = CinematicArtworkNSView(frame: .zero)
        view.fit = true
        view.update(image: nil, blurred: nil, moving: true)
        view.setFrameSize(NSSize(width: 1710, height: 1107))
        view.layout()
        view.update(image: image(width: 1200, height: 600), blurred: image(width: 60, height: 30), moving: true)
        view.layout()
        let (cover, soft, bands) = try layers(view)
        XCTAssertEqual(cover.bounds.width / cover.bounds.height, 2, accuracy: 0.01, "kapak kendi oranında sığar")
        XCTAssertFalse(soft.isHidden)
        try assertPathsSpan(bands, width: soft.bounds.width, height: soft.bounds.height)
    }

    func testPausedSpotsStopInPlace() throws {
        let view = CinematicArtworkNSView(frame: CGRect(x: 0, y: 0, width: 800, height: 500))
        view.update(image: image(width: 400, height: 400), blurred: image(width: 40, height: 40), moving: true)
        view.layout()
        view.update(image: image(width: 400, height: 400), blurred: image(width: 40, height: 40), moving: false)
        let (_, _, bands) = try layers(view)
        XCTAssertTrue(bands.allSatisfy { $0.animation(forKey: "focus") == nil })
    }
}
