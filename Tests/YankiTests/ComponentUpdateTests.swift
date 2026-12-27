import AppKit
import CryptoKit
import XCTest
@testable import Yanki

final class ComponentUpdateTests: XCTestCase {
    func testOnlyNewerStableVersionsAreOffered() {
        XCTAssertEqual(PackagePins.release("v1.2.3"), "1.2.3")
        XCTAssertTrue(PackagePins.newer("6.10.0", than: "6.9.2"))
        XCTAssertFalse(PackagePins.newer("1.2.0", than: "1.2.0"))
        XCTAssertFalse(PackagePins.newer("1.1.1", than: "1.2.0"))
        for bad in ["6.4.1-rc.2", "v", "1.2.3\n", "1.2", "1.002.3", "6.4.1;exit", "../"] {
            XCTAssertNil(PackagePins.release(bad))
        }
    }

    func testPinnedManifestCanBeUpdatedTwiceAndDoesNotEditOtherURLs() throws {
        let manifest = """
        .package(url: "https://github.com/jpsim/Yams.git", from: "6.1.0")
        .package(url: "https://github.com/argmaxinc/argmax-oss-swift.git", exact: "1.2.0")
        """
        let first = try ComponentBuilder.pin(manifest, component: .yams, version: "6.4.1")
        let next = try ComponentBuilder.pin(first, component: .yams, version: "6.4.2")
        XCTAssertTrue(next.contains("exact: \"6.4.2\""))
        XCTAssertTrue(next.contains("exact: \"1.2.0\""))
        XCTAssertThrowsError(try ComponentBuilder.pin(manifest, component: .turbo, version: "1.2.0"))
        XCTAssertThrowsError(try ComponentBuilder.pin(manifest + manifest, component: .yams, version: "6.4.2"))
    }

    private func fixture() throws -> URL {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: path) }
        return path
    }

    func testModelFileVerificationAndBackup() async throws {
        let root = try fixture(), variant = LocalVocalDecoder.variant
        let model = root.appendingPathComponent(variant)
        let names = ["AudioEncoder.mlmodelc/coremldata.bin", "MelSpectrogram.mlmodelc/coremldata.bin",
                     "TextDecoder.mlmodelc/coremldata.bin", "config.json"]
        let payload = Data("sample".utf8)
        let digest = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let objects: [[String: Any]] = try names.map { name in
            let file = model.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try payload.write(to: file)
            return ["type":"file","path":variant + "/" + name, "size":payload.count, "oid":"mock", "lfs":["oid":digest]]
        }
        let data = try JSONSerialization.data(withJSONObject: objects)
        let files = try ModelAsset.files(data, variant: variant)
        XCTAssertThrowsError(try ModelAsset.files(data, variant: "other"))
        XCTAssertThrowsError(try ModelAsset.files(JSONSerialization.data(withJSONObject: objects + objects), variant: variant))
        var traversal = objects
        traversal[0]["path"] = variant + "/../file"
        XCTAssertThrowsError(try ModelAsset.files(JSONSerialization.data(withJSONObject: traversal), variant: variant))
        let corrupt = root.appendingPathComponent("different")
        try Data("broken".utf8).write(to: corrupt)
        XCTAssertFalse(try files[0].matches(corrupt))
        let sentinel = model.appendingPathComponent("old")
        try payload.write(to: sentinel)
        try await ComponentStore.installModel(.turbo, offer: .init(assets: files, available: true), root: root) { _ in }
        XCTAssertTrue(FileManager.default.fileExists(atPath: model.appendingPathComponent(".tini-model-ready").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: sentinel.path))
        let old = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.hasPrefix(".Tini-model-") })
        XCTAssertEqual(try Data(contentsOf: old.appendingPathComponent(variant + "/old")), payload)
    }

    func testRefusesReplacingSymlinkAndPreservesOriginal() throws {
        let base = try fixture()
        let original = base.appendingPathComponent("original")
        let link = base.appendingPathComponent("link")
        let next = base.appendingPathComponent("next")
        try Data([12]).write(to: original)
        try Data([14]).write(to: next)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: original)
        XCTAssertThrowsError(try ComponentStore.commit(next, to: link))
        XCTAssertEqual(try Data(contentsOf: original), Data([12]))
    }
}
