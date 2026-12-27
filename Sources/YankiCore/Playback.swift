import Foundation

public enum MusicSource: String, CaseIterable, Codable, Sendable {
    case automatic, spotify, music, system
    public var name: String {
        switch self { case .automatic: return "Otomatik"; case .spotify: return "Spotify"; case .music: return "Apple Music"; case .system: return "Tarayıcı / Sistem" }
    }
    public var bundleID: String {
        switch self { case .spotify: return "com.spotify.client"; case .music: return "com.apple.Music"; case .system: return "com.apple.Safari"; case .automatic: return "" }
    }
}

public struct Track: Equatable, Codable, Sendable {
    public var id: String
    public var title: String
    public var artist: String
    public var album: String
    public var duration: Double
    public var position: Double
    public var playing: Bool
    public var source: MusicSource
    public var artworkURL: String

    public init(id: String, title: String, artist: String, album: String, duration: Double, position: Double, playing: Bool, source: MusicSource, artworkURL: String = "") {
        self.id = id; self.title = title; self.artist = artist; self.album = album
        self.duration = duration.isFinite ? max(0, duration) : 0
        self.position = position.isFinite ? min(max(0, position), self.duration) : 0
        self.playing = playing; self.source = source; self.artworkURL = artworkURL
    }
    public var progress: Double { duration > 0 ? min(1, max(0, position / duration)) : 0 }
    public var lyricsIdentity: LyricsTrackIdentity { LyricsTrackIdentity(track: self) }
    public static let demo = Track(id: "tini-demo", title: "Yavaş Akan Zaman", artist: "Tını Sessions", album: "Sessiz görsel önizleme", duration: 224, position: 52, playing: true, source: .automatic)
}

/// Playback position changes do not invalidate a lookup, but late metadata does.
public struct LyricsTrackIdentity: Equatable, Sendable {
    public let id: String
    public let title: String
    public let artist: String
    public let album: String
    public let duration: Double
    public init(track: Track) {
        id = track.id; title = track.title; artist = track.artist; album = track.album; duration = track.duration
    }
}

public enum PlaybackTime {
    public static func format(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00" }
        let value = Int(min(359_999, max(0, seconds)))
        return String(format: "%d:%02d", value / 60, value % 60)
    }
}

public struct FocusSession: Sendable {
    public private(set) var deadline: Date?
    public private(set) var pausedRemaining: TimeInterval?
    public var duration: TimeInterval
    public init(minutes: Int = 25) { duration = Double(max(1, minutes)) * 60 }
    public var isRunning: Bool { deadline != nil }
    public func remaining(at date: Date) -> TimeInterval { max(0, deadline?.timeIntervalSince(date) ?? pausedRemaining ?? duration) }
    public mutating func start(at date: Date) { deadline = date.addingTimeInterval(pausedRemaining ?? duration); pausedRemaining = nil }
    public mutating func pause(at date: Date) { guard deadline != nil else { return }; pausedRemaining = remaining(at: date); deadline = nil }
    public mutating func reset() { deadline = nil; pausedRemaining = nil }
    @discardableResult public mutating func finishIfNeeded(at date: Date) -> Bool {
        guard isRunning, remaining(at: date) <= 0 else { return false }
        reset(); return true
    }
}

public enum OverlayGeometry {
    /// Reserves the middle band, leaving the system clock and authentication UI clear.
    public static func lockPanel(in screen: CGRect) -> CGRect {
        let width = min(450, screen.width * 0.78)
        let height = min(430, screen.height * 0.46)
        return CGRect(x: screen.midX - width / 2, y: screen.minY + screen.height * 0.49 - height / 2, width: width, height: height)
    }
}

/// Shared top-origin geometry for drawing and AppKit click-through hit testing.
public struct FloatingPlayerLayout {
    public let art: CGRect
    public let card: CGRect
    public init(size: CGSize) {
        let cardWidth = min(340, max(100, size.width - 20))
        let cardHeight = min(124, max(70, size.height * 0.34))
        let diameter = min(280, max(50, min(size.width - 28, size.height - cardHeight - 26)))
        art = CGRect(x: (size.width - diameter) / 2, y: 2, width: diameter, height: diameter)
        card = CGRect(x: (size.width - cardWidth) / 2, y: diameter + 18, width: cardWidth, height: cardHeight)
    }
    public func contains(_ point: CGPoint, circularArt: Bool) -> Bool {
        if card.contains(point) { return true }
        if !circularArt { return art.contains(point) }
        let dx = point.x - art.midX, dy = point.y - art.midY
        return dx * dx + dy * dy <= pow(art.width / 2, 2)
    }
}
