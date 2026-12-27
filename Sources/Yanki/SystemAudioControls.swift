import AppKit
import AudioToolbox
import CoreAudio
import Darwin
import SwiftUI

/// Reads the actual current output device. Writes happen only through explicit slider bindings.
@MainActor final class SystemAudioControls: ObservableObject {
    static let shared = SystemAudioControls()
    @Published private(set) var volume: Double = 0
    @Published private(set) var brightness: Double = 0
    @Published private(set) var volumeAvailable = false
    @Published private(set) var brightnessAvailable = false
    @Published private(set) var outputName = "Ses çıkışı bulunamadı"
    @Published private(set) var displayName = "Ekran"
    @Published private(set) var error: String?
    @Published var edgesEnabled = false { didSet { updateEdgeWindows() } }
    private var output = AudioObjectID(kAudioObjectUnknown)
    private var volumeAddresses: [AudioObjectPropertyAddress] = []
    private var display: CGDirectDisplayID = 0
    private var timer: Timer?
    private var panels: [NSPanel] = []
    private var observers: [NSObjectProtocol] = []
    private let brightnessBackend = DisplayBrightnessBackend()

    init() {
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh(); self?.updateEdgeWindows() }
        }
        timer?.tolerance = 0.3
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.shutdown() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.panels.forEach { $0.close() }; self?.panels = []; self?.refresh(); self?.updateEdgeWindows() }
        })
    }
    func refresh() {
        // Değerler yalnızca değiştiğinde yayınlanır; aynı değeri her saniye yazmak bu nesneyi izleyen
        // kilit kartını her saniye yeniden çizdiriyordu.
        func set<T: Equatable>(_ path: ReferenceWritableKeyPath<SystemAudioControls, T>, _ value: T) { if self[keyPath: path] != value { self[keyPath: path] = value } }
        var device = AudioObjectID(kAudioObjectUnknown)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        if AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr, device != kAudioObjectUnknown {
            output = device
            set(\.outputName, Self.name(of: device) ?? "Sistem ses çıkışı")
            let virtual = AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume, mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
            let main = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar, mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
            if isWritable(virtual, on: device) { volumeAddresses = [virtual] }
            else if isWritable(main, on: device) { volumeAddresses = [main] }
            else {
                volumeAddresses = [UInt32(1), UInt32(2)].map { AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar, mScope: kAudioObjectPropertyScopeOutput, mElement: $0) }.filter { isWritable($0, on: device) }
            }
            let readings = volumeAddresses.compactMap { readFloat($0, on: device) }
            set(\.volumeAvailable, !readings.isEmpty)
            if !readings.isEmpty { set(\.volume, Double(readings.reduce(0, +) / Float(readings.count))) }
        } else { output = 0; set(\.volumeAvailable, false); volumeAddresses = [] }
        let screen = NSScreen.main ?? NSScreen.screens.first
        display = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? CGMainDisplayID()
        set(\.displayName, screen?.localizedName ?? "Ana ekran")
        if let level = brightnessBackend.read(display: display) { set(\.brightness, Double(level)); set(\.brightnessAvailable, true) }
        else { set(\.brightnessAvailable, false) }
    }
    func setVolume(_ value: Double) {
        guard value.isFinite, volumeAvailable else { return }
        let clamped = Float(min(1, max(0, value)))
        for var address in volumeAddresses {
            var scalar = clamped
            let result = AudioObjectSetPropertyData(output, &address, 0, nil, UInt32(MemoryLayout<Float>.size), &scalar)
            if result != noErr { error = "Ses düzeyi değiştirilemedi (\(result))."; refresh(); return }
        }
        volume = Double(clamped); error = nil
    }
    func setBrightness(_ value: Double) {
        guard value.isFinite, brightnessAvailable else { return }
        let clamped = Float(min(1, max(0.05, value)))
        guard brightnessBackend.write(clamped, display: display) else { error = "Bu ekranın parlaklığı değiştirilemedi."; refresh(); return }
        brightness = Double(clamped); error = nil
    }
    private func isWritable(_ value: AudioObjectPropertyAddress, on object: AudioObjectID) -> Bool {
        var address = value, settable: DarwinBoolean = false
        return AudioObjectHasProperty(object, &address) && AudioObjectIsPropertySettable(object, &address, &settable) == noErr && settable.boolValue
    }
    private func readFloat(_ value: AudioObjectPropertyAddress, on object: AudioObjectID) -> Float? {
        var address = value, scalar: Float = 0, size = UInt32(MemoryLayout<Float>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &scalar) == noErr, scalar.isFinite else { return nil }
        return min(1, max(0, scalar))
    }
    static func name(of object: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?, size = UInt32(MemoryLayout<UnsafeRawPointer?>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }
    private static var locked: Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return session?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }
    private func updateEdgeWindows() {
        guard edgesEnabled, !Self.locked else { panels.forEach { $0.orderOut(nil) }; return }
        if panels.isEmpty, let screen = NSScreen.main {
            for left in [true, false] {
                let frame = CGRect(x: left ? screen.visibleFrame.minX + 8 : screen.visibleFrame.maxX - 62, y: screen.visibleFrame.midY - 118, width: 54, height: 236)
                let panel = AudioEdgePanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
                panel.title = left ? "Tını · Ses kenar kontrolü" : "Tını · Parlaklık kenar kontrolü"
                panel.backgroundColor = .clear; panel.isOpaque = false; panel.hasShadow = false; panel.hidesOnDeactivate = false
                panel.isReleasedWhenClosed = false; panel.level = .floating
                panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
                panel.contentView = NSHostingView(rootView: EdgeSliderView(model: self, volumeControl: left))
                panels.append(panel)
            }
        }
        panels.filter { !$0.isVisible }.forEach { $0.orderFrontRegardless() }
    }
    func shutdown() { timer?.invalidate(); timer = nil; panels.forEach { $0.close() }; panels = [] }
}

private final class AudioEdgePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct EdgeSliderView: View {
    @ObservedObject var model: SystemAudioControls
    let volumeControl: Bool
    var body: some View {
        VStack(spacing: 9) {
            Image(systemName: volumeControl ? "speaker.wave.2" : "sun.max").font(.system(size: 13))
            Slider(value: Binding(get: { volumeControl ? model.volume : model.brightness }, set: { volumeControl ? model.setVolume($0) : model.setBrightness($0) }), in: volumeControl ? 0...1 : 0.05...1)
                .rotationEffect(.degrees(-90)).frame(width: 152, height: 30).frame(width: 28, height: 154)
                .disabled(volumeControl ? !model.volumeAvailable : !model.brightnessAvailable)
                .accessibilityLabel(volumeControl ? "Sistem ses düzeyi" : "Ekran parlaklığı")
            Text(volumeControl && !model.volumeAvailable || !volumeControl && !model.brightnessAvailable ? "—" : "%\(Int((volumeControl ? model.volume : model.brightness) * 100))").font(.system(size: 9, design: .monospaced))
        }.foregroundStyle(.white.opacity(0.8)).padding(.vertical, 12).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.ultraThinMaterial, in: Capsule()).overlay(Capsule().strokeBorder(.white.opacity(0.1))).preferredColorScheme(.dark)
    }
}

/// Optional private symbols are checked before use; no gamma dimming is substituted.
private final class DisplayBrightnessBackend {
    private typealias Read = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias Write = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private var handle: UnsafeMutableRawPointer?
    private var getter: Read?
    private var setter: Write?
    init() {
        handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY | RTLD_LOCAL)
        if let handle, let symbol = dlsym(handle, "DisplayServicesGetBrightness") { getter = unsafeBitCast(symbol, to: Read.self) }
        if let handle, let symbol = dlsym(handle, "DisplayServicesSetBrightness") { setter = unsafeBitCast(symbol, to: Write.self) }
    }
    deinit { if let handle { dlclose(handle) } }
    func read(display: CGDirectDisplayID) -> Float? {
        guard let getter, setter != nil else { return nil }
        var value: Float = 0
        guard getter(display, &value) == 0, value.isFinite else { return nil }
        return min(1, max(0, value))
    }
    func write(_ value: Float, display: CGDirectDisplayID) -> Bool { setter?(display, value) == 0 }
}
