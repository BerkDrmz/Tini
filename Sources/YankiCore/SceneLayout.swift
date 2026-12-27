import Foundation

/// Kilit ekranı sahnesinin üç görünümü. Sıra referanstaki tıklama sırasıdır:
/// plak → kapak (albüm duvar kâğıdı olur) → sözler → plak.
public enum SceneMode: Int, CaseIterable, Sendable {
    case record, cover, lyrics
    public func next(lyricsAvailable: Bool) -> SceneMode {
        switch self {
        case .record: return .cover
        case .cover: return lyricsAvailable ? .lyrics : .record
        case .lyrics: return .record
        }
    }
}

public enum RecordPresentation: Int, CaseIterable, Codable, Sendable {
    case vinyl, sleeve, turntable
    public var aspectRatio: CGFloat {
        switch self { case .vinyl: return 1; case .sleeve: return 1.573; case .turntable: return 2.06 }
    }
}

/// Referans ölçümlerinden türetilen yerleşim. Tüm değerler, 1710 × 1107 pt ekranda
/// çalışan referans uygulamanın erişilebilirlik çerçevelerinden (plak 174 pt, küçük kapak
/// 54 pt, kart içeriği 708…1001 pt) ve resmî sitedeki etkileşimli örneğin oranlarından
/// (kapak 18,6 / 25,8 birim, söz sütunu 27 birim; 1 birim = ekran genişliğinin %1'i) gelir.
/// Dikey konumlar ekran yüksekliğine, boyutlar ekran genişliğine oranlanır.
public struct LockSceneLayout: Equatable, Sendable {
    public static let referenceWidth: CGFloat = 1710
    public static let referenceHeight: CGFloat = 1107

    public let screen: CGSize
    public let mode: SceneMode
    public let showsRecord: Bool
    public let recordPresentation: RecordPresentation
    public let mainVisual: CGRect
    public var recordControl: CGRect { mode == .record ? mainVisual : vinyl }
    /// Ölçek: ekranın referansa (1710 × 1107) oranı; geniş ekranlarda yükseklik belirleyicidir.
    public let scale: CGFloat

    public let vinyl: CGRect
    public let cover: CGRect
    public let coverRadius: CGFloat
    public let card: CGRect
    public let cardRadius: CGFloat
    public let slot: CGFloat
    public let hint: CGPoint
    public let lyrics: CGRect
    /// Kelime stilleri tam ekranken (Needle kaydı: kart ve kapak yok) kelimelerin çizildiği ve
    /// tıklanınca plağa dönülen alan. Diğer durumlarda boş.
    public let words: CGRect
    public let fullScreenWords: Bool

    public init(screen: CGSize, mode: SceneMode, showsRecord: Bool = true, recordPresentation: RecordPresentation = .vinyl, recordSize: Double = 1,
                fullScreenWords: Bool = false, wideLyrics: Bool = false) {
        self.screen = screen; self.mode = mode; self.showsRecord = showsRecord
        self.fullScreenWords = mode == .lyrics && fullScreenWords
        var wordsRect = CGRect.zero
        self.recordPresentation = recordPresentation
        let s = min(1.6, max(0.62, min(screen.width / Self.referenceWidth, screen.height / Self.referenceHeight)))
        scale = s
        let midX = screen.width / 2
        // Dikey çapa: referansta plağın üstü ekran yüksekliğinin %42,46'sında (470 / 1107).
        let top = screen.height * (470 / Self.referenceHeight)
        func y(_ reference: CGFloat) -> CGFloat { top + (reference - 470) * s }

        switch mode {
        case .record:
            let cardWidth = 323 * s, cardHeight = 140 * s
            let cardTop = showsRecord ? y(678) : y(560)
            card = CGRect(x: midX - cardWidth / 2, y: cardTop, width: cardWidth, height: cardHeight)
            slot = 54 * s
            vinyl = CGRect(x: midX - 87 * s, y: y(470), width: 174 * s, height: 174 * s)
            cover = CGRect(x: card.minX + 15 * s, y: card.minY + 13 * s, width: slot, height: slot)
            coverRadius = 6 * s
            lyrics = CGRect(x: midX, y: y(292), width: 0, height: 0)
        case .cover:
            let side = 318 * s
            cover = CGRect(x: midX - side / 2, y: y(354), width: side, height: side)
            coverRadius = 24 * s
            let cardWidth = 311 * s, cardHeight = 136 * s
            card = CGRect(x: midX - cardWidth / 2, y: y(710), width: cardWidth, height: cardHeight)
            slot = 51 * s
            vinyl = CGRect(x: card.minX + 15 * s, y: card.minY + 13 * s, width: slot, height: slot)
            lyrics = CGRect(x: midX, y: y(292), width: 0, height: 0)
        case .lyrics where fullScreenWords:
            // Kapak ortadaki yerinde söner (arka plan zaten kapaktır), kart gizlenir.
            let side = 318 * s
            cover = CGRect(x: midX - side / 2, y: y(354), width: side, height: side)
            coverRadius = 24 * s
            let cardWidth = 311 * s, cardHeight = 136 * s
            card = CGRect(x: midX - cardWidth / 2, y: y(710), width: cardWidth, height: cardHeight)
            slot = 51 * s
            vinyl = CGRect(x: card.minX + 15 * s, y: card.minY + 13 * s, width: slot, height: slot)
            // Sözlerin kaynağı ve "tahmini kelime zamanı" notu sol altta, parola alanının üstünde.
            lyrics = CGRect(x: screen.width * 0.08, y: screen.height * 0.765, width: screen.width * 0.42, height: screen.height * 0.05)
            wordsRect = CGRect(x: screen.width * 0.08, y: screen.height * 0.27, width: screen.width * 0.84, height: screen.height * 0.50)
        case .lyrics:
            let side = 430 * s
            // Kapak solda (ekranın %13,7'sinden başlar), sözler sağda (%51,4'ten başlar).
            let coverX = screen.width * 0.137
            let lyricsTop = screen.height * 0.29
            cover = CGRect(x: coverX, y: lyricsTop, width: side, height: side)
            coverRadius = 26 * s
            let cardWidth = 308 * s, cardHeight = 120 * s
            card = CGRect(x: cover.midX - cardWidth / 2, y: cover.maxY + 28 * s, width: cardWidth, height: cardHeight)
            slot = 46 * s
            vinyl = CGRect(x: card.minX + 14 * s, y: card.minY + 11 * s, width: slot, height: slot)
            // Satırlar: referanstaki 27 birimlik sütun. Kelime stilleri (kapak solda kalır): kapağın
            // sağındaki alanın tamamı, böylece büyük kelimeler dar sütunda küçülmez.
            lyrics = wideLyrics
                ? CGRect(x: screen.width * 0.47, y: lyricsTop, width: screen.width * 0.45, height: min(581 * s, screen.height * 0.82 - lyricsTop))
                : CGRect(x: screen.width * 0.514, y: lyricsTop, width: screen.width * 0.27, height: min(581 * s, screen.height * 0.82 - lyricsTop))
        }
        // Grow upward from a fixed gap above the card; never scale the transport or
        // place the artwork in the system clock/password areas or outside the panel.
        let size = recordSize.isFinite ? min(1.6, max(0.75, recordSize)) : 1
        let bottom = card.minY - 34 * s
        let availableHeight = max(0, bottom - screen.height * 0.25)
        let height = min(174 * s * size, availableHeight, screen.width * 0.82 / recordPresentation.aspectRatio)
        let width = height * recordPresentation.aspectRatio
        mainVisual = CGRect(x: midX - width / 2, y: bottom - height, width: width, height: height)
        cardRadius = 22 * s
        hint = CGPoint(x: card.midX, y: card.maxY + 25 * s)
        words = wordsRect
    }

    /// Kart, görünür kapak/plak ve elle gezilen sözlerin sınırlı sütunu fareyi yakalar.
    /// Bunların dışındaki her nokta kilit ekranına ve masaüstüne geçer.
    public func isInteractive(_ point: CGPoint, coverVisible: Bool = true, lyricsInteractive: Bool = false) -> Bool {
        if fullScreenWords { return words.contains(point) || (lyricsInteractive && lyrics.contains(point)) }
        if mode == .lyrics, lyricsInteractive, lyrics.contains(point) { return true }
        if card.contains(point) || (coverVisible && cover.contains(point)) { return true }
        guard mode != .record || showsRecord else { return false }
        if mode == .record && recordPresentation != .vinyl { return mainVisual.contains(point) }
        let rect = recordControl
        let dx = point.x - rect.midX, dy = point.y - rect.midY
        return dx * dx + dy * dy <= (rect.width / 2) * (rect.width / 2)
    }

    /// Sistem saati ve tarihinin bulunduğu üst bant ile parola / Touch ID alanının bulunduğu
    /// alt bant. Etkileşimli öğeler bu bantlara taşmamalıdır.
    public var reservedTop: CGFloat { screen.height * 0.25 }
    public var reservedBottom: CGFloat { screen.height * 0.82 }
    public var staysClearOfSystemUI: Bool {
        if fullScreenWords { return words.minY >= reservedTop && max(words.maxY, lyrics.maxY) <= reservedBottom }
        let tops = [card.minY, cover.minY, (mode == .record && showsRecord) ? mainVisual.minY : card.minY]
        let bottoms = [card.maxY, cover.maxY, (mode == .record && showsRecord) ? mainVisual.maxY : card.maxY] + (mode == .lyrics ? [] : [hint.y + 10 * scale])
        return (tops.min() ?? 0) >= reservedTop && (bottoms.max() ?? 0) <= reservedBottom
    }
}

/// Masaüstü sahnelerinin (pikap, kılıf, aura) referans ekran görüntülerinden ölçülen oranları.
public struct DesktopSceneLayout: Equatable, Sendable {
    public let screen: CGSize
    public let unit: CGFloat
    public init(screen: CGSize) { self.screen = screen; unit = screen.width / 100 }

    // Pikap: gövde ekran genişliğinin %40,6'sı, en-boy 0,78. Kılıf (%25,2) gövdenin soluna
    // yaslanır ve ikisi birlikte ortalanır; kılıf −5,7° eğiktir ve gövdenin biraz altındadır.
    public var sleeveSide: CGFloat { 25.2 * unit }
    public static let sleeveTilt: Double = -5.7
    public var deck: CGRect {
        let width = 40.6 * unit, height = width * 0.78
        let total = width + sleeveSide * 0.98
        return CGRect(x: (screen.width - total) / 2 + sleeveSide * 0.98, y: screen.height * 0.2656, width: width, height: height)
    }
    public var tiltedSleeve: CGRect {
        let deck = deck, side = sleeveSide
        return CGRect(x: deck.minX - side * 0.98, y: deck.midY + deck.width * 0.045 - side / 2, width: side, height: side)
    }
    /// Kolun dikeyden açısı (derece): şarkının başında 30,2°, ilerledikçe iç oluğa doğru +20°.
    /// Duraklatıldığında kol plağın dışındaki dinlenme konumuna (12°) döner.
    public static func tonearmAngle(progress: Double, playing: Bool) -> Double {
        playing ? 30.2 + 20 * min(1, max(0, progress)) : 12
    }
    // Kılıf: kapak %29,1; plak kapağın sağından dışarı çıkar.
    public var jacket: CGRect {
        let side = 29.1 * unit, total = side + 0.573 * side
        return CGRect(x: (screen.width - total) / 2, y: screen.height * 0.219, width: side, height: side)
    }
    public func jacketVinyl(out: Bool) -> CGRect {
        let jacket = jacket, diameter = jacket.width * 0.955
        let centerX = out ? jacket.maxX + jacket.width * 0.095 : jacket.midX
        return CGRect(x: centerX - diameter / 2, y: jacket.midY - diameter / 2, width: diameter, height: diameter)
    }
    // Aura: kapak %24,3, ortalanmış.
    public var auraCover: CGRect {
        let side = 24.3 * unit
        return CGRect(x: (screen.width - side) / 2, y: screen.height * 0.245, width: side, height: side)
    }
}
