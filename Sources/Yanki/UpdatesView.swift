import AppKit
import SwiftUI

@MainActor final class ComponentUpdates: ObservableObject {
    static let shared = ComponentUpdates()
    @Published var offers: [TiniComponent: UpdateOffer] = [:]
    @Published var issues: [TiniComponent: String] = [:]
    @Published var checking = false
    @Published var updating: TiniComponent?
    @Published var progress: Double = 0
    @Published var lastChecked: Date?
    @Published var restart: TiniComponent?
    private var task: Task<Void, Never>?
    let installed: [TiniComponent: String]
    var busy: Bool { checking || updating != nil }
    var models: [TiniComponent] { installed[.small] == nil ? [.turbo] : [.turbo, .small] }

    init() {
        installed = Dictionary(uniqueKeysWithValues: TiniComponent.allCases.compactMap { item in
            ComponentStore.installed(item).map { (item, $0) }
        })
    }
    func check() {
        guard !busy, restart == nil else { return }
        checking = true
        offers.removeAll()
        issues.removeAll()
        task = Task {
            defer { checking = false; task = nil }
            for item in [TiniComponent.whisper, .yams] + models {
                if Task.isCancelled { return }
                do {
                    offers[item] = try await ComponentStore.check(item, installed: installed[item])
                } catch {
                    if Task.isCancelled { return }
                    issues[item] = error.localizedDescription
                }
            }
            lastChecked = Date()
        }
    }
    func cancel() { task?.cancel() }

    func update(_ item: TiniComponent) {
        guard !busy, restart == nil, let offer = offers[item], offer.available else { return }
        progress = 0
        updating = item
        issues[item] = nil
        task = Task {
            defer { updating = nil; task = nil }
            do {
                if let version = offer.version {
                    try await Task.detached(priority: .utility) {
                        try ComponentBuilder.install(item, version: version)
                    }.value
                } else {
                    try await ComponentStore.installModel(item, offer: offer) { [self] value in
                        Task { @MainActor in
                            if self.updating == item { self.progress = value }
                        }
                    }
                }
                restart = item
            } catch {
                if !Task.isCancelled { issues[item] = error.localizedDescription }
            }
        }
    }

    func relaunch() {
        guard let item = restart else { return }
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/bash")
        helper.arguments = ["-c", """
        for i in {1..100}; do
          kill -0 "$1" 2>/dev/null || exec /usr/bin/open "$2"
          /bin/sleep 0.15
        done
        """, "Tini", String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath]
        do {
            try helper.run()
            NSApp.terminate(nil)
        } catch {
            issues[item] = "Tını’yı kapatıp Uygulamalar klasöründen tekrar aç."
        }
    }
}

struct UpdatesView: View {
    @ObservedObject var sync: VocalSyncService
    @ObservedObject private var store = ComponentUpdates.shared
    @State private var selection: TiniComponent?

    var body: some View {
        Card {
            HStack(spacing: 12) {
                Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                    .font(.system(size: 32)).foregroundStyle(Theme.olive)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Bileşenler").font(.system(size: 14, weight: .semibold))
                    Text(status).font(.system(size: 11)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 2)
                if store.restart != nil {
                    Button("Yeniden başlat") { store.relaunch() }.buttonStyle(PillButton(filled: true))
                } else if store.checking {
                    ProgressView().controlSize(.small)
                    Button("İptal") { store.cancel() }.buttonStyle(PillButton())
                } else {
                    Button("Güncellemeleri denetle") { store.check() }.buttonStyle(PillButton(filled: true))
                        .disabled(store.busy)
                }
            }
        }
        SectionTitle("İndirilen ses modelleri")
        rows(store.models)
        SectionTitle("Uygulamayla gelen kütüphaneler")
        rows([.whisper, .yams])
        Text("Denetleme yalnızca düğmeye bastığında GitHub ve Hugging Face’e bağlanır. Ses ve şarkı bilgisi gönderilmez. Kütüphaneler Xcode ile bu Mac’te derlenir. Testler geçerse önceki sürüm yedeklenir.")
            .font(.system(size: 11)).foregroundStyle(Theme.muted).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            .alert(item: $selection) { component in
                let isModel = component.variant != nil
                return Alert(title: Text("\(component.name) güncellensin mi?"),
                             message: Text(isModel
                               ? "Değişen dosyalar Hugging Face’ten indirilip doğrulanacak. Önceki model yedeklenecek."
                               : "GitHub’daki \(store.offers[component]?.version ?? "") sürümü ayrı bir kopyada derlenecek. Bu işlem birkaç dakika sürebilir. Başarılı olursa önceki Tını yedeklenir ve yeni sürüm yeniden başlatınca açılır."),
                             primaryButton: .default(Text("Güncelle")) { store.update(component) },
                             secondaryButton: .cancel(Text("Vazgeç")))
            }
    }
    private var status: String {
        if store.restart != nil { return "Kurulum tamamlandı. Değişikliği uygulamak için Tını’yı yeniden başlat." }
        if store.checking { return "Sürümler ve yerel dosyalar kontrol ediliyor…" }
        if let item = store.updating { return item.variant == nil ? "Derleniyor ve test ediliyor…" : "Model hazırlanıyor…" }
        guard let date = store.lastChecked else { return "Sürümleri ve dosya bütünlüğünü kontrol et." }
        let count = store.offers.values.filter(\.available).count
        let text = count > 0 ? "\(count) güncelleme var" : store.issues.isEmpty ? "Tüm bileşenler güncel" : "Denetleme tamamlanamadı"
        return text + " · " + date.formatted(date: .omitted, time: .shortened)
    }
    private func rows(_ items: [TiniComponent]) -> some View {
        Card {
            ForEach(items) { item in
                if item != items.first { Divider().overlay(Theme.line) }
                let offer = store.offers[item]
                let current = store.installed[item] ?? "Yüklü değil"
                let size = offer.map { $0.bytes > 0 ? " · " + ByteCountFormatter.string(fromByteCount: Int64($0.bytes), countStyle: .file) : "" } ?? ""
                let version = offer.flatMap { $0.available ? $0.version : nil }
                SettingsRow(title: item.name, detail: item.detail + "\n" + current + (version.map { " → " + $0 } ?? "") + size,
                            symbol: item.variant == nil ? "shippingbox" : "waveform") {
                    if store.restart == item {
                        Text("Kuruldu").foregroundStyle(.green)
                    } else if store.updating == item {
                        ProgressView().controlSize(.small)
                        if item.variant != nil { Button("İptal") { store.cancel() }.buttonStyle(PillButton()) }
                    } else if offer?.available == true {
                        Button(store.installed[item] == nil ? "İndir" : "Güncelle") { selection = item }
                            .buttonStyle(PillButton(filled: true))
                            .disabled(store.busy || store.restart != nil || (item == .turbo && sync.enabled))
                    } else if offer != nil {
                        Label("Güncel", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                }.font(.system(size: 11, weight: .medium))
                if item == .turbo && sync.enabled && offer?.available == true {
                    NoticeView(text: "Kurulum için Şarkı Sözleri’nden otomatik ses senkronunu geçici olarak kapat.")
                }
                if store.updating == item && item.variant != nil { ProgressView(value: store.progress) }
                if let issue = store.issues[item] {
                    NoticeView(text: issue)
                    if item.variant == nil && FileManager.default.fileExists(atPath: ComponentBuilder.logURL.path) {
                        Button("İşlem günlüğünü aç") { NSWorkspace.shared.open(ComponentBuilder.logURL) }.buttonStyle(PillButton())
                    }
                }
            }
        }
    }
}
