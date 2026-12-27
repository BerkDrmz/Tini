import AppKit
import Combine
import CoreAudio
import EventKit
import Foundation
import IOKit.ps

struct ContextWeatherLocation: Codable, Identifiable, Equatable, Sendable {
    let id: Int
    let name: String
    let latitude: Double
    let longitude: Double
    let country: String?
    let admin1: String?
    let timezone: String?

    var displayName: String {
        var parts = [name]
        if let admin1, !admin1.isEmpty, admin1 != name { parts.append(admin1) }
        if let country, !country.isEmpty { parts.append(country) }
        return parts.joined(separator: ", ")
    }
}

struct ContextWeatherHour: Codable, Identifiable, Sendable {
    let time: Date
    let temperature: Double
    let code: Int
    var id: Date { time }
}

struct ContextWeatherSnapshot: Codable, Sendable {
    let location: ContextWeatherLocation
    let temperature: Double
    let feelsLike: Double?
    let weatherCode: Int
    let isDay: Bool
    let hours: [ContextWeatherHour]
    let updatedAt: Date
    let timezone: String

    var condition: String { ContextWeatherCondition.description(weatherCode) }
    var symbol: String { ContextWeatherCondition.symbol(weatherCode, isDay: isDay) }
    var isStale: Bool { Date().timeIntervalSince(updatedAt) > 15 * 60 }

    func hourLabel(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "tr_TR")
        formatter.timeZone = TimeZone(identifier: timezone) ?? .current
        formatter.dateFormat = "HH"
        return formatter.string(from: date)
    }
}

enum ContextWeatherCondition {
    static func description(_ code: Int) -> String {
        switch code {
        case 0: return "Açık"
        case 1: return "Çoğunlukla açık"
        case 2: return "Parçalı bulutlu"
        case 3: return "Kapalı"
        case 45, 48: return "Sisli"
        case 51, 53, 55: return "Çiseleme"
        case 56, 57: return "Donan çiseleme"
        case 61, 63, 65: return "Yağmurlu"
        case 66, 67: return "Donan yağmur"
        case 71, 73, 75, 77: return "Karlı"
        case 80, 81, 82: return "Sağanak yağış"
        case 85, 86: return "Kar sağanağı"
        case 95: return "Gök gürültülü"
        case 96, 99: return "Dolu ve gök gürültüsü"
        default: return "Hava durumu kodu: \(code)"
        }
    }

    static func symbol(_ code: Int, isDay: Bool = true) -> String {
        switch code {
        case 0, 1: return isDay ? "sun.max" : "moon.stars"
        case 2: return isDay ? "cloud.sun" : "cloud.moon"
        case 3: return "cloud"
        case 45, 48: return "cloud.fog"
        case 51...57: return "cloud.drizzle"
        case 61...67, 80...82: return "cloud.rain"
        case 71...77, 85, 86: return "cloud.snow"
        case 95...99: return "cloud.bolt.rain"
        default: return "cloud"
        }
    }
}

struct ContextCalendarEntry: Identifiable, Sendable {
    let id: String
    let title: String
    let calendarName: String
    let start: Date
    let end: Date
    let allDay: Bool
}

struct ContextOutputDevice: Equatable, Sendable {
    let name: String
    let transport: String
    let isWireless: Bool
    let isHeadphoneLike: Bool
    var isAirPods: Bool { name.localizedCaseInsensitiveContains("AirPods") }
}

struct ContextPowerState: Equatable, Sendable {
    let percentage: Int?
    let charging: Bool
    let externalPower: Bool?

    var description: String {
        guard let percentage else { return "Dahili pil bilgisi yok" }
        if charging { return "%\(percentage) · Şarj oluyor" }
        if externalPower == true { return "%\(percentage) · Güç adaptörüne bağlı" }
        return "%\(percentage) · Pil gücü"
    }
    var symbol: String {
        if charging { return "battery.100.bolt" }
        guard let percentage else { return "powerplug" }
        if percentage > 80 { return "battery.100" }
        if percentage > 45 { return "battery.75" }
        if percentage > 20 { return "battery.50" }
        return "battery.25"
    }
}

/// Optional context lives outside music playback. No location or calendar permission
/// is requested at startup, and no weather network request happens without a button.
@MainActor final class SystemContextModel: ObservableObject {
    @Published var cityQuery = UserDefaults.standard.string(forKey: "contextWeatherCity") ?? ""
    @Published private(set) var weatherLocations: [ContextWeatherLocation] = []
    @Published private(set) var weather: ContextWeatherSnapshot?
    @Published private(set) var weatherLoading = false
    @Published private(set) var weatherError: String?
    @Published private(set) var weatherStatus = "Bir şehir ara ve sonucu seç."
    @Published private(set) var calendarEnabled = UserDefaults.standard.bool(forKey: "contextCalendarEnabled")
    @Published private(set) var calendarLoading = false
    @Published private(set) var calendarEvents: [ContextCalendarEntry] = []
    @Published private(set) var calendarStatus = "Takvim erişimi kapalı."
    @Published private(set) var calendarError: String?
    @Published private(set) var outputDevice: ContextOutputDevice?
    @Published private(set) var outputError: String?
    @Published private(set) var power = ContextPowerState(percentage: nil, charging: false, externalPower: nil)

    let airPodsBatteryNote = "macOS’un bu arayüzü sol, sağ ve kutu pilini sağlamıyor."
    let focusStatusNote = "Sistem Odak durumu okunmuyor; uygulamanın kendi odak zamanlayıcısı ayrı çalışır."

    private var weatherTask: Task<Void, Never>?
    private var weatherGeneration = UUID()
    private var deviceTimer: Timer?
    private var calendarObserver: NSObjectProtocol?
    private let calendarReader = ContextCalendarReader()
    private let session: URLSession
    private var weatherCache: [Int: ContextWeatherSnapshot] = [:]

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 20
        session = URLSession(configuration: config)
        if let data = UserDefaults.standard.data(forKey: "contextWeatherSnapshot"),
           let cached = try? JSONDecoder().decode(ContextWeatherSnapshot.self, from: data),
           cached.temperature.isFinite, Date().timeIntervalSince(cached.updatedAt) < 24 * 60 * 60 {
            weather = cached; weatherCache[cached.location.id] = cached
            weatherStatus = "Kaydedilen tahmin · \(cached.location.name)"
        }
        refreshDevices()
        if calendarEnabled { refreshCalendar() }
        deviceTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshDevices()
                if self?.calendarEnabled == true { self?.refreshCalendar() }
            }
        }
        calendarObserver = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.calendarEnabled == true { self?.refreshCalendar() } }
        }
    }

    deinit {
        weatherTask?.cancel()
        deviceTimer?.invalidate()
        if let calendarObserver { NotificationCenter.default.removeObserver(calendarObserver) }
        session.invalidateAndCancel()
    }

    func searchWeather() {
        let city = cityQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard city.count >= 2, city.count <= 120 else {
            weatherError = "En az iki harfli bir şehir adı yaz."; return
        }
        weatherTask?.cancel(); weatherGeneration = UUID()
        let requestID = weatherGeneration
        weatherLoading = true; weatherError = nil; weatherLocations = []
        weatherStatus = "Şehir aranıyor…"
        UserDefaults.standard.set(city, forKey: "contextWeatherCity")
        weatherTask = Task { [weak self] in
            guard let self else { return }
            defer { if weatherGeneration == requestID { weatherLoading = false } }
            do {
                var url = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
                url.queryItems = [URLQueryItem(name: "name", value: city), URLQueryItem(name: "count", value: "5"), URLQueryItem(name: "language", value: "tr"), URLQueryItem(name: "format", value: "json")]
                let data = try await request(url.url!)
                let reply = try JSONDecoder().decode(ContextGeocodingReply.self, from: data)
                guard !Task.isCancelled, weatherGeneration == requestID else { return }
                weatherLocations = (reply.results ?? []).filter { $0.latitude.isFinite && $0.longitude.isFinite && (-90...90).contains($0.latitude) && (-180...180).contains($0.longitude) }
                weatherStatus = weatherLocations.isEmpty ? "Bu şehir için sonuç bulunamadı." : "Hava durumunu görmek istediğin yeri seç."
            } catch is CancellationError { }
            catch {
                guard weatherGeneration == requestID else { return }
                weatherError = "Şehir araması tamamlanamadı. İnternet bağlantını kontrol edip yeniden dene."
                weatherStatus = "Şehir bilgisi alınamadı."
            }
        }
    }

    func selectWeatherLocation(_ location: ContextWeatherLocation) {
        weatherLocations = []
        fetchWeather(location: location, force: false)
    }

    func refreshWeather() {
        guard let location = weather?.location else { searchWeather(); return }
        fetchWeather(location: location, force: true)
    }

    func clearWeather() {
        weatherTask?.cancel(); weatherGeneration = UUID(); weatherLoading = false
        weather = nil; weatherLocations = []; weatherCache = [:]; weatherError = nil
        weatherStatus = "Bir şehir ara ve sonucu seç."
        UserDefaults.standard.removeObject(forKey: "contextWeatherSnapshot")
    }

    private func fetchWeather(location: ContextWeatherLocation, force: Bool) {
        weatherTask?.cancel(); weatherGeneration = UUID()
        let requestID = weatherGeneration
        weatherError = nil
        if !force, let cached = weatherCache[location.id], Date().timeIntervalSince(cached.updatedAt) < 15 * 60 {
            weather = cached; weatherLoading = false; weatherStatus = "Önbellekten · \(location.name)"; return
        }
        weatherLoading = true; weatherStatus = "Tahmin alınıyor…"
        weatherTask = Task { [weak self] in
            guard let self else { return }
            defer { if weatherGeneration == requestID { weatherLoading = false } }
            do {
                var url = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
                url.queryItems = [
                    URLQueryItem(name: "latitude", value: String(location.latitude)),
                    URLQueryItem(name: "longitude", value: String(location.longitude)),
                    URLQueryItem(name: "current", value: "temperature_2m,apparent_temperature,weather_code,is_day"),
                    URLQueryItem(name: "hourly", value: "temperature_2m,weather_code"),
                    URLQueryItem(name: "forecast_hours", value: "12"),
                    URLQueryItem(name: "timezone", value: "auto"),
                    URLQueryItem(name: "timeformat", value: "unixtime")
                ]
                let data = try await request(url.url!)
                let reply = try JSONDecoder().decode(ContextForecastReply.self, from: data)
                guard !Task.isCancelled, weatherGeneration == requestID else { return }
                guard let current = reply.current, let temperature = current.temperature, temperature.isFinite,
                      let code = current.code else { throw ContextRequestError.invalidData }
                var hours: [ContextWeatherHour] = []
                if let hourly = reply.hourly {
                    for i in hourly.time.indices {
                        guard i < hourly.temperature.count, let value = hourly.temperature[i], value.isFinite,
                              hourly.time[i].isFinite else { continue }
                        let date = Date(timeIntervalSince1970: hourly.time[i])
                        guard date >= Date().addingTimeInterval(-5 * 60) else { continue }
                        let hourCode = i < hourly.code.count ? hourly.code[i] ?? code : code
                        hours.append(ContextWeatherHour(time: date, temperature: value, code: hourCode))
                    }
                }
                let snapshot = ContextWeatherSnapshot(location: location, temperature: temperature, feelsLike: current.feelsLike.flatMap { $0.isFinite ? $0 : nil }, weatherCode: code, isDay: current.isDay == 1, hours: Array(hours.prefix(6)), updatedAt: Date(), timezone: reply.timezone ?? location.timezone ?? TimeZone.current.identifier)
                weather = snapshot; weatherCache[location.id] = snapshot
                weatherStatus = "Güncellendi · \(location.name)"
                if let encoded = try? JSONEncoder().encode(snapshot) { UserDefaults.standard.set(encoded, forKey: "contextWeatherSnapshot") }
            } catch is CancellationError { }
            catch {
                guard weatherGeneration == requestID else { return }
                weatherError = "Hava durumu alınamadı. Varsa önceki tahminin tarihi aşağıda görünür."
                weatherStatus = "Güncelleme başarısız."
            }
        }
    }

    private func request(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue("Tini/0.3 (macOS; personal weather display)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), data.count <= 1_000_000 else { throw ContextRequestError.invalidResponse }
        return data
    }

    func requestCalendarAccess() {
        guard !calendarLoading else { return }
        guard let usage = Bundle.main.object(forInfoDictionaryKey: "NSCalendarsFullAccessUsageDescription") as? String, !usage.isEmpty else {
            calendarError = "Bu derlemede takvim izin açıklaması eksik. Uygulamayı güncelle."; return
        }
        calendarError = nil; calendarLoading = true
        Task { [weak self] in
            guard let self else { return }
            do {
                let granted = try await calendarReader.requestAccess()
                calendarLoading = false
                calendarEnabled = granted
                UserDefaults.standard.set(granted, forKey: "contextCalendarEnabled")
                if granted { refreshCalendar() }
                else { calendarEvents = []; calendarStatus = "Takvim erişimi verilmedi." }
            } catch {
                calendarLoading = false; calendarError = "Takvim izni alınamadı. Sistem Ayarları’ndan izin durumunu kontrol edebilirsin."
            }
        }
    }

    func disableCalendar() {
        calendarEnabled = false; calendarEvents = []; calendarStatus = "Takvim erişimi uygulamada kapalı."
        UserDefaults.standard.set(false, forKey: "contextCalendarEnabled")
    }

    func refreshCalendar() {
        guard calendarEnabled else { return }
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
            calendarEvents = []; calendarStatus = "Takvimi okumak için tam erişim gerekiyor."; return
        }
        guard !calendarLoading else { return }
        calendarLoading = true; calendarError = nil
        Task { [weak self] in
            guard let self else { return }
            let entries = await calendarReader.upcomingEvents()
            guard calendarEnabled, EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
                calendarLoading = false; calendarEvents = []; return
            }
            calendarEvents = entries; calendarLoading = false
            calendarStatus = entries.isEmpty ? "Önümüzdeki 7 günde etkinlik yok." : "Önümüzdeki 7 gün · \(entries.count) etkinlik"
        }
    }

    func openCalendarPrivacy() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") { NSWorkspace.shared.open(url) }
    }

    func refreshDevices() {
        outputDevice = ContextHardwareReader.outputDevice()
        outputError = outputDevice == nil ? "Varsayılan ses çıkışı okunamadı." : nil
        power = ContextHardwareReader.powerState()
    }
}

private actor ContextCalendarReader {
    private let store = EKEventStore()
    func requestAccess() async throws -> Bool {
        if EKEventStore.authorizationStatus(for: .event) == .fullAccess { return true }
        return try await store.requestFullAccessToEvents()
    }
    func upcomingEvents() -> [ContextCalendarEntry] {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return [] }
        let now = Date()
        let start = Calendar.current.startOfDay(for: now)
        let end = Calendar.current.date(byAdding: .day, value: 7, to: start) ?? now.addingTimeInterval(7 * 86_400)
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: predicate).filter { $0.endDate > now }.sorted { $0.startDate < $1.startDate }.prefix(20).map {
            ContextCalendarEntry(id: $0.eventIdentifier ?? "\($0.calendar.calendarIdentifier)|\($0.startDate.timeIntervalSince1970)|\($0.title ?? "")", title: $0.title?.isEmpty == false ? $0.title! : "Adsız etkinlik", calendarName: $0.calendar.title, start: $0.startDate, end: $0.endDate, allDay: $0.isAllDay)
        }
    }
}

private enum ContextHardwareReader {
    static func outputDevice() -> ContextOutputDevice? {
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr, device != 0 else { return nil }
        var rawName: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<UnsafeRawPointer?>.size)
        address.mSelector = kAudioObjectPropertyName
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &rawName) == noErr, let rawName else { return nil }
        let name = rawName.takeRetainedValue()
        var transport: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        address.mSelector = kAudioDevicePropertyTransportType
        let hasTransport = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &transport) == noErr
        let wireless = hasTransport && (transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE)
        let kind: String
        switch transport {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: kind = "Bluetooth"
        case kAudioDeviceTransportTypeUSB: kind = "USB"
        case kAudioDeviceTransportTypeBuiltIn: kind = "Dahili"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: kind = "Ekran ses çıkışı"
        case kAudioDeviceTransportTypeAirPlay: kind = "AirPlay"
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate: kind = "Sanal / birleşik aygıt"
        default: kind = hasTransport ? "Ses aygıtı" : "Bağlantı türü okunamadı"
        }
        let title = name as String
        let lower = title.lowercased()
        let headphone = ["airpods", "headphone", "kulaklık", "beats"].contains { lower.contains($0) }
        return ContextOutputDevice(name: title, transport: kind, isWireless: wireless, isHeadphoneLike: headphone)
    }

    static func powerState() -> ContextPowerState {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else {
            return ContextPowerState(percentage: nil, charging: false, externalPower: nil)
        }
        for source in sources {
            guard let info = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any],
                  info[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  info[kIOPSIsPresentKey] as? Bool != false,
                  let current = info[kIOPSCurrentCapacityKey] as? NSNumber,
                  let maximum = info[kIOPSMaxCapacityKey] as? NSNumber,
                  maximum.doubleValue > 0 else { continue }
            let fraction = current.doubleValue / maximum.doubleValue
            guard fraction.isFinite else { continue }
            return ContextPowerState(percentage: Int((min(1, max(0, fraction)) * 100).rounded()), charging: info[kIOPSIsChargingKey] as? Bool ?? false, externalPower: (info[kIOPSPowerSourceStateKey] as? String).map { $0 == kIOPSACPowerValue })
        }
        return ContextPowerState(percentage: nil, charging: false, externalPower: nil)
    }
}

private struct ContextGeocodingReply: Decodable { let results: [ContextWeatherLocation]? }
private struct ContextForecastReply: Decodable {
    let timezone: String?
    let current: Current?
    let hourly: Hourly?
    struct Current: Decodable {
        let temperature: Double?
        let feelsLike: Double?
        let code: Int?
        let isDay: Int?
        enum CodingKeys: String, CodingKey { case temperature = "temperature_2m", feelsLike = "apparent_temperature", code = "weather_code", isDay = "is_day" }
    }
    struct Hourly: Decodable {
        let time: [Double]
        let temperature: [Double?]
        let code: [Int?]
        enum CodingKeys: String, CodingKey { case time, temperature = "temperature_2m", code = "weather_code" }
    }
}
private enum ContextRequestError: Error { case invalidResponse, invalidData }
