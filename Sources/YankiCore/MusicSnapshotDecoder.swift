import AppKit

/// Decode a typed Apple-event list, preserving punctuation and line breaks in titles.
public enum MusicSnapshotDecoder {
    public static func decode(_ list: NSAppleEventDescriptor, source: MusicSource) -> Track? {
        guard list.descriptorType == typeAEList, list.numberOfItems >= 8, source != .automatic else { return nil }
        func text(_ n: Int) -> String { list.atIndex(n)?.stringValue ?? "" }
        func number(_ n: Int) -> Double { list.atIndex(n)?.doubleValue ?? 0 }
        guard !text(2).isEmpty, !text(8).isEmpty else { return nil }
        return Track(id: source.rawValue + ":" + text(8), title: text(2), artist: text(3), album: text(4), duration: number(5), position: number(6), playing: text(1) == "playing", source: source, artworkURL: text(7))
    }
}
