import XCTest
@testable import YankiCore

final class VisualPulseTests: XCTestCase {
    func testCatalogGenresMapToInternalProfiles() {
        for (genre, expected) in [("Hip-Hop/Rap", VisualPulse.Profile.rap), ("Turkish Pop", .pop), ("Dance", .electronic), ("Alternative Rock", .rock), ("Classical", .calm), ("Singer/Songwriter", .calm), ("Soundtrack", .balanced), ("", .balanced)] {
            XCTAssertEqual(VisualPulse.Profile.matching(genre: genre), expected)
        }
    }
    func testGenreProfilesHaveDifferentBoundedMotion() {
        var patterns = Set<[Double]>()
        for profile in VisualPulse.Profile.allCases {
            let tempo = VisualPulse.tempo(for: "same song", profile: profile)
            XCTAssertTrue((60...140).contains(tempo))
            let pattern = (0..<32).map { VisualPulse.level(at: Double($0) / 10, tempo: tempo, profile: profile) }
            XCTAssertTrue(pattern.allSatisfy { $0.isFinite && (0...1).contains($0) })
            patterns.insert(pattern)
            XCTAssertEqual(VisualPulse.level(at: .infinity, tempo: tempo, profile: profile), 0)
            XCTAssertTrue(VisualPulse.level(at: .greatestFiniteMagnitude, tempo: tempo, profile: profile).isFinite)
        }
        XCTAssertEqual(patterns.count, VisualPulse.Profile.allCases.count)
    }
}
