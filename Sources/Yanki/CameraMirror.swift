import AppKit
import AVFoundation
import SwiftUI

/// This is an opt-in local mirror, not a system authentication mechanism.
@MainActor final class CameraMirrorModel: ObservableObject {
    @Published private(set) var running = false
    @Published private(set) var starting = false
    @Published private(set) var error: String?
    private let controller = MirrorCaptureController()
    private var generation = 0
    var session: AVCaptureSession { controller.session }

    func start() {
        guard !running, !starting else { return }
        guard Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") != nil else {
            error = "Bu uygulama paketinin kamera izin açıklaması eksik."; return
        }
        generation += 1; let request = generation
        starting = true; error = nil
        Task { @MainActor [weak self] in
            guard let self else { return }
            var authorized = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
            if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
                authorized = await AVCaptureDevice.requestAccess(for: .video)
            }
            guard request == self.generation else { return }
            guard authorized else {
                self.starting = false
                self.error = "Kamera izni kapalı. Sistem Ayarları → Gizlilik ve Güvenlik → Kamera bölümünden Tını’ya izin verebilirsin."
                return
            }
            self.controller.start { [weak self] failure in
                DispatchQueue.main.async {
                    guard let self else { return }
                    guard self.generation == request else { self.controller.stop(); return }
                    self.starting = false
                    self.running = failure == nil
                    self.error = failure
                }
            }
        }
    }
    func stop() {
        generation += 1; starting = false; running = false
        controller.stop()
    }
}

/// All capture-session mutation runs on one queue; the preview layer only displays it.
private final class MirrorCaptureController: @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "studio.tini.mirror", qos: .userInitiated)
    func start(completion: @escaping @Sendable (String?) -> Void) {
        queue.async { [self] in
            do {
                guard let device = AVCaptureDevice.default(for: .video) else { completion("Bu Mac’te kullanılabilir kamera bulunamadı."); return }
                let input = try AVCaptureDeviceInput(device: device)
                session.beginConfiguration()
                session.inputs.forEach { session.removeInput($0) }
                if session.canSetSessionPreset(.medium) { session.sessionPreset = .medium }
                guard session.canAddInput(input) else {
                    session.commitConfiguration(); completion("Kamera başka bir uygulama tarafından kullanılıyor olabilir."); return
                }
                session.addInput(input); session.commitConfiguration()
                session.startRunning()
                completion(session.isRunning ? nil : "Kamera önizlemesi başlatılamadı.")
            } catch { completion("Kamera açılamadı. Bağlantıyı ve macOS kamera iznini kontrol et.") }
        }
    }
    func stop() {
        queue.async { [self] in
            if session.isRunning { session.stopRunning() }
            session.beginConfiguration(); session.inputs.forEach { session.removeInput($0) }; session.commitConfiguration()
        }
    }
    deinit { if session.isRunning { session.stopRunning() } }
}

private struct MirrorPreview: NSViewRepresentable {
    let session: AVCaptureSession
    func makeNSView(context: Context) -> NSView {
        let view = NSView(); view.wantsLayer = true
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill; layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        view.layer = layer
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        guard let layer = nsView.layer as? AVCaptureVideoPreviewLayer else { return }
        layer.frame = nsView.bounds
        if let connection = layer.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false; connection.isVideoMirrored = true
        }
    }
}

struct CameraMirrorView: View {
    @StateObject private var camera = CameraMirrorModel()
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Ayna", systemImage: "camera").font(.system(size: 12, weight: .semibold))
                Spacer()
                if camera.running { Circle().fill(.green).frame(width: 5, height: 5); Text("Kamera açık").font(.system(size: 9)).foregroundStyle(Theme.muted) }
            }
            if camera.running {
                MirrorPreview(session: camera.session).frame(height: 160).clipShape(RoundedRectangle(cornerRadius: 12))
                Button("Kamerayı kapat") { camera.stop() }.buttonStyle(PillButton())
            } else {
                Text("Kameranı yalnızca bu Mac’te ayna olarak kullan. Görüntü kaydedilmez veya gönderilmez.")
                    .font(.system(size: 10)).foregroundStyle(Theme.muted).lineSpacing(3)
                Button { camera.start() } label: { Label(camera.starting ? "Kamera açılıyor…" : "Kamerayı aç", systemImage: "camera") }
                    .buttonStyle(PillButton()).disabled(camera.starting)
            }
            if let error = camera.error { Text(error).font(.system(size: 10)).foregroundStyle(Theme.orange).lineSpacing(3) }
            Text("Yüzle Mac kilidi açma uygulanmadı. Ayna, Face ID veya macOS oturum açma işlemi değildir.")
                .font(.system(size: 9)).foregroundStyle(Theme.muted).lineSpacing(3)
        }.foregroundStyle(Theme.ink).onDisappear { camera.stop() }
    }
}
