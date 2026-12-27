import SwiftUI

/// Coordinates in the 1419 x 1108 master. Keep targets separate even at the
/// smallest lock setting, and outside the album sleeve's click area.
enum DeckControl: CaseIterable, Hashable {
    case restart, power, speed

    func frame(in deck: CGRect) -> CGRect {
        let area: CGRect
        switch self {
        case .restart: area = CGRect(x: 43, y: 920, width: 246, height: 170)
        case .power: area = CGRect(x: 1048, y: 829, width: 149, height: 203)
        case .speed: area = CGRect(x: 1198, y: 826, width: 179, height: 209)
        }
        return CGRect(x: deck.minX + deck.width * area.minX / 1419,
                      y: deck.minY + deck.height * area.minY / 1108,
                      width: deck.width * area.width / 1419, height: deck.height * area.height / 1108)
    }

    static func lockDeck(in size: CGSize) -> CGRect {
        let width = min(size.height / 0.78, size.width / 1.6076)
        return CGRect(x: width * 0.6076, y: size.height / 2 - width * 0.39, width: width, height: width * 0.78)
    }

    @MainActor func perform(on model: AppModel, send: (MusicService.Command) -> Void) {
        switch self {
        case .restart: if (model.track?.duration ?? 0) > 0 { send(.seek(0)) }
        case .power: if model.track != nil { send(.toggle) }
        case .speed: model.vinylPeriod = PlatterSpeed(period: model.vinylPeriod).next.period
        }
    }
}

/// The actual markings live on the hardware. These targets sit beside the
/// cover button in the view tree, so a transport click can't open the cover.
struct DeckButton: View {
    @ObservedObject var model: AppModel
    let control: DeckControl
    @State private var hovering = false

    private var title: String {
        switch control {
        case .restart: return "Şarkıyı başa sar"
        case .power: return model.playing ? "Duraklat" : "Oynat"
        case .speed: return "Plak hızını değiştir"
        }
    }
    private var enabled: Bool {
        switch control {
        case .restart: return (model.track?.duration ?? 0) > 0
        case .power: return model.track != nil
        case .speed: return true
        }
    }

    var body: some View {
        let speed = PlatterSpeed(period: model.vinylPeriod)
        Button { control.perform(on: model, send: model.command) } label: {
            RoundedRectangle(cornerRadius: 5)
                .fill(Theme.orange.opacity(hovering && enabled ? 0.12 : 0.01))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false).disabled(!enabled)
        .onHover { hovering = $0 }
        .accessibilityLabel(title)
        .accessibilityValue(control == .speed ? speed.title : "")
        .help(control == .speed ? "Plak hızı · \(speed.title) → \(speed.next.title)" : title)
    }
}

struct LockDeckButtons: View {
    @ObservedObject var model: AppModel
    var body: some View {
        GeometryReader { geometry in
            let deck = DeckControl.lockDeck(in: geometry.size)
            ForEach(DeckControl.allCases, id: \.self) { control in
                let rect = control.frame(in: deck)
                DeckButton(model: model, control: control)
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
            }
        }
    }
}
