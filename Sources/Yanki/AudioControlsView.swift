import SwiftUI

struct AudioControlsView: View {
    @StateObject private var controls = SystemAudioControls.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Eyebrow(text: "Ses ve parlaklık")
            VStack(alignment: .leading, spacing: 9) {
                Label(controls.outputName, systemImage: "speaker.wave.2").font(.system(size: 11))
                Slider(value: Binding(get: { controls.volume }, set: { controls.setVolume($0) }), in: 0...1).disabled(!controls.volumeAvailable).accessibilityLabel("Sistem ses düzeyi")
                Text(controls.volumeAvailable ? "Ses: %\(Int(controls.volume * 100))" : "Bu çıkışın ses düzeyi macOS tarafından değiştirilemiyor.").font(.system(size: 10)).foregroundStyle(Theme.muted)
            }
            VStack(alignment: .leading, spacing: 9) {
                Label(controls.displayName, systemImage: "sun.max").font(.system(size: 11))
                Slider(value: Binding(get: { controls.brightness }, set: { controls.setBrightness($0) }), in: 0.05...1).disabled(!controls.brightnessAvailable).accessibilityLabel("Ekran parlaklığı")
                Text(controls.brightnessAvailable ? "Parlaklık: %\(Int(controls.brightness * 100))" : "Bu ekranda parlaklık denetimi desteklenmiyor.").font(.system(size: 10)).foregroundStyle(Theme.muted)
            }
            Toggle("Ekran kenarında kaydırıcılar", isOn: $controls.edgesEnabled).toggleStyle(.switch).controlSize(.small).font(.system(size: 11))
            Text("Kenar denetimleri kilit ekranında saklanır. Ses ve parlaklık yalnızca kaydırıcıyı değiştirdiğinde ayarlanır.").font(.system(size: 10)).foregroundStyle(Theme.muted).lineSpacing(3)
            if let error = controls.error { NoticeView(text: error) }
        }
    }
}
