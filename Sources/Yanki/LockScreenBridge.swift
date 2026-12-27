import AppKit
import Darwin

/// Private WindowServer integration. All optional API use stays inside this file.
/// Signatures independently checked against SkyLightWindow/Maestro; see docs/REFERENCES.md.
@MainActor final class LockScreenBridge {
    private typealias Connection = @convention(c) () -> Int32
    private typealias Create = @convention(c) (Int32, Int32, CFDictionary?) -> UInt64
    private typealias SetLevel = @convention(c) (Int32, UInt64, Int32) -> Void
    private typealias Show = @convention(c) (Int32, CFArray) -> Void
    private typealias Adopt = @convention(c) (Int32, UInt64, CFArray, Int32) -> Void
    private typealias Destroy = @convention(c) (Int32, UInt64) -> Void
    private var handle: UnsafeMutableRawPointer?
    private var space: UInt64 = 0
    private var connection: Int32 = 0
    private var mainConnection: Connection?
    private var create: Create?
    private var setLevel: SetLevel?
    private var show: Show?
    private var adopt: Adopt?
    private var destroy: Destroy?
    private var absoluteLevel: Int32?
    var available: Bool { mainConnection != nil && create != nil && setLevel != nil && show != nil && adopt != nil && destroy != nil && absoluteLevel != nil }

    init() {
        handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight", RTLD_LAZY | RTLD_LOCAL)
        mainConnection = resolve("SLSMainConnectionID", Connection.self)
        create = resolve("SLSSpaceCreate", Create.self)
        setLevel = resolve("SLSSpaceSetAbsoluteLevel", SetLevel.self)
        show = resolve("SLSShowSpaces", Show.self)
        adopt = resolve("SLSSpaceAddWindowsAndRemoveFromSpaces", Adopt.self)
        destroy = resolve("SLSSpaceDestroy", Destroy.self)
        if let handle, let value = dlsym(handle, "kSLSSpaceAbsoluteLevelNotificationCenterAtScreenLock") {
            absoluteLevel = value.assumingMemoryBound(to: Int32.self).pointee
        }
    }
    private func resolve<T>(_ name: String, _ type: T.Type) -> T? {
        guard let handle, let symbol = dlsym(handle, name) else { return nil }
        return unsafeBitCast(symbol, to: type)
    }
    func present(_ windows: [NSWindow]) -> Bool {
        guard available, let create, let setLevel, let show, let adopt, let mainConnection, let absoluteLevel else { return false }
        if connection == 0 { connection = mainConnection() }
        if space == 0 {
            space = create(connection, 1, nil)
            guard space != 0 else { return false }
            setLevel(connection, space, absoluteLevel)
        }
        let ids = windows.filter { $0.windowNumber > 0 }.map { NSNumber(value: $0.windowNumber) }
        guard !ids.isEmpty else { return false }
        show(connection, [NSNumber(value: space)] as CFArray)
        adopt(connection, space, ids as CFArray, 7)
        AppLog.write("lock-panel-adopted: panels=\(ids.count), level=\(absoluteLevel), visible-unverified")
        return true
    }
    func teardown() {
        if space != 0 { destroy?(connection, space); space = 0 }
    }
    static var sessionIsLocked: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return session["CGSSessionScreenIsLocked"] as? Bool ?? false
    }
    func diagnostics() -> [String: Any] {
        ["symbolsAvailable": available, "absoluteLevel": absoluteLevel as Any? ?? NSNull(), "sessionLocked": Self.sessionIsLocked]
    }
    /// Checks creation/cleanup without showing a space or changing session lock state.
    func probe() -> Bool {
        guard available, let mainConnection, let create, let destroy else { return false }
        let connection = mainConnection()
        let temporary = create(connection, 1, nil)
        guard temporary != 0 else { return false }
        destroy(connection, temporary)
        return true
    }
}
