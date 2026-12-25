import AppKit
import Combine
import SwiftUI

/// Состояние умного дома: устройства, комнаты, подключение.
@MainActor
final class HomeStore: ObservableObject {
    struct DeviceItem: Identifiable, Equatable {
        let id: String
        let name: String
        let type: String
        let icon: String
        let roomID: String?
        let roomName: String?
        /// nil — у устройства нет вкл/выкл (датчик и т.п.)
        var isOn: Bool?
        var controls: [Control]
        var sensors: [SensorReading]
        /// Когда облако последний раз получило вкл/выкл (Unix-время)
        var onUpdated: Double? = nil
        /// Состояние неизвестно (ИК-пульт и т.п.) — только отправляем команды
        var stateless = false
        /// Отдельные кнопки «включить» и «выключить»
        var split = false

        var isOpenable: Bool { type.hasPrefix("devices.types.openable") }
        var isLock: Bool { type.hasPrefix("devices.types.openable.door_lock") }
        /// Как называть состояния: свет — вкл/выкл, шторы и ворота — открыто/закрыто
        var stateWords: (on: String, off: String) {
            isLock ? ("Открыт", "Закрыт") : isOpenable ? ("Открыто", "Закрыто") : ("Вкл", "Выкл")
        }
        var actionWords: (on: String, off: String) {
            isOpenable ? ("Открыть", "Закрыть") : ("Включить", "Выключить")
        }
        /// Иконка с учётом состояния (у замка — открытый/закрытый)
        var tileIcon: String {
            isLock ? (isOn == true ? "lock.open.fill" : "lock.fill") : icon
        }
        /// Участвует ли в «Выключить всё»: шторы, ворота, краны и замки не трогаем
        var turnsOffWithAll: Bool { !isOpenable && !stateless }

        var hasDetails: Bool { !controls.isEmpty || !sensors.isEmpty }

        var brightness: Double? {
            for c in controls { if case .range(let r) = c, r.instance == "brightness" { return r.value } }
            return nil
        }

        var color: ColorControl? {
            for c in controls { if case .color(let cc) = c { return cc } }
            return nil
        }

        var lightColor: Color? { color?.current?.displayColor }

        mutating func updateControl(_ id: String, _ change: (inout Control) -> Void) {
            if let i = controls.firstIndex(where: { $0.id == id }) { change(&controls[i]) }
        }
    }

    struct RoomItem: Identifiable, Equatable {
        let id: String
        let name: String
    }

    struct ScenarioItem: Identifiable, Equatable {
        let id: String
        let name: String
        let isActive: Bool
        /// Своя иконка (у фастов); у сценариев Алисы подбирается по названию
        var icon: String? = nil
        /// Фаст — свой сценарий, который выполняет само приложение
        var isFast = false
    }

    /// Фасты и сценарии «Дома с Алисой» одним списком (фасты — первыми)
    @Published private(set) var scenarios: [ScenarioItem] = []
    /// Свои сценарии: шаги выполняются по порядку (см. Fasts.swift)
    @Published private(set) var fasts: [Fast] = FastStore.load()
    /// Какой шаг фаста сейчас выполняется: «3/7»
    @Published private(set) var fastProgress: String?
    private var yandexScenarios: [ScenarioItem] = []
    /// Пока идёт фаст, ошибки шагов копятся здесь, а не показываются по одной
    private var errorSink: [String]?
    /// Остановить выполняемый фаст (долгие паузы)
    private var fastCancelled = false

    var isFastRunning: Bool { runningScenario?.hasPrefix(Fast.scenarioPrefix) == true }

    func cancelFast() {
        if isFastRunning { fastCancelled = true }
    }
    /// Сценарий, который сейчас запускается
    @Published private(set) var runningScenario: String?
    /// Только что успешно запущенный сценарий (для галочки)
    @Published private(set) var lastRunScenario: String?

    @Published private(set) var devices: [DeviceItem] = []
    @Published private(set) var rooms: [RoomItem] = []
    @Published var selectedRoomID: String?
    @Published private(set) var isLoading = false
    @Published var errorMessage: String?
    @Published private(set) var isConnected: Bool
    /// Устройства, у которых идёт команда вкл/выкл
    @Published private(set) var pending: Set<String> = []
    /// Отдельные регуляторы, по которым идёт команда: "deviceID|controlID"
    @Published private(set) var busyControls: Set<String> = []

    private var token: String?
    private var lastRefresh: Date?
    /// Последний ответ user/info как есть — для экспорта
    private(set) var lastRawInfo: Data?
    private var errorClearTask: Task<Void, Never>?
    /// После команды облако какое-то время отдаёт старое состояние — не перетираем его
    private var protectedUntil: [String: Date] = [:]

    init() {
        token = Keychain.load()
        isConnected = token != nil
        rebuildScenarios()
    }

    var visibleDevices: [DeviceItem] {
        let all = displayDevices
        guard let room = selectedRoomID else { return all }
        return all.filter { $0.roomID == room }
    }

    var switchableDevices: [DeviceItem] { displayDevices.filter { $0.isOn != nil } }

    /// Устройство по id; для объединённых — собранная плитка группы
    func device(_ id: String) -> DeviceItem? {
        if let g = group(id) { return groupItem(g) }
        return rawDevice(id)
    }

    private func rawDevice(_ id: String) -> DeviceItem? { devices.first { $0.id == id } }

    func isBusy(_ deviceID: String, _ controlID: String) -> Bool {
        if let g = group(deviceID) { return g.memberIDs.contains { isBusy($0, controlID) } }
        return busyControls.contains("\(deviceID)|\(controlID)")
    }

    func isPending(_ id: String) -> Bool {
        if let g = group(id) {
            return g.memberIDs.contains { pending.contains($0) } || (g.powerID.map { pending.contains($0) } ?? false)
        }
        return pending.contains(id)
    }

    // MARK: - Объединённые устройства (выключатель + лампы)

    struct DeviceGroup: Equatable {
        let id: String
        let name: String
        let powerID: String?
        let memberIDs: [String]
    }

    @Published private(set) var groups: [DeviceGroup] = []
    private var groupConfigs: [HomePlan.Group] = []

    func configureGroups(_ configs: [HomePlan.Group]) {
        groupConfigs = configs
        resolveGroups()
    }

    static func norm(_ s: String?) -> String {
        guard let s else { return "" }
        let base = s.components(separatedBy: " · ").first ?? s
        return base.trimmingCharacters(in: .whitespaces).lowercased()
    }

    /// Устройство по комнате и имени (index — какое по счёту среди одноимённых)
    func find(room: String, name: String, index: Int = 0) -> DeviceItem? {
        let matches = devices
            .filter { Self.norm($0.roomName) == Self.norm(room) && Self.norm($0.name) == Self.norm(name) }
            .sorted { $0.id < $1.id }
        return index < matches.count ? matches[index] : nil
    }

    private func resolveGroups() {
        let resolved: [DeviceGroup] = groupConfigs.compactMap { cfg in
            let members = cfg.members.compactMap { find(room: cfg.room, name: $0.name, index: $0.index ?? 0) }
            guard !members.isEmpty else { return nil }
            let power = cfg.power.flatMap { find(room: cfg.room, name: $0) }
            return DeviceGroup(id: "group:\(cfg.room)/\(cfg.name)", name: cfg.name,
                               powerID: power?.id, memberIDs: members.map(\.id))
        }
        if resolved != groups { groups = resolved }
    }

    private func group(_ id: String) -> DeviceGroup? {
        guard id.hasPrefix("group:") else { return nil }
        return groups.first { $0.id == id }
    }

    /// id плитки, в которую входит устройство (группа или само устройство)
    func displayID(for rawID: String) -> String {
        groups.first { $0.powerID == rawID || $0.memberIDs.contains(rawID) }?.id ?? rawID
    }

    private func groupItem(_ g: DeviceGroup) -> DeviceItem? {
        let members = g.memberIDs.compactMap(rawDevice)
        guard let first = members.first else { return nil }
        let power = g.powerID.flatMap(rawDevice)
        let anyOn = members.contains { $0.isOn == true }
        let powered = power.map { $0.isOn == true } ?? true
        return DeviceItem(id: g.id, name: g.name, type: first.type, icon: first.icon,
                          roomID: power?.roomID ?? first.roomID, roomName: power?.roomName ?? first.roomName,
                          isOn: powered && anyOn, controls: first.controls, sensors: [])
    }

    /// Список для интерфейса: участники групп спрятаны, вместо них — плитка группы
    var displayDevices: [DeviceItem] {
        guard !groups.isEmpty else { return devices }
        var hidden = Set<String>()
        var anchors: [String: DeviceGroup] = [:]
        for g in groups {
            hidden.formUnion(g.memberIDs)
            if let p = g.powerID { hidden.insert(p) }
            anchors[g.powerID ?? g.memberIDs[0]] = g
        }
        var out: [DeviceItem] = []
        for d in devices {
            if let g = anchors[d.id], let item = groupItem(g) {
                out.append(item)
            } else if !hidden.contains(d.id) {
                out.append(d)
            }
        }
        return out
    }

    /// Какие реальные устройства выключить, чтобы погасла плитка
    private func offTargets(_ item: DeviceItem) -> [String] {
        guard let g = group(item.id) else { return [item.id] }
        return g.powerID.map { [$0] } ?? g.memberIDs
    }

    private func setGroupPower(_ g: DeviceGroup, on: Bool) async {
        if on {
            if let p = g.powerID, rawDevice(p)?.isOn != true {
                // Питание было выключено — лампы сейчас не в сети, команда им не дойдёт.
                // Включаем только выключатель: лампы загорятся сами, как только получат питание.
                guard await set([p], on: true) else { return }
                for id in g.memberIDs {
                    if let i = devices.firstIndex(where: { $0.id == id }) { devices[i].isOn = true }
                }
                protect(g.memberIDs, seconds: 30)
                return
            }
            await set(g.memberIDs.filter { rawDevice($0)?.isOn != true }, on: true)
        } else {
            await set(g.powerID.map { [$0] } ?? g.memberIDs, on: false)
        }
    }

    // MARK: - Загрузка

    /// force = false — не дёргать API чаще раза в 5 секунд (при каждом наведении на чёлку).
    // MARK: - Демо-режим (для промо-ролика)

    /// В демо-режиме команды не уходят в Яндекс: меняется только картинка в приложении и виджетах
    @Published private(set) var demoMode = false
    private var demoSaved: [DeviceItem]?

    func beginDemo() {
        demoSaved = devices
        demoMode = true
    }

    /// Конец ролика: возвращаем всё как было и подтягиваем настоящее состояние
    func endDemo() async {
        demoMode = false
        if let saved = demoSaved { devices = saved }
        demoSaved = nil
        runningScenario = nil
        lastRunScenario = nil
        selectedRoomID = nil
        await refresh()
    }

    func refresh(force: Bool = true) async {
        guard let token, !isLoading, !demoMode else { return }
        if !force, let last = lastRefresh, Date().timeIntervalSince(last) < 5 { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let result = try await YandexIoTClient(token: token).userInfoWithRaw()
            lastRawInfo = result.raw
            apply(result.info)
            lastRefresh = Date()
            if errorMessage != nil { errorMessage = nil }
        } catch {
            show(error)
        }
    }

    private func apply(_ info: UserInfo) {
        let householdCount = Set((info.rooms ?? []).compactMap(\.householdId)).count
        let householdNames = Dictionary((info.households ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        var roomNames: [String: String] = [:]
        for room in info.rooms ?? [] {
            if householdCount > 1, let h = room.householdId, let hn = householdNames[h] {
                roomNames[room.id] = "\(room.name) · \(hn)"
            } else {
                roomNames[room.id] = room.name
            }
        }

        let items: [DeviceItem] = (info.devices ?? []).compactMap { device in
            let parsed = DeviceParser.parse(device)
            guard parsed.isOn != nil || !parsed.controls.isEmpty || !parsed.sensors.isEmpty else { return nil }
            return DeviceItem(
                id: device.id,
                name: device.name,
                type: device.type,
                icon: DeviceIcon.symbol(for: device.type),
                roomID: device.room,
                roomName: device.room.flatMap { roomNames[$0] },
                isOn: parsed.isOn,
                controls: parsed.controls,
                sensors: parsed.sensors,
                onUpdated: parsed.onUpdated,
                stateless: parsed.stateless,
                split: parsed.split
            )
        }

        var roomOrder: [String: Int] = [:]
        for (index, room) in (info.rooms ?? []).enumerated() where roomOrder[room.id] == nil {
            roomOrder[room.id] = index
        }
        func order(_ item: DeviceItem) -> Int {
            guard let id = item.roomID, let index = roomOrder[id] else { return Int.max }
            return index
        }
        // Внутри комнаты: сначала управляемые, потом датчики
        let sorted = items.sorted { lhs, rhs in
            let a = order(lhs), b = order(rhs)
            if a != b { return a < b }
            let lhsSensor = lhs.isOn == nil && lhs.controls.isEmpty
            let rhsSensor = rhs.isOn == nil && rhs.controls.isEmpty
            if lhsSensor != rhsSensor { return !lhsSensor }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }

        // Пока идёт команда или облако ещё не догнало — оставляем локальное состояние
        let now = Date()
        devices = sorted.map { item in
            if isProtected(item.id, now: now), let old = devices.first(where: { $0.id == item.id }) {
                var copy = item
                copy.isOn = old.isOn
                copy.controls = old.controls
                return copy
            }
            return item
        }
        protectedUntil = protectedUntil.filter { $0.value > now }

        yandexScenarios = (info.scenarios ?? []).map {
            ScenarioItem(id: $0.id, name: $0.name ?? "Сценарий", isActive: $0.isActive ?? true)
        }
        rebuildScenarios()

        let usedRooms = Set(sorted.compactMap(\.roomID))
        rooms = (info.rooms ?? [])
            .filter { usedRooms.contains($0.id) }
            .map { RoomItem(id: $0.id, name: roomNames[$0.id] ?? $0.name) }
        if let selected = selectedRoomID, !usedRooms.contains(selected) {
            selectedRoomID = nil
        }
        resolveGroups()
        inferPoweredMembers()
    }

    private func isProtected(_ id: String, now: Date = Date()) -> Bool {
        pending.contains(id)
            || busyControls.contains(where: { $0.hasPrefix(id + "|") })
            || (protectedUntil[id].map { $0 > now } ?? false)
    }

    /// Лампы за выключателем (бра, лента за реле) загораются сами, как только на них приходит питание.
    /// Пока питания не было, они были не в сети, и облако помнит их старое «выкл». Если состояние лампы
    /// старше включения питания — считаем её включённой: так она на самом деле и горит.
    private func inferPoweredMembers() {
        var adjusted = devices
        for g in groups {
            guard let pid = g.powerID, let power = adjusted.first(where: { $0.id == pid }),
                  power.isOn == true, let poweredAt = power.onUpdated else { continue }
            for mid in g.memberIDs {
                guard let i = adjusted.firstIndex(where: { $0.id == mid }),
                      adjusted[i].isOn == false, !isProtected(mid) else { continue }
                if (adjusted[i].onUpdated ?? 0) < poweredAt - 1 { adjusted[i].isOn = true }
            }
        }
        if adjusted != devices { devices = adjusted }
    }

    // MARK: - Вкл / выкл

    func toggle(_ id: String) async {
        if let g = group(id) {
            await setGroupPower(g, on: groupItem(g)?.isOn != true)
            return
        }
        guard let current = rawDevice(id), let isOn = current.isOn else { return }
        if current.stateless {
            // Состояние неизвестно — «нажатие» всегда включает (выключение — отдельной кнопкой)
            await press(id, on: true)
            return
        }
        await set([id], on: !isOn)
    }

    func setPower(_ id: String, on: Bool) async {
        if let g = group(id) {
            await setGroupPower(g, on: on)
            return
        }
        if rawDevice(id)?.stateless == true {
            await press(id, on: on)
            return
        }
        await set([id], on: on)
    }

    /// Пульт и другие устройства без обратной связи: отправляем команду, состояние не запоминаем
    func press(_ id: String, on: Bool) async {
        guard let token, !pending.contains(id), !demoMode else { return }
        pending.insert(id)
        defer { pending.remove(id) }
        do {
            try await YandexIoTClient(token: token).setOnOff([(id: id, on: on)])
        } catch {
            show(error)
        }
    }

    /// Выключить все включённые устройства в текущей комнате (или во всём доме).
    /// Шторы, ворота, краны и замки не трогаем — «выключить» для них значит «закрыть».
    func turnOffVisible() async {
        await set(visibleDevices.filter { $0.isOn == true && $0.turnsOffWithAll }.flatMap(offTargets), on: false)
    }

    func turnOffAll() async {
        await set(displayDevices.filter { $0.isOn == true && $0.turnsOffWithAll }.flatMap(offTargets), on: false)
    }

    var anyVisibleOn: Bool { visibleDevices.contains { $0.isOn == true && $0.turnsOffWithAll } }

    @discardableResult
    private func set(_ ids: [String], on: Bool) async -> Bool {
        guard let token else { return false }
        let ids = ids.filter { !pending.contains($0) }
        guard !ids.isEmpty else { return true }

        var previous: [String: Bool?] = [:]
        for id in ids {
            if let i = devices.firstIndex(where: { $0.id == id }) {
                previous[id] = .some(devices[i].isOn)
                devices[i].isOn = on
            }
        }
        pending.formUnion(ids)
        defer { pending.subtract(ids) }

        if demoMode {
            try? await Task.sleep(nanoseconds: 250_000_000)
            return true
        }

        do {
            try await YandexIoTClient(token: token).setOnOff(ids.map { (id: $0, on: on) })
            protect(ids)
            let stamp = Date().timeIntervalSince1970
            for id in ids {
                if let i = devices.firstIndex(where: { $0.id == id }) { devices[i].onUpdated = stamp }
            }
            return true
        } catch {
            for (id, was) in previous {
                if let i = devices.firstIndex(where: { $0.id == id }) { devices[i].isOn = was }
            }
            show(error)
            return false
        }
    }

    // MARK: - Сценарии

    func runScenario(_ id: String) async {
        if id.hasPrefix(Fast.scenarioPrefix) {
            if let fast = fasts.first(where: { $0.scenarioID == id }) { await runFast(fast) }
            return
        }
        guard let token, runningScenario == nil else { return }
        runningScenario = id
        if demoMode {
            try? await Task.sleep(nanoseconds: 900_000_000)
            runningScenario = nil
            lastRunScenario = id
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if lastRunScenario == id { lastRunScenario = nil }
            return
        }
        do {
            try await YandexIoTClient(token: token).runScenario(id)
            runningScenario = nil
            lastRunScenario = id
            // Устройства меняются не мгновенно — подтягиваем состояние чуть позже
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            await refresh()
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if lastRunScenario == id { lastRunScenario = nil }
        } catch {
            runningScenario = nil
            show(error)
        }
    }

    // MARK: - Фасты

    private func rebuildScenarios() {
        let own = fasts.map {
            ScenarioItem(id: $0.scenarioID, name: $0.name, isActive: !$0.steps.isEmpty, icon: $0.icon, isFast: true)
        }
        let all = own + yandexScenarios
        if all != scenarios { scenarios = all }
    }

    /// Сохранить новый или изменённый фаст
    func saveFast(_ fast: Fast) {
        if let i = fasts.firstIndex(where: { $0.id == fast.id }) {
            fasts[i] = fast
        } else {
            fasts.append(fast)
        }
        FastStore.save(fasts)
        rebuildScenarios()
    }

    func deleteFast(_ id: String) {
        guard let fast = fasts.first(where: { $0.id == id }) else { return }
        fasts.removeAll { $0.id == id }
        FastStore.save(fasts)
        Prefs.pinnedScenarios = Prefs.pinnedScenarios.filter { $0 != fast.scenarioID }
        rebuildScenarios()
    }

    /// Выполнить фаст: блоки идут строго по порядку, внутри блока — настройки одного устройства. Фаст можно запустить и несохранённым (кнопка «Проверить»).
    func runFast(_ fast: Fast) async {
        guard token != nil, runningScenario == nil, !fast.steps.isEmpty else { return }
        let sid = fast.scenarioID
        runningScenario = sid
        fastCancelled = false
        // Запуск из виджета сразу после старта приложения — устройств ещё нет
        if devices.isEmpty { await refresh() }

        var failed: [String] = []
        var poweredAt: [String: Date] = [:]
        for (n, step) in fast.steps.enumerated() {
            if fastCancelled { break }
            fastProgress = "\(n + 1)/\(fast.steps.count)"
            if let seconds = step.pauseSeconds {
                // Пауза любой длины, но её можно прервать кнопкой фаста
                let end = Date().addingTimeInterval(max(0, seconds))
                while !fastCancelled, Date() < end {
                    let left = end.timeIntervalSinceNow
                    try? await Task.sleep(nanoseconds: UInt64(min(max(left, 0), 0.5) * 1_000_000_000))
                }
                continue
            }
            guard let before = device(step.deviceID) else {
                failed.append("\(step.deviceName): не найдено")
                continue
            }
            // Настройки одного устройства идут по очереди: включить → яркость → цвет → остальное
            for action in step.ordered {
                // Лампа за выключателем выходит в сеть не сразу после подачи питания:
                // ждём несколько секунд и даём таким командам больше попыток
                let sincePower = poweredAt[step.deviceID].map { Date().timeIntervalSince($0) }
                let justPowered = (sincePower ?? 100) < 30
                if let sincePower, sincePower < 5, !demoMode {
                    try? await Task.sleep(nanoseconds: UInt64((5 - sincePower) * 1_000_000_000))
                }
                var attempts = justPowered ? 6 : 2
                var ok = false
                while attempts > 0 && !ok {
                    attempts -= 1
                    errorSink = []
                    await perform(action, on: step.deviceID)
                    ok = errorSink?.isEmpty ?? true
                    errorSink = nil
                    if !ok && attempts > 0 { try? await Task.sleep(nanoseconds: 3_000_000_000) }
                }
                if !ok {
                    failed.append("\(step.deviceName): \(FastCatalog.describe(action, device: before).lowercased())")
                }
                // Запоминаем, когда подали питание на лампы за выключателем (объединённое устройство)
                if case .power(let on) = action, on, before.isOn != true,
                   group(step.deviceID)?.powerID != nil {
                    poweredAt[step.deviceID] = Date()
                }
            }
        }

        fastProgress = nil
        runningScenario = nil
        if fastCancelled {
            fastCancelled = false
            showText("Фаст «\(fast.name)» остановлен")
            return
        }
        if failed.isEmpty {
            lastRunScenario = sid
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if lastRunScenario == sid { lastRunScenario = nil }
        } else {
            let rest = failed.count > 2 ? " и ещё \(failed.count - 2)" : ""
            let name = fast.name.isEmpty ? "Фаст" : "Фаст «\(fast.name)»"
            showText("\(name) — не вышло: \(failed.prefix(2).joined(separator: "; "))\(rest)", seconds: 10)
        }
    }

    private func perform(_ action: FastAction, on id: String) async {
        switch action {
        case .power(let on):
            await setPower(id, on: on)
        case .range(let instance, let value):
            await setRange(id, instance: instance, value: value)
        case .white(let kelvin):
            await setColor(id, .temperature(kelvin))
        case .color(let hue):
            let control = device(id)?.color
            await setColor(id, control?.colorValue(hue: hue) ?? .hsv(h: hue, s: 100, v: 100))
        case .scene(let scene):
            await setColor(id, .scene(scene))
        case .mode(let instance, let value):
            await setMode(id, instance: instance, value: value)
        case .toggle(let instance, let on):
            await setToggle(id, instance: instance, value: on)
        case .pause:
            break
        }
    }

    // MARK: - Регуляторы

    func setRange(_ deviceID: String, instance: String, value: Double) async {
        if let g = group(deviceID) {
            for m in g.memberIDs { await setRange(m, instance: instance, value: value) }
            return
        }
        let controlID = "range.\(instance)"
        guard let r = rangeControl(deviceID, controlID) else { return }
        let v = r.clamp(value)
        await send(deviceID, controlID,
                   CapabilityAction(type: CapabilityType.range, instance: instance, value: .number(v))) { item in
            item.updateControl(controlID) { c in
                if case .range(var rc) = c { rc.value = v; c = .range(rc) }
            }
        }
    }

    /// Шаг для регуляторов без произвольного значения (канал, громкость и т.п.)
    func stepRange(_ deviceID: String, instance: String, delta: Double) async {
        if let g = group(deviceID) {
            for m in g.memberIDs { await stepRange(m, instance: instance, delta: delta) }
            return
        }
        let controlID = "range.\(instance)"
        guard let r = rangeControl(deviceID, controlID) else { return }
        await send(deviceID, controlID,
                   CapabilityAction(type: CapabilityType.range, instance: instance, value: .number(delta), relative: true)) { item in
            item.updateControl(controlID) { c in
                if case .range(var rc) = c, let old = rc.value { rc.value = r.clamp(old + delta); c = .range(rc) }
            }
        }
    }

    func setColor(_ deviceID: String, _ color: ColorValue) async {
        if let g = group(deviceID) {
            for m in g.memberIDs { await setColor(m, color) }
            return
        }
        let action: CapabilityAction
        switch color {
        case .hsv(let h, let s, let v):
            action = CapabilityAction(type: CapabilityType.colorSetting, instance: "hsv",
                                      value: .hsv(h: Int(h.rounded()), s: Int(s.rounded()), v: Int(v.rounded())))
        case .rgb(let v):
            action = CapabilityAction(type: CapabilityType.colorSetting, instance: "rgb", value: .number(Double(v)))
        case .temperature(let k):
            action = CapabilityAction(type: CapabilityType.colorSetting, instance: "temperature_k", value: .number(k.rounded()))
        case .scene(let id):
            action = CapabilityAction(type: CapabilityType.colorSetting, instance: "scene", value: .string(id))
        }
        await send(deviceID, "color", action) { item in
            item.updateControl("color") { c in
                if case .color(var cc) = c { cc.current = color; c = .color(cc) }
            }
        }
    }

    func setMode(_ deviceID: String, instance: String, value: String) async {
        if let g = group(deviceID) {
            for m in g.memberIDs { await setMode(m, instance: instance, value: value) }
            return
        }
        let controlID = "mode.\(instance)"
        await send(deviceID, controlID,
                   CapabilityAction(type: CapabilityType.mode, instance: instance, value: .string(value))) { item in
            item.updateControl(controlID) { c in
                if case .mode(var m) = c { m.value = value; c = .mode(m) }
            }
        }
    }

    func setToggle(_ deviceID: String, instance: String, value: Bool) async {
        if let g = group(deviceID) {
            for m in g.memberIDs { await setToggle(m, instance: instance, value: value) }
            return
        }
        let controlID = "toggle.\(instance)"
        await send(deviceID, controlID,
                   CapabilityAction(type: CapabilityType.toggle, instance: instance, value: .bool(value))) { item in
            item.updateControl(controlID) { c in
                if case .toggle(var t) = c { t.value = value; c = .toggle(t) }
            }
        }
    }

    private func rangeControl(_ deviceID: String, _ controlID: String) -> RangeControl? {
        guard let item = rawDevice(deviceID) else { return nil }
        for c in item.controls { if case .range(let r) = c, c.id == controlID { return r } }
        return nil
    }

    /// Оптимистично меняет состояние, отправляет команду, при ошибке откатывает.
    private func send(_ deviceID: String, _ controlID: String, _ action: CapabilityAction,
                      update: (inout DeviceItem) -> Void) async {
        guard let token, let index = devices.firstIndex(where: { $0.id == deviceID }) else { return }
        let key = "\(deviceID)|\(controlID)"
        let before = devices[index].controls
        update(&devices[index])
        busyControls.insert(key)
        defer { busyControls.remove(key) }
        if demoMode {
            try? await Task.sleep(nanoseconds: 150_000_000)
            return
        }

        do {
            try await YandexIoTClient(token: token).perform([(id: deviceID, actions: [action])])
            protect([deviceID])
        } catch {
            if let i = devices.firstIndex(where: { $0.id == deviceID }) { devices[i].controls = before }
            show(error)
        }
    }

    private func protect(_ ids: [String], seconds: TimeInterval = 6) {
        let until = Date().addingTimeInterval(seconds)
        for id in ids { protectedUntil[id] = until }
    }

    // MARK: - Экспорт

    /// Полный ответ Яндекса (комнаты, устройства, умения, сценарии) в читаемом JSON. Токена в нём нет.
    func exportDevicesJSON() async -> Data? {
        await refresh()
        guard let raw = lastRawInfo,
              let object = try? JSONSerialization.jsonObject(with: raw)
        else { return nil }
        return try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    }

    // MARK: - Подключение

    func connect(token raw: String) async throws {
        let token = Self.extractToken(raw)
        guard !token.isEmpty else { throw APIError.actionFailed("Вставьте токен.") }
        let result = try await YandexIoTClient(token: token).userInfoWithRaw()
        let info = result.info
        lastRawInfo = result.raw
        Keychain.save(token)
        self.token = token
        isConnected = true
        errorMessage = nil
        apply(info)
        lastRefresh = Date()
    }

    func disconnect() {
        Keychain.delete()
        token = nil
        isConnected = false
        devices = []
        rooms = []
        yandexScenarios = []
        rebuildScenarios()
        selectedRoomID = nil
        errorMessage = nil
    }

    /// Принимает и сам токен, и целиком адрес вида …#access_token=XXX&token_type=bearer…
    static func extractToken(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = text.range(of: "access_token=") {
            let rest = text[range.upperBound...]
            return String(rest.prefix { $0 != "&" && $0 != "#" && !$0.isWhitespace })
        }
        return text
    }

    private func show(_ error: Error) {
        // Идёт фаст — ошибку шага забирает он: повторит попытку и в конце покажет общий итог
        if errorSink != nil {
            errorSink?.append(error.localizedDescription)
            return
        }
        if let apiError = error as? APIError, case .unauthorized = apiError {
            errorMessage = error.localizedDescription
            return
        }
        if let urlError = error as? URLError {
            showText(urlError.code == .notConnectedToInternet ? "Нет подключения к интернету." : "Сеть: \(urlError.localizedDescription)")
        } else {
            showText(error.localizedDescription)
        }
    }

    private func showText(_ text: String, seconds: Double = 6) {
        errorMessage = text
        errorClearTask?.cancel()
        errorClearTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.errorMessage = nil
        }
    }
}

// MARK: - Иконки по типу устройства

enum DeviceIcon {
    /// Иконки по типу Яндекса; выбирается самый точный префикс (light.strip точнее light)
    private static let table: [(String, [String])] = [
        ("light", ["lightbulb.fill"]),
        ("light.ceiling", ["light.recessed.fill", "lightbulb.fill"]),
        ("light.strip", ["light.strip.2.fill", "lightbulb.fill"]),
        ("light.lamp", ["lamp.desk.fill", "lightbulb.fill"]),
        ("light.torchere", ["lamp.floor.fill", "lightbulb.fill"]),
        ("light.sconce", ["lamp.table.fill", "lightbulb.fill"]),
        ("light.garland", ["sparkles"]),
        ("socket", ["powerplug.fill", "poweroutlet.type.f.fill", "bolt.fill"]),
        ("switch", ["switch.2", "power"]),
        ("thermostat", ["heater.vertical.fill", "thermometer.medium", "thermometer"]),
        ("thermostat.ac", ["air.conditioner.horizontal.fill", "snowflake"]),
        ("media_device", ["hifispeaker.fill", "speaker.wave.2.fill"]),
        ("media_device.tv", ["tv.fill", "tv"]),
        ("media_device.tv_box", ["appletvremote.gen4.fill", "tv.fill"]),
        ("media_device.receiver", ["hifireceiver.fill", "hifispeaker.fill"]),
        ("cooking", ["frying.pan.fill", "flame.fill"]),
        ("cooking.kettle", ["cup.and.saucer.fill"]),
        ("cooking.coffee_maker", ["cup.and.saucer.fill"]),
        ("cooking.multicooker", ["frying.pan.fill", "flame.fill"]),
        ("humidifier", ["humidifier.fill", "humidity.fill", "drop.fill"]),
        ("purifier", ["air.purifier.fill", "wind"]),
        ("ventilation", ["wind", "fan.fill"]),
        ("ventilation.fan", ["fan.fill", "wind"]),
        ("vacuum_cleaner", ["fan.floor.fill", "circle.circle.fill"]),
        ("openable", ["door.left.hand.closed", "door.left.hand.open"]),
        ("openable.curtain", ["blinds.horizontal.closed", "curtains.closed", "rectangle.split.3x1.fill"]),
        ("openable.door_lock", ["lock.fill"]),
        ("openable.valve", ["spigot.fill", "drop.fill"]),
        ("washing_machine", ["washer.fill", "drop.circle.fill"]),
        ("dishwasher", ["dishwasher.fill", "drop.circle.fill"]),
        ("iron", ["flame.fill"]),
        ("pet_feeder", ["pawprint.fill"]),
        ("pet_drinking_fountain", ["pawprint.fill", "drop.fill"]),
        ("camera", ["video.fill"]),
        ("sensor", ["sensor.fill", "dot.radiowaves.left.and.right"]),
        ("sensor.climate", ["thermometer.medium", "thermometer"]),
        ("sensor.motion", ["figure.walk.motion", "figure.walk"]),
        ("sensor.open", ["door.left.hand.open"]),
        ("sensor.water_leak", ["drop.triangle.fill", "drop.fill"]),
        ("sensor.smoke", ["smoke.fill", "flame.fill"]),
        ("sensor.gas", ["flame.fill", "smoke.fill"]),
        ("sensor.button", ["button.programmable", "hand.tap.fill"]),
        ("sensor.illumination", ["sun.max.fill"]),
        ("sensor.vibration", ["waveform.path", "waveform"]),
        ("smart_meter", ["gauge.with.dots.needle.33percent", "gauge"]),
        ("smart_meter.electricity", ["bolt.circle.fill", "bolt.fill"]),
        ("smart_meter.cold_water", ["drop.circle.fill", "drop.fill"]),
        ("smart_meter.hot_water", ["drop.circle.fill", "drop.fill"]),
        ("smart_meter.gas", ["flame.circle.fill", "flame.fill"]),
        ("smart_meter.heat", ["flame.circle.fill", "flame.fill"]),
    ]

    static func symbol(for type: String) -> String {
        let t = type.replacingOccurrences(of: "devices.types.", with: "")
        let best = table
            .filter { t == $0.0 || t.hasPrefix($0.0 + ".") }
            .max { $0.0.count < $1.0.count }
        let candidates = best?.1 ?? ["power"]
        return candidates.first { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil } ?? "power"
    }
}
