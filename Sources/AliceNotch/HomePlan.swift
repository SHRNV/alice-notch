import Foundation

/// План квартиры для 3D-карты. Координаты в метрах: x — вправо, z — вниз по плану,
/// начало — внешний верхний левый угол квартиры. Прямоугольники — [x0, z0, x1, z1].
struct HomePlan: Codable {
    var version: Int
    var wallHeight: Double
    var rooms: [Room]
    var walls: [Wall]
    var openings: [Opening]
    var furniture: [Furniture]
    var devices: [Device]
    /// Объединённые устройства: выключатель + лампы, которые он питает, — одна плитка
    var groups: [Group]?

    struct Group: Codable {
        struct Member: Codable {
            var name: String
            var index: Int?
        }
        var room: String
        /// Как показывать объединённое устройство
        var name: String
        /// Выключатель/реле, которое подаёт питание
        var power: String?
        /// Лампы, через которые задаются цвет и яркость
        var members: [Member]
    }

    struct Room: Codable {
        /// Как комната называется в «Доме с Алисой»
        var name: String
        /// "wood" | "tile"
        var floor: String
        var rects: [[Double]]
    }

    struct Wall: Codable {
        var from: [Double]
        var to: [Double]
        var thickness: Double
        var exterior: Bool?
    }

    struct Opening: Codable {
        /// "door" | "window" | "balcony"
        var type: String
        var from: [Double]
        var to: [Double]
        var sill: Double?
        var head: Double?
    }

    struct Furniture: Codable {
        var type: String
        var rect: [Double]
        var height: Double?
        var elevation: Double?
        /// Куда смотрит «лицо» предмета: "+x" | "-x" | "+z" | "-z" (для устройств ещё "down" — на потолке)
        var facing: String?
        var color: String?
    }

    struct Device: Codable {
        /// Комната и имя устройства как в «Доме с Алисой»
        var room: String
        var name: String
        /// Если в комнате несколько устройств с одинаковым именем — какое по счёту (с 0)
        var index: Int?
        /// spots | ceiling | pendant | sconce | strip | track | mirror | humidifier | curtains | fan
        var kind: String
        var pos: [Double]
        var to: [Double]?
        /// Точки для группы точечных светильников
        var points: [[Double]]?
        /// Ломаные для лент и треков (несколько — несколько отдельных линий)
        var paths: [[[Double]]]?
        var height: Double?
        var facing: String?
        /// Для зеркала: радиус и полукруг — с какой стороны дуга ("left" | "right" | "up")
        var radius: Double?
        var half: String?
        /// Имя устройства в той же комнате, которое подаёт питание (лента горит, только если оба включены)
        var power: String?
    }
}

// MARK: - Хранение

enum PlanStore {
    static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("AliceNotch", isDirectory: true)
        return base.appendingPathComponent("plan.json")
    }

    /// Загружен ли свой план (иначе показывается демо-квартира)
    static var hasCustomPlan: Bool { FileManager.default.fileExists(atPath: fileURL.path) }

    /// Свой план из Application Support, иначе встроенная демо-квартира.
    static func load() -> HomePlan? {
        if let data = try? Data(contentsOf: fileURL), let plan = try? JSONDecoder().decode(HomePlan.self, from: data) {
            return plan
        }
        return try? JSONDecoder().decode(HomePlan.self, from: Data(DemoPlan.json.utf8))
    }

    /// Проверяет файл плана и ставит его вместо текущего.
    static func install(from url: URL) throws {
        let data = try Data(contentsOf: url)
        do {
            _ = try JSONDecoder().decode(HomePlan.self, from: data)
        } catch {
            throw APIError.actionFailed("Это не файл плана «Алисы в чёлке»: \(error.localizedDescription)")
        }
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
    }

    /// Убрать свой план и вернуться к демо-квартире.
    static func resetToDemo() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}

// MARK: - Демо-квартира (пока пользователь не загрузил свой план)

enum DemoPlan {
    static let json = #"""
    {
      "version": 1,
      "wallHeight": 2.6,
      "rooms": [
        { "name": "Гостиная", "floor": "wood", "rects": [[0.3, 0.3, 4.8, 5.3]] },
        { "name": "Спальня",  "floor": "wood", "rects": [[4.9, 0.3, 7.7, 3.0]] },
        { "name": "Прихожая", "floor": "wood", "rects": [[4.9, 3.1, 6.1, 5.3]] },
        { "name": "Ванная",   "floor": "tile", "rects": [[6.2, 3.1, 7.7, 5.3]] }
      ],
      "walls": [
        { "from": [0.15, 0.0], "to": [0.15, 5.6], "thickness": 0.3, "exterior": true },
        { "from": [0.0, 0.15], "to": [8.0, 0.15], "thickness": 0.3, "exterior": true },
        { "from": [7.85, 0.0], "to": [7.85, 5.6], "thickness": 0.3, "exterior": true },
        { "from": [0.0, 5.45], "to": [8.0, 5.45], "thickness": 0.3, "exterior": true },
        { "from": [4.85, 0.3], "to": [4.85, 5.3], "thickness": 0.1 },
        { "from": [4.85, 3.05], "to": [7.7, 3.05], "thickness": 0.1 },
        { "from": [6.15, 3.05], "to": [6.15, 5.3], "thickness": 0.1 }
      ],
      "openings": [
        { "type": "door",   "from": [5.1, 5.45],  "to": [6.0, 5.45],  "head": 2.1 },
        { "type": "door",   "from": [4.85, 4.4],  "to": [4.85, 5.2],  "head": 2.1 },
        { "type": "door",   "from": [5.1, 3.05],  "to": [5.9, 3.05],  "head": 2.1 },
        { "type": "door",   "from": [6.15, 3.6],  "to": [6.15, 4.3],  "head": 2.1 },
        { "type": "window", "from": [3.3, 0.15],  "to": [4.6, 0.15],  "sill": 0.6, "head": 2.3 },
        { "type": "window", "from": [5.6, 0.15],  "to": [7.2, 0.15],  "sill": 0.8, "head": 2.3 }
      ],
      "furniture": [
        { "type": "kitchen",  "rect": [0.3, 0.3, 2.6, 0.9], "height": 0.9, "facing": "+z" },
        { "type": "upper",    "rect": [0.3, 0.3, 2.6, 0.65], "height": 0.75, "elevation": 1.55, "facing": "+z" },
        { "type": "fridge",   "rect": [2.6, 0.3, 3.2, 0.9], "height": 2.2, "facing": "+z" },
        { "type": "table",    "rect": [2.4, 1.3, 3.4, 1.9], "height": 0.75 },
        { "type": "chair",    "rect": [2.65, 1.95, 3.15, 2.35], "facing": "-z" },
        { "type": "chair",    "rect": [3.45, 1.35, 3.85, 1.85], "facing": "-x" },
        { "type": "sofa",     "rect": [0.4, 2.2, 1.35, 4.6], "facing": "+x" },
        { "type": "rug",      "rect": [1.6, 2.2, 3.7, 4.6], "color": "#5d5753" },
        { "type": "coffee",   "rect": [2.35, 3.1, 2.95, 3.7], "height": 0.4 },
        { "type": "sideboard","rect": [4.3, 2.0, 4.8, 4.0], "height": 0.55, "facing": "-x" },
        { "type": "tv",       "rect": [4.76, 2.3, 4.8, 3.7], "height": 0.8, "elevation": 1.0, "facing": "-x" },
        { "type": "plant",    "rect": [0.4, 4.75, 0.85, 5.2] },
        { "type": "bed",      "rect": [5.6, 0.35, 7.2, 2.4], "facing": "+z" },
        { "type": "plant",    "rect": [7.25, 2.5, 7.65, 2.9] },
        { "type": "wardrobe", "rect": [4.9, 3.15, 5.5, 4.3], "height": 2.3, "facing": "+x" },
        { "type": "bath",     "rect": [6.25, 4.6, 7.65, 5.3], "height": 0.55 },
        { "type": "toilet",   "rect": [7.15, 3.2, 7.7, 3.6], "facing": "-x" },
        { "type": "washbasin","rect": [6.25, 3.15, 6.7, 3.55], "height": 0.85, "facing": "+z" }
      ],
      "devices": [
        { "room": "Гостиная", "name": "Люстра",     "kind": "pendant",  "pos": [2.65, 3.4] },
        { "room": "Гостиная", "name": "Лента",      "kind": "strip",    "pos": [4.77, 3.0], "paths": [[[4.77, 2.3], [4.77, 3.7]]], "height": 1.4, "facing": "-x" },
        { "room": "Гостиная", "name": "Подсветка",  "kind": "strip",    "pos": [1.45, 0.34], "paths": [[[0.35, 0.34], [2.55, 0.34]]], "height": 1.5, "facing": "+z" },
        { "room": "Гостиная", "name": "Шторы",      "kind": "curtains", "pos": [3.3, 0.36], "to": [4.6, 0.36] },
        { "room": "Спальня",  "name": "Свет",       "kind": "spots",    "pos": [6.3, 1.6], "points": [[5.6, 1.0], [7.0, 1.0], [5.6, 2.3], [7.0, 2.3]] },
        { "room": "Спальня",  "name": "Ночник",     "kind": "sconce",   "pos": [5.4, 0.32], "height": 0.95, "facing": "+z" },
        { "room": "Спальня",  "name": "Увлажнитель","kind": "humidifier","pos": [7.35, 0.65] },
        { "room": "Прихожая", "name": "Свет",       "kind": "spots",    "pos": [5.5, 4.2], "points": [[5.5, 3.6], [5.5, 4.8]] },
        { "room": "Прихожая", "name": "Зеркало",    "kind": "mirror",   "pos": [6.09, 4.75], "height": 1.3, "facing": "-x", "radius": 0.4 },
        { "room": "Ванная",   "name": "Свет",       "kind": "spots",    "pos": [6.95, 4.2], "points": [[6.6, 3.8], [7.3, 3.8]] },
        { "room": "Ванная",   "name": "Вытяжка",    "kind": "fan",      "pos": [6.95, 4.3], "height": 2.58, "facing": "down" }
      ]
    }
    """#
}
