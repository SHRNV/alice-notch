import AppIntents
import AppKit
import OSLog
import SwiftUI
import WidgetKit

// Три виджета для рабочего стола и Центра уведомлений (macOS 14+):
// «Квартира» — снимок 3D-карты с кнопками устройств, «Устройства» — плитки вкл/выкл, «Сценарии».
// Данные берут из файлов, которые пишет основное приложение:
// ~/Library/Application Support/AliceNotch/widget.json, map-square.png, map-wide.png.
// Команды (запустить сценарий, включить устройство) выполняет основное приложение:
// виджет шлёт ему распределённое уведомление, а если оно не запущено — открывает ссылку alicenotch://…
// Токен Яндекса в виджет не попадает.

private let log = Logger(subsystem: "dev.alicenotch", category: "widget")
private let appBundleID = "dev.alicenotch.app"

// MARK: - Данные

struct WidgetSnapshot: Codable {
    struct Scenario: Codable, Identifiable {
        let id: String
        let name: String
        let icon: String
        let active: Bool
        let pinned: Bool
    }

    struct Device: Codable, Identifiable {
        let id: String
        let name: String
        let icon: String
        let room: String?
        /// toggle — вкл/выкл; press — пульт; sensor — показания; lock — замок (только состояние)
        let kind: String
        let on: Bool?
        let detail: String
        let color: String?
        let pinned: Bool
    }

    struct Spot: Codable {
        let id: String
        let x: Double
        let y: Double
    }

    struct Map: Codable {
        let square: [Spot]
        let wide: [Spot]
        let stamp: Double
    }

    var connected: Bool
    var scenarios: [Scenario]
    var running: String?
    var done: String?
    var doneAt: Double?
    var devices: [Device]?
    var map: Map?

    /// Папка данных — в обычной папке пользователя, а не в контейнере виджета:
    /// домашнюю папку берём из системы (FileManager в песочнице вернул бы контейнер)
    static var folder: URL? {
        guard let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir else { return nil }
        return URL(fileURLWithPath: String(cString: dir))
            .appendingPathComponent("Library/Application Support/AliceNotch", isDirectory: true)
    }

    static func load() -> WidgetSnapshot? {
        guard let url = folder?.appendingPathComponent("widget.json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }

    static func mapImage(wide: Bool) -> NSImage? {
        guard let url = folder?.appendingPathComponent(wide ? "map-wide.png" : "map-square.png") else { return nil }
        return NSImage(contentsOf: url)
    }

    func device(_ id: String) -> Device? { devices?.first { $0.id == id } }

    static let preview = WidgetSnapshot(
        connected: true,
        scenarios: [
            .init(id: "1", name: "Кино", icon: "film.fill", active: true, pinned: true),
            .init(id: "2", name: "Спать", icon: "moon.fill", active: true, pinned: true),
            .init(id: "3", name: "Я дома", icon: "house.fill", active: true, pinned: true),
            .init(id: "4", name: "Ушёл", icon: "figure.walk", active: true, pinned: true),
            .init(id: "5", name: "Утро", icon: "sunrise.fill", active: true, pinned: false),
            .init(id: "6", name: "Ужин", icon: "fork.knife", active: true, pinned: false),
        ],
        devices: [
            .init(id: "a", name: "Люстра", icon: "lightbulb.fill", room: "Кухня", kind: "toggle", on: true, detail: "80%", color: "#ffd27a", pinned: true),
            .init(id: "b", name: "Лента", icon: "lightbulb.fill", room: "Зал", kind: "toggle", on: true, detail: "60%", color: "#b48cff", pinned: true),
            .init(id: "c", name: "Бра", icon: "lightbulb.fill", room: "Зал", kind: "toggle", on: false, detail: "Выкл", color: nil, pinned: true),
            .init(id: "d", name: "Шторы", icon: "blinds.horizontal.closed", room: "Зал", kind: "toggle", on: false, detail: "Закрыто", color: nil, pinned: true),
            .init(id: "e", name: "Увлажнитель", icon: "humidifier.fill", room: "Зал", kind: "toggle", on: true, detail: "Вкл", color: nil, pinned: false),
            .init(id: "f", name: "Датчик", icon: "thermometer.medium", room: "Спальня", kind: "sensor", on: nil, detail: "22,5° · 41%", color: nil, pinned: false),
        ])
}

// MARK: - Команды из виджета

/// Отправить команду основному приложению; если оно не запущено — открыть его ссылкой
@MainActor
private func sendToApp(notification: String, object: String, fallback: URL?) {
    DistributedNotificationCenter.default().postNotificationName(
        Notification.Name(notification), object: object, userInfo: nil, deliverImmediately: true)
    let running = !NSRunningApplication.runningApplications(withBundleIdentifier: appBundleID).isEmpty
    log.notice("widget: \(notification, privacy: .public) \(object, privacy: .public), app running = \(running, privacy: .public)")
    if !running, let fallback {
        NSWorkspace.shared.open(fallback)
    }
}

struct RunScenarioIntent: AppIntent {
    static let title: LocalizedStringResource = "Запустить сценарий"
    static let isDiscoverable = false

    @Parameter(title: "Сценарий")
    var scenarioID: String

    init() {}

    init(scenarioID: String) {
        self.scenarioID = scenarioID
    }

    func perform() async throws -> some IntentResult {
        let id = scenarioID
        await sendToApp(notification: "dev.alicenotch.widget.runScenario", object: id,
                        fallback: URL(string: "alicenotch://run/\(id)"))
        return .result()
    }
}

struct SetDevicePowerIntent: AppIntent {
    static let title: LocalizedStringResource = "Включить или выключить устройство"
    static let isDiscoverable = false

    @Parameter(title: "Устройство")
    var deviceID: String

    @Parameter(title: "Включить")
    var on: Bool

    init() {}

    init(deviceID: String, on: Bool) {
        self.deviceID = deviceID
        self.on = on
    }

    func perform() async throws -> some IntentResult {
        let id = deviceID, value = on
        var link = URLComponents()
        link.scheme = "alicenotch"
        link.host = "power"
        link.queryItems = [URLQueryItem(name: "id", value: id), URLQueryItem(name: "on", value: value ? "1" : "0")]
        await sendToApp(notification: "dev.alicenotch.widget.setPower", object: "\(id)|\(value ? "1" : "0")",
                        fallback: link.url)
        return .result()
    }
}

// MARK: - Таймлайн (общий для всех трёх виджетов)

struct HomeEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
    /// Сценарий с галочкой «выполнено»
    let doneID: String?
    let isPreview: Bool
}

struct HomeProvider: TimelineProvider {
    func placeholder(in context: Context) -> HomeEntry {
        HomeEntry(date: Date(), snapshot: .preview, doneID: nil, isPreview: true)
    }

    func getSnapshot(in context: Context, completion: @escaping (HomeEntry) -> Void) {
        let snap = WidgetSnapshot.load()
        if context.isPreview && (snap == nil || snap?.scenarios.isEmpty == true) {
            completion(HomeEntry(date: Date(), snapshot: .preview, doneID: nil, isPreview: true))
        } else {
            completion(HomeEntry(date: Date(), snapshot: snap, doneID: nil, isPreview: false))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<HomeEntry>) -> Void) {
        let snap = WidgetSnapshot.load()
        let now = Date()
        var entries: [HomeEntry] = []
        // Галочка у сценария держится 4 секунды, потом виджет сам её убирает
        if let done = snap?.done, let at = snap?.doneAt, at + 4 > now.timeIntervalSince1970 {
            entries.append(HomeEntry(date: now, snapshot: snap, doneID: done, isPreview: false))
            entries.append(HomeEntry(date: Date(timeIntervalSince1970: at + 4), snapshot: snap, doneID: nil, isPreview: false))
        } else {
            entries.append(HomeEntry(date: now, snapshot: snap, doneID: nil, isPreview: false))
        }
        // Приложение само обновляет виджеты при каждом изменении; это — страховка
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(30 * 60))))
    }
}

// MARK: - Общее оформление

private let accent = Color(red: 0.62, green: 0.42, blue: 1.0)
private let accentDeep = Color(red: 0.42, green: 0.22, blue: 0.86)
private let warmLight = Color(red: 1.0, green: 0.82, blue: 0.45)

private extension Color {
    init?(hex: String?) {
        guard let hex, hex.hasPrefix("#"), hex.count == 7, let v = Int(hex.dropFirst(), radix: 16) else { return nil }
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

private struct WidgetBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .containerBackground(for: .widget) {
                LinearGradient(colors: [Color(red: 0.13, green: 0.10, blue: 0.20), Color(red: 0.05, green: 0.04, blue: 0.08)],
                               startPoint: .top, endPoint: .bottom)
            }
            .widgetURL(URL(string: "alicenotch://open"))
    }
}

private struct WidgetMessage: View {
    let title: String
    let subtitle: String
    let icon: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(accent)
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
            Text(subtitle)
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.55))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Нет данных или нет подключения — общий текст для всех виджетов
@ViewBuilder
private func statusMessage(_ snap: WidgetSnapshot?) -> some View {
    if let snap, !snap.connected {
        WidgetMessage(title: "Подключите Яндекс", subtitle: "в приложении «Алиса в чёлке»", icon: "house.fill")
    } else {
        WidgetMessage(title: "Откройте «Алиса в чёлке»", subtitle: "чтобы виджет получил данные", icon: "house.fill")
    }
}

private struct WidgetHeader: View {
    let title: String
    let icon: String

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
            Text(title)
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(.white.opacity(0.6))
    }
}

/// Плитка виджета. В маленьком виджете — иконка над названием, в среднем и большом — строкой:
/// так плитки гарантированно помещаются по высоте при любом размере.
private struct TileLabel: View {
    let icon: String
    let title: String
    let detail: String?
    /// Подсвеченная плитка (устройство горит / сценарий только что выполнен)
    let lit: Bool
    /// Точка-индикатор справа (цвет света), nil — без точки
    let dot: Color?
    let compact: Bool

    var body: some View {
        Group {
            if compact {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .top, spacing: 0) {
                        iconView(size: 22)
                        Spacer(minLength: 0)
                        dotView
                    }
                    Spacer(minLength: 0)
                    texts(titleSize: 10, detailSize: 8.5)
                }
                .padding(6)
            } else {
                HStack(spacing: 7) {
                    iconView(size: 24)
                    texts(titleSize: 11, detailSize: 9.5)
                    Spacer(minLength: 0)
                    dotView
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: compact ? 11 : 12, style: .continuous)
                .fill(lit
                      ? AnyShapeStyle(LinearGradient(colors: [accent, accentDeep], startPoint: .topLeading, endPoint: .bottomTrailing))
                      : AnyShapeStyle(Color.white.opacity(0.08)))
        )
    }

    private func iconView(size: CGFloat) -> some View {
        ZStack {
            Circle().fill(lit ? Color.white.opacity(0.22) : accent.opacity(0.2))
            Image(systemName: icon)
                .font(.system(size: size * 0.48, weight: .bold))
                .foregroundStyle(lit ? Color.white : accent)
        }
        .frame(width: size, height: size)
    }

    @ViewBuilder
    private var dotView: some View {
        if let dot {
            Circle()
                .fill(dot)
                .frame(width: 7, height: 7)
                .shadow(color: lit ? dot.opacity(0.8) : .clear, radius: 3)
        }
    }

    private func texts(titleSize: CGFloat, detailSize: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: titleSize, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.system(size: detailSize, weight: .medium))
                    .foregroundStyle(.white.opacity(lit ? 0.85 : 0.5))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
    }
}

/// Сетка плиток: колонки и число плиток зависят от размера виджета
private struct TileGrid<Item: Identifiable, Tile: View>: View {
    let items: [Item]
    let columns: Int
    let spacing: CGFloat
    let tile: (Item) -> Tile

    var body: some View {
        let rows = stride(from: 0, to: items.count, by: columns).map { Array(items[$0..<min($0 + columns, items.count)]) }
        VStack(spacing: spacing) {
            ForEach(rows.indices, id: \.self) { r in
                HStack(spacing: spacing) {
                    ForEach(rows[r]) { item in tile(item) }
                    ForEach(0..<(columns - rows[r].count), id: \.self) { _ in
                        Color.clear.frame(maxWidth: .infinity)
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

private func gridShape(_ family: WidgetFamily) -> (capacity: Int, columns: Int) {
    switch family {
    case .systemSmall: return (4, 2)
    case .systemMedium: return (6, 3)
    default: return (12, 2)
    }
}

/// Заголовок + сетка, растянутые ровно на высоту виджета
private struct WidgetGrid<Item: Identifiable, Tile: View>: View {
    let family: WidgetFamily
    let title: String
    let icon: String
    let items: [Item]
    let tile: (Item) -> Tile

    var body: some View {
        let shape = gridShape(family)
        let spacing: CGFloat = family == .systemSmall ? 5 : 6
        VStack(alignment: .leading, spacing: spacing) {
            if family != .systemSmall { WidgetHeader(title: title, icon: icon) }
            TileGrid(items: items, columns: shape.columns, spacing: spacing, tile: tile)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

// MARK: - Виджет «Сценарии»

struct ScenariosWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: HomeEntry

    var body: some View {
        content.modifier(WidgetBackground())
    }

    @ViewBuilder
    private var content: some View {
        let shape = gridShape(family)
        let items = Array((entry.snapshot?.scenarios ?? []).prefix(shape.capacity))
        if entry.snapshot == nil || entry.snapshot?.connected == false {
            statusMessage(entry.snapshot)
        } else if items.isEmpty {
            WidgetMessage(title: "Сценариев нет", subtitle: "создайте их в «Доме с Алисой»", icon: "sparkles")
        } else {
            WidgetGrid(family: family, title: "Сценарии", icon: "sparkles", items: items) { tile($0) }
        }
    }

    private func tile(_ s: WidgetSnapshot.Scenario) -> some View {
        let done = entry.doneID == s.id
        let running = entry.snapshot?.running == s.id
        return Button(intent: RunScenarioIntent(scenarioID: s.id)) {
            TileLabel(icon: done ? "checkmark" : (running ? "hourglass" : s.icon),
                      title: s.name, detail: nil, lit: done, dot: nil,
                      compact: family == .systemSmall)
        }
        .buttonStyle(.plain)
        .disabled(!s.active)
        .opacity(s.active ? 1 : 0.4)
    }
}

// MARK: - Виджет «Устройства»

struct DevicesWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: HomeEntry

    var body: some View {
        content.modifier(WidgetBackground())
    }

    @ViewBuilder
    private var content: some View {
        let shape = gridShape(family)
        let items = Array((entry.snapshot?.devices ?? []).prefix(shape.capacity))
        if entry.snapshot == nil || entry.snapshot?.connected == false {
            statusMessage(entry.snapshot)
        } else if items.isEmpty {
            WidgetMessage(title: "Устройств нет", subtitle: "добавьте их в «Доме с Алисой»", icon: "lightbulb")
        } else {
            WidgetGrid(family: family, title: "Устройства", icon: "square.grid.2x2.fill", items: items) { tile($0) }
        }
    }

    @ViewBuilder
    private func tile(_ d: WidgetSnapshot.Device) -> some View {
        switch d.kind {
        case "toggle":
            Button(intent: SetDevicePowerIntent(deviceID: d.id, on: d.on != true)) { label(d) }
                .buttonStyle(.plain)
        case "press":
            Button(intent: SetDevicePowerIntent(deviceID: d.id, on: true)) { label(d) }
                .buttonStyle(.plain)
        default:
            label(d)   // датчик и замок — только показания
        }
    }

    private func label(_ d: WidgetSnapshot.Device) -> some View {
        let on = d.on == true
        let glow = Color(hex: d.color) ?? warmLight
        let hasDot = d.kind == "toggle" || d.kind == "lock"
        return TileLabel(icon: d.icon, title: d.name, detail: d.detail, lit: on,
                         dot: hasDot ? (on ? glow : Color.white.opacity(0.2)) : nil,
                         compact: family == .systemSmall)
    }
}

// MARK: - Виджет «Квартира»

struct MapWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: HomeEntry

    private var wide: Bool { family == .systemMedium }

    var body: some View {
        content.modifier(WidgetBackground())
    }

    @ViewBuilder
    private var content: some View {
        if entry.isPreview {
            WidgetMessage(title: "3D-карта квартиры", subtitle: "свет на карте — как дома, клик по лампе — вкл/выкл", icon: "house.lodge.fill")
        } else if entry.snapshot == nil || entry.snapshot?.connected == false {
            statusMessage(entry.snapshot)
        } else if let image = WidgetSnapshot.mapImage(wide: wide), let map = entry.snapshot?.map {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .overlay { spots(wide ? map.wide : map.square) }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(family == .systemSmall ? -6 : -4)   // карте можно чуть залезть в поля
        } else {
            WidgetMessage(title: "Карта появится", subtitle: "через пару секунд после запуска приложения", icon: "house.lodge.fill")
        }
    }

    private func spots(_ list: [WidgetSnapshot.Spot]) -> some View {
        GeometryReader { geo in
            ForEach(Array(list.enumerated()), id: \.offset) { _, spot in
                if let d = entry.snapshot?.device(spot.id), d.kind == "toggle" || d.kind == "press" {
                    Button(intent: SetDevicePowerIntent(deviceID: d.id, on: d.kind == "press" ? true : d.on != true)) {
                        marker(d)
                    }
                    .buttonStyle(.plain)
                    .position(x: spot.x * geo.size.width, y: spot.y * geo.size.height)
                }
            }
        }
    }

    private func marker(_ d: WidgetSnapshot.Device) -> some View {
        let on = d.on == true
        let glow = Color(hex: d.color) ?? warmLight
        let size: CGFloat = family == .systemSmall ? 14 : 18
        return ZStack {
            Circle()
                .fill(on ? glow : Color.black.opacity(0.55))
                .overlay(Circle().stroke(Color.white.opacity(on ? 0.9 : 0.5), lineWidth: 1.2))
                .shadow(color: on ? glow : .clear, radius: 5)
            Image(systemName: "power")
                .font(.system(size: size * 0.48, weight: .heavy))
                .foregroundStyle(on ? Color.black.opacity(0.6) : Color.white.opacity(0.85))
        }
        .frame(width: size, height: size)
        .frame(width: size + 10, height: size + 10)   // зона нажатия чуть больше кружка
        .contentShape(Circle())
    }
}

// MARK: - Виджеты

struct ScenariosWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "AliceScenarios", provider: HomeProvider()) { ScenariosWidgetView(entry: $0) }
            .configurationDisplayName("Сценарии")
            .description("Сценарии «Дома с Алисой» — запуск в один клик. Закреплённые в панели — первыми.")
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct DevicesWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "AliceDevices", provider: HomeProvider()) { DevicesWidgetView(entry: $0) }
            .configurationDisplayName("Устройства")
            .description("Свет и техника — вкл/выкл в один клик. Выбрать устройства: правый клик по плитке в панели → «Показывать в виджете».")
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct MapWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "AliceMap", provider: HomeProvider()) { MapWidgetView(entry: $0) }
            .configurationDisplayName("Квартира")
            .description("3D-карта с живым светом. Клик по кружку — вкл/выкл, по карте — открыть панель.")
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

@main
struct AliceWidgetsBundle: WidgetBundle {
    var body: some Widget {
        MapWidget()
        DevicesWidget()
        ScenariosWidget()
    }
}
