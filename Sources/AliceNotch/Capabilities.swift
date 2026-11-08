import AppKit
import SwiftUI

// MARK: - Управляемые параметры устройства

enum ColorValue: Equatable {
    case hsv(h: Double, s: Double, v: Double)
    case rgb(Int)
    case temperature(Double)
    case scene(String)

    /// Цвет для отображения (сцены своего цвета не имеют).
    var displayColor: Color? {
        switch self {
        case .hsv(let h, let s, _):
            return Color(hue: h / 360, saturation: s / 100, brightness: 1)
        case .rgb(let v):
            return Color(red: Double((v >> 16) & 0xFF) / 255,
                         green: Double((v >> 8) & 0xFF) / 255,
                         blue: Double(v & 0xFF) / 255)
        case .temperature(let k):
            return Palette.kelvinColor(k)
        case .scene:
            return nil
        }
    }

    /// Цвет для 3D-сцены (сцены — условный тёплый белый).
    var rgb: (Double, Double, Double) {
        switch self {
        case .hsv(let h, let s, _):
            return Palette.rgb(h: h, s: s / 100, v: 1)
        case .rgb(let v):
            return (Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255)
        case .temperature(let k):
            return Palette.kelvinRGB(k)
        case .scene:
            return Palette.kelvinRGB(2700)
        }
    }

    /// Оттенок 0…360, если цвет задан цветом (а не белым/сценой).
    var hue: Double? {
        switch self {
        case .hsv(let h, _, _):
            return h
        case .rgb(let v):
            let r = Double((v >> 16) & 0xFF) / 255, g = Double((v >> 8) & 0xFF) / 255, b = Double(v & 0xFF) / 255
            return Palette.hsv(r: r, g: g, b: b).h
        default:
            return nil
        }
    }
}

struct RangeControl: Equatable {
    let instance: String
    let unit: String?
    let min: Double?
    let max: Double?
    let step: Double
    let randomAccess: Bool
    var value: Double?

    var title: String { Names.range[instance] ?? instance }
    var icon: String { Names.rangeIcon[instance] ?? "slider.horizontal.3" }

    var isSlider: Bool {
        guard randomAccess, let min, let max else { return false }
        return max > min
    }

    func clamp(_ v: Double) -> Double {
        var x = v
        if step > 0 { x = (x / step).rounded() * step }
        if let min { x = Swift.max(min, x) }
        if let max { x = Swift.min(max, x) }
        return x
    }

    func format(_ v: Double?) -> String {
        guard let v else { return "—" }
        let n = Format.number(v)
        switch unit {
        case "unit.percent": return "\(n)%"
        case "unit.temperature.celsius": return "\(n)°"
        case "unit.temperature.kelvin": return "\(n) K"
        default: return n
        }
    }
}

struct ColorControl: Equatable {
    let model: String?            // "rgb" | "hsv" | nil (только белый/сцены)
    let temperatureRange: ClosedRange<Double>?
    let scenes: [String]
    var current: ColorValue?

    var supportsColor: Bool { model != nil }

    /// Значение для отправки выбранного оттенка с учётом цветовой модели лампы.
    func colorValue(hue: Double, saturation: Double = 100) -> ColorValue {
        if model == "rgb" {
            return .rgb(Palette.rgbInt(h: hue, s: saturation / 100, v: 1))
        }
        return .hsv(h: hue.rounded(), s: saturation.rounded(), v: 100)
    }

    /// Доступные пресеты белого из палитры Яндекса.
    var temperaturePresets: [Double] {
        guard let range = temperatureRange else { return [] }
        let palette: [Double] = [1500, 2700, 3400, 4500, 5600, 6500, 7500, 9000]
        let inRange = palette.filter { range.contains($0) }
        return inRange.isEmpty ? [range.lowerBound, range.upperBound] : inRange
    }
}

struct ModeControl: Equatable {
    let instance: String
    let modes: [String]
    var value: String?

    var title: String { Names.modeInstance[instance] ?? instance }
}

struct ToggleControl: Equatable {
    let instance: String
    var value: Bool

    var title: String { Names.toggle[instance] ?? instance }
    var icon: String { Names.toggleIcon[instance] ?? "switch.2" }
}

enum Control: Identifiable, Equatable {
    case range(RangeControl)
    case color(ColorControl)
    case mode(ModeControl)
    case toggle(ToggleControl)

    var id: String {
        switch self {
        case .range(let r): return "range.\(r.instance)"
        case .color: return "color"
        case .mode(let m): return "mode.\(m.instance)"
        case .toggle(let t): return "toggle.\(t.instance)"
        }
    }

    var sortOrder: Int {
        switch self {
        case .range(let r): return r.instance == "brightness" ? 0 : 2
        case .color: return 1
        case .mode: return 3
        case .toggle: return 4
        }
    }
}

struct SensorReading: Identifiable, Equatable {
    let id: String
    let title: String
    let valueText: String
    let icon: String
    let isAlert: Bool
}

// MARK: - Разбор устройства

enum DeviceParser {
    struct Parsed {
        var isOn: Bool?
        /// Когда облако последний раз получило вкл/выкл (Unix-время)
        var onUpdated: Double?
        var controls: [Control]
        var sensors: [SensorReading]
        /// Состояние вкл/выкл неизвестно (ИК-пульт, «глухие» ворота): только отправляем команды
        var stateless = false
        /// Отдельные команды «включить» и «выключить» (две кнопки пульта)
        var split = false
    }

    static func parse(_ device: Device) -> Parsed {
        var isOn: Bool?
        var onUpdated: Double?
        var stateless = false
        var split = false
        var controls: [Control] = []

        for cap in device.capabilities {
            let p = cap.parameters
            switch cap.type {
            case CapabilityType.onOff:
                isOn = cap.state?.value?.boolValue ?? false
                onUpdated = cap.lastUpdated
                stateless = cap.retrievable == false
                split = p?.split == true

            case CapabilityType.range:
                guard let instance = p?.instance else { continue }
                let percentLike = p?.unit == "unit.percent" || ["brightness", "humidity", "open"].contains(instance)
                let min = p?.range?.min ?? (percentLike ? 0 : nil)
                let max = p?.range?.max ?? (percentLike ? 100 : nil)
                let step = p?.range?.precision ?? 1
                controls.append(.range(RangeControl(
                    instance: instance,
                    unit: p?.unit ?? (percentLike ? "unit.percent" : nil),
                    min: min, max: max,
                    step: step > 0 ? step : 1,
                    randomAccess: p?.randomAccess ?? true,
                    value: cap.state?.value?.doubleValue
                )))

            case CapabilityType.colorSetting:
                var tempRange: ClosedRange<Double>?
                if let t = p?.temperatureK {
                    let lo = t.min ?? 2000, hi = t.max ?? 9000
                    tempRange = lo <= hi ? lo...hi : nil
                }
                let scenes = (p?.colorScene?.scenes ?? []).compactMap(\.id)
                controls.append(.color(ColorControl(
                    model: p?.colorModel,
                    temperatureRange: tempRange,
                    scenes: scenes,
                    current: colorValue(from: cap.state)
                )))

            case CapabilityType.mode:
                guard let instance = p?.instance else { continue }
                let modes = (p?.modes ?? []).compactMap(\.value)
                guard !modes.isEmpty else { continue }
                controls.append(.mode(ModeControl(instance: instance, modes: modes, value: cap.state?.value?.stringValue)))

            case CapabilityType.toggle:
                guard let instance = p?.instance else { continue }
                controls.append(.toggle(ToggleControl(instance: instance, value: cap.state?.value?.boolValue ?? false)))

            default:
                continue
            }
        }

        let sensors = device.properties.compactMap(sensor(from:))
        controls.sort { $0.sortOrder < $1.sortOrder }
        return Parsed(isOn: isOn, onUpdated: onUpdated, controls: controls, sensors: sensors,
                      stateless: stateless, split: split)
    }

    private static func colorValue(from state: CapabilityState?) -> ColorValue? {
        guard let state, let value = state.value else { return nil }
        switch state.instance {
        case "hsv":
            guard let h = value["h"]?.doubleValue, let s = value["s"]?.doubleValue else { return nil }
            return .hsv(h: h, s: s, v: value["v"]?.doubleValue ?? 100)
        case "rgb":
            return value.doubleValue.map { .rgb(Int($0)) }
        case "temperature_k":
            return value.doubleValue.map { .temperature($0) }
        case "scene":
            return value.stringValue.map { .scene($0) }
        default:
            return nil
        }
    }

    private static func sensor(from prop: Capability) -> SensorReading? {
        guard let instance = prop.parameters?.instance ?? prop.state?.instance else { return nil }
        let title = Names.sensor[instance] ?? instance
        let icon = Names.sensorIcon(instance)

        if prop.type == CapabilityType.float {
            guard let v = prop.state?.value?.doubleValue else { return nil }
            return SensorReading(id: "float.\(instance)", title: title,
                                 valueText: Format.sensor(v, unit: prop.parameters?.unit),
                                 icon: icon,
                                 isAlert: instance == "battery_level" && v <= 15)
        }
        if prop.type == CapabilityType.event {
            guard let v = prop.state?.value?.stringValue else { return nil }
            let alert = ["detected", "high", "leak", "empty", "low", "fall"].contains(v)
                && !(instance == "motion")   // движение — не тревога
            return SensorReading(id: "event.\(instance)", title: title,
                                 valueText: Names.event(instance, v),
                                 icon: icon, isAlert: alert)
        }
        return nil
    }
}

// MARK: - Форматирование

enum Format {
    private static let formatter: NumberFormatter = {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.minimumFractionDigits = 0
        f.maximumFractionDigits = 1
        return f
    }()

    static func number(_ v: Double) -> String {
        formatter.string(from: NSNumber(value: v)) ?? "\(v)"
    }

    static func sensor(_ v: Double, unit: String?) -> String {
        let n = number(v)
        switch unit {
        case "unit.percent": return "\(n)%"
        case "unit.temperature.celsius": return "\(n)°"
        case "unit.temperature.kelvin": return "\(n) K"
        case "unit.ppm": return "\(n) ppm"
        case "unit.density.mcg_m3": return "\(n) мкг/м³"
        case "unit.illumination.lux": return "\(n) лк"
        case "unit.watt": return "\(n) Вт"
        case "unit.volt": return "\(n) В"
        case "unit.ampere": return "\(n) А"
        case "unit.kilowatt_hour": return "\(n) кВт·ч"
        case "unit.cubic_meter": return "\(n) м³"
        case "unit.gigacalorie": return "\(n) Гкал"
        case "unit.pressure.mmhg": return "\(n) мм рт. ст."
        case "unit.pressure.atm": return "\(n) атм"
        case "unit.pressure.pascal": return "\(n) Па"
        case "unit.pressure.bar": return "\(n) бар"
        default: return n
        }
    }
}

// MARK: - Цвета

enum Palette {
    /// Пресеты цветов: оттенок и насыщенность.
    static let colorPresets: [(h: Double, s: Double)] = [
        (0, 100), (25, 100), (50, 100), (110, 90), (170, 90),
        (205, 100), (235, 100), (275, 90), (315, 80), (30, 45),
    ]

    static func kelvinColor(_ kelvin: Double) -> Color {
        let (r, g, b) = kelvinRGB(kelvin)
        return Color(red: r, green: g, blue: b)
    }

    /// Приближённый цвет белого света по температуре (алгоритм Таннера Хелланда), 0…1.
    static func kelvinRGB(_ kelvin: Double) -> (Double, Double, Double) {
        let t = kelvin / 100
        var r: Double, g: Double, b: Double
        if t <= 66 {
            r = 255
            g = 99.4708025861 * log(t) - 161.1195681661
        } else {
            r = 329.698727446 * pow(t - 60, -0.1332047592)
            g = 288.1221695283 * pow(t - 60, -0.0755148492)
        }
        if t >= 66 { b = 255 }
        else if t <= 19 { b = 0 }
        else { b = 138.5177312231 * log(t - 10) - 305.0447927307 }
        func c(_ x: Double) -> Double { Swift.min(255, Swift.max(0, x)) / 255 }
        return (c(r), c(g), c(b))
    }

    static func rgbInt(h: Double, s: Double, v: Double) -> Int {
        let (r, g, b) = rgb(h: h, s: s, v: v)
        return (Int((r * 255).rounded()) << 16) | (Int((g * 255).rounded()) << 8) | Int((b * 255).rounded())
    }

    /// h: 0…360, s/v: 0…1 → r, g, b: 0…1
    static func rgb(h: Double, s: Double, v: Double) -> (Double, Double, Double) {
        let hh = (h.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 60
        let i = Int(hh)
        let f = hh - Double(i)
        let p = v * (1 - s), q = v * (1 - s * f), t = v * (1 - s * (1 - f))
        switch i {
        case 0: return (v, t, p)
        case 1: return (q, v, p)
        case 2: return (p, v, t)
        case 3: return (p, q, v)
        case 4: return (t, p, v)
        default: return (v, p, q)
        }
    }

    /// r, g, b: 0…1 → h: 0…360, s/v: 0…100
    static func hsv(r: Double, g: Double, b: Double) -> (h: Double, s: Double, v: Double) {
        let mx = Swift.max(r, g, b), mn = Swift.min(r, g, b), d = mx - mn
        var h = 0.0
        if d > 0 {
            if mx == r { h = 60 * ((g - b) / d).truncatingRemainder(dividingBy: 6) }
            else if mx == g { h = 60 * ((b - r) / d + 2) }
            else { h = 60 * ((r - g) / d + 4) }
        }
        if h < 0 { h += 360 }
        return (h, mx == 0 ? 0 : d / mx * 100, mx * 100)
    }
}

// MARK: - Русские названия

enum Names {
    static let range: [String: String] = [
        "brightness": "Яркость", "temperature": "Температура", "humidity": "Влажность",
        "open": "Открытие", "volume": "Громкость", "channel": "Канал",
    ]
    static let rangeIcon: [String: String] = [
        "brightness": "sun.max.fill", "temperature": "thermometer.medium", "humidity": "drop.fill",
        "open": "arrow.left.and.right", "volume": "speaker.wave.2.fill", "channel": "tv",
    ]
    static let toggle: [String: String] = [
        "backlight": "Подсветка", "controls_locked": "Блокировка кнопок", "ionization": "Ионизация",
        "keep_warm": "Поддержание тепла", "mute": "Без звука", "oscillation": "Поворот",
        "pause": "Пауза",
    ]
    static let toggleIcon: [String: String] = [
        "backlight": "lightbulb.fill", "controls_locked": "lock.fill", "ionization": "sparkles",
        "keep_warm": "flame.fill", "mute": "speaker.slash.fill", "oscillation": "arrow.left.and.right",
        "pause": "pause.fill",
    ]
    static let modeInstance: [String: String] = [
        "thermostat": "Режим", "fan_speed": "Скорость вентилятора", "swing": "Направление воздуха",
        "work_speed": "Скорость работы", "program": "Программа", "heat": "Нагрев",
        "input_source": "Источник сигнала", "cleanup_mode": "Режим уборки", "coffee_mode": "Кофе",
        "tea_mode": "Чай", "dishwashing": "Мойка", "ventilation_mode": "Вентиляция",
    ]
    static let mode: [String: String] = [
        "wet_cleaning": "Влажная", "dry_cleaning": "Сухая", "mixed_cleaning": "Смешанная",
        "auto": "Авто", "eco": "Эко", "smart": "Умный", "turbo": "Турбо",
        "cool": "Охлаждение", "dry": "Осушение", "fan_only": "Вентиляция", "heat": "Обогрев",
        "preheat": "Подогрев", "high": "Высокая", "low": "Низкая", "medium": "Средняя",
        "max": "Макс.", "min": "Мин.", "fast": "Быстрый", "slow": "Медленный",
        "express": "Экспресс", "normal": "Нормальный", "quiet": "Тихий",
        "horizontal": "Горизонтально", "stationary": "Неподвижно", "vertical": "Вертикально",
        "supply_air": "Приток", "extraction_air": "Вытяжка",
        "one": "1", "two": "2", "three": "3", "four": "4", "five": "5",
        "six": "6", "seven": "7", "eight": "8", "nine": "9", "ten": "10",
        "americano": "Американо", "cappuccino": "Капучино", "double_espresso": "Двойной эспрессо",
        "espresso": "Эспрессо", "latte": "Латте",
        "black_tea": "Чёрный", "flower_tea": "Цветочный", "green_tea": "Зелёный", "herbal_tea": "Травяной",
        "oolong_tea": "Улун", "puerh_tea": "Пуэр", "red_tea": "Красный", "white_tea": "Белый",
        "glass": "Стекло", "intensive": "Интенсивный", "pre_rinse": "Ополаскивание",
        "aspic": "Холодец", "baby_food": "Детское питание", "baking": "Выпечка", "bread": "Хлеб",
        "boiling": "Варка", "cereals": "Крупы", "cheesecake": "Чизкейк", "deep_fryer": "Фритюр",
        "dessert": "Десерты", "fowl": "Дичь", "frying": "Жарка", "macaroni": "Макароны",
        "milk_porridge": "Молочная каша", "multicooker": "Мультиповар", "pasta": "Паста",
        "pilaf": "Плов", "pizza": "Пицца", "sauce": "Соус", "slow_cook": "Томление",
        "soup": "Суп", "steam": "Пар", "stewing": "Тушение", "vacuum": "Вакуум", "yogurt": "Йогурт",
    ]
    static let scene: [String: String] = [
        "alarm": "Тревога", "alice": "Алиса", "candle": "Свеча", "dinner": "Ужин",
        "fantasy": "Фантазия", "garland": "Гирлянда", "jungle": "Джунгли", "movie": "Кино",
        "neon": "Неон", "night": "Ночь", "ocean": "Океан", "party": "Вечеринка",
        "reading": "Чтение", "rest": "Отдых", "romance": "Романтика", "siren": "Сирена",
    ]
    static let sensor: [String: String] = [
        "temperature": "Температура", "humidity": "Влажность", "battery_level": "Батарея",
        "co2_level": "CO₂", "pm1_density": "PM1", "pm2.5_density": "PM2.5", "pm10_density": "PM10",
        "tvoc": "Летучие в-ва", "illumination": "Освещённость", "pressure": "Давление",
        "power": "Мощность", "voltage": "Напряжение", "amperage": "Ток",
        "electricity_meter": "Электроэнергия", "gas_meter": "Газ", "heat_meter": "Тепло",
        "water_meter": "Вода", "meter": "Счётчик", "water_level": "Уровень воды", "food_level": "Корм",
        "open": "Открытие", "motion": "Движение", "smoke": "Дым", "gas": "Газ",
        "water_leak": "Протечка", "button": "Кнопка", "vibration": "Вибрация",
    ]

    static func sensorIcon(_ instance: String) -> String {
        let candidates: [String]
        switch instance {
        case "temperature": candidates = ["thermometer.medium", "thermometer"]
        case "humidity": candidates = ["humidity.fill", "drop.fill"]
        case "battery_level": candidates = ["battery.75percent", "battery.75"]
        case "co2_level": candidates = ["carbon.dioxide.cloud.fill", "cloud.fill"]
        case "pm1_density", "pm2.5_density", "pm10_density", "tvoc": candidates = ["aqi.medium", "aqi.low", "wind"]
        case "illumination": candidates = ["sun.max.fill"]
        case "pressure": candidates = ["gauge.with.dots.needle.33percent", "gauge"]
        case "power", "voltage", "amperage", "electricity_meter": candidates = ["bolt.fill"]
        case "gas_meter", "gas": candidates = ["flame.fill"]
        case "heat_meter": candidates = ["heat.waves", "flame"]
        case "water_meter", "water_level": candidates = ["drop.fill"]
        case "food_level": candidates = ["pawprint.fill"]
        case "open": candidates = ["door.left.hand.open", "rectangle.portrait.and.arrow.right"]
        case "motion": candidates = ["figure.walk.motion", "figure.walk"]
        case "smoke": candidates = ["smoke.fill", "cloud.fill"]
        case "water_leak": candidates = ["drop.triangle.fill", "drop.fill"]
        case "button": candidates = ["button.programmable", "hand.tap.fill", "circle.fill"]
        case "vibration": candidates = ["waveform.path", "waveform"]
        default: candidates = ["sensor.fill", "dot.radiowaves.left.and.right"]
        }
        return candidates.first { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil } ?? "circle.fill"
    }

    static func event(_ instance: String, _ value: String) -> String {
        switch (instance, value) {
        case ("open", "opened"): return "Открыто"
        case ("open", "closed"): return "Закрыто"
        case ("motion", "detected"): return "Есть движение"
        case ("motion", "not_detected"): return "Нет движения"
        case ("smoke", "detected"), ("gas", "detected"): return "Обнаружен!"
        case ("smoke", "high"), ("gas", "high"): return "Высокий уровень!"
        case ("smoke", "not_detected"), ("gas", "not_detected"): return "Норма"
        case ("water_leak", "leak"): return "Протечка!"
        case ("water_leak", "dry"): return "Сухо"
        case (_, "empty"): return "Пусто"
        case (_, "low"): return "Низкий"
        case (_, "normal"): return "Норма"
        case ("button", "click"): return "Нажатие"
        case ("button", "double_click"): return "Двойное нажатие"
        case ("button", "long_press"): return "Долгое нажатие"
        case ("vibration", "tilt"): return "Наклон"
        case ("vibration", "fall"): return "Падение"
        case ("vibration", "vibration"): return "Вибрация"
        default: return value
        }
    }
}
