import SwiftUI

@MainActor struct SystemContextView: View {
    @StateObject private var model: SystemContextModel

    init() { _model = StateObject(wrappedValue: SystemContextModel()) }
    init(model: SystemContextModel) { _model = StateObject(wrappedValue: model) }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            weather
            Divider()
            devices
            Divider()
            calendar
        }.font(.system(size: 11)).foregroundStyle(Theme.ink).preferredColorScheme(.dark)
    }

    private var weather: some View {
        VStack(alignment: .leading, spacing: 12) {
            Eyebrow(text: "Hava durumu")
            Text("Şehir adıyla hava durumunu ekle. Konum izni kullanılmaz; arama Open-Meteo’ya gönderilir.")
                .font(.system(size: 10)).foregroundStyle(Theme.muted).lineSpacing(3)
            HStack(spacing: 8) {
                TextField("Şehir, ülke", text: $model.cityQuery).textFieldStyle(.roundedBorder).onSubmit { model.searchWeather() }
                Button { model.searchWeather() } label: { Image(systemName: "magnifyingglass") }.buttonStyle(.plain).help("Şehir ara").disabled(model.weatherLoading)
            }
            if model.weatherLoading { ProgressView().controlSize(.small) }
            if !model.weatherLocations.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(model.weatherLocations) { location in
                        Button { model.selectWeatherLocation(location) } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "mappin")
                                Text(location.displayName).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 2)
                                Image(systemName: "chevron.right").font(.system(size: 8))
                            }.padding(.vertical, 5).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }
            if let value = model.weather {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: value.symbol).font(.system(size: 26, weight: .light)).foregroundStyle(Theme.olive)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(String(format: "%.0f°", value.temperature)).font(.system(size: 32, weight: .light, design: .rounded))
                        Text(value.condition).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 5) {
                        Text(value.location.name).fontWeight(.medium)
                        if let feels = value.feelsLike { Text(String(format: "Hissedilen %.0f°", feels)).font(.system(size: 9)).foregroundStyle(Theme.muted) }
                    }
                }
                if !value.hours.isEmpty {
                    HStack(spacing: 0) {
                        ForEach(value.hours) { hour in
                            VStack(spacing: 6) {
                                Text(value.hourLabel(hour.time)).font(.system(size: 9, design: .monospaced)).foregroundStyle(Theme.muted)
                                Image(systemName: ContextWeatherCondition.symbol(hour.code)).font(.system(size: 12)).foregroundStyle(Theme.olive)
                                Text(String(format: "%.0f°", hour.temperature)).font(.system(size: 10)).monospacedDigit()
                            }.frame(maxWidth: .infinity)
                        }
                    }.padding(.vertical, 6)
                }
                HStack {
                    Text(value.isStale ? "Kaydedilen tahmin" : "Son güncelleme").foregroundStyle(value.isStale ? Theme.orange : Theme.muted)
                    Text(value.updatedAt, style: .time).foregroundStyle(Theme.muted)
                    Spacer(minLength: 2)
                    Button { model.refreshWeather() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.plain).help("Hava durumunu yenile").disabled(model.weatherLoading)
                    Button { model.clearWeather() } label: { Image(systemName: "xmark") }.buttonStyle(.plain).help("Kaydedilen hava durumunu kaldır")
                }.font(.system(size: 9))
            } else {
                Text(model.weatherStatus).font(.system(size: 10)).foregroundStyle(Theme.muted)
            }
            if let error = model.weatherError { Text(error).font(.system(size: 10)).foregroundStyle(Theme.orange).lineSpacing(3) }
            Link("Hava: Open-Meteo · Konum adları: GeoNames ↗", destination: URL(string: "https://open-meteo.com/")!)
                .font(.system(size: 8)).foregroundStyle(Theme.muted)
        }
    }

    private var devices: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Eyebrow(text: "Aygıt durumu")
                Spacer()
                Button { model.refreshDevices() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.plain).help("Aygıt durumunu yenile")
            }
            if let device = model.outputDevice {
                HStack(spacing: 11) {
                    Image(systemName: device.isHeadphoneLike ? "headphones" : "speaker.wave.2").font(.system(size: 18)).foregroundStyle(Theme.olive).frame(width: 25)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(device.name).fontWeight(.medium).lineLimit(2)
                        Text("Etkin ses çıkışı · \(device.transport)").font(.system(size: 9)).foregroundStyle(Theme.muted)
                    }
                }
                if device.isAirPods {
                    HStack(spacing: 14) {
                        ForEach(["Sol", "Sağ", "Kutu"], id: \.self) { label in
                            VStack(spacing: 4) { Text(label).font(.system(size: 9)); Text("—").font(.system(size: 12, design: .monospaced)) }.foregroundStyle(Theme.muted).frame(maxWidth: .infinity)
                        }
                    }
                    Text(model.airPodsBatteryNote).font(.system(size: 9)).foregroundStyle(Theme.muted).lineSpacing(3)
                }
            } else if let error = model.outputError {
                Text(error).font(.system(size: 10)).foregroundStyle(Theme.orange)
            }
            HStack(spacing: 11) {
                Image(systemName: model.power.symbol).font(.system(size: 18)).foregroundStyle(Theme.olive).frame(width: 25)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Mac pili").fontWeight(.medium)
                    Text(model.power.description).font(.system(size: 10)).foregroundStyle(Theme.muted)
                }
            }
            Text(model.focusStatusNote).font(.system(size: 9)).foregroundStyle(Theme.muted).lineSpacing(3)
        }
    }

    private var calendar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Eyebrow(text: "Yaklaşan etkinlikler")
                Spacer()
                if model.calendarLoading { ProgressView().controlSize(.small) }
                if model.calendarEnabled {
                    Button { model.refreshCalendar() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.plain).help("Takvimi yenile")
                }
            }
            Text("Takvim bilgileri yalnızca bu Mac’te gösterilir. Tını etkinlik oluşturmaz veya değiştirmez.")
                .font(.system(size: 10)).foregroundStyle(Theme.muted).lineSpacing(3)
            if model.calendarEnabled {
                Button("Takvimi uygulamada kapat") { model.disableCalendar() }.buttonStyle(PillButton())
            } else {
                Button { model.requestCalendarAccess() } label: { Label("Takvim erişimini aç", systemImage: "calendar.badge.plus") }.buttonStyle(PillButton()).disabled(model.calendarLoading)
            }
            Text(model.calendarStatus).font(.system(size: 10)).foregroundStyle(Theme.muted)
            ForEach(model.calendarEvents) { event in
                HStack(alignment: .top, spacing: 10) {
                    RoundedRectangle(cornerRadius: 2).fill(Theme.olive.opacity(0.65)).frame(width: 2)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(event.title).fontWeight(.medium).lineLimit(2)
                        HStack(spacing: 6) {
                            Text(event.start, format: .dateTime.day().month(.abbreviated))
                            if event.allDay { Text("Tüm gün") }
                            else { Text(event.start, style: .time) }
                        }.font(.system(size: 9)).foregroundStyle(Theme.muted)
                        Text(event.calendarName).font(.system(size: 8)).foregroundStyle(Theme.muted)
                    }
                    Spacer(minLength: 0)
                }.fixedSize(horizontal: false, vertical: true).padding(.vertical, 3)
            }
            if let error = model.calendarError { Text(error).font(.system(size: 10)).foregroundStyle(Theme.orange).lineSpacing(3) }
            Button("macOS takvim izinleri ↗") { model.openCalendarPrivacy() }.font(.system(size: 9)).buttonStyle(.plain).foregroundStyle(Theme.muted)
        }
    }
}
