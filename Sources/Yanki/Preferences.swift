import Foundation

enum AppPreferences {
    static func migrate(defaults: UserDefaults = .standard) {
        if !defaults.bool(forKey: "lyricsColumnLayoutV1") {
            defaults.set(0, forKey: "lyricKind")
            defaults.set(1, forKey: "lyricColor")
            defaults.set(2, forKey: "lyricBackground")
            defaults.set(true, forKey: "lyricsColumnLayoutV1")
        }
        guard !defaults.bool(forKey: "tiniMigrationV2") else { return }
        let previous = defaults.persistentDomain(forName: "studio.yanki.mac") ?? [:]
        let allowed = ["musicConnected", "musicSource", "glowEnabled", "lockEnabled", "miniEnabled", "intensity", "glowStyle", "autoPalette", "reduceMotion", "accentColor"]
        for key in allowed where defaults.object(forKey: key) == nil {
            if let value = previous[key] { defaults.set(value, forKey: key) }
        }
        defaults.set(true, forKey: "tiniMigrationV2")
    }
}
