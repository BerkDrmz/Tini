import AppKit
import SwiftUI

struct DiaryView: View {
    @ObservedObject var diary: ListeningDiary
    @State private var confirmsClear = false
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Label("Dinleme günlüğü", systemImage: "book.closed").font(.system(size: 12, weight: .semibold))
                Spacer()
                Toggle("Dinleme günlüğü", isOn: $diary.enabled).labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
            HStack(spacing: 20) {
                metric("Bugün", ListeningDiary.durationText(diary.todaySeconds))
                metric("Bu hafta", ListeningDiary.durationText(diary.weekSeconds))
            }
            if diary.entries.isEmpty {
                Text("Gerçek bir şarkı çalındığında bu Mac’te bir dinleme günlüğü oluşur. Önizleme şarkısı günlüğe eklenmez.")
                    .font(.system(size: 10)).foregroundStyle(Theme.muted).lineSpacing(3)
            } else {
                ForEach(Array(diary.entries.prefix(8))) { entry in
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.title).font(.system(size: 11, weight: .medium)).lineLimit(1)
                            Text(entry.artist + " · " + entry.source).font(.system(size: 9)).foregroundStyle(Theme.muted).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        VStack(alignment: .trailing, spacing: 3) {
                            Text(ListeningDiary.durationText(entry.seconds)).font(.system(size: 10, design: .monospaced))
                            Text(entry.day, format: .dateTime.day().month(.abbreviated)).font(.system(size: 9)).foregroundStyle(Theme.muted)
                        }
                    }
                }
                Button("Günlüğü yedekleyip temizle") { confirmsClear = true }.font(.system(size: 10)).buttonStyle(.plain).foregroundStyle(Theme.muted)
                    .confirmationDialog("Günlük temizlensin mi?", isPresented: $confirmsClear, titleVisibility: .visible) {
                        Button("Yedekle ve temizle") { diary.clearWithBackup() }
                        Button("Vazgeç", role: .cancel) {}
                    } message: { Text("Önceki kayıtlar Tını’nın yerel DiaryBackups klasöründe korunacak.") }
            }
            Text("Yalnızca yerel kayıt. Açık bir oynatma oturumu arasındaki en fazla 5 saniyelik aralıklar sayılır; uyku ve bağlantı kopması dinleme süresini artırmaz.")
                .font(.system(size: 9)).foregroundStyle(Theme.muted).lineSpacing(3)
            if let error = diary.error { Text(error).font(.system(size: 10)).foregroundStyle(Theme.orange) }
        }.foregroundStyle(Theme.ink)
    }
    private func metric(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(name).font(.system(size: 9)).foregroundStyle(Theme.muted)
            Text(value).font(.system(size: 18, weight: .light, design: .rounded)).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
