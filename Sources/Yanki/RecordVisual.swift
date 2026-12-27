import SwiftUI
import YankiCore

/// Main lock artwork only. The compact return control stays a simple record.
struct RecordVisual: View {
    @ObservedObject var model: AppModel
    let presentation: RecordPresentation

    var body: some View {
        GeometryReader { g in
            switch presentation {
            case .vinyl:
                disc.frame(width: g.size.height, height: g.size.height)
                    .position(x: g.size.width / 2, y: g.size.height / 2)
            case .sleeve:
                let side = min(g.size.height, g.size.width / RecordPresentation.sleeve.aspectRatio)
                let diameter = side * 0.955
                ZStack(alignment: .topLeading) {
                    disc.frame(width: diameter, height: diameter)
                        .position(x: side * 1.573 - diameter / 2, y: g.size.height / 2)
                    jacket.frame(width: side, height: side)
                        .position(x: side / 2, y: g.size.height / 2)
                }
            case .turntable:
                let deck = DeckControl.lockDeck(in: g.size)
                let deckWidth = deck.width
                let sleeveSide = deckWidth * 0.62
                let deckHeight = deck.height
                ZStack(alignment: .topLeading) {
                    jacket.frame(width: sleeveSide, height: sleeveSide)
                        .rotationEffect(.degrees(DesktopSceneLayout.sleeveTilt))
                        .position(x: sleeveSide / 2, y: g.size.height / 2 + deckWidth * 0.025)
                    TurntableDeck(model: model).frame(width: deckWidth, height: deckHeight)
                        .position(x: deck.midX, y: deck.midY)
                }
            }
        }
        .accessibilityHidden(true)
    }

    private var disc: some View {
        VinylRecord(artwork: model.artwork, artworkKey: model.artworkKey, playing: model.playing, reducedMotion: model.motionReduced,
                    tint: model.vinylTint, period: model.vinylPeriod, shadow: true, labelRatio: model.vinylLabelSize, grooves: model.vinylGrooves)
    }
    private var jacket: some View {
        HeldArtworkView(image: model.artwork, missing: model.artworkMissing)
            .overlay(Rectangle().strokeBorder(.white.opacity(0.1), lineWidth: 1))
            .overlay(CoverSheen(radius: 2))
            .shadow(color: .black.opacity(0.4), radius: 8, x: 2, y: 5)
    }
}

/// Kılıf kapağı: yeni şarkının kapağı yüklenirken (genelde yarım saniye) boş kılıf göstermek yerine son
/// kapağı tutar, yeni kapak gelince 0,45 sn'de yumuşakça geçer. Kapak hiç yoksa boş kılıf gösterilir.
struct HeldArtworkView: View {
    var image: NSImage?
    var missing: Bool
    @State private var held: NSImage?
    var body: some View {
        let shown = image ?? (missing ? nil : held)
        ZStack {
            ArtworkView(image: shown, missing: missing && image == nil)
                .id(shown.map(ObjectIdentifier.init))
                .transition(.opacity)
        }
        .animation(.easeInOut(duration: 0.45), value: shown.map(ObjectIdentifier.init))
        .onChange(of: image.map(ObjectIdentifier.init), initial: true) { _, _ in if let image { held = image } }
    }
}

struct RecordControlShape: Shape {
    var circular: Bool
    func path(in rect: CGRect) -> Path {
        circular ? Path(ellipseIn: rect) : Path(roundedRect: rect, cornerRadius: min(rect.width, rect.height) * 0.02)
    }
}
