import SwiftUI
import YankiCore

/// A short, manually paged column for records without reliable timestamps.
struct PlainLyricsColumn: View {
    let text: String
    let scale: CGFloat
    let alignment: HorizontalAlignment
    let tint: Color
    let onLight: Bool
    @State private var page = 0

    var body: some View {
        let pages = PlainLyricsPages(text)
        let index = pages.clampedIndex(page)
        let foreground: Color = onLight ? .black : .white
        VStack(alignment: alignment, spacing: 18 * scale) {
            Text("Zamanlama yok · elle ilerlet")
                .font(.system(size: 12 * scale, weight: .medium)).foregroundStyle(foreground.opacity(0.55))
            ScrollView {
                VStack(alignment: alignment, spacing: 24 * scale) {
                    ForEach(Array(pages.lines(at: index).enumerated()), id: \.offset) { _, line in
                        Text(line).font(.system(size: 28 * scale, weight: .semibold))
                            .foregroundStyle(tint).lineSpacing(3 * scale)
                            .multilineTextAlignment(alignment == .leading ? .leading : .center)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: alignment == .leading ? .leading : .center)
                    }
                }.frame(maxWidth: .infinity).padding(.vertical, 4 * scale)
            }.id(index)
            HStack(spacing: 20 * scale) {
                Button { page = max(0, index - 1) } label: {
                    Image(systemName: "chevron.left").frame(width: 40 * scale, height: 40 * scale).contentShape(Rectangle())
                }.disabled(index == 0).accessibilityLabel("Önceki söz sayfası")
                Text("\(pages.pages.isEmpty ? 0 : index + 1) / \(pages.pages.count)")
                    .font(.system(size: 13 * scale, weight: .medium).monospacedDigit())
                    .accessibilityLabel("Söz sayfası \(index + 1), toplam \(pages.pages.count)")
                Button { page = min(pages.pages.count - 1, index + 1) } label: {
                    Image(systemName: "chevron.right").frame(width: 40 * scale, height: 40 * scale).contentShape(Rectangle())
                }.disabled(index >= pages.pages.count - 1).accessibilityLabel("Sonraki söz sayfası")
            }.buttonStyle(.plain).foregroundStyle(foreground.opacity(0.75))
                .font(.system(size: 16 * scale, weight: .semibold)).focusable(false)
                .frame(maxWidth: .infinity, alignment: alignment == .leading ? .leading : .center)
        }.onChange(of: text) { _, _ in page = 0 }
    }
}
