import SwiftUI
import YankiCore

struct LyricsAttribution: View {
    @ObservedObject var service: LyricsService
    let scale: CGFloat
    let onLight: Bool
    var body: some View {
        if let name = service.lrcmuxSourceName, let sourceURL = service.originURL {
            HStack(spacing: 6 * scale) {
                Link("LRCMux", destination: URL(string: "https://lrcmux.dev/")!)
                Text("·")
                Link(name, destination: sourceURL)
            }.font(.system(size: 10 * scale)).foregroundStyle((onLight ? Color.black : .white).opacity(0.7))
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if let credit = service.unisonCredit {
            VStack(alignment: .leading, spacing: 4 * scale) {
                Link("Lyrics from Unison", destination: credit.sourceURL)
                Link("Gönderen: \(credit.submitter)", destination: credit.submitterURL)
            }.font(.system(size: 10 * scale)).foregroundStyle((onLight ? Color.black : .white).opacity(0.7))
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if service.attributionID != nil {
            VStack(alignment: .leading, spacing: 5 * scale) {
                HStack(spacing: 6 * scale) {
                    Text("Lyrics powered by").font(.system(size: 10 * scale))
                    Link(destination: service.originURL ?? URL(string: "https://www.musixmatch.com/")!) {
                        Group {
                            if let url = Bundle.main.url(forResource: "Musixmatch", withExtension: "png"), let logo = NSImage(contentsOf: url) {
                                Image(nsImage: logo).resizable().scaledToFit()
                            } else { Text("Musixmatch").font(.system(size: 11 * scale, weight: .semibold)) }
                        }.frame(width: 88 * scale, height: 19 * scale).padding(4 * scale)
                            .foregroundStyle(.black).background(.white, in: RoundedRectangle(cornerRadius: 4 * scale))
                    }.accessibilityLabel("Musixmatch söz kaynağı")
                }
                Text(service.copyright).font(.system(size: 9 * scale)).fixedSize(horizontal: false, vertical: true)
            }.foregroundStyle((onLight ? Color.black : .white).opacity(0.7))
                .frame(maxWidth: .infinity, alignment: .leading)
                .task(id: service.attributionID) { await service.recordLyricsView() }
        }
    }
}
