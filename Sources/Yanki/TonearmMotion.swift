import SwiftUI
import YankiCore

struct TonearmPlaybackKey: Equatable {
    let trackID: String?
    let playing: Bool
    let reducedMotion: Bool
}

/// One cancellable cueing sequence per song, independent of periodic playhead updates.
/// Şarkı değişince gerçek bir pikaptaki gibi plak da değişir: kol kalkıp dinlenme yerine döner,
/// eski plak durup kılıfına kayar, tabla bir an boş kalır, yeni plak kılıftan çıkıp tablaya iner,
/// sonra kol iğneyi yeni şarkının konumuna koyar. Hızlı geçişler önceki sırayı iptal eder.
@MainActor final class TonearmMotion: ObservableObject {
    enum Phase: Equatable { case parked, lifting, returning, swapping, swinging, lowering, tracking }
    @Published private(set) var phase = Phase.parked
    @Published private(set) var angle = 12.0
    @Published private(set) var lifted = false
    /// Tabladaki plağın ait olduğu şarkı. nil: tabla boş (plak değişirken).
    @Published private(set) var recordKey: String?
    /// Plak tablaya oturmuşsa döner; değiştirilirken (elde) durur.
    var recordSpinning: Bool { phase != .swapping }
    private(set) var travel = ArmTravel()
    private var generation = UUID()
    private let timeScale: Double
    /// Bir değiştirme iptal edilip tabla boş kaldıysa sıradaki plak yine kılıftan kayarak gelir.
    private var emptiedBySwap = false

    init(timeScale: Double = 1) { self.timeScale = timeScale }

    /// Görünüm ilk açıldığında çalan şarkının plağı animasyonsuz yerinde durur.
    func place(_ trackID: String?) {
        guard recordKey == nil, !emptiedBySwap, let trackID else { return }
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) { recordKey = trackID }
    }

    func cue(_ key: TonearmPlaybackKey, progress: Double, artworkReady: @escaping () -> Bool = { true }) async {
        guard !Task.isCancelled else { return }
        let token = UUID(); generation = token
        // İlk plak doğrudan yerleşir; farklı şarkının plağı tablada ise değiştirilir.
        if recordKey == nil, !emptiedBySwap, let id = key.trackID { place(id) }
        let needsSwap = key.trackID != nil && recordKey != key.trackID
        guard key.trackID != nil, key.playing else {
            // Lift the stylus clear of the grooves before any sideways motion.
            // A new play/skip can interrupt any stage of the return.
            if !key.reducedMotion && angle != 12 {
                do {
                    phase = .lifting
                    travel = ArmTravel(duration: 0.13 * timeScale, curve: .lift)
                    lifted = true
                    try await wait(0.13, token: token)
                    phase = .returning
                    travel = ArmTravel(duration: 0.34 * timeScale, curve: .smooth)
                    angle = 12
                    try await wait(0.34, token: token)
                    phase = .lowering
                    travel = ArmTravel(duration: 0.14 * timeScale, curve: .smooth)
                    lifted = false
                    try await wait(0.14, token: token)
                } catch { return }
            }
            park(reducedMotion: key.reducedMotion)
            if needsSwap {
                if key.reducedMotion { setRecord(key.trackID) }
                else { phase = .swapping; try? await swapRecord(to: key.trackID, token: token, artworkReady: artworkReady); if generation == token { phase = .parked } }
            }
            return
        }
        let target = DesktopSceneLayout.tonearmAngle(progress: progress, playing: true)
        if key.reducedMotion {
            var transaction = Transaction(); transaction.disablesAnimations = true
            travel = ArmTravel()
            withTransaction(transaction) { angle = target; lifted = false; phase = .tracking; recordKey = key.trackID }
            emptiedBySwap = false
            return
        }
        do {
            phase = .lifting
            travel = ArmTravel(duration: 0.12 * timeScale, curve: .lift)
            lifted = true
            try await wait(0.12, token: token)
            phase = .returning
            travel = ArmTravel(duration: (needsSwap ? 0.30 : 0.20) * timeScale, curve: .smooth)
            angle = 12
            try await wait(needsSwap ? 0.30 : 0.20, token: token)
            if needsSwap {
                phase = .swapping
                try await swapRecord(to: key.trackID, token: token, artworkReady: artworkReady)
            }
            phase = .swinging
            travel = ArmTravel(duration: 0.52 * timeScale, curve: .swing)
            angle = target
            try await wait(0.52, token: token)
            phase = .lowering
            travel = ArmTravel(duration: 0.16 * timeScale, curve: .smooth)
            lifted = false
            try await wait(0.16, token: token)
            phase = .tracking
        } catch {
            // A skip, pause or disappearing view cancels the old landing.
        }
    }
    func follow(progress: Double, reducedMotion: Bool) {
        guard phase == .tracking else { return }
        let target = DesktopSceneLayout.tonearmAngle(progress: progress, playing: true)
        guard angle != target else { return }
        // Kol bütün şarkıda yalnızca ~20° ilerler: sürekli animasyon (her karede yeniden çizim) yerine
        // 10 sn'de bir 0,6 sn'lik kısa geçiş yeterli ve gözle fark edilmez.
        guard abs(angle - target) >= 0.05 else { return }
        travel = ArmTravel(duration: reducedMotion ? 0 : 0.6)
        angle = target
    }
    func stop() {
        generation = UUID()
        park(reducedMotion: true)
    }
    private func setRecord(_ id: String?) {
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) { recordKey = id }
        emptiedBySwap = false
    }
    /// Eski plak kılıfa kayar (0,42 sn), tabla boş kalır; yeni kapak hazır olunca (en çok 0,9 sn
    /// beklenir) yeni plak kılıftan çıkıp tablaya iner (0,65 sn).
    private func swapRecord(to id: String?, token: UUID, artworkReady: () -> Bool) async throws {
        if recordKey != nil {
            emptiedBySwap = true
            withAnimation(.easeIn(duration: 0.42 * timeScale)) { recordKey = nil }
            try await wait(0.46, token: token)
        }
        var waited = 0.0
        while !artworkReady() && waited < 0.9 { try await wait(0.1, token: token); waited += 0.1 }
        withAnimation(.timingCurve(0.22, 0.8, 0.3, 1, duration: 0.65 * timeScale)) { recordKey = id }
        emptiedBySwap = false
        try await wait(0.65, token: token)
    }
    private func park(reducedMotion: Bool) {
        phase = .parked
        travel = ArmTravel(duration: reducedMotion ? 0 : 0.24)
        angle = 12; lifted = false
    }
    private func wait(_ seconds: Double, token: UUID) async throws {
        try await Task.sleep(nanoseconds: UInt64(seconds * timeScale * 1_000_000_000))
        try Task.checkCancellation()
        guard generation == token else { throw CancellationError() }
    }
}
