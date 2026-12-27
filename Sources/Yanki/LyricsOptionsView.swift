import SwiftUI
import YankiCore

/// The parent should own this service and call prepare(for:) on every track change.
struct LyricsOptionsView: View {
    @ObservedObject var service: LyricsService
    @ObservedObject var autoSync: VocalSyncService
    let track: Track?
    var onRetryAudio: () -> Void = {}
    let onApply: ([TimedLyric]) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Sesle otomatik senkron", isOn: $autoSync.enabled).toggleStyle(.switch).controlSize(.small)
            Text("Çalan uygulamanın sesi bu Mac’te kelimelere dönüştürülüp sözlerle eşleştirilir. Ses sunucuya gönderilmez veya dosyaya kaydedilmez. macOS kayıt göstergesi görünür.")
                .font(.system(size: 10)).foregroundStyle(.secondary).lineSpacing(3)
            Text("Ücretsiz yerel ses modeli ilk kullanımda yaklaşık 646 MB indirilir. İlk eşleşme için birkaç dize dinlenir; sonraki şarkılarda model tekrar indirilmez.")
                .font(.system(size: 10)).foregroundStyle(.secondary).lineSpacing(3)
            if autoSync.enabled {
                Text(autoSync.status).font(.system(size: 11, weight: .medium))
                Text(autoSync.adjustmentLabel).font(.system(size: 10)).foregroundStyle(.secondary)
                DisclosureGroup("Eşleşme ayrıntıları") {
                    Text("Yıldızlar · Vokale göre tahmini fark").fontWeight(.semibold)
                    Text(autoSync.timingSummary?.label ?? "Yıldızlar görünürken güvenilir bir başlangıç bekleniyor.")
                        .monospacedDigit().fixedSize(horizontal: false, vertical: true)
                    Text("Son 64 benzersiz eşleşmede ilk çizim ile ses modelinin bulduğu başlangıç karşılaştırılır. Satır zamanlı sözlerde yalnızca satır başları ölçülür. Ekran ve hoparlör gecikmeleri tahminidir.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Text(autoSync.recognizedPreview.isEmpty ? "Henüz anlaşılır bir ifade duyulmadı." : "Son duyulan ifade: \(autoSync.recognizedPreview)")
                        .font(.system(size: 10)).foregroundStyle(.secondary).lineSpacing(3)
                    Text("Bu kısa ifade yalnızca bellekte tutulur; dosyaya kaydedilmez.")
                        .font(.system(size: 9)).foregroundStyle(.secondary)
                }.font(.system(size: 10))
                HStack {
                    Button("Tekrar dene") { onRetryAudio(); autoSync.retry() }
                    Button("Ses izni") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") { NSWorkspace.shared.open(url) }
                    }
                }.buttonStyle(.bordered).controlSize(.small)
            }
            Divider()
            Toggle("Çevrimiçi şarkı sözleri", isOn: $service.onlineEnabled).toggleStyle(.switch).controlSize(.small)
            Text("Zamanlı sözler önceliklidir. Uygun kayıt yoksa satır geçişleri tahmin edilir.")
                .font(.system(size: 10)).foregroundStyle(.secondary).lineSpacing(3)
            Text("Ücretsiz kaynaklar: LRCLIB + LRCMux + Unison. Şarkı adı, sanatçı, albüm ve süreyle eşleşme aranır. Ödeme, hesap veya API anahtarı gerekmez.")
                .font(.system(size: 10)).foregroundStyle(.secondary).lineSpacing(3)
            if service.lrcmux != nil {
                Link("LRCMux kaynağı ↗", destination: URL(string: "https://lrcmux.dev/")!).font(.system(size: 10))
            }
            if service.unison != nil {
                Text(service.unisonStatus).font(.system(size: 10)).foregroundStyle(.secondary)
                Link("Unison kaynağı ↗", destination: URL(string: "https://unison.betterlyrics.org/")!).font(.system(size: 10))
            }
            HStack(spacing: 12) {
                Button { if let track { service.fetch(track: track, refresh: true) } } label: {
                    Label(service.isLoading ? "Aranıyor…" : "Bu şarkının sözlerini bul", systemImage: "text.magnifyingglass")
                }.disabled(!service.onlineEnabled || service.isLoading || track == nil || track?.source == .automatic)
                if service.isLoading { Button("İptal") { service.cancel() }.font(.system(size: 10)) }
            }.buttonStyle(.bordered).controlSize(.small)
            Text(service.status.label).font(.system(size: 11, weight: .medium))
            if let error = service.error { Text(error).font(.system(size: 10)).foregroundStyle(.orange).lineSpacing(3) }
            if let warning = service.warning { Text(warning).font(.system(size: 10)).foregroundStyle(.orange).lineSpacing(3) }
            if let origin = service.origin {
                HStack(spacing: 6) {
                    Text(origin)
                    if let url = service.originURL { Link("Kaynak ↗", destination: url) }
                }.font(.system(size: 9)).foregroundStyle(.secondary)
            }
            if track != nil && !autoSync.enabled {
                VStack(alignment: .leading, spacing: 7) {
                    Text("Bu şarkının senkron ayarı").font(.system(size: 11, weight: .medium))
                    HStack(spacing: 8) {
                        Button("Geri al") { service.setTimingAdjustment(service.timingAdjustment - 0.1) }
                            .accessibilityLabel("Sözleri 0,1 saniye geri al")
                            .disabled(!service.canAdjustTiming || service.timingAdjustment <= -5)
                        Text(service.timingAdjustmentLabel).font(.system(size: 11, weight: .medium)).monospacedDigit()
                            .frame(width: 110)
                        Button("Öne al") { service.setTimingAdjustment(service.timingAdjustment + 0.1) }
                            .accessibilityLabel("Sözleri 0,1 saniye öne al")
                            .disabled(!service.canAdjustTiming || service.timingAdjustment >= 5)
                        Button("Sıfırla") { service.setTimingAdjustment(0) }
                            .disabled(!service.canAdjustTiming || service.timingAdjustment == 0)
                    }.buttonStyle(.bordered).controlSize(.small)
                    Text("Sözler geç geliyorsa öne, erken geliyorsa geri al. 0,1 saniyelik ayar yalnızca bu kayıt için saklanır; kaynak zamanları değişmez.")
                        .font(.system(size: 10)).foregroundStyle(.secondary).lineSpacing(3)
                }.padding(.vertical, 4)
            }
            if !service.lines.isEmpty {
                Text(service.timingQuality.label).font(.system(size: 10)).foregroundStyle(.secondary)
                if service.timingQuality == .lineOnly {
                    Text("Mercek, kelime zamanı bulunmayan satırları bir bütün olarak gösterir. Büyük Sözler, Yıldızlar ve Terminal bu satırlarda kelime zamanlarını tahmin eder.").font(.system(size: 10)).foregroundStyle(.secondary)
                }
                Button("Söz görünümünde göster") { onApply(service.lines) }.buttonStyle(.borderedProminent).controlSize(.small)
            } else if service.status == .unsynced {
                Text(!service.versionGuide.isEmpty ? "Satır aralıkları aynı albümdeki farklı süreli kayıttan tahmin ediliyor." : service.estimatedVersionLines.isEmpty ? "Satır geçişleri şarkı süresinden tahmin ediliyor. Kendi zamanlaman için LRC dosyası ekleyebilirsin." : "Aynı sözlere sahip iki kaydın satır zamanlarından tahmin ediliyor. Bu sürümde geçişler farklı olabilir.").font(.system(size: 10)).foregroundStyle(.secondary).lineSpacing(3)
                ScrollView {
                    Text(service.plainLyrics).font(.system(size: 12)).textSelection(.enabled).lineSpacing(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 180)
            }
        }
    }

}
