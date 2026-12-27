import SwiftUI
import AppKit

/// Ayar sayfalarının ortak renkleri ve küçük yapı taşları.
enum Theme {
    static let paper = Color(white: 0.075)
    static let surface = Color(white: 0.115)
    static let ink = Color(white: 0.94)
    static let muted = Color(white: 0.6)
    static let line = Color.white.opacity(0.10)
    static let olive = Color(red: 0.75, green: 0.80, blue: 0.95)
    static let orange = Color(cgColor: VinylRenderer.sportOrange)
}

enum AppInfo {
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.4.38" }
}

struct Eyebrow: View {
    let text: String
    var body: some View { Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.muted) }
}

struct PillButton: ButtonStyle {
    var filled = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 11, weight: .medium)).padding(.horizontal, 14).padding(.vertical, 8)
            .foregroundStyle(filled ? Color.black : Theme.ink)
            .background(filled ? Color.white : Color.white.opacity(0.08), in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.line, lineWidth: 1)).opacity(configuration.isPressed ? 0.65 : 1)
    }
}

struct SettingsRow<Content: View>: View {
    let title: String
    let detail: String
    let symbol: String
    @ViewBuilder let content: () -> Content
    var body: some View {
        HStack(alignment: .center, spacing: 11) {
            Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(Theme.muted).frame(width: 18)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 12, weight: .medium))
                Text(detail).font(.system(size: 10)).foregroundStyle(Theme.muted).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 3)
            content()
        }
    }
}

struct NoticeView: View {
    let text: String
    var body: some View { Text(text).font(.system(size: 11)).foregroundStyle(Theme.orange).lineSpacing(3).fixedSize(horizontal: false, vertical: true) }
}
