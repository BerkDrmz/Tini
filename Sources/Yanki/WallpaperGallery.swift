import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ImageIO

struct WallpaperEntry: Identifiable, Equatable {
    let id: String
    let title: String
    let preset: Int?
    let fileURL: URL?
}

struct WallpaperScreen: Identifiable {
    let id: String
    let name: String
    fileprivate let screen: NSScreen
}

@MainActor final class WallpaperLibrary: ObservableObject {
    static let shared = WallpaperLibrary()
    @Published private(set) var entries: [WallpaperEntry] = []
    @Published private(set) var screens: [WallpaperScreen] = []
    @Published private(set) var favorites: Set<String>
    @Published var selectedID: String
    @Published var screenID = "all"
    @Published private(set) var status: String?
    @Published private(set) var error: String?
    @Published private(set) var busy = false
    @Published private(set) var canRestore = false
    private var thumbnails: [String: NSImage] = [:]
    private var previous: [String: PreviousWallpaper] = [:]
    private let defaults: UserDefaults
    private let directory: URL

    private struct ImportedImage: Codable {
        let id: String
        let title: String
        let filename: String
    }
    private struct PreviousWallpaper: Codable {
        let url: URL
        let scaling: Int
        let clipping: Bool
        let fill: [Double]?
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Tini/Wallpapers", isDirectory: true)
        favorites = Set(defaults.stringArray(forKey: "wallpaperFavorites") ?? [])
        selectedID = defaults.string(forKey: "wallpaperSelection") ?? "original-0"
        if let data = defaults.data(forKey: "wallpaperRestoreV1"),
           let saved = try? JSONDecoder().decode([String: PreviousWallpaper].self, from: data) { previous = saved }
        canRestore = !previous.isEmpty
        reloadScreens()
        reloadEntries()
    }

    func reloadScreens() {
        screens = NSScreen.screens.enumerated().map { index, screen in
            let number = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
            return WallpaperScreen(id: number.map { String($0) } ?? "screen-\(index)", name: screen.localizedName, screen: screen)
        }
        if screenID != "all", !screens.contains(where: { $0.id == screenID }) { screenID = screens.first?.id ?? "all" }
    }

    func select(_ entry: WallpaperEntry) {
        selectedID = entry.id
        defaults.set(entry.id, forKey: "wallpaperSelection")
        error = nil; status = nil
    }

    func toggleFavorite(_ entry: WallpaperEntry) {
        if favorites.contains(entry.id) { favorites.remove(entry.id) } else { favorites.insert(entry.id) }
        defaults.set(Array(favorites).sorted(), forKey: "wallpaperFavorites")
    }

    var selectedEntry: WallpaperEntry? { entries.first { $0.id == selectedID } }

    func thumbnail(for entry: WallpaperEntry) -> NSImage? {
        if let cached = thumbnails[entry.id] { return cached }
        let image: NSImage?
        if let index = entry.preset {
            image = try? WallpaperPainter.render(index: index, size: CGSize(width: 480, height: 300))
        } else if let url = entry.fileURL {
            image = try? Self.readImage(url, maximumDimension: 640)
        } else { image = nil }
        if let image { thumbnails[entry.id] = image }
        return image
    }

    func importImages() {
        let picker = NSOpenPanel()
        picker.title = "Galerine görsel ekle"
        picker.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .bmp]
        picker.allowsMultipleSelection = true
        picker.canChooseDirectories = false
        guard picker.runModal() == .OK else { return }
        busy = true; error = nil; status = nil
        defer { busy = false }
        var imported = loadImports()
        var failures: [String] = []
        var count = 0
        for source in picker.urls.prefix(30) {
            let access = source.startAccessingSecurityScopedResource()
            defer { if access { source.stopAccessingSecurityScopedResource() } }
            do {
                let image = try Self.readImage(source, maximumDimension: 7680)
                let id = UUID().uuidString.lowercased()
                let target = try exportPNG(image, filename: "import-\(id).png")
                let title = source.deletingPathExtension().lastPathComponent
                imported.append(ImportedImage(id: id, title: title, filename: target.lastPathComponent))
                selectedID = id; count += 1
            } catch { failures.append(source.lastPathComponent) }
        }
        if let data = try? JSONEncoder().encode(imported) { defaults.set(data, forKey: "wallpaperImportsV1") }
        defaults.set(selectedID, forKey: "wallpaperSelection")
        reloadEntries()
        if count > 0 { status = "\(count) görsel galeriye eklendi. Duvar kâğıdı henüz değiştirilmedi." }
        if !failures.isEmpty { error = "Bazı görseller okunamadı. En fazla 40 MB / 40 megapiksel boyutunda PNG, JPEG, HEIC, TIFF veya BMP seç." }
    }

    /// This method is called only by an explicit Apply action in the UI.
    func applySelected() {
        guard let entry = selectedEntry else { error = "Önce galeriden bir görsel seç."; return }
        apply(title: entry.title) { size in
            if let preset = entry.preset { return try WallpaperPainter.render(index: preset, size: size) }
            guard let url = entry.fileURL else { throw WallpaperError.unreadableImage }
            return try Self.readImage(url, maximumDimension: 7680)
        }
    }

    /// Album images are supplied by the caller; no music or network access occurs here.
    func applyAlbumArtwork(_ artwork: NSImage) {
        apply(title: "Albüm kapağı") { _ in artwork }
    }

    func restorePrevious() {
        reloadScreens()
        let targets = chosenScreens()
        guard !targets.isEmpty else { error = "Uygulanacak ekran bulunamadı."; return }
        busy = true; error = nil; status = nil
        defer { busy = false }
        var restored = 0
        var failures: [String] = []
        for display in targets {
            guard let original = previous[display.id] else { continue }
            guard original.url.isFileURL, FileManager.default.fileExists(atPath: original.url.path) else {
                failures.append("\(display.name): önceki görsel bulunamadı"); continue
            }
            var options: [NSWorkspace.DesktopImageOptionKey: Any] = [
                .imageScaling: original.scaling,
                .allowClipping: original.clipping
            ]
            if let fill = original.fill, fill.count == 3 {
                options[.fillColor] = NSColor(srgbRed: fill[0], green: fill[1], blue: fill[2], alpha: 1)
            }
            do {
                try NSWorkspace.shared.setDesktopImageURL(original.url, for: display.screen, options: options)
                previous.removeValue(forKey: display.id); restored += 1
            } catch { failures.append("\(display.name): \(error.localizedDescription)") }
        }
        persistPrevious()
        if restored > 0 { status = "\(restored) ekranın önceki duvar kâğıdı geri yüklendi." }
        else if failures.isEmpty { status = "Seçili ekran için saklanmış önceki duvar kâğıdı yok." }
        if !failures.isEmpty { error = failures.joined(separator: "\n") }
    }

    private func apply(title: String, image: (CGSize) throws -> NSImage) {
        reloadScreens()
        let targets = chosenScreens()
        guard !targets.isEmpty else { error = "Uygulanacak ekran bulunamadı."; return }
        busy = true; error = nil; status = nil
        defer { busy = false }
        var applied = 0
        var failures: [String] = []
        for display in targets {
            do {
                // Keep the pre-Tını image until the user explicitly restores it.
                if previous[display.id] == nil {
                    guard let url = NSWorkspace.shared.desktopImageURL(for: display.screen), url.isFileURL else {
                        throw WallpaperError.previousImageUnavailable
                    }
                    let options = NSWorkspace.shared.desktopImageOptions(for: display.screen) ?? [:]
                    let color = (options[.fillColor] as? NSColor)?.usingColorSpace(.sRGB)
                    previous[display.id] = PreviousWallpaper(
                        url: url,
                        scaling: (options[.imageScaling] as? NSNumber)?.intValue ?? Int(NSImageScaling.scaleProportionallyUpOrDown.rawValue),
                        clipping: (options[.allowClipping] as? NSNumber)?.boolValue ?? false,
                        fill: color.map { [Double($0.redComponent), Double($0.greenComponent), Double($0.blueComponent)] }
                    )
                    persistPrevious()
                }
                let size = Self.outputSize(for: display.screen)
                let source = try image(size)
                let cropped = try Self.aspectFill(source, size: size)
                // Unique paths avoid WindowServer keeping a stale cached rendition.
                let url = try exportPNG(cropped, filename: "wallpaper-\(display.id)-\(UUID().uuidString.lowercased()).png")
                try NSWorkspace.shared.setDesktopImageURL(url, for: display.screen, options: [
                    .imageScaling: NSImageScaling.scaleProportionallyUpOrDown.rawValue,
                    .allowClipping: true,
                    .fillColor: NSColor.black
                ])
                applied += 1
            } catch { failures.append("\(display.name): \(error.localizedDescription)") }
        }
        if applied > 0 { status = "\(title), \(applied) ekrana uygulandı." }
        if !failures.isEmpty { error = failures.joined(separator: "\n") }
    }

    private func chosenScreens() -> [WallpaperScreen] { screenID == "all" ? screens : screens.filter { $0.id == screenID } }
    private func persistPrevious() {
        if let data = try? JSONEncoder().encode(previous) { defaults.set(data, forKey: "wallpaperRestoreV1") }
        canRestore = !previous.isEmpty
    }
    private func loadImports() -> [ImportedImage] {
        guard let data = defaults.data(forKey: "wallpaperImportsV1") else { return [] }
        return (try? JSONDecoder().decode([ImportedImage].self, from: data)) ?? []
    }
    private func reloadEntries() {
        entries = WallpaperPainter.names.enumerated().map { WallpaperEntry(id: "original-\($0.offset)", title: $0.element, preset: $0.offset, fileURL: nil) }
        entries += loadImports().compactMap { imported in
            // Imported filenames are generated UUIDs, not arbitrary paths.
            guard imported.filename == URL(fileURLWithPath: imported.filename).lastPathComponent else { return nil }
            let url = directory.appendingPathComponent(imported.filename)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            return WallpaperEntry(id: imported.id, title: imported.title, preset: nil, fileURL: url)
        }
        if !entries.contains(where: { $0.id == selectedID }) { selectedID = entries.first?.id ?? "original-0" }
    }
    private func exportPNG(_ image: NSImage, filename: String) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let data = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { throw WallpaperError.renderFailed }
        let target = directory.appendingPathComponent(filename)
        try data.write(to: target, options: .atomic)
        return target
    }
    private static func readImage(_ url: URL, maximumDimension: Int) throws -> NSImage {
        let info = try url.resourceValues(forKeys: [.fileSizeKey])
        guard (info.fileSize ?? .max) <= 40_000_000,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let values = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = values[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = values[kCGImagePropertyPixelHeight] as? NSNumber,
              width.doubleValue > 0, height.doubleValue > 0,
              width.doubleValue * height.doubleValue <= 40_000_000 else { throw WallpaperError.unreadableImage }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumDimension,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw WallpaperError.unreadableImage }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
    private static func outputSize(for screen: NSScreen) -> CGSize {
        var width = max(1, screen.frame.width * screen.backingScaleFactor)
        var height = max(1, screen.frame.height * screen.backingScaleFactor)
        let factor = min(1, 7680 / max(width, height), sqrt(32_000_000 / (width * height)))
        width *= factor; height *= factor
        return CGSize(width: width.rounded(), height: height.rounded())
    }
    private static func aspectFill(_ image: NSImage, size: CGSize) throws -> NSImage {
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let context = WallpaperPainter.context(size: size) else { throw WallpaperError.renderFailed }
        let scale = max(size.width / CGFloat(source.width), size.height / CGFloat(source.height))
        let width = CGFloat(source.width) * scale, height = CGFloat(source.height) * scale
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height))
        guard let cg = context.makeImage() else { throw WallpaperError.renderFailed }
        return NSImage(cgImage: cg, size: size)
    }
}

private enum WallpaperError: LocalizedError {
    case unreadableImage, renderFailed, previousImageUnavailable
    var errorDescription: String? {
        switch self {
        case .unreadableImage: return "Görsel okunamadı veya boyut sınırını aşıyor."
        case .renderFailed: return "Duvar kâğıdı görseli hazırlanamadı."
        case .previousImageUnavailable: return "Önceki duvar kâğıdı okunamadığı için bu ekran değiştirilmedi."
        }
    }
}

/// Twelve original, deterministic paintings; no external gallery or licensed assets.
private enum WallpaperPainter {
    static let names = ["Akşam Kıyısı", "Kum ve Sessizlik", "Sisli Orman", "Gece Dağları", "Limon Bahçesi", "Kızıl Vadi", "Adaçayı Tepeleri", "Ay Işığı", "Mavi Körfez", "Sonbahar Gölü", "Karlı Ufuk", "Renk Katmanları"]
    private struct Paint {
        let sky: [NSColor]
        let land: [NSColor]
        let kind: Int
    }
    private static func color(_ hex: Int) -> NSColor {
        NSColor(srgbRed: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255, alpha: 1)
    }
    private static let paintings: [Paint] = [
        Paint(sky: [color(0xE8AD83), color(0x8D6975)], land: [color(0x626575), color(0x3D5460), color(0x263C47)], kind: 0),
        Paint(sky: [color(0xEADFC5), color(0xCBB997)], land: [color(0xC79E74), color(0xA47854), color(0x775C47)], kind: 1),
        Paint(sky: [color(0xBBC8BE), color(0x6E8982)], land: [color(0x6F8A79), color(0x476459), color(0x233D36)], kind: 2),
        Paint(sky: [color(0x6B6D8A), color(0x202943)], land: [color(0x4B536D), color(0x313C55), color(0x1C283E)], kind: 3),
        Paint(sky: [color(0xF4DEAF), color(0xB5C4A4)], land: [color(0xB3BC82), color(0x85945C), color(0x506E46)], kind: 4),
        Paint(sky: [color(0xE9C19D), color(0xBD7C65)], land: [color(0xBA7962), color(0x985C53), color(0x653F43)], kind: 3),
        Paint(sky: [color(0xE0E3CE), color(0xA4B4A8)], land: [color(0x9CAA82), color(0x6E8466), color(0x465F51)], kind: 1),
        Paint(sky: [color(0x4C6683), color(0x17283E)], land: [color(0x37576A), color(0x223F55), color(0x122C40)], kind: 0),
        Paint(sky: [color(0xD5DBD3), color(0x7396A5)], land: [color(0x6694A0), color(0x3D7487), color(0x244E67)], kind: 0),
        Paint(sky: [color(0xD7BFA6), color(0xA4AAA3)], land: [color(0xB19B70), color(0x7E866B), color(0x536F6B)], kind: 5),
        Paint(sky: [color(0xD6E0E7), color(0xA6B9CB)], land: [color(0xDCE2DE), color(0xA0B0B7), color(0x6D8799)], kind: 3),
        Paint(sky: [color(0xDBB6A4), color(0x7C839A)], land: [color(0xB18A83), color(0x7F8797), color(0x4B677C)], kind: 6)
    ]
    private struct Random {
        var state: UInt64
        mutating func unit() -> CGFloat {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat((state >> 32) & 0xFFFF_FFFF) / CGFloat(UInt32.max)
        }
    }
    static func context(size: CGSize) -> CGContext? {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
        return CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
    static func render(index: Int, size: CGSize) throws -> NSImage {
        guard paintings.indices.contains(index), let context = context(size: size) else { throw WallpaperError.renderFailed }
        let paint = paintings[index], width = size.width, height = size.height
        let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: paint.sky.map(\.cgColor) as CFArray, locations: [0, 1])!
        context.drawLinearGradient(gradient, start: CGPoint(x: width * 0.3, y: height * 0.22), end: CGPoint(x: width * 0.68, y: height), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        var random = Random(state: UInt64(index + 1) * 9137)
        if paint.kind == 0 || paint.kind == 5 {
            let horizon = height * 0.43
            context.setFillColor(paint.land[0].cgColor)
            context.fill(CGRect(x: 0, y: 0, width: width, height: horizon))
            // Brushy horizontal water, not an animated or photographic claim.
            for _ in 0..<240 {
                let y = random.unit() * horizon
                context.setStrokeColor(paint.sky[0].withAlphaComponent(0.035 + random.unit() * 0.09).cgColor)
                context.setLineWidth(max(1, height * 0.0015))
                context.move(to: CGPoint(x: random.unit() * width, y: y))
                context.addLine(to: CGPoint(x: random.unit() * width, y: y + height * 0.001)); context.strokePath()
            }
        }
        for layer in 0..<3 {
            let path = CGMutablePath(); path.move(to: .zero)
            let base = height * (0.45 - Double(layer) * 0.14)
            for step in 0...80 {
                let x = CGFloat(step) / 80 * width
                let wave = sin(x / width * 5.4 + CGFloat(index) * 0.6 + CGFloat(layer) * 1.2)
                let ripple = sin(x / width * 17 + CGFloat(layer) * 0.7) * height * 0.025
                var y = base + wave * height * (paint.kind == 3 ? 0.13 : 0.065) + ripple
                if paint.kind == 0 { y = base * 0.52 + sin(x / width * 3.3 + CGFloat(layer)) * height * 0.055; if layer == 0 { y += height * 0.18 } }
                if paint.kind == 6 { y += sin(x / width * 2.1 + CGFloat(index)) * height * 0.09 }
                path.addLine(to: CGPoint(x: x, y: y))
            }
            path.addLine(to: CGPoint(x: width, y: 0)); path.closeSubpath()
            context.setFillColor(paint.land[layer].cgColor); context.addPath(path); context.fillPath()
            context.saveGState(); context.addPath(path); context.clip()
            for _ in 0..<500 {
                let x = random.unit() * width, y = random.unit() * height * 0.6
                let color = random.unit() > 0.45 ? paint.sky[0] : paint.land[min(2, layer + 1)]
                context.setStrokeColor(color.withAlphaComponent(0.04 + random.unit() * 0.08).cgColor)
                context.setLineWidth(max(0.7, height * (0.0006 + random.unit() * 0.0018)))
                context.move(to: CGPoint(x: x, y: y)); context.addLine(to: CGPoint(x: x + width * (0.008 + random.unit() * 0.035), y: y + height * (random.unit() - 0.5) * 0.008)); context.strokePath()
            }
            context.restoreGState()
        }
        if paint.kind == 2 || paint.kind == 4 || paint.kind == 5 {
            for i in 0..<18 {
                let x = (CGFloat(i) + random.unit() * 0.4) / 18 * width
                let base = height * (0.11 + random.unit() * 0.19)
                let treeHeight = height * (0.10 + random.unit() * 0.18)
                context.setFillColor(paint.land[2].withAlphaComponent(0.65 + random.unit() * 0.3).cgColor)
                if paint.kind == 2 {
                    let tree = CGMutablePath(); tree.move(to: CGPoint(x: x, y: base + treeHeight)); tree.addLine(to: CGPoint(x: x - treeHeight * 0.2, y: base)); tree.addLine(to: CGPoint(x: x + treeHeight * 0.2, y: base)); tree.closeSubpath(); context.addPath(tree); context.fillPath()
                } else {
                    context.fill(CGRect(x: x - width * 0.0015, y: base - treeHeight * 0.35, width: width * 0.003, height: treeHeight))
                    context.fillEllipse(in: CGRect(x: x - treeHeight * 0.26, y: base, width: treeHeight * 0.52, height: treeHeight * 0.65))
                    if paint.kind == 4 {
                        context.setFillColor(color(0xE5C66C).withAlphaComponent(0.9).cgColor)
                        for _ in 0..<5 { let dot = max(1.3, width * 0.0024); context.fillEllipse(in: CGRect(x: x + (random.unit() - 0.5) * treeHeight * 0.34, y: base + random.unit() * treeHeight * 0.5, width: dot, height: dot)) }
                    }
                }
            }
        }
        // A fine, deterministic paint grain keeps exports from becoming flat gradients.
        for _ in 0..<1800 {
            context.setFillColor(NSColor.white.withAlphaComponent(random.unit() * 0.025).cgColor)
            context.fill(CGRect(x: random.unit() * width, y: random.unit() * height, width: max(0.6, width * 0.00045), height: max(0.7, height * 0.0015)))
        }
        guard let cg = context.makeImage() else { throw WallpaperError.renderFailed }
        return NSImage(cgImage: cg, size: size)
    }
}

@MainActor struct WallpaperGalleryView: View {
    let artwork: NSImage?
    @StateObject private var library = WallpaperLibrary.shared
    @State private var favoritesOnly = false
    @State private var query = ""
    private var visibleEntries: [WallpaperEntry] {
        library.entries.filter { (!favoritesOnly || library.favorites.contains($0.id)) && (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)) }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Eyebrow(text: "Duvar kâğıtları")
            Text("Tını için çizilmiş 12 özgün manzara. Kendi görsellerini de ekleyebilirsin.").font(.system(size: 11)).foregroundStyle(Theme.muted).lineSpacing(3)
            HStack(spacing: 10) {
                Button { library.importImages() } label: { Label("Görsel ekle", systemImage: "photo.badge.plus") }.buttonStyle(PillButton())
                Button { favoritesOnly.toggle() } label: { Image(systemName: favoritesOnly ? "star.fill" : "star").foregroundStyle(favoritesOnly ? Theme.orange : Theme.muted) }.buttonStyle(.plain).help("Yalnızca favoriler")
            }.disabled(library.busy)
            TextField("Galeride ara", text: $query).textFieldStyle(.roundedBorder).font(.system(size: 11))
            if visibleEntries.isEmpty { Text("Bu seçimde görsel yok.").font(.system(size: 11)).foregroundStyle(Theme.muted) }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120, maximum: 220), spacing: 10)], spacing: 13) {
                ForEach(visibleEntries) { entry in tile(entry) }
            }
            Divider()
            Picker("Uygulanacak ekran", selection: $library.screenID) {
                Text("Tüm ekranlar").tag("all")
                ForEach(library.screens) { Text($0.name).tag($0.id) }
            }.font(.system(size: 11))
            Button { library.applySelected() } label: { Label("Seçili duvar kâğıdını uygula", systemImage: "desktopcomputer") }.buttonStyle(PillButton(filled: true)).disabled(library.busy || library.selectedEntry == nil)
            Button {
                if let artwork { library.applyAlbumArtwork(artwork) }
            } label: { Label("Albüm kapağını duvar kâğıdı yap", systemImage: "square.stack") }.buttonStyle(PillButton()).disabled(library.busy || artwork == nil)
            Button { library.restorePrevious() } label: { Label("Önceki duvar kâğıdını geri getir", systemImage: "arrow.uturn.backward") }.buttonStyle(PillButton()).disabled(library.busy || !library.canRestore)
            if let status = library.status { Text(status).font(.system(size: 10)).foregroundStyle(Theme.olive).lineSpacing(3).fixedSize(horizontal: false, vertical: true) }
            if let error = library.error { NoticeView(text: error) }
            Text("Seçmek yalnızca önizler. Ekranın duvar kâğıdı Uygula düğmesine bastığında değişir; görseller bu Mac’te saklanır.").font(.system(size: 10)).foregroundStyle(Theme.muted).lineSpacing(3)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in library.reloadScreens() }
    }
    private func tile(_ entry: WallpaperEntry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                Button { library.select(entry) } label: {
                    Group {
                        if let image = library.thumbnail(for: entry) { Image(nsImage: image).resizable().aspectRatio(1.6, contentMode: .fit) }
                        else { Rectangle().fill(Theme.surface).aspectRatio(1.6, contentMode: .fit).overlay(Image(systemName: "photo")) }
                    }.clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(library.selectedID == entry.id ? Theme.olive : Theme.line, lineWidth: library.selectedID == entry.id ? 2 : 1))
                }.buttonStyle(.plain).accessibilityLabel("\(entry.title), seç").accessibilityAddTraits(library.selectedID == entry.id ? .isSelected : [])
                Button { library.toggleFavorite(entry) } label: {
                    Image(systemName: library.favorites.contains(entry.id) ? "star.fill" : "star").font(.system(size: 10)).foregroundStyle(.white).frame(width: 24, height: 24).background(.black.opacity(0.3), in: Circle())
                }.buttonStyle(.plain).padding(5).accessibilityLabel("\(entry.title), favori")
            }
            Text(entry.title).font(.system(size: 10)).foregroundStyle(library.selectedID == entry.id ? Theme.ink : Theme.muted).lineLimit(1)
        }
    }
}
