import AppKit
import SwiftUI

// Фасты — свои сценарии внутри приложения: название, иконка и шаги, которые выполняются по порядку.
// В отличие от сценариев «Дома с Алисой», живут только на этом Mac
// (~/Library/Application Support/AliceNotch/fasts.json) и выполняются самим приложением.

// MARK: - Модель

struct Fast: Codable, Identifiable, Equatable {
    var id: String = UUID().uuidString
    var name: String
    var icon: String
    var steps: [FastStep]

    /// Под этим id фаст виден в списке сценариев, быстром доступе, меню и виджете
    var scenarioID: String { Self.scenarioPrefix + id }
    static let scenarioPrefix = "fast:"

    static func blank() -> Fast {
        Fast(name: "", icon: "bolt.fill", steps: [])
    }
}

/// Блок фаста: устройство и все настройки, которые для него нужно выставить (или пауза).
struct FastStep: Codable, Identifiable, Equatable {
    var id: String = UUID().uuidString
    /// id плитки устройства (для объединённых — id группы); пусто у паузы
    var deviceID: String
    /// Имя и комната на момент создания — чтобы блок читался, даже если устройство пропало
    var deviceName: String
    var roomName: String?
    /// Настройки устройства: не больше одной каждого вида (питание, яркость, цвет, режим…)
    var actions: [FastAction]

    init(deviceID: String, deviceName: String, roomName: String?, actions: [FastAction]) {
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.roomName = roomName
        self.actions = actions
    }

    private enum CodingKeys: String, CodingKey {
        case id, deviceID, deviceName, roomName, actions
        case action   // так шаг хранился в первой версии: одно действие на шаг
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        deviceID = try c.decode(String.self, forKey: .deviceID)
        deviceName = try c.decode(String.self, forKey: .deviceName)
        roomName = try c.decodeIfPresent(String.self, forKey: .roomName)
        if let list = try c.decodeIfPresent([FastAction].self, forKey: .actions) {
            actions = list
        } else if let single = try c.decodeIfPresent(FastAction.self, forKey: .action) {
            actions = [single]
        } else {
            actions = []
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(deviceID, forKey: .deviceID)
        try c.encode(deviceName, forKey: .deviceName)
        try c.encodeIfPresent(roomName, forKey: .roomName)
        try c.encode(actions, forKey: .actions)
    }

    var pauseSeconds: Double? {
        for action in actions {
            if case .pause(let seconds) = action { return seconds }
        }
        return nil
    }

    var isPause: Bool { pauseSeconds != nil }

    /// Настройка этого вида, если она включена в блок
    func action(family: String) -> FastAction? {
        actions.first { $0.family == family }
    }

    /// Включить настройку в блок или заменить её значение
    mutating func set(_ action: FastAction) {
        if let i = actions.firstIndex(where: { $0.family == action.family }) {
            actions[i] = action
        } else {
            actions.append(action)
        }
    }

    mutating func remove(family: String) {
        actions.removeAll { $0.family == family }
    }

    /// Порядок выполнения внутри блока: сначала включить, потом яркость, цвет и остальное; выключение — последним
    var ordered: [FastAction] {
        actions.enumerated()
            .sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }
            .map { $0.element }
    }

    static func pause(_ seconds: Double = 2) -> FastStep {
        FastStep(deviceID: "", deviceName: "Пауза", roomName: nil, actions: [.pause(seconds: seconds)])
    }
}

enum FastAction: Codable, Equatable {
    case power(on: Bool)
    case range(instance: String, value: Double)
    /// Белый свет: цветовая температура в кельвинах
    case white(kelvin: Double)
    /// Цветной свет: оттенок 0…360
    case color(hue: Double)
    case scene(id: String)
    case mode(instance: String, value: String)
    case toggle(instance: String, on: Bool)
    case pause(seconds: Double)

    /// Вид действия — по нему строится выпадающий список в редакторе
    var kindKey: String {
        switch self {
        case .power(let on): return on ? "power.on" : "power.off"
        case .range(let instance, _): return "range.\(instance)"
        case .white, .color, .scene: return "color"
        case .mode(let instance, _): return "mode.\(instance)"
        case .toggle(let instance, _): return "toggle.\(instance)"
        case .pause: return "pause"
        }
    }

    /// Вид настройки: в блоке устройства каждая встречается не больше раза (вкл и выкл — один вид)
    var family: String {
        if case .power = self { return "power" }
        return kindKey
    }

    /// Очерёдность внутри блока устройства
    var rank: Int {
        switch self {
        case .pause: return 0
        case .power(let on): return on ? 0 : 9
        case .range(let instance, _): return instance == "brightness" ? 1 : 3
        case .white, .color, .scene: return 2
        case .mode: return 4
        case .toggle: return 5
        }
    }
}

// MARK: - Хранение

enum FastStore {
    static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("AliceNotch", isDirectory: true)
        return base.appendingPathComponent("fasts.json")
    }

    static func load() -> [Fast] {
        guard let data = try? Data(contentsOf: fileURL),
              let fasts = try? JSONDecoder().decode([Fast].self, from: data) else { return [] }
        return fasts
    }

    static func save(_ fasts: [Fast]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(fasts) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}

// MARK: - Что можно сделать с устройством

/// Вариант действия для устройства в редакторе фаста
struct FastOption: Identifiable {
    /// Совпадает с FastAction.kindKey
    let id: String
    let title: String
    /// Действие со значением по умолчанию
    let action: FastAction
}

enum FastCatalog {
    /// Иконки на выбор
    static let icons: [String] = [
        "bolt.fill", "film.fill", "popcorn.fill", "tv.fill", "moon.fill", "moon.stars.fill", "bed.double.fill",
        "sunrise.fill", "sun.max.fill", "house.fill", "figure.walk", "figure.run", "lock.fill",
        "flame.fill", "sparkles", "lightbulb.fill", "power", "music.note", "party.popper.fill",
        "sofa.fill", "fork.knife", "cup.and.saucer.fill", "book.fill", "gamecontroller.fill", "laptopcomputer",
        "heart.fill", "star.fill", "leaf.fill", "drop.fill", "wind", "snowflake", "shower.fill",
        "airplane", "wand.and.stars",
    ].filter { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil }

    /// Пресеты цвета: оттенок и название
    static let hues: [(hue: Double, name: String)] = [
        (0, "Красный"), (25, "Оранжевый"), (50, "Жёлтый"), (110, "Зелёный"), (170, "Бирюзовый"),
        (205, "Голубой"), (235, "Синий"), (275, "Фиолетовый"), (315, "Розовый"),
    ]

    static func whiteName(_ kelvin: Double) -> String {
        switch kelvin {
        case ..<2100: return "Свеча"
        case ..<3050: return "Тёплый белый"
        case ..<3950: return "Мягкий белый"
        case ..<5050: return "Белый"
        case ..<6050: return "Дневной белый"
        case ..<7000: return "Холодный белый"
        default: return "Ледяной белый"
        }
    }

    static func hueName(_ hue: Double) -> String {
        let nearest = hues.min { a, b in
            hueDistance(a.hue, hue) < hueDistance(b.hue, hue)
        }
        return nearest?.name ?? "Цвет"
    }

    private static func hueDistance(_ a: Double, _ b: Double) -> Double {
        let d = abs(a - b).truncatingRemainder(dividingBy: 360)
        return min(d, 360 - d)
    }

    /// Подходит ли устройство для фастов: замки не открываем, датчикам нечего приказать
    static func isUsable(_ device: HomeStore.DeviceItem) -> Bool {
        !device.isLock && !options(for: device).isEmpty
    }

    /// Все действия, которые умеет устройство
    static func options(for device: HomeStore.DeviceItem) -> [FastOption] {
        var out: [FastOption] = []
        if device.isOn != nil {
            let words = device.actionWords
            if device.stateless && !device.split {
                out.append(FastOption(id: "power.on", title: "Нажать", action: .power(on: true)))
            } else {
                out.append(FastOption(id: "power.on", title: words.on, action: .power(on: true)))
                out.append(FastOption(id: "power.off", title: words.off, action: .power(on: false)))
            }
        }
        for control in device.controls {
            switch control {
            case .range(let r):
                // Только регуляторы с точным значением (не «громче/тише»)
                guard r.isSlider, let lo = r.min, let hi = r.max else { continue }
                let start = r.clamp(r.value ?? (lo + hi) / 2)
                out.append(FastOption(id: "range.\(r.instance)", title: r.title,
                                      action: .range(instance: r.instance, value: start)))
            case .color(let c):
                guard let start = defaultColor(c) else { continue }
                out.append(FastOption(id: "color", title: "Цвет", action: start))
            case .mode(let m):
                guard let first = m.value ?? m.modes.first, !m.modes.isEmpty else { continue }
                out.append(FastOption(id: "mode.\(m.instance)", title: m.title,
                                      action: .mode(instance: m.instance, value: first)))
            case .toggle(let t):
                out.append(FastOption(id: "toggle.\(t.instance)", title: t.title,
                                      action: .toggle(instance: t.instance, on: true)))
            }
        }
        return out
    }

    /// Цвет по умолчанию: тёплый белый, если лампа умеет белый; иначе оранжевый или первая сцена
    private static func defaultColor(_ c: ColorControl) -> FastAction? {
        let whites = c.temperaturePresets
        if let warm = whites.min(by: { abs($0 - 2700) < abs($1 - 2700) }) {
            return .white(kelvin: warm)
        }
        if c.supportsColor { return .color(hue: 25) }
        if let scene = c.scenes.first { return .scene(id: scene) }
        return nil
    }

    /// Настройки устройства, кроме питания: яркость, цвет, режимы, переключатели
    static func settings(for device: HomeStore.DeviceItem) -> [FastOption] {
        options(for: device).filter { $0.action.family != "power" }
    }

    /// Новый блок для устройства: по умолчанию «включить», остальные настройки отмечаются в блоке
    static func newStep(for device: HomeStore.DeviceItem) -> FastStep? {
        guard let first = options(for: device).first else { return nil }
        return FastStep(deviceID: device.id, deviceName: device.name, roomName: device.roomName, actions: [first.action])
    }

    /// Регулятор устройства для действия «диапазон»
    static func rangeControl(_ device: HomeStore.DeviceItem?, _ instance: String) -> RangeControl? {
        for control in device?.controls ?? [] {
            if case .range(let r) = control, r.instance == instance { return r }
        }
        return nil
    }

    static func modeControl(_ device: HomeStore.DeviceItem?, _ instance: String) -> ModeControl? {
        for control in device?.controls ?? [] {
            if case .mode(let m) = control, m.instance == instance { return m }
        }
        return nil
    }

    /// Что делает блок целиком: «включить, яркость 30%, цвет: тёплый белый»
    static func summary(_ step: FastStep, device: HomeStore.DeviceItem?) -> String {
        let parts = step.ordered.map { describe($0, device: device).lowercased() }
        return parts.isEmpty ? "ничего не меняет" : parts.joined(separator: ", ")
    }

    /// Одна настройка — коротко, для списка и сообщений об ошибке: «Яркость 30%», «Цвет: тёплый белый»
    static func describe(_ action: FastAction, device: HomeStore.DeviceItem?) -> String {
        switch action {
        case .power(let on):
            if let device {
                if device.stateless && !device.split { return "Нажать" }
                return on ? device.actionWords.on : device.actionWords.off
            }
            return on ? "Включить" : "Выключить"
        case .range(let instance, let value):
            let title = Names.range[instance] ?? instance
            if let r = rangeControl(device, instance) { return "\(title) \(r.format(value))" }
            return "\(title) \(Format.number(value))"
        case .white(let kelvin):
            return "Цвет: \(whiteName(kelvin).lowercased())"
        case .color(let hue):
            return "Цвет: \(hueName(hue).lowercased())"
        case .scene(let id):
            return "Сцена «\(Names.scene[id] ?? id)»"
        case .mode(let instance, let value):
            return "\(Names.modeInstance[instance] ?? instance): \((Names.mode[value] ?? value).lowercased())"
        case .toggle(let instance, let on):
            return "\(Names.toggle[instance] ?? instance): \(on ? "вкл" : "выкл")"
        case .pause(let seconds):
            if seconds >= 3600, seconds.truncatingRemainder(dividingBy: 3600) == 0 { return "Пауза \(Format.number(seconds / 3600)) ч" }
            if seconds >= 60, seconds.truncatingRemainder(dividingBy: 60) == 0 { return "Пауза \(Format.number(seconds / 60)) мин" }
            return "Пауза \(Format.number(seconds)) с"
        }
    }

    /// Строка для карточки фаста: «Бра: включить → Люстра: выключить → …»
    @MainActor
    static func outline(_ fast: Fast, store: HomeStore) -> String {
        fast.steps.map { step in
            let text = summary(step, device: store.device(step.deviceID))
            return step.isPause ? text : "\(step.deviceName): \(text)"
        }
        .joined(separator: " → ")
    }

    static func stepsWord(_ count: Int) -> String {
        let n10 = count % 10, n100 = count % 100
        if n10 == 1 && n100 != 11 { return "\(count) шаг" }
        if (2...4).contains(n10) && !(12...14).contains(n100) { return "\(count) шага" }
        return "\(count) шагов"
    }
}
