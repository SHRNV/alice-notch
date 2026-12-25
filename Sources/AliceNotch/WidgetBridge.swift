import AppKit
import Combine
import OSLog
import WidgetKit

private let log = Logger(subsystem: "dev.alicenotch", category: "app")

/// Связь с виджетами «Сценарии», «Устройства» и «Квартира»:
/// - пишет ~/Library/Application Support/AliceNotch/widget.json и снимки карты map-square.png / map-wide.png;
/// - принимает команды из виджетов (распределённые уведомления) и ссылки alicenotch://run/<id>, alicenotch://open;
/// - пока панель закрыта, раз в минуту подтягивает состояние из Яндекса, чтобы виджеты не отставали.
@MainActor
final class WidgetBridge: NSObject {
    static let runNotification = Notification.Name("dev.alicenotch.widget.runScenario")
    static let powerNotification = Notification.Name("dev.alicenotch.widget.setPower")

    /// Снимок карты для виджета; nil — сейчас нельзя (панель открыта), попробуем позже
    typealias MapRenderer = (CGSize) -> (png: Data, spots: [HomeScene.WidgetSpot])?

    private let store: HomeStore
    private var bag = Set<AnyCancellable>()
    private var lastData: Data?
    private var doneID: String?
    private var doneAt: Double?
    private var pendingOpen = false
    private var refreshTimer: Timer?

    private var mapSpots: (square: [Spot], wide: [Spot]) = ([], [])
    private var mapStamp: Double = 0
    private var mapDirty = true

    /// Открыть панель — задаётся, когда панель создана
    var openPanel: (() -> Void)? {
        didSet {
            if pendingOpen, let openPanel {
                pendingOpen = false
                openPanel()
            }
        }
    }

    /// Демо-ролик (alicenotch://demo) — задаёт контроллер панели
    var runDemo: (() -> Void)?

    /// Рендер карты — задаёт контроллер панели
    var renderMap: MapRenderer? {
        didSet { invalidateMap() }
    }

    init(store: HomeStore) {
        self.store = store
        super.init()

        let center = DistributedNotificationCenter.default()
        center.addObserver(self, selector: #selector(runRequested(_:)), name: Self.runNotification,
                           object: nil, suspensionBehavior: .deliverImmediately)
        center.addObserver(self, selector: #selector(powerRequested(_:)), name: Self.powerNotification,
                           object: nil, suspensionBehavior: .deliverImmediately)

        // Сценарии и их запуск
        Publishers.CombineLatest4(store.$scenarios, store.$runningScenario, store.$lastRunScenario, store.$isConnected)
            .debounce(for: .milliseconds(250), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.write() }
            .store(in: &bag)
        // Устройства: состояние для виджета «Устройства» и подсветка на карте
        store.$devices
            .removeDuplicates()
            .debounce(for: .milliseconds(800), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.mapDirty = true
                self?.write()
            }
            .store(in: &bag)
        // Закрепили или открепили сценарий или устройство
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .debounce(for: .milliseconds(400), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.write() }
            .store(in: &bag)

        // Пока панель закрыта, состояние из Яндекса само не обновляется — подтягиваем раз в минуту
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.store.isConnected else { return }
                await self.store.refresh(force: false)
            }
        }
    }

    /// Панель закрылась — если карта менялась, пока она была открыта, перерисовываем снимок
    func panelCollapsed() {
        guard mapDirty else { return }
        // Даём панели доиграть анимацию закрытия, чтобы снимок не мелькнул в ней
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            self?.write()
        }
    }

    /// Карту нужно перерисовать (например, загрузили новый план)
    func invalidateMap() {
        mapDirty = true
        write()
    }

    // MARK: Команды из виджетов

    @objc private func runRequested(_ note: Notification) {
        log.notice("app: widget asked to run \(String(describing: note.object), privacy: .public)")
        guard let id = note.object as? String else { return }
        Task { await store.runScenario(id) }
    }

    /// Объект уведомления: «<id плитки>|1» — включить, «|0» — выключить
    @objc private func powerRequested(_ note: Notification) {
        log.notice("app: widget asked power \(String(describing: note.object), privacy: .public)")
        guard let raw = note.object as? String, let bar = raw.lastIndex(of: "|") else { return }
        let id = String(raw[..<bar])
        let on = raw[raw.index(after: bar)...] == "1"
        guard !id.isEmpty else { return }
        // Замок из виджета не открываем — только в панели, с подтверждением
        if let device = store.device(id), device.isLock, on { return }
        Task { await store.setPower(id, on: on) }
    }

    /// Ссылки alicenotch://run/<id> и alicenotch://open
    func handle(_ url: URL) {
        log.notice("app: url \(url.absoluteString, privacy: .public)")
        guard url.scheme == "alicenotch" else { return }
        switch url.host {
        case "run":
            let id = url.lastPathComponent
            guard !id.isEmpty, id != "/" else { return }
            Task { await store.runScenario(id) }
        case "power":
            // alicenotch://power?id=<id плитки>&on=1 — из виджета, когда приложение не было запущено
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            guard let id = items.first(where: { $0.name == "id" })?.value, !id.isEmpty else { return }
            let on = items.first(where: { $0.name == "on" })?.value == "1"
            Task {
                if store.devices.isEmpty { await store.refresh() }
                if let device = store.device(id), device.isLock, on { return }
                await store.setPower(id, on: on)
            }
        case "open":
            if let openPanel { openPanel() } else { pendingOpen = true }
        case "demo":
            runDemo?()
        default:
            break
        }
    }

    // MARK: Файл для виджетов

    private struct Snapshot: Encodable {
        struct Scenario: Encodable {
            let id: String
            let name: String
            let icon: String
            let active: Bool
            let pinned: Bool
        }
        struct Device: Encodable {
            let id: String
            let name: String
            let icon: String
            let room: String?
            /// toggle — вкл/выкл; press — пульт (только команда); sensor — показания; lock — замок (только состояние)
            let kind: String
            let on: Bool?
            let detail: String
            /// Цвет света, если лампа цветная и горит: "#rrggbb"
            let color: String?
            let pinned: Bool
        }
        struct Map: Encodable {
            let square: [Spot]
            let wide: [Spot]
            let stamp: Double
        }
        let connected: Bool
        let scenarios: [Scenario]
        let running: String?
        let done: String?
        let doneAt: Double?
        let devices: [Device]
        let map: Map?
    }

    struct Spot: Encodable {
        let id: String
        let x: Double
        let y: Double
    }

    private var folder: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("AliceNotch", isDirectory: true)
    }

    private func write() {
        guard let dir = folder else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        if mapDirty { renderMapImages(into: dir) }

        let pinned = Prefs.pinnedScenarios
        let ordered = store.scenarios.filter { pinned.contains($0.id) }
            .sorted { (pinned.firstIndex(of: $0.id) ?? 0) < (pinned.firstIndex(of: $1.id) ?? 0) }
            + store.scenarios.filter { !pinned.contains($0.id) }

        if store.lastRunScenario != doneID {
            doneID = store.lastRunScenario
            doneAt = doneID == nil ? nil : Date().timeIntervalSince1970
        }

        let snapshot = Snapshot(
            connected: store.isConnected,
            scenarios: ordered.map {
                .init(id: $0.id, name: $0.name, icon: $0.symbol,
                      active: $0.isActive, pinned: pinned.contains($0.id))
            },
            running: store.runningScenario,
            done: doneID,
            doneAt: doneAt,
            devices: widgetDevices(),
            map: mapStamp > 0 ? .init(square: mapSpots.square, wide: mapSpots.wide, stamp: mapStamp) : nil
        )
        guard let data = try? JSONEncoder().encode(snapshot), data != lastData else { return }
        lastData = data
        try? data.write(to: dir.appendingPathComponent("widget.json"), options: .atomic)
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// Устройства для виджетов: закреплённые — первыми (в порядке закрепления), потом остальные с вкл/выкл, потом датчики
    private func widgetDevices() -> [Snapshot.Device] {
        let pinned = Prefs.pinnedDevices
        let all = store.displayDevices
        let pinnedItems = pinned.compactMap { id in all.first { $0.id == id } }
        // Без закреплённых: сначала свет, потом шторы и климат, техника, а голые выключатели и розетки — в конце
        func rank(_ d: HomeStore.DeviceItem) -> Int {
            let t = d.type.replacingOccurrences(of: "devices.types.", with: "")
            if d.isOn == nil { return 9 }
            if t.hasPrefix("light") { return 0 }
            if t.hasPrefix("openable.curtain") { return 1 }
            if t.hasPrefix("humidifier") || t.hasPrefix("purifier") || t.hasPrefix("thermostat") || t.hasPrefix("ventilation") { return 2 }
            if t.hasPrefix("switch") || t.hasPrefix("socket") || t == "other" { return 5 }
            if d.isLock { return 6 }
            return 3
        }
        let rest = all.filter { !pinned.contains($0.id) }
            .enumerated()
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
            .map(\.element)
        let ordered = pinnedItems + rest
        return ordered.map { d in
            let kind: String
            if d.isOn == nil { kind = "sensor" }
            else if d.isLock { kind = "lock" }
            else if d.stateless { kind = "press" }
            else { kind = "toggle" }

            var detail: String
            if d.isOn == nil {
                detail = d.sensors.prefix(2).map(\.valueText).joined(separator: " · ")
            } else if d.stateless {
                detail = d.split ? "\(d.actionWords.on) / \(d.actionWords.off)" : "Нажать"
            } else if d.isOn == true, let b = d.brightness {
                detail = "\(Format.number(b))%"
            } else {
                detail = d.isOn == true ? d.stateWords.on : d.stateWords.off
            }
            if detail.isEmpty { detail = "—" }

            var color: String?
            if d.isOn == true, let c = d.color?.current {
                if case .scene = c {
                    color = nil   // у сцены своего цвета нет
                } else {
                    let (r, g, b) = c.rgb
                    color = String(format: "#%02x%02x%02x", Int(r * 255), Int(g * 255), Int(b * 255))
                }
            }
            return .init(id: d.id, name: d.name, icon: d.tileIcon, room: d.roomName, kind: kind,
                         on: d.stateless ? nil : d.isOn, detail: detail, color: color,
                         pinned: pinned.contains(d.id))
        }
    }

    /// Снимки карты: квадратный (маленький и большой виджет) и широкий (средний)
    private func renderMapImages(into dir: URL) {
        guard let renderMap else { return }
        guard let square = renderMap(CGSize(width: 720, height: 720)),
              let wide = renderMap(CGSize(width: 760, height: 352)) else { return }   // панель открыта — позже
        do {
            try square.png.write(to: dir.appendingPathComponent("map-square.png"), options: .atomic)
            try wide.png.write(to: dir.appendingPathComponent("map-wide.png"), options: .atomic)
        } catch {
            log.error("app: map write failed \(error.localizedDescription, privacy: .public)")
            return
        }
        mapSpots = (square.spots.map { Spot(id: $0.id, x: $0.x, y: $0.y) },
                    wide.spots.map { Spot(id: $0.id, x: $0.x, y: $0.y) })
        mapStamp = Date().timeIntervalSince1970
        mapDirty = false
    }
}
