import AppKit
import CryptoKit
import Foundation

enum TiniComponent: String, CaseIterable, Identifiable, Sendable {
    case turbo, small, whisper, yams
    var id: String { rawValue }
    var name: String {
        switch self {
        case .turbo: return "Whisper Large v3 Turbo"
        case .small: return "Whisper Small"
        case .whisper: return "WhisperKit"
        case .yams: return "Yams"
        }
    }
    var variant: String? {
        switch self {
        case .turbo: return LocalVocalDecoder.variant
        case .small: return "openai_whisper-small"
        default: return nil
        }
    }
    var repository: String? {
        switch self {
        case .whisper: return "argmaxinc/argmax-oss-swift"
        case .yams: return "jpsim/Yams"
        default: return nil
        }
    }
    var detail: String {
        switch self {
        case .turbo: return "Söz senkronu için kullanılan yerel ses modeli"
        case .small: return "Önceki ses modeli · kullanımda değil"
        case .whisper: return "Cihazda ses tanıma"
        case .yams: return "Kelime zamanlarını okuma"
        }
    }
}

struct ComponentFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct PackagePins: Decodable {
    struct Pin: Decodable {
        struct State: Decodable { let version: String? }
        let identity: String
        let state: State
    }
    let pins: [Pin]

    static func read(_ file: URL) throws -> PackagePins {
        try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
    }

    func version(_ component: TiniComponent) -> String? {
        guard let identity = component.repository?.split(separator: "/").last?.lowercased() else { return nil }
        return pins.first { $0.identity == identity }?.state.version
    }

    static func release(_ tag: String) -> String? {
        let value = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ part in
            guard let n = UInt32(part) else { return false }
            return String(n) == part
        }) else { return nil }
        return value
    }

    static func newer(_ candidate: String, than installed: String) -> Bool {
        guard let a = release(candidate), let b = release(installed) else { return false }
        return b.split(separator: ".").compactMap { Int($0) }
            .lexicographicallyPrecedes(a.split(separator: ".").compactMap { Int($0) })
    }
}

/// Manifest paths are relative to one specific allow-listed model. Downloaded
/// bytes must match the size and file identifier advertised by the model hub.
struct ModelAsset: Decodable, Sendable {
    struct LFS: Decodable, Sendable { let oid: String }
    let type: String
    let path: String
    let size: Int
    let oid: String
    let lfs: LFS?

    static func files(_ data: Data, variant: String) throws -> [ModelAsset] {
        let files = try JSONDecoder().decode([Self].self, from: data).filter { $0.type == "file" }
        let invalid = ComponentFailure("Model dosya listesi geçersiz.")
        guard (1...256).contains(files.count), Set(files.map(\.path)).count == files.count else { throw invalid }
        for file in files {
            let parts = file.path.components(separatedBy: "/")
            let digest = file.lfs?.oid ?? file.oid
            guard parts.count >= 2, parts.first == variant, parts.allSatisfy({ part in
                !part.isEmpty && !part.hasPrefix(".") && part.utf8.count <= 180 &&
                    part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
            }), (0...900_000_000).contains(file.size), digest.count == (file.lfs == nil ? 40 : 64),
               digest.allSatisfy(\.isHexDigit) else { throw invalid }
        }
        let required = ["AudioEncoder.mlmodelc/coremldata.bin", "MelSpectrogram.mlmodelc/coremldata.bin",
                        "TextDecoder.mlmodelc/coremldata.bin", "config.json"]
        guard files.reduce(0, { $0 + $1.size }) < 1_500_000_000,
              required.allSatisfy({ item in files.contains { $0.path == variant + "/" + item && $0.size > 0 } })
        else { throw invalid }
        return files
    }

    func matches(_ file: URL) throws -> Bool {
        let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, info.fileSize == size else { return false }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        // LFS publishes SHA-256. Ordinary Git objects use a blob identifier
        // including a length header, never used here as a signature.
        var sha = SHA256(), blob = Insecure.SHA1()
        if lfs == nil { blob.update(data: Data("blob \(size)\0".utf8)) }
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            try Task.checkCancellation()
            if lfs != nil { sha.update(data: chunk) } else { blob.update(data: chunk) }
        }
        let digest = lfs != nil ? Array(sha.finalize()) : Array(blob.finalize())
        return digest.map { String(format: "%02x", $0) }.joined() == (lfs?.oid ?? oid).lowercased()
    }
}

struct UpdateOffer: Sendable {
    var version: String?
    var assets: [ModelAsset] = []
    var available: Bool
    var bytes: Int { assets.reduce(0) { $0 + $1.size } }
}

enum ComponentStore {
    static let fm = FileManager.default
    static let hub = "https://huggingface.co"
    static let modelRepo = "argmaxinc/whisperkit-coreml"

    static func modelFolder(_ variant: String, root: URL = LocalVocalDecoder.root) -> URL {
        let direct = root.appendingPathComponent(variant, isDirectory: true)
        if fm.fileExists(atPath: direct.path) { return direct }
        if variant == LocalVocalDecoder.variant,
           let path = try? String(contentsOf: root.appendingPathComponent("model-location.txt"), encoding: .utf8) {
            let folder = URL(fileURLWithPath: path.trimmingCharacters(in: .whitespacesAndNewlines)).standardizedFileURL
            if folder.lastPathComponent == variant,
               folder.resolvingSymlinksInPath().path.hasPrefix(root.resolvingSymlinksInPath().path + "/"),
               fm.fileExists(atPath: folder.path) { return folder }
        }
        return direct
    }

    static func installed(_ item: TiniComponent, bundle: Bundle = .main) -> String? {
        if let variant = item.variant {
            let location = modelFolder(variant)
            return fm.fileExists(atPath: location.appendingPathComponent(".tini-model-ready").path) ? "Yüklü" : nil
        }
        guard let file = bundle.url(forResource: "Components", withExtension: "json") else { return nil }
        return try? PackagePins.read(file).version(item)
    }

    static func fetch(_ address: String, session: URLSession) async throws -> Data {
        guard let url = URL(string: address) else { throw URLError(.badURL) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 24)
        request.setValue("Tini-macOS/" + AppInfo.version, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.host == url.host, data.count < 2_000_000 else {
            throw ComponentFailure("Sürüm bilgisi alınamadı. Daha sonra tekrar dene.")
        }
        return data
    }

    static func check(_ item: TiniComponent, installed: String?, session: URLSession = .shared) async throws -> UpdateOffer {
        if let repo = item.repository {
            struct Release: Decodable { let tag_name: String; let draft: Bool; let prerelease: Bool }
            let data = try await fetch("https://api.github.com/repos/\(repo)/releases/latest", session: session)
            let entry = try JSONDecoder().decode(Release.self, from: data)
            guard !entry.draft, !entry.prerelease, let version = PackagePins.release(entry.tag_name),
                  let installed, PackagePins.release(installed) != nil else {
                throw ComponentFailure("Paket sürümleri doğrulanamadı.")
            }
            return UpdateOffer(version: version, available: PackagePins.newer(version, than: installed))
        }
        guard let variant = item.variant else { throw URLError(.badURL) }
        let data = try await fetch("\(hub)/api/models/\(modelRepo)/tree/main/\(variant)?recursive=true", session: session)
        let files = try ModelAsset.files(data, variant: variant)
        let base = modelFolder(variant).deletingLastPathComponent()
        var changed = installed == nil
        for file in files where !changed {
            let local = base.appendingPathComponent(file.path)
            if !fm.fileExists(atPath: local.path) { changed = true }
            else { changed = try !file.matches(local) }
        }
        return UpdateOffer(assets: files, available: changed)
    }

    /// Replace within the same volume, keeping the previous folder intact.
    static func commit(_ prepared: URL, to target: URL) throws {
        guard try prepared.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true,
              (try? fm.destinationOfSymbolicLink(atPath: target.path)) == nil else {
            throw ComponentFailure("Sembolik bağlantı olan hedef değiştirilemez.")
        }
        if fm.fileExists(atPath: target.path) {
            guard renamex_np(prepared.path, target.path, UInt32(RENAME_SWAP)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } else {
            try fm.moveItem(at: prepared, to: target)
        }
    }

    static func installModel(_ item: TiniComponent, offer: UpdateOffer, root: URL = LocalVocalDecoder.root,
                             session: URLSession = .shared, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let variant = item.variant, !offer.assets.isEmpty else { throw URLError(.badURL) }
        let destination = modelFolder(variant, root: root)
        let parent = destination.deletingLastPathComponent()
        let stage = parent.appendingPathComponent(".Tini-model-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        var saved = false
        defer { if !saved { try? fm.removeItem(at: stage) } }
        var done = 0
        for asset in offer.assets {
            try Task.checkCancellation()
            let file = stage.appendingPathComponent(asset.path)
            guard file.standardizedFileURL.path.hasPrefix(stage.path + "/" + variant + "/"),
                  let remote = URL(string: "\(hub)/\(modelRepo)/resolve/main/\(asset.path)") else { throw URLError(.badURL) }
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let old = parent.appendingPathComponent(asset.path)
            if fm.fileExists(atPath: old.path), (try? asset.matches(old)) == true {
                try fm.copyItem(at: old, to: file)
            } else {
                var request = URLRequest(url: remote, timeoutInterval: 120)
                request.setValue("Tini-macOS/" + AppInfo.version, forHTTPHeaderField: "User-Agent")
                let (temporary, response) = try await session.download(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.scheme == "https",
                      try asset.matches(temporary) else { throw ComponentFailure("İndirilen model dosyası doğrulanamadı.") }
                try fm.moveItem(at: temporary, to: file)
            }
            done += asset.size
            progress(Double(done) / Double(max(1, offer.bytes)))
        }
        try Task.checkCancellation()
        let folder = stage.appendingPathComponent(variant)
        try Data().write(to: folder.appendingPathComponent(".tini-model-ready"))
        let hadOld = fm.fileExists(atPath: destination.path)
        try commit(folder, to: destination)
        saved = hadOld
    }
}

/// Swift packages are statically linked. Build an isolated copy using only
/// the signed local sources, replacing the requested dependency constraint.
enum ComponentBuilder {
    static func pin(_ manifest: String, component: TiniComponent, version: String) throws -> String {
        guard let repository = component.repository, PackagePins.release(version) == version else {
            throw ComponentFailure("Sürüm geçersiz.")
        }
        let prefix = ".package(url: \"https://github.com/\(repository).git\", "
        guard let start = manifest.range(of: prefix)?.upperBound,
              let end = manifest[start...].firstIndex(of: ")"),
              manifest.components(separatedBy: prefix).count == 2 else {
            throw ComponentFailure("Yerel paket tanımı değişmiş.")
        }
        return manifest.replacingCharacters(in: start..<end, with: "exact: \"\(version)\"")
    }

    static func run(_ executable: String, _ args: [String], directory: URL, log: FileHandle) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        process.currentDirectoryURL = directory
        process.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                               "TMPDIR": NSTemporaryDirectory(), "LANG": "en_US.UTF-8", "GIT_TERMINAL_PROMPT": "0"]
        process.standardOutput = log
        process.standardError = log
        process.standardInput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw ComponentFailure("Derleme veya doğrulama başarısız. Mevcut Tını korundu. Xcode kurulumunu ve işlem günlüğünü kontrol et.")
        }
    }

    static var logURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Tini/component-update.log")
    }

    static func install(_ component: TiniComponent, version: String, bundle: Bundle = .main) throws {
        let fm = FileManager.default
        let target = bundle.bundleURL.standardizedFileURL
        let applications = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        guard target.path == applications.appendingPathComponent("Tini.app").path,
              bundle.bundleIdentifier == "studio.tini.mac",
              let archive = bundle.url(forResource: "BuildKit", withExtension: "zip"),
              let installed = ComponentStore.installed(component, bundle: bundle),
              PackagePins.newer(version, than: installed)
        else { throw ComponentFailure("Güncelleme için Uygulamalar klasöründeki Tını’yı aç.") }

        let temp = fm.temporaryDirectory.appendingPathComponent("Tini-build-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: temp) }
        try fm.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: logURL, options: .atomic)
        let log = try FileHandle(forWritingTo: logURL)
        defer { try? log.close() }
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", target.path], directory: temp, log: log)
        try run("/usr/bin/ditto", ["-x", "-k", archive.path, temp.path], directory: temp, log: log)
        let file = temp.appendingPathComponent("Package.swift")
        var manifest = try String(contentsOf: file, encoding: .utf8)
        for library in [TiniComponent.whisper, .yams] {
            guard let current = ComponentStore.installed(library, bundle: bundle) else { throw ComponentFailure("Sürüm bilgisi eksik.") }
            manifest = try pin(manifest, component: library, version: library == component ? version : current)
        }
        try manifest.write(to: file, atomically: true, encoding: .utf8)
        try run("/bin/bash", ["scripts/build-app.sh", "--component-update"], directory: temp, log: log)

        let backup = applications.appendingPathComponent(".Tini-backup-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: backup, withIntermediateDirectories: false)
        let candidate = backup.appendingPathComponent("Tini.app")
        var swapped = false
        defer { if !swapped { try? fm.removeItem(at: backup) } }
        try run("/usr/bin/ditto", ["--norsrc", "--noextattr", temp.appendingPathComponent("dist/Tini.app").path,
                                 candidate.path], directory: temp, log: log)
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", candidate.path], directory: temp, log: log)
        guard let built = Bundle(url: candidate), built.bundleIdentifier == "studio.tini.mac",
              ComponentStore.installed(component, bundle: built) == version,
              fm.isExecutableFile(atPath: candidate.appendingPathComponent("Contents/MacOS/Tini").path),
              built.url(forResource: "BuildKit", withExtension: "zip") != nil,
              try PackagePins.read(target.appendingPathComponent("Contents/Resources/Components.json")).version(component) == installed
        else { throw ComponentFailure("Paket bilgisi doğrulanamadı. Mevcut sürüm korundu.") }
        try ComponentStore.commit(candidate, to: target)
        swapped = true
    }
}
