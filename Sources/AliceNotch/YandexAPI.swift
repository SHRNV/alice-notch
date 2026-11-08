import Foundation

// MARK: - Произвольное JSON-значение (state.value бывает bool / number / string / object)

enum JSONValue: Decodable, Equatable {
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])
    case null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else if let v = try? c.decode([String: JSONValue].self) { self = .object(v) }
        else { self = .null }
    }

    var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    var doubleValue: Double? {
        if case .number(let n) = self { return n }
        return nil
    }

    var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }
}

// MARK: - GET /v1.0/user/info

struct UserInfo: Decodable {
    let status: String?
    let rooms: [Room]?
    let devices: [Device]?
    let households: [Household]?
    let scenarios: [Scenario]?
}

struct Scenario: Decodable {
    let id: String
    let name: String?
    let isActive: Bool?
}

struct Room: Decodable {
    let id: String
    let name: String
    let householdId: String?
}

struct Household: Decodable {
    let id: String
    let name: String
}

struct Device: Decodable {
    let id: String
    let name: String
    let type: String
    let room: String?
    let householdId: String?
    let capabilities: [Capability]
    let properties: [Capability]

    enum CodingKeys: String, CodingKey {
        case id, name, type, room, householdId, capabilities, properties
    }

    // Терпимый разбор: странное поле у одного устройства не должно ронять весь ответ
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = (try? c.decode(String.self, forKey: .name)) ?? "Устройство"
        type = (try? c.decode(String.self, forKey: .type)) ?? "devices.types.other"
        room = try? c.decodeIfPresent(String.self, forKey: .room)
        householdId = try? c.decodeIfPresent(String.self, forKey: .householdId)
        capabilities = (try? c.decodeIfPresent([Capability].self, forKey: .capabilities)) ?? []
        properties = (try? c.decodeIfPresent([Capability].self, forKey: .properties)) ?? []
    }
}

/// Умение (capability) или свойство (property) — у них одинаковая форма.
struct Capability: Decodable {
    let type: String
    let retrievable: Bool?
    let parameters: CapabilityParameters?
    let state: CapabilityState?
    /// Когда облако последний раз получило состояние (Unix-время, секунды)
    let lastUpdated: Double?

    enum CodingKeys: String, CodingKey { case type, retrievable, parameters, state, lastUpdated = "last_updated" }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decode(String.self, forKey: .type)
        retrievable = try? c.decodeIfPresent(Bool.self, forKey: .retrievable)
        parameters = try? c.decodeIfPresent(CapabilityParameters.self, forKey: .parameters)
        state = try? c.decodeIfPresent(CapabilityState.self, forKey: .state)
        lastUpdated = try? c.decodeIfPresent(Double.self, forKey: .lastUpdated)
    }
}

struct CapabilityParameters: Decodable {
    struct NumberRange: Decodable {
        let min: Double?
        let max: Double?
        let precision: Double?
    }
    struct Scenes: Decodable {
        let scenes: [Item]?
    }
    struct Item: Decodable {
        let id: String?
        let value: String?
    }

    let instance: String?
    let unit: String?
    let randomAccess: Bool?
    let split: Bool?
    let range: NumberRange?
    let colorModel: String?
    let temperatureK: NumberRange?
    let colorScene: Scenes?
    let modes: [Item]?
    let events: [Item]?

    enum CodingKeys: String, CodingKey {
        case instance, unit, randomAccess, split, range, colorModel, temperatureK, colorScene, modes, events
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        instance = try? c.decodeIfPresent(String.self, forKey: .instance)
        unit = try? c.decodeIfPresent(String.self, forKey: .unit)
        randomAccess = try? c.decodeIfPresent(Bool.self, forKey: .randomAccess)
        split = try? c.decodeIfPresent(Bool.self, forKey: .split)
        range = try? c.decodeIfPresent(NumberRange.self, forKey: .range)
        colorModel = try? c.decodeIfPresent(String.self, forKey: .colorModel)
        temperatureK = try? c.decodeIfPresent(NumberRange.self, forKey: .temperatureK)
        colorScene = try? c.decodeIfPresent(Scenes.self, forKey: .colorScene)
        modes = try? c.decodeIfPresent([Item].self, forKey: .modes)
        events = try? c.decodeIfPresent([Item].self, forKey: .events)
    }
}

struct CapabilityState: Decodable {
    let instance: String?
    let value: JSONValue?
}

enum CapabilityType {
    static let onOff = "devices.capabilities.on_off"
    static let colorSetting = "devices.capabilities.color_setting"
    static let range = "devices.capabilities.range"
    static let mode = "devices.capabilities.mode"
    static let toggle = "devices.capabilities.toggle"
    static let float = "devices.properties.float"
    static let event = "devices.properties.event"
}

// MARK: - POST /v1.0/devices/actions

enum ActionValue: Encodable, Equatable {
    case bool(Bool)
    case number(Double)
    case string(String)
    case hsv(h: Int, s: Int, v: Int)

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .bool(let b):
            try c.encode(b)
        case .number(let n):
            // rgb и temperature_k API ждёт целыми
            if n.rounded() == n, abs(n) < 1e15 { try c.encode(Int(n)) } else { try c.encode(n) }
        case .string(let s):
            try c.encode(s)
        case .hsv(let h, let s, let v):
            try c.encode(["h": h, "s": s, "v": v])
        }
    }
}

struct CapabilityAction: Encodable {
    struct State: Encodable {
        let instance: String
        let value: ActionValue
        let relative: Bool?
    }
    let type: String
    let state: State

    init(type: String, instance: String, value: ActionValue, relative: Bool? = nil) {
        self.type = type
        self.state = State(instance: instance, value: value, relative: relative)
    }

    static func onOff(_ on: Bool) -> CapabilityAction {
        CapabilityAction(type: CapabilityType.onOff, instance: "on", value: .bool(on))
    }
}

private struct ActionRequest: Encodable {
    struct DeviceAction: Encodable {
        let id: String
        let actions: [CapabilityAction]
    }
    let devices: [DeviceAction]
}

private struct ActionResponse: Decodable {
    struct DeviceResult: Decodable {
        let id: String?
        let capabilities: [CapabilityResult]?
        let actionResult: ActionResult?
    }
    struct CapabilityResult: Decodable {
        let type: String?
        let state: CapabilityResultState?
    }
    struct CapabilityResultState: Decodable {
        let instance: String?
        let actionResult: ActionResult?
    }
    struct ActionResult: Decodable {
        let status: String?
        let errorCode: String?
        let errorMessage: String?
    }
    let status: String?
    let message: String?
    let devices: [DeviceResult]?
}

private struct ErrorResponse: Decodable {
    let status: String?
    let message: String?
}

// MARK: - Ошибки

enum APIError: LocalizedError {
    case unauthorized
    case http(Int, String?)
    case actionFailed(String)
    case badResponse

    var errorDescription: String? {
        switch self {
        case .unauthorized:
            return "Токен не подходит или истёк — подключите Яндекс заново в настройках."
        case .http(let code, let message):
            return "Ошибка API (\(code))" + (message.map { ": \($0)" } ?? "")
        case .actionFailed(let message):
            return message
        case .badResponse:
            return "Неожиданный ответ сервера."
        }
    }
}

// MARK: - Клиент

struct YandexIoTClient {
    let token: String

    private static let base = URL(string: "https://api.iot.yandex.net/v1.0/")!

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }()

    func userInfo() async throws -> UserInfo {
        try await userInfoWithRaw().info
    }

    /// Разобранный ответ и исходный JSON (для экспорта списка устройств).
    func userInfoWithRaw() async throws -> (info: UserInfo, raw: Data) {
        let data = try await send(path: "user/info")
        return (try Self.decoder.decode(UserInfo.self, from: data), data)
    }

    /// Запускает сценарий из «Дома с Алисой».
    func runScenario(_ id: String) async throws {
        let data = try await send(path: "scenarios/\(id)/actions", method: "POST")
        if let response = try? Self.decoder.decode(ErrorResponse.self, from: data), response.status == "error" {
            throw APIError.actionFailed(response.message ?? "Сценарий не запустился.")
        }
    }

    /// Включает/выключает одно или несколько устройств одним запросом.
    func setOnOff(_ changes: [(id: String, on: Bool)]) async throws {
        try await perform(changes.map { (id: $0.id, actions: [CapabilityAction.onOff($0.on)]) })
    }

    /// Отправляет произвольные команды нескольким устройствам одним запросом.
    func perform(_ commands: [(id: String, actions: [CapabilityAction])]) async throws {
        guard !commands.isEmpty else { return }
        let body = ActionRequest(devices: commands.map { ActionRequest.DeviceAction(id: $0.id, actions: $0.actions) })
        let data = try await send(path: "devices/actions", method: "POST", body: try JSONEncoder().encode(body))
        let response = try? Self.decoder.decode(ActionResponse.self, from: data)

        if let response, response.status == "error" {
            throw APIError.actionFailed(response.message ?? "Устройство не ответило.")
        }
        for device in response?.devices ?? [] {
            let results = (device.capabilities ?? []).compactMap { $0.state?.actionResult } + [device.actionResult].compactMap { $0 }
            if let failed = results.first(where: { $0.status == "ERROR" }) {
                throw APIError.actionFailed(Self.describe(failed))
            }
        }
    }

    private static func describe(_ r: ActionResponse.ActionResult) -> String {
        switch r.errorCode {
        case "DEVICE_UNREACHABLE": return "Устройство недоступно (не в сети)."
        case "DEVICE_BUSY": return "Устройство занято, попробуйте ещё раз."
        case "DEVICE_NOT_FOUND": return "Устройство не найдено."
        case "INVALID_VALUE": return "Устройство не принимает такое значение."
        case "INVALID_ACTION": return "Устройство не поддерживает эту команду."
        case "NOT_SUPPORTED_IN_CURRENT_MODE": return "Недоступно в текущем режиме устройства."
        default: return r.errorMessage ?? "Не удалось выполнить команду (\(r.errorCode ?? "ERROR"))."
        }
    }

    private func send(path: String, method: String = "GET", body: Data? = nil) async throws -> Data {
        var request = URLRequest(url: Self.base.appendingPathComponent(path))
        request.httpMethod = method
        request.timeoutInterval = 15
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw APIError.badResponse }
        if http.statusCode == 401 || http.statusCode == 403 { throw APIError.unauthorized }
        guard (200..<300).contains(http.statusCode) else {
            let message = (try? Self.decoder.decode(ErrorResponse.self, from: data))?.message
            throw APIError.http(http.statusCode, message)
        }
        return data
    }
}
