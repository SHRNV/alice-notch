import Foundation

/// Вымышленный дом для скриншотов: устройства стоят там же, где в DemoPlan (HomePlan.swift).
/// Ответ собран в формате GET /v1.0/user/info, поэтому проходит через настоящий разбор приложения.
enum DemoHome {
    static let fastID = "evening"

    static func userInfo() -> Data {
        let rooms = [("living", "Гостиная"), ("bedroom", "Спальня"), ("hall", "Прихожая"), ("bath", "Ванная")]
        let scenarios = [("sc-home", "Я дома"), ("sc-movie", "Кино"), ("sc-morning", "Доброе утро"),
                         ("sc-night", "Спокойной ночи"), ("sc-leave", "Ухожу")]
        let info: [String: Any] = [
            "status": "ok",
            "households": [["id": "home", "name": "Дом"]],
            "rooms": rooms.map { ["id": $0.0, "name": $0.1, "household_id": "home"] },
            "scenarios": scenarios.map { ["id": $0.0, "name": $0.1, "is_active": true] as [String: Any] },
            "devices": [
                device("chandelier", "Люстра", "light", "living", [onOff(true), brightness(100), color(kelvin: 3000)]),
                device("tv-strip", "Лента", "light.strip", "living", [onOff(true), brightness(100), color(hue: 275)]),
                device("kitchen-strip", "Подсветка", "light.strip", "living", [onOff(false), brightness(60), color(kelvin: 4000)]),
                device("curtains", "Шторы", "openable.curtain", "living", [onOff(true), range("open", 20)]),
                device("night-light", "Ночник", "light.sconce", "bedroom", [onOff(true), brightness(35), color(kelvin: 2700)]),
                device("bedroom-light", "Свет", "light.ceiling", "bedroom", [onOff(true), brightness(100), color(kelvin: 3400)]),
                device("humidifier", "Увлажнитель", "humidifier", "bedroom",
                       [onOff(true), range("humidity", 45), mode("fan_speed", ["auto", "low", "medium", "high"], "auto")]),
                device("climate", "Климат", "sensor.climate", "bedroom", [],
                       [property("temperature", "unit.temperature.celsius", 22.5), property("humidity", "unit.percent", 41)]),
                device("hall-light", "Свет", "light.ceiling", "hall", [onOff(true), brightness(100)]),
                device("mirror", "Зеркало", "light", "hall", [onOff(false), brightness(80)]),
                device("bath-light", "Свет", "light.ceiling", "bath", [onOff(false), brightness(100)]),
                device("fan", "Вытяжка", "ventilation.fan", "bath", [onOff(false)]),
            ],
        ]
        return try! JSONSerialization.data(withJSONObject: info)
    }

    /// Пример фаста из README
    static var fast: Fast {
        func step(_ id: String, _ name: String, _ room: String, _ actions: [FastAction]) -> FastStep {
            FastStep(deviceID: id, deviceName: name, roomName: room, actions: actions)
        }
        return Fast(id: fastID, name: "Вечер", icon: "moon.stars.fill", steps: [
            step("chandelier", "Люстра", "Гостиная", [.power(on: false)]),
            step("tv-strip", "Лента", "Гостиная", [.power(on: true), .range(instance: "brightness", value: 40), .color(hue: 275)]),
            .pause(1),
            step("curtains", "Шторы", "Гостиная", [.range(instance: "open", value: 100)]),
            step("night-light", "Ночник", "Спальня", [.power(on: true), .white(kelvin: 2700)]),
        ])
    }

    private static func device(_ id: String, _ name: String, _ type: String, _ room: String,
                               _ capabilities: [[String: Any]], _ properties: [[String: Any]] = []) -> [String: Any] {
        ["id": id, "name": name, "type": "devices.types.\(type)", "room": room, "household_id": "home",
         "capabilities": capabilities, "properties": properties]
    }

    private static func capability(_ type: String, _ parameters: [String: Any], _ instance: String, _ value: Any) -> [String: Any] {
        ["type": "devices.capabilities.\(type)", "retrievable": true, "parameters": parameters,
         "state": ["instance": instance, "value": value] as [String: Any]]
    }

    private static func onOff(_ on: Bool) -> [String: Any] { capability("on_off", ["split": false], "on", on) }

    private static func range(_ instance: String, _ value: Double) -> [String: Any] {
        capability("range", ["instance": instance, "unit": "unit.percent", "random_access": true,
                             "range": ["min": 0, "max": 100, "precision": 1]], instance, value)
    }

    private static func brightness(_ value: Double) -> [String: Any] { range("brightness", value) }

    private static let colorParameters: [String: Any] =
        ["color_model": "hsv", "temperature_k": ["min": 2700, "max": 6500]]

    private static func color(kelvin: Int) -> [String: Any] {
        capability("color_setting", colorParameters, "temperature_k", kelvin)
    }

    private static func color(hue: Int) -> [String: Any] {
        capability("color_setting", colorParameters, "hsv", ["h": hue, "s": 80, "v": 100])
    }

    private static func mode(_ instance: String, _ modes: [String], _ value: String) -> [String: Any] {
        capability("mode", ["instance": instance, "modes": modes.map { ["value": $0] }], instance, value)
    }

    private static func property(_ instance: String, _ unit: String, _ value: Double) -> [String: Any] {
        ["type": "devices.properties.float", "retrievable": true, "parameters": ["instance": instance, "unit": unit],
         "state": ["instance": instance, "value": value] as [String: Any]]
    }
}

/// Перехватывает все запросы процесса: в сеть не уходит ничего, вместо api.iot.yandex.net отвечает DemoHome.
final class OfflineAPI: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let isInfo = request.url?.path.hasSuffix("user/info") == true
        let body = isInfo ? DemoHome.userInfo() : Data(#"{"status":"ok"}"#.utf8)
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}
