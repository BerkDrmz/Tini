import SwiftUI
import AppKit
import YankiCore

enum SettingsPage: String, CaseIterable, Identifiable {
    case nowPlaying, lock, desktop, lyrics, sound, glow, keys, diary, updates, general
    var id: String { rawValue }
    var title: String {
        switch self {
        case .nowPlaying: return "Şimdi Çalıyor"; case .lock: return "Kilit Ekranı"; case .desktop: return "Masaüstü"
        case .lyrics: return "Şarkı Sözleri"; case .sound: return "Ses"; case .glow: return "Ritim Işığı"
        case .keys: return "Tuşlar"
        case .updates: return "Güncellemeler"
        case .diary: return "Günlük"; case .general: return "Genel"
        }
    }
    var symbol: String {
        switch self {
        case .nowPlaying: return "music.note"; case .lock: return "lock.fill"; case .desktop: return "opticaldisc.fill"
        case .lyrics: return "quote.bubble.fill"; case .sound: return "slider.vertical.3"; case .glow: return "waveform"
        case .keys: return "keyboard.fill"
        case .updates: return "arrow.triangle.2.circlepath"
        case .diary: return "book.fill"; case .general: return "gearshape.fill"
        }
    }
    static let features: [SettingsPage] = [.lock, .desktop, .lyrics, .sound, .glow, .keys]
    static let more: [SettingsPage] = [.diary, .updates, .general]
}

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @State private var search = ""
    /// Zamanların nereden geldiği: kaynak, satır zamanından tahmini kelime ya da düz metinden tahmini satır.
    private var lyricsTimingSummary: String {
        if model.lyrics.isEmpty { return "Zamanlanmamış söz metni hazır" }
        if model.lyricsLinesEstimated {
            if !model.lyricsService.estimatedVersionLines.isEmpty {
                return "\(model.lyrics.count) satır · İki kaydın zamanlarından tahmini"
            }
            if !model.lyricsService.versionGuide.isEmpty {
                return "\(model.lyrics.count) satır · Yakın süreli bir kayıttan tahmini"
            }
            return "\(model.lyrics.count) satır · Şarkı süresinden tahmini"
        }
        var text = "\(model.lyrics.count) satır · \(model.lyricTiming.label)"
        if model.wordTimesEstimated && model.lyricStyle != .lines {
            text += model.lyricStyle == .lens ? " · kelime zamanı olmayan satırlar bütün gösterilir" : " · kelime zamanları satır zamanından tahmini"
        }
        return text
    }
    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 206)
            Rectangle().fill(Color.white.opacity(0.06)).frame(width: 1)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: model.page.symbol).font(.system(size: 17, weight: .semibold))
                    Text(model.page.title).font(.system(size: 22, weight: .bold))
                }.padding(.horizontal, 24).padding(.top, 26).padding(.bottom, 14)
                ScrollView { pageBody.padding(.horizontal, 24).padding(.bottom, 28).frame(maxWidth: .infinity, alignment: .leading) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .foregroundStyle(Theme.ink)
        .background {
            ZStack {
                Color(white: 0.085)
                if let backdrop = model.backdrop { Image(nsImage: backdrop).resizable().scaledToFill().opacity(0.22).blur(radius: 30).clipped() }
                LinearGradient(colors: [.black.opacity(0.1), .black.opacity(0.45)], startPoint: .top, endPoint: .bottom)
            }.ignoresSafeArea()
        }
        .tint(Color(nsColor: model.albumColor.readable(onDark: true)))
        .preferredColorScheme(.dark)
        .frame(minWidth: 682, minHeight: 620)
    }

    // MARK: Kenar çubuğu
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Theme.muted)
                TextField("Ara", text: $search).textFieldStyle(.plain).font(.system(size: 12))
            }.padding(.horizontal, 10).frame(height: 30).background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
                .padding(.top, 48).padding(.bottom, 10)
            sidebarButton(.nowPlaying)
            if !visible(SettingsPage.features).isEmpty { Text("Özellikler").font(.system(size: 10, weight: .medium)).foregroundStyle(Theme.muted).padding(.leading, 8).padding(.top, 12).padding(.bottom, 4) }
            ForEach(visible(SettingsPage.features)) { sidebarButton($0) }
            Divider().overlay(Theme.line).padding(.vertical, 10).padding(.horizontal, 8)
            ForEach(visible(SettingsPage.more)) { sidebarButton($0) }
            Spacer(minLength: 0)
            Text("Tını \(AppInfo.version)").font(.system(size: 9, design: .monospaced)).foregroundStyle(Theme.muted.opacity(0.7)).padding(.leading, 8).padding(.bottom, 12)
        }.padding(.horizontal, 12).background(Color.black.opacity(0.18))
    }
    private func visible(_ pages: [SettingsPage]) -> [SettingsPage] {
        let query = search.trimmingCharacters(in: .whitespaces)
        return query.isEmpty ? pages : pages.filter { $0.title.localizedCaseInsensitiveContains(query) }
    }
    private func state(_ page: SettingsPage) -> String? {
        switch page {
        case .lock: return model.lockEnabled ? nil : "Kapalı"
        case .desktop: return model.desktopEnabled ? nil : "Kapalı"
        case .glow: return model.glowEnabled ? nil : "Kapalı"
        default: return nil
        }
    }
    private func sidebarButton(_ page: SettingsPage) -> some View {
        Button { model.page = page } label: {
            HStack(spacing: 10) {
                Image(systemName: page.symbol).font(.system(size: 12, weight: .medium)).frame(width: 26, height: 26)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                Text(page.title).font(.system(size: 13, weight: .medium))
                Spacer(minLength: 0)
                if let state = state(page) { Text(state).font(.system(size: 10)).foregroundStyle(Theme.muted) }
            }.padding(.horizontal, 7).frame(height: 38)
                .background(model.page == page ? Color.white.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(page.title)
    }

    // MARK: Sayfalar
    @ViewBuilder private var pageBody: some View {
        VStack(alignment: .leading, spacing: 18) {
            if model.conflictingApp {
                Card {
                    NoticeView(text: "Needle açık. İki çalar üst üste binmesin diye Tını’nın kaplamaları bekletiliyor.")
                    Button("Needle’ı kapat ve Tını’yı kullan") { model.closeConflictingPlayer() }.buttonStyle(PillButton())
                }
            }
            switch model.page {
            case .nowPlaying: nowPlaying
            case .lock: lock
            case .desktop: desktop
            case .lyrics: lyrics
            case .sound: Card { AudioControlsView() }; Card { EqualizerView(source: model.track?.source) }
            case .glow: glow
            case .keys: Card { TypingCompanionView() }
            case .diary: Card { DiaryView(diary: model.diary) }
            case .updates: UpdatesView(sync: model.vocalSync)
            case .general: general
            }
        }
    }

    private var nowPlaying: some View {
        Group {
            Card {
                HStack(spacing: 14) {
                    ZStack(alignment: .leading) {
                        VinylRecord(artwork: model.artwork, artworkKey: model.artworkKey, playing: model.playing, reducedMotion: model.motionReduced, tint: model.vinylTint, period: model.vinylPeriod, shadow: false, labelRatio: model.vinylLabelSize, grooves: model.vinylGrooves)
                            .frame(width: 62, height: 62).offset(x: 26)
                        ArtworkView(image: model.artwork, missing: model.artworkMissing).frame(width: 64, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous)).shadow(color: .black.opacity(0.3), radius: 6, x: 2)
                    }.frame(width: 92, height: 64, alignment: .leading)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.track?.title ?? model.emptyStateTitle).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                        Text(model.track.map { [$0.artist, $0.album].filter { !$0.isEmpty }.joined(separator: " · ") } ?? "Spotify veya Apple Music’te bir şarkı çal.")
                            .font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
                        if let track = model.track { Text(track.source.name).font(.system(size: 10)).foregroundStyle(Theme.muted.opacity(0.8)) }
                    }
                    Spacer(minLength: 0)
                }
                NowPlayingTransport(model: model)
            }
            if !model.connected {
                Card {
                    Text("Tını, Spotify ve Apple Music’te çalan şarkıyı okumak ve oynatmayı denetlemek için macOS’tan otomasyon izni ister. Parola veya hesap bilgisi istenmez.")
                        .font(.system(size: 11)).foregroundStyle(Theme.muted).lineSpacing(3)
                    Button { model.connect() } label: { Label("Müziğini bağla", systemImage: "link") }.buttonStyle(PillButton(filled: true))
                }
            }
            if let error = model.musicError {
                Card {
                    NoticeView(text: error)
                    Button { model.openPrivacy("Privacy_Automation") } label: { Label("Otomasyon izinlerini aç", systemImage: "hand.raised") }.buttonStyle(PillButton())
                }
            }
            if model.offline { Card { NoticeView(text: "İnternet bağlantısı yok: yeni kapaklar ve sözler yüklenemiyor. Önbellekteki kapaklar ve yerel sözler çalışmaya devam eder.") } }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
                FeatureTile(title: "Kilit Ekranı", detail: "Plak ve oynatıcı", symbol: "lock.fill", isOn: $model.lockEnabled)
                FeatureTile(title: "Ritim Işığı", detail: "Yalnızca kilit ekranı", symbol: "waveform", isOn: glowBinding)
                FeatureTile(title: "Masaüstü", detail: model.desktopStyle.title, symbol: "opticaldisc.fill", isOn: $model.desktopEnabled)
                FeatureTile(title: "Mini Çalar", detail: "Sürüklenebilir kart", symbol: "pip.fill", isOn: $model.miniEnabled)
            }
            Card {
                HStack {
                    Text("Müzik kaynağı").font(.system(size: 12, weight: .medium))
                    Spacer()
                    Picker("Müzik kaynağı", selection: $model.source) { ForEach(MusicSource.allCases, id: \.self) { Text($0.name).tag($0) } }.labelsHidden().frame(width: 170)
                }
                Text("Otomatik seçim önce Spotify ve Apple Music’e, ikisi de çalmıyorsa Safari’de oynayan medyaya bakar.").font(.system(size: 10)).foregroundStyle(Theme.muted)
                HStack(spacing: 14) {
                    Button("Spotify’ı aç") { model.openPlayer(.spotify) }
                    Button("Apple Music’i aç") { model.openPlayer(.music) }
                    if model.connected { Button("Bağlantıyı kes") { model.disconnect() } }
                }.font(.system(size: 11)).buttonStyle(.plain).foregroundStyle(Theme.muted)
            }
        }
    }
    private var glowBinding: Binding<Bool> {
        Binding(get: { model.glowEnabled }, set: { on in
            model.glowEnabled = on
        })
    }

    private var lock: some View {
        Group {
            Card { ToggleRow(title: "Plak ve Oynatıcı", isOn: $model.lockEnabled) }
            Text("Müzik çalarken kilit ekranında · \(model.lockStatus)").font(.system(size: 11)).foregroundStyle(Theme.muted)
            LockPreview(model: model)
            Card {
                ToggleRow(title: "Çalarken uyanık tut", detail: "Müzik çalarken otomatik uyku bekler; kilit ekranı da açık kalır. Duraklatınca normal düzene döner.", isOn: $model.keepAwakeWhilePlaying)
                Text("Kapağı kapatmak veya elle Uyut seçmek Mac’i yine uyutur. Tam uyku sırasında Tını ve müzik çalışmaz.")
                    .font(.system(size: 11)).foregroundStyle(Theme.muted)
            }
            SectionTitle("Oynatıcı görünümü")
            recordPresentationOptions
            SectionTitle("Plak görünümü")
            vinylOptions
            SectionTitle("Sesler")
            Card {
                ToggleRow(title: "Kilit Sesi", detail: "Mac kilitlenirken kısa bir tık", isOn: $model.lockSound)
                Divider().overlay(Theme.line)
                ToggleRow(title: "Kilit Açma Sesi", detail: "Kilit açılırken hafif bir ses", isOn: $model.unlockSound)
            }
            SectionTitle("Kart")
            Card {
                ToggleRow(title: "Ana görsel", detail: "Kartın üzerinde seçilen Plak, Kılıf veya Pikap", isOn: $model.lockShowsRecord)
                Divider().overlay(Theme.line)
                Text("Cam").font(.system(size: 12, weight: .medium))
                HStack(spacing: 8) {
                    ForEach(GlassStyle.allCases, id: \.self) { style in
                        ChoiceButton(title: style.title, selected: model.glass == style) { model.glass = style }.help(style.detail)
                    }
                }
            }
            SectionTitle("İpuçları")
            Card {
                tip("Kapağa tıkla", "Albüm duvar kâğıdı olur")
                tip("Yeniden tıkla", "Sözler, satır satır")
                tip("Küçük plağa tıkla", "Seçtiğin oynatıcı görünümüne döner")
            }
        }
    }
    private var recordPresentationOptions: some View {
        Card {
            HStack(spacing: 8) {
                ForEach(RecordPresentation.allCases, id: \.self) { style in
                    IconChoice(title: style.title, symbol: style.symbol, selected: model.recordPresentation == style) {
                        model.recordPresentation = style; model.lockShowsRecord = true; model.sceneMode = .record
                    }
                }
            }
            HStack(spacing: 12) {
                Text("Görsel boyutu").font(.system(size: 11))
                Slider(value: $model.recordSize, in: 0.75...1.6, step: 0.05, onEditingChanged: { editing in
                    if editing { model.sceneMode = .record }
                }).accessibilityLabel("Oynatıcı görsel boyutu")
                    .onChange(of: model.recordSize) { _, _ in model.sceneMode = .record }
                Text("%\(Int((model.recordSize * 100).rounded()))").font(.system(size: 11)).monospacedDigit().frame(width: 38)
            }
            HStack {
                Text("Kart ve düğmeler sabit kalır. Seçim kilit ekranında ve önizlemede kullanılır.")
                    .font(.system(size: 10)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("%100") { model.recordSize = 1; model.sceneMode = .record }.font(.system(size: 11)).buttonStyle(.bordered)
            }
        }
    }
    private var vinylOptions: some View {
        Card {
            HStack(spacing: 16) {
                VinylRecord(artwork: model.artwork, artworkKey: model.artworkKey, playing: model.playing, reducedMotion: model.motionReduced,
                            tint: model.vinylTint, period: model.vinylPeriod, shadow: false, labelRatio: model.vinylLabelSize, grooves: model.vinylGrooves)
                    .frame(width: 116, height: 116).padding(8)
                VStack(alignment: .leading, spacing: 12) {
                    Picker("Yüzey rengi", selection: $model.vinylFinish) {
                        ForEach(VinylFinish.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.font(.system(size: 11))
                    if model.vinylFinish == .custom {
                        HStack {
                            Text("Renk tonu").font(.system(size: 11))
                            Slider(value: $model.vinylHue).accessibilityLabel("Plak renk tonu")
                        }
                    }
                    Toggle("Oluklu yüzey", isOn: $model.vinylGrooves).toggleStyle(.switch).controlSize(.small).font(.system(size: 11))
                }.frame(maxWidth: .infinity)
            }
            HStack {
                Text("Etiket boyutu").font(.system(size: 11)).frame(width: 90, alignment: .leading)
                Slider(value: $model.vinylLabelSize, in: 0.22...0.48).accessibilityLabel("Plak etiket boyutu")
            }
            HStack {
                Text("Dönüş hızı").font(.system(size: 11)); Spacer()
                Picker("Dönüş hızı", selection: $model.vinylPeriod) {
                    ForEach(PlatterSpeed.allCases, id: \.rawValue) { speed in Text(speed.title).tag(speed.period) }
                }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 268)
            }
            Button("Plak görünümünü sıfırla") {
                model.vinylFinish = .classic; model.vinylLabelSize = 0.34; model.vinylGrooves = true; model.vinylPeriod = 1.8; model.vinylHue = 0.62
            }.font(.system(size: 10)).buttonStyle(.plain).foregroundStyle(Theme.muted)
        }
    }
    private func tip(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 12, weight: .medium)); Text(detail).font(.system(size: 11)).foregroundStyle(Theme.muted)
        }
    }

    private var desktop: some View {
        Group {
            Card { ToggleRow(title: "Masaüstünde Albüm", isOn: $model.desktopEnabled) }
            Text("Pencerelerin arkasında, müzik çalarken").font(.system(size: 11)).foregroundStyle(Theme.muted)
            SectionTitle("Stil")
            Card {
                HStack(spacing: 0) {
                    ForEach(DesktopStyle.allCases, id: \.self) { style in
                        IconChoice(title: style.title, symbol: style.symbol, selected: model.desktopStyle == style) { model.desktopStyle = style }
                    }
                }
            }
            SectionTitle("Küçük kart")
            Card { ToggleRow(title: "Mini Çalar", detail: "Masaüstünde sürüklenebilen oynatma kartı; konumu hatırlanır", isOn: $model.miniEnabled) }
        }
    }

    private var lyrics: some View {
        Group {
            Card { LyricsOptionsView(service: model.lyricsService, autoSync: model.vocalSync, track: model.track,
                                     onRetryAudio: { model.audio.retry() }) { model.applyOnlineLyrics($0) } }
            Card {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Yerel LRC dosyası").font(.system(size: 12, weight: .medium))
                        Text("Zaman damgalı bir dosyayı bu şarkıya bağla; çevrimdışı da çalışır.").font(.system(size: 10)).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Button("Dosya seç") { model.importLyrics() }.buttonStyle(PillButton()).disabled(model.track == nil)
                }
                if let error = model.lyricsError { NoticeView(text: error) }
                if model.lyricsAvailable {
                    Text(lyricsTimingSummary).font(.system(size: 10)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
                Text("Ses çıkışı: \(model.outputLatency.label)").font(.system(size: 10)).foregroundStyle(Theme.muted)
            }
            SectionTitle("Stil")
            Card {
                HStack(spacing: 0) {
                    ForEach(LyricStyle.allCases, id: \.self) { style in
                        IconChoice(title: style.title, symbol: style.symbol, selected: model.lyricStyle == style) { model.lyricStyle = style; model.sceneMode = .lyrics }
                    }
                }
            }
            Text("Sözleri açmak için kilit ekranında kapağa iki kez tıkla.").font(.system(size: 11)).foregroundStyle(Theme.muted)
            SectionTitle("Canlı söz görünümü")
            LockPreview(model: model).onAppear { if !model.locked { model.sceneMode = .lyrics } }
            Text("Kapak solda, sözler sağdaki sütunda görünür; ekranı kaplamaz.").font(.system(size: 11)).foregroundStyle(Theme.muted)
            SectionTitle("Arka plan")
            Card {
                HStack(spacing: 8) {
                    ForEach(LyricBackground.allCases, id: \.self) { item in
                        ChoiceButton(title: item.title, selected: model.lyricBackground == item) { model.lyricBackground = item }
                    }
                }
                Text(model.lyricBackground.detail).font(.system(size: 10)).foregroundStyle(Theme.muted)
            }
            SectionTitle("Yazı rengi")
            Card {
                HStack(spacing: 7) {
                    swatch(0, fill: AnyShapeStyle(AngularGradient(colors: [.red, .yellow, .green, .blue, .purple, .red], center: .center)), label: "Albümden")
                    ForEach(Array(AppModel.swatches.enumerated()), id: \.offset) { index, color in
                        swatch(index + 1, fill: AnyShapeStyle(Color(nsColor: color)), label: "Renk \(index + 1)")
                    }
                }
                Text(model.lyricColor == 0 ? "Albümden" : "Kendi seçimin").font(.system(size: 10)).foregroundStyle(Theme.muted)
            }
            SectionTitle("Hareket")
            Card {
                SliderRow(title: "Dağılım", detail: "Kelimeler ortadan ne kadar uzaklaşır", value: $model.lyricScatter)
                Divider().overlay(Theme.line)
                SliderRow(title: "Eğim", detail: "Ne kadar yatık dururlar", value: $model.lyricTilt)
                Button("Varsayılana dön") { model.lyricScatter = 0.35; model.lyricTilt = 0.25 }.font(.system(size: 11)).buttonStyle(.plain).foregroundStyle(Theme.muted)
                Divider().overlay(Theme.line)
                ToggleRow(title: "Resimler", detail: "Kelimelerin yanında küçük simgeler", isOn: $model.lyricPictures)
                Divider().overlay(Theme.line)
                ToggleRow(title: "Kelimelerin İçinde Kapak", detail: "Harfler albüme açılan pencere olur", isOn: $model.lyricCoverInside)
            }
            SectionTitle("Nerede")
            Card {
                ToggleRow(title: "Kilitlenince Aç", detail: "Mac doğrudan sözlere kilitlenir", isOn: $model.lyricsOpenWhenLocked)
                Divider().overlay(Theme.line)
                ToggleRow(title: "Masaüstünde", detail: "Müzik çalarken sözler pencerelerin arkasında", isOn: Binding(
                    get: { model.desktopEnabled && model.desktopStyle == .lyrics },
                    set: { on in if on { model.desktopStyle = .lyrics; model.desktopEnabled = true } else if model.desktopStyle == .lyrics { model.desktopEnabled = false } }))
            }
        }
    }
    private func swatch(_ index: Int, fill: AnyShapeStyle, label: String) -> some View {
        Button { model.lyricColor = index } label: {
            Circle().fill(fill).frame(width: 22, height: 22)
                .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 1))
                .overlay(Circle().strokeBorder(.white, lineWidth: model.lyricColor == index ? 2 : 0).padding(-3))
        }.buttonStyle(.plain).accessibilityLabel(label)
    }

    private var glow: some View {
        Group {
            Card { ToggleRow(title: "Ritim Işığı", isOn: glowBinding) }
            Text("Yalnızca Mac kilitliyken görünür. Renkler albüm kapağını izler; hareket modunu aşağıdan seçebilirsin.").font(.system(size: 11)).foregroundStyle(Theme.muted)
            ZStack {
                LyricsBackground(model: model, coverDim: 0.50)
                LiveBeatGlowPreview(model: model)
            }.frame(height: 210).clipShape(RoundedRectangle(cornerRadius: 14))
            SectionTitle("Stil")
            Card {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(GlowStyle.allCases, id: \.self) { style in
                        Button { model.glowStyle = style } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                BeatGlowPreview(settings: .init(style: style, thickness: 0.7, brightness: 0.9, colors: model.glowColors, reducedMotion: model.motionReduced, cornerRadius: 9), level: 0.5)
                                    .frame(height: 62).background(Color.black, in: RoundedRectangle(cornerRadius: 9)).clipShape(RoundedRectangle(cornerRadius: 9))
                                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(model.glowStyle == style ? 0.9 : 0.12), lineWidth: model.glowStyle == style ? 2 : 1))
                                Text(style.title).font(.system(size: 12, weight: .semibold))
                                Text(style.detail).font(.system(size: 10)).foregroundStyle(Theme.muted).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                            }.frame(maxWidth: .infinity, alignment: .topLeading)
                        }.buttonStyle(.plain)
                    }
                }
            }
            SectionTitle("Işık")
            Card {
                SliderRow(title: "Kalınlık", value: $model.glowThickness)
                Divider().overlay(Theme.line)
                SliderRow(title: "Parlaklık", value: $model.glowBrightness)
                Divider().overlay(Theme.line)
                HStack {
                    Text("Hareket").font(.system(size: 12, weight: .medium)); Spacer()
                    Picker("Hareket", selection: $model.glowMotion) {
                        ForEach(GlowMotion.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.labelsHidden().frame(width: 180)
                }
                Text(model.glowMotion.detail).font(.system(size: 10)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                Divider().overlay(Theme.line)
                HStack {
                    Text("Renkler").font(.system(size: 12, weight: .medium)); Spacer()
                    Picker("Renkler", selection: $model.glowFromAlbum) { Text("Albümden").tag(true); Text("Kendi Rengim").tag(false) }.pickerStyle(.segmented).labelsHidden().frame(width: 190)
                }
                if !model.glowFromAlbum {
                    ColorPicker("Işık rengi", selection: Binding(get: { Color(nsColor: model.accent) }, set: { model.accent = NSColor($0) }), supportsOpacity: false).font(.system(size: 12))
                }
                Divider().overlay(Theme.line)
                ToggleRow(title: "Daha Az Hareket", detail: "Renk akışını durdurur, parlamayı yumuşatır", isOn: $model.reduceMotion)
            }
            Card {
                HStack(spacing: 8) {
                    Circle().fill(model.audio.running ? Color.green : Theme.muted).frame(width: 6, height: 6)
                    Text(model.glowMotion != .audio ? "Bu hareket modu ses erişimi gerektirmez" : !model.playing ? "Duraklatıldı · ritim analizi müzikle birlikte başlayacak" : model.audio.starting ? "Sistem sesine bağlanılıyor…" : model.audio.running ? "Gerçek ritim için sistem sesi hazır" : "Gerçek ritim için ses erişimi gerekli").font(.system(size: 11))
                    Spacer()
                    if model.glowMotion == .audio && model.playing && !model.audio.running {
                        Button("Ses erişimini aç") { model.audio.start(bundleID: model.track?.source.bundleID) }.buttonStyle(PillButton()).disabled(model.audio.starting)
                    }
                }
                Text(model.glowFromAlbum ? "Şarkı değişince yeni kapağın renkleri kullanılır. Aynı albümde renkler benzer kalabilir." : "Kendi rengin seçili. Şarkıya göre renk değişimi için Albümden seç.")
                    .font(.system(size: 10)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                if let error = model.audio.error {
                    NoticeView(text: error)
                    Button("Ekran ve Sistem Sesi Kaydı iznini aç") { model.openPrivacy("Privacy_ScreenCapture") }.buttonStyle(PillButton())
                }
                Text(model.glowMotion == .audio
                     ? "Bu Mac’te çalan sesin yalnızca yüksekliği ve frekans dağılımı analiz edilir. Hiçbir şey kaydedilmez veya gönderilmez; mikrofon kullanılmaz."
                     : model.glowMotion == .pulse ? "Ses veya ekran akışı açılmaz. Şarkı adı ve sanatçı, tür eşleştirmesi için Apple’ın müzik kataloğunda aranır; sonuç bu Mac’te saklanır." : "Sabit modda sistem sesi veya ekran akışı açılmaz.")
                    .font(.system(size: 10)).foregroundStyle(Theme.muted).lineSpacing(3)
            }
        }
    }

    private var general: some View {
        Group {
            Card {
                HStack(spacing: 12) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 48, height: 48)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Tını").font(.system(size: 16, weight: .semibold))
                        Text("Sürüm \(AppInfo.version) · bu Mac’te yerel olarak derlendi").font(.system(size: 11)).foregroundStyle(Theme.muted)
                    }
                }
            }
            SectionTitle("Uygulama")
            Card {
                ToggleRow(title: "Dock’ta göster", detail: "Kapalıyken Tını Dock’ta ve ⌘Tab listesinde görünmez; menü çubuğundaki plak simgesinden açılır.", isOn: $model.showInDock)
            }
            SectionTitle("İzinler")
            Card {
                permission("Otomasyon", "Spotify ve Apple Music’te çalanı okumak, oynatmayı denetlemek", "Privacy_Automation")
                Divider().overlay(Theme.line)
                permission("Ekran ve Sistem Sesi Kaydı", "Ritim ışığı ve ekolayzır için sistem sesi", "Privacy_ScreenCapture")
                Divider().overlay(Theme.line)
                permission("Girdi İzleme", "Diğer uygulamalarda tuş sayacı ve tuş sesleri", "Privacy_ListenEvent")
                Text("Her izin, yalnızca ilgili özelliği açtığında istenir.").font(.system(size: 10)).foregroundStyle(Theme.muted)
            }
            SectionTitle("Kilit ekranı")
            Card {
                Text(model.lockStatus).font(.system(size: 12, weight: .medium))
                Text("Kilit ekranı kaplaması macOS’un belgelenmemiş pencere alanı arayüzünü kullanır. Bu arayüz bulunamazsa özellik kapalı kalır ve uygulama çalışmaya devam eder. Tını parolanı istemez, saklamaz ve yazmaz; yüzle kilit açma yoktur.")
                    .font(.system(size: 10)).foregroundStyle(Theme.muted).lineSpacing(3)
            }
            Card { Button("Tını’dan Çık") { NSApp.terminate(nil) }.buttonStyle(PillButton()) }
        }
    }
    private func permission(_ title: String, _ detail: String, _ pane: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) { Text(title).font(.system(size: 12, weight: .medium)); Text(detail).font(.system(size: 10)).foregroundStyle(Theme.muted) }
            Spacer()
            Button("Ayarları Aç") { model.openPrivacy(pane) }.buttonStyle(PillButton())
        }
    }
}

// MARK: - Yapı taşları

struct Card<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content() }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.06), lineWidth: 1))
    }
}
struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.muted).padding(.top, 4).padding(.leading, 4) }
}
struct ToggleRow: View {
    let title: String
    var detail: String? = nil
    @Binding var isOn: Bool
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                if let detail { Text(detail).font(.system(size: 10)).foregroundStyle(Theme.muted) }
            }
            Spacer()
            Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch)
        }
    }
}
struct SliderRow: View {
    let title: String
    var detail: String? = nil
    @Binding var value: Double
    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12, weight: .medium))
                if let detail { Text(detail).font(.system(size: 10)).foregroundStyle(Theme.muted) }
            }.frame(width: 150, alignment: .leading)
            Slider(value: $value, in: 0...1).accessibilityLabel(title)
        }
    }
}
struct ChoiceButton: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 12, weight: .medium)).frame(maxWidth: .infinity).frame(height: 32)
                .foregroundStyle(selected ? Color.black : Theme.ink)
                .background(selected ? Color.white : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }.buttonStyle(.plain)
    }
}
struct IconChoice: View {
    let title: String
    let symbol: String
    let selected: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 15, weight: .medium)).frame(width: 40, height: 40)
                    .foregroundStyle(selected ? Color.black : Theme.ink)
                    .background(selected ? Color.white : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                Text(title).font(.system(size: 11, weight: selected ? .semibold : .regular)).foregroundStyle(selected ? Theme.ink : Theme.muted)
            }.frame(maxWidth: .infinity).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(title)
    }
}
struct FeatureTile: View {
    let title: String, detail: String, symbol: String
    @Binding var isOn: Bool
    var body: some View {
        Button { isOn.toggle() } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 13, weight: .medium)).frame(width: 30, height: 30)
                    .foregroundStyle(isOn ? Color.black : Theme.ink).background(isOn ? Color.white : Color.white.opacity(0.1), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 12, weight: .semibold)); Text(isOn ? detail : "Kapalı").font(.system(size: 10)).foregroundStyle(Theme.muted)
                }
                Spacer(minLength: 0)
            }.padding(10).background(Color.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 13, style: .continuous)).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(title).accessibilityValue(isOn ? "Açık" : "Kapalı")
    }
}

struct NowPlayingTransport: View {
    @ObservedObject var model: AppModel
    @State private var scrub: Double?
    var body: some View {
        VStack(spacing: 4) {
            ProgressTrack(model: model, height: 4, hitHeight: 16, scrub: $scrub)
            HStack {
                TimeLabels(model: model, scrub: scrub, size: 10, leading: true); Spacer(); TimeLabels(model: model, scrub: scrub, size: 10, leading: false)
            }.foregroundStyle(Theme.muted)
            HStack(spacing: 34) {
                TransportButton(symbol: "backward.fill", size: 18, label: "Önceki şarkı") { model.command(.previous) }
                TransportButton(symbol: model.playing ? "pause.fill" : "play.fill", size: 24, label: model.playing ? "Duraklat" : "Oynat") { model.command(.toggle) }
                TransportButton(symbol: "forward.fill", size: 18, label: "Sonraki şarkı") { model.command(.next) }
            }.disabled(model.track == nil).padding(.top, 2)
        }
    }
}

/// Ayarlardaki küçük canlı önizleme. Yalnızca görünümü gösterir; gerçek kilit ekranı testi değildir.
struct LockPreview: View {
    @ObservedObject var model: AppModel
    @State private var nearViewport = false

    // Keep the layout slot while offscreen. Warm it just before it scrolls into view.
    nonisolated static func needsScene(frame: CGRect, viewport: CGSize?) -> Bool {
        guard let viewport, viewport.height > 0 else { return true }
        return frame.intersects(CGRect(origin: .zero, size: viewport).insetBy(dx: 0, dy: -56))
    }

    var body: some View {
        GeometryReader { g in
            if nearViewport && !model.locked {
                scene(width: g.size.width)
            }
        }
        .aspectRatio(1060.0 / 686.0, contentMode: .fit)
        .onGeometryChange(for: Bool.self) { proxy in
            Self.needsScene(frame: proxy.frame(in: .scrollView), viewport: proxy.bounds(of: .scrollView)?.size)
        } action: { nearViewport = $0 }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.08), lineWidth: 1))
    }

    private func scene(width: CGFloat) -> some View {
        let stage = CGSize(width: 1060, height: 686), factor = width / stage.width
        return ZStack {
            LinearGradient(colors: [Color(red: 0.09, green: 0.11, blue: 0.2), Color(red: 0.05, green: 0.06, blue: 0.12)], startPoint: .top, endPoint: .bottom)
            LockBackdropScene(model: model)
            PlayerSceneView(model: model, showHint: false)
            if model.glowEnabled { LiveBeatGlowPreview(model: model, cornerRadius: 14 / max(0.01, factor)) }
        }
        .frame(width: stage.width, height: stage.height)
        .scaleEffect(factor, anchor: .topLeading)
        .frame(width: width, height: stage.height * factor, alignment: .topLeading)
        .animation(SceneMotion.backdrop, value: model.sceneMode)
    }
}
