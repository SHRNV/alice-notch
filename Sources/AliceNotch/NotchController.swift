import AppKit
import SwiftUI

/// Прозрачная панель поверх строки меню, которая «выезжает» из чёлки.
final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    // Не даём системе сдвинуть окно ниже строки меню
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Клик срабатывает сразу, даже если панель не в фокусе.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class NotchController {
    let model: NotchModel
    private let store: HomeStore
    private var home: HomeScene?
    private var hosting: FirstMouseHostingView<NotchRootView>?
    private let openSettings: () -> Void
    private var panel: NotchPanel!
    private var screen: NSScreen?
    private var monitors: [Any] = []
    private var expandTask: Task<Void, Never>?
    private var collapseTask: Task<Void, Never>?
    private var refreshTimer: Timer?
    /// Панель закрылась (для виджетов: можно перерисовать снимок карты)
    var onCollapse: (() -> Void)?
    /// Загрузили другой план квартиры
    var onPlanChanged: (() -> Void)?

    /// Окно с запасом под самую большую панель; лишнее прозрачно и не ловит мышь в свёрнутом виде.
    private static let windowSize = CGSize(width: 920, height: 640)

    init(store: HomeStore, openSettings: @escaping () -> Void) {
        self.model = NotchModel()
        self.store = store
        let scene = HomeScene(store: store)
        self.home = scene
        NotchLayout.mapEnabled = scene != nil && Prefs.showMap
        self.openSettings = openSettings
        createPanel()
        layoutForScreen()
        installMonitors()
        writeDevPreviews()
        NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.applyMapPref() }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.layoutForScreen() }
        }
    }

    /// Режим разработки: снимок 3D-карты в папку из переменной окружения ALICENOTCH_PREVIEW_DIR
    private func writeDevPreviews() {
        guard home != nil, let path = ProcessInfo.processInfo.environment["ALICENOTCH_PREVIEW_DIR"] else { return }
        let dev = URL(fileURLWithPath: path, isDirectory: true)
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)   // ждём загрузки устройств
            guard let home = self?.home else { return }
            home.writePreview(to: dev.appendingPathComponent("map-preview.png"))
        }
    }

    // MARK: - Окно

    private func createPanel() {
        let panel = NotchPanel(
            contentRect: NSRect(origin: .zero, size: Self.windowSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.acceptsMouseMovedEvents = true
        panel.ignoresMouseEvents = true

        let hosting = FirstMouseHostingView(rootView: makeRoot())
        self.hosting = hosting
        hosting.frame = NSRect(origin: .zero, size: Self.windowSize)
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        self.panel = panel
    }

    private func makeRoot() -> NotchRootView {
        NotchRootView(model: model, store: store, home: Prefs.showMap ? home : nil, openSettings: { [weak self] in
            self?.collapse()
            self?.openSettings()
        })
    }

    /// Перечитать план квартиры (после загрузки нового файла)
    func reloadPlan() {
        collapse()
        let scene = HomeScene(store: store)
        if scene == nil { store.configureGroups([]) }
        home = scene
        NotchLayout.mapEnabled = scene != nil && Prefs.showMap
        hosting?.rootView = makeRoot()
        onPlanChanged?()
    }

    // MARK: - Демо-ролик

    private var demoTask: Task<Void, Never>?

    /// Сценарий промо-ролика (alicenotch://demo), около 45 секунд. Команды в Яндекс не уходят —
    /// всё меняется только на экране (store.demoMode), в конце состояние возвращается.
    /// Панель: выезд, оборот квартиры, подсветка ламп, свет на карте, сценарий, плитки, карточка
    /// с цветом и яркостью, фильтр комнаты, шторы, вид сверху. Потом панель уезжает — и видно,
    /// как на рабочем столе меняются виджеты.
    func runDemo() {
        demoTask?.cancel()
        demoTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let store = self.store

            func pause(_ seconds: Double) async -> Bool {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                return !Task.isCancelled
            }
            func ui(_ change: () -> Void) {
                withAnimation(.spring(response: 0.45, dampingFraction: 0.85), change)
            }

            // Что показывать — выбираем из настоящего дома
            let display = store.displayDevices
            let lights = display.filter { $0.type.contains("light") && $0.isOn != nil && !$0.stateless }
            let colorLight = lights.first { $0.color?.supportsColor == true } ?? lights.first
            let otherLight = lights.first { $0.id != colorLight?.id }
            let curtain = display.first { d in
                d.type.hasPrefix("devices.types.openable.curtain")
                    && d.controls.contains { if case .range(let r) = $0 { return r.instance == "open" }; return false }
            }
            let pinned = Prefs.pinnedScenarios
            let scenario = pinned.compactMap { id in store.scenarios.first { $0.id == id && $0.isActive } }.first
                ?? store.scenarios.first { $0.isActive }
            let scenario2 = store.scenarios.first { $0.isActive && $0.id != scenario?.id } ?? scenario
            let scenario3 = store.scenarios.first { $0.isActive && $0.id != scenario?.id && $0.id != scenario2?.id } ?? scenario2
            let humidifier = display.first { $0.type.hasPrefix("devices.types.humidifier") && $0.isOn != nil }
            let savedPins = pinned

            func finish() async {
                await store.endDemo()
                Prefs.pinnedScenarios = savedPins
            }

            store.beginDemo()
            NSApp.hideOtherApplications(nil)   // чистый рабочий стол: видны только виджеты
            defer {
                NSApp.unhideAllApplications(nil)
            }
            // Начинаем с выключенного света, чтобы было видно, как он загорается
            for d in [colorLight, otherLight, humidifier].compactMap({ $0 }) { await store.setPower(d.id, on: false) }

            self.collapse()
            guard await pause(1.5) else { await finish(); return }

            // 1. Панель выезжает из чёлки
            self.expand(pinned: true)
            guard await pause(1.2) else { await finish(); return }

            // 2. Полный оборот квартиры
            let steps = 300
            for _ in 0..<steps {
                self.home?.rotate(by: 2 * Double.pi / Double(steps))
                guard await pause(5.0 / Double(steps)) else { await finish(); return }
            }
            guard await pause(0.4) else { await finish(); return }

            // 3. Наведение: лампы подсвечиваются
            for index in self.home?.demoHoverIndices(limit: 4) ?? [] {
                self.home?.setHover(device: index, room: nil)
                guard await pause(0.6) else { await finish(); return }
            }
            self.home?.setHover(device: nil, room: nil)

            // 4. Свет загорается на карте
            if let colorLight {
                await store.setPower(colorLight.id, on: true)
                guard await pause(1.3) else { await finish(); return }
            }

            // 5. Сценарии: запуск в один клик, закрепление (встаёт наверх) и ещё один запуск
            if let scenario {
                await store.runScenario(scenario.id)
                guard await pause(0.6) else { await finish(); return }
            }
            if let scenario2, !Prefs.pinnedScenarios.contains(scenario2.id) {
                ui { Prefs.togglePin(scenario2.id) }
                guard await pause(1.2) else { await finish(); return }
            }
            if let scenario2, scenario2.id != scenario?.id {
                await store.runScenario(scenario2.id)
                guard await pause(0.6) else { await finish(); return }
            }

            // 6. Панель раздвигается до плиток устройств, включаем ещё одну лампу
            ui { self.model.showDevices = true }
            guard await pause(1.4) else { await finish(); return }
            if let otherLight {
                await store.setPower(otherLight.id, on: true)
                guard await pause(1.0) else { await finish(); return }
            }

            // 6б. Увлажнитель: включаем (на карте пар) и задаём влажность в карточке
            if let humidifier {
                await store.setPower(humidifier.id, on: true)
                guard await pause(1.2) else { await finish(); return }
                let humidity = humidifier.controls.compactMap { c -> RangeControl? in
                    if case .range(let r) = c, r.instance == "humidity" { return r }
                    return nil
                }.first
                let mode = humidifier.controls.compactMap { c -> ModeControl? in
                    if case .mode(let m) = c { return m }
                    return nil
                }.first
                if humidity != nil || mode != nil {
                    ui { self.model.openDetail(humidifier.id) }
                    guard await pause(1.0) else { await finish(); return }
                    if humidity != nil {
                        for value in [40.0, 50.0, 60.0] {
                            await store.setRange(humidifier.id, instance: "humidity", value: value)
                            guard await pause(0.6) else { await finish(); return }
                        }
                    }
                    if let mode, let next = mode.modes.first(where: { $0 != mode.value }) {
                        await store.setMode(humidifier.id, instance: mode.instance, value: next)
                        guard await pause(0.9) else { await finish(); return }
                    }
                    ui { self.model.detailDeviceID = nil }
                    guard await pause(0.7) else { await finish(); return }
                }
            }

            // 6в. Быстрый доступ: закреплённые сценарии кнопками в шапке
            if let scenario3 {
                await store.runScenario(scenario3.id)
                guard await pause(0.8) else { await finish(); return }
            }

            // 7. Карточка лампы: цвет и яркость
            if let colorLight {
                ui { self.model.openDetail(colorLight.id) }
                guard await pause(1.2) else { await finish(); return }
                if let control = colorLight.color, control.supportsColor {
                    for hue in [275.0, 200.0, 25.0, 320.0] {
                        await store.setColor(colorLight.id, control.colorValue(hue: hue))
                        guard await pause(0.8) else { await finish(); return }
                    }
                }
                if colorLight.brightness != nil {
                    for value in [25.0, 60.0, 100.0] {
                        await store.setRange(colorLight.id, instance: "brightness", value: value)
                        guard await pause(0.6) else { await finish(); return }
                    }
                }
                ui { self.model.detailDeviceID = nil }
                guard await pause(0.8) else { await finish(); return }
            }

            // 8. Фильтр по комнате
            if let room = colorLight?.roomID {
                ui { store.selectedRoomID = room }
                guard await pause(1.8) else { await finish(); return }
                ui { store.selectedRoomID = nil }
                guard await pause(0.8) else { await finish(); return }
            }

            // 9. Шторы
            if let curtain {
                await store.setRange(curtain.id, instance: "open", value: 85)
                guard await pause(1.6) else { await finish(); return }
                await store.setRange(curtain.id, instance: "open", value: 15)
                guard await pause(1.4) else { await finish(); return }
            }

            // 10. Вид сверху и обратно
            self.home?.toggleTopView()
            guard await pause(2.0) else { await finish(); return }
            self.home?.resetView()
            guard await pause(1.0) else { await finish(); return }

            // 11. Обратно к сценариям, панель уезжает
            ui { self.model.showDevices = false }
            guard await pause(1.0) else { await finish(); return }
            self.collapse()
            guard await pause(2.0) else { await finish(); return }

            // 12. Виджеты на рабочем столе реагируют на изменения
            if let otherLight {
                await store.setPower(otherLight.id, on: false)
                guard await pause(2.2) else { await finish(); return }
            }
            if let scenario2 {
                await store.runScenario(scenario2.id)
                guard await pause(1.0) else { await finish(); return }
            }
            if let colorLight {
                await store.setPower(colorLight.id, on: false)
                guard await pause(2.2) else { await finish(); return }
                await store.setPower(colorLight.id, on: true)
                guard await pause(2.5) else { await finish(); return }
            }

            await finish()
        }
    }

    /// Снимок карты для виджета «Квартира». Только при закрытой панели — живую сцену в этот момент не трогаем.
    func widgetMapSnapshot(size: CGSize) -> (png: Data, spots: [HomeScene.WidgetSpot])? {
        guard !model.isExpanded, let home else { return nil }
        return home.widgetSnapshot(size: size)
    }

    /// Переключили «3D-карту» в настройках — перестраиваем панель
    private func applyMapPref() {
        let enabled = home != nil && Prefs.showMap
        guard enabled != NotchLayout.mapEnabled else { return }
        collapse()
        NotchLayout.mapEnabled = enabled
        hosting?.rootView = makeRoot()
    }

    /// Экран с чёлкой (встроенный дисплей MacBook), иначе — основной.
    private static func preferredScreen() -> NSScreen? {
        NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main ?? NSScreen.screens.first
    }

    private func layoutForScreen() {
        guard let screen = Self.preferredScreen() else { return }
        self.screen = screen

        if screen.safeAreaInsets.top > 0,
           let left = screen.auxiliaryTopLeftArea,
           let right = screen.auxiliaryTopRightArea {
            let width = screen.frame.width - left.width - right.width
            model.notchSize = CGSize(width: max(width, 120), height: screen.safeAreaInsets.top)
        } else {
            // Нет чёлки — рисуем «виртуальную» по центру строки меню
            let menuBar = screen.frame.maxY - screen.visibleFrame.maxY
            model.notchSize = CGSize(width: 190, height: menuBar > 0 ? menuBar : 24)
        }

        let size = Self.windowSize
        let frame = NSRect(
            x: screen.frame.midX - size.width / 2,
            y: screen.frame.maxY - size.height,
            width: size.width,
            height: size.height
        )
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
    }

    // MARK: - Геометрия в экранных координатах

    private var notchHoverRect: NSRect {
        guard let screen else { return .zero }
        let w = model.notchSize.width + 16
        let h = model.notchSize.height
        return NSRect(x: screen.frame.midX - w / 2, y: screen.frame.maxY - h, width: w, height: h + 2)
    }

    private var expandedRect: NSRect {
        guard let screen else { return .zero }
        let w = NotchLayout.shapeWidth(expanded: true, notchWidth: model.notchSize.width, wide: model.isWide)
        let h = NotchLayout.expandedHeight(notchHeight: model.notchSize.height, store: store, model: model)
        return NSRect(x: screen.frame.midX - w / 2, y: screen.frame.maxY - h, width: w, height: h + 2)
    }

    // MARK: - Мышь

    private func installMonitors() {
        let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]

        if let m = NSEvent.addGlobalMonitorForEvents(matching: moves, handler: { [weak self] _ in
            Task { @MainActor in self?.mouseMoved() }
        }) { monitors.append(m) }

        if let m = NSEvent.addLocalMonitorForEvents(matching: moves, handler: { [weak self] event in
            Task { @MainActor in self?.mouseMoved() }
            return event
        }) { monitors.append(m) }

        // Клики в других приложениях / по строке меню
        if let m = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] _ in
            let point = NSEvent.mouseLocation
            Task { @MainActor in self?.mouseClicked(at: point) }
        }) { monitors.append(m) }

        // Клики по прозрачной части нашего окна
        if let m = NSEvent.addLocalMonitorForEvents(matching: clicks, handler: { [weak self] event in
            let point = NSEvent.mouseLocation
            Task { @MainActor in self?.mouseClicked(at: point) }
            return event
        }) { monitors.append(m) }

        // Esc — свернуть
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.keyDown], handler: { [weak self] event in
            if event.keyCode == 53 {
                Task { @MainActor in self?.escapePressed() }
                return nil
            }
            return event
        }) { monitors.append(m) }
    }

    private func mouseMoved() {
        let point = NSEvent.mouseLocation
        if model.isExpanded {
            if expandedRect.insetBy(dx: -12, dy: -12).contains(point) || NSEvent.pressedMouseButtons != 0 {
                // Внутри панели или тянем слайдер — не закрываем
                cancelCollapse()
            } else if !model.pinned {
                scheduleCollapse()
            }
        } else if notchHoverRect.contains(point) {
            if !suppressHover { scheduleExpand() }
        } else {
            suppressHover = false
            expandTask?.cancel()
            expandTask = nil
        }
    }

    /// После ручного закрытия (Esc, клик) не раскрываться снова, пока курсор не уйдёт с чёлки.
    private var suppressHover = false

    private func mouseClicked(at point: NSPoint) {
        if model.isExpanded {
            if !expandedRect.contains(point) { collapse() }
        } else if notchHoverRect.contains(point) {
            suppressHover = false
            expand(pinned: true)
        }
    }

    private func scheduleExpand() {
        guard expandTask == nil else { return }
        expandTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            self?.expandTask = nil
            self?.expand(pinned: false)
        }
    }

    private func scheduleCollapse() {
        guard collapseTask == nil else { return }
        collapseTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            self?.collapseTask = nil
            self?.collapse()
        }
    }

    private func cancelCollapse() {
        collapseTask?.cancel()
        collapseTask = nil
    }

    // MARK: - Открыть / закрыть

    private func escapePressed() {
        if model.detailDeviceID != nil {
            model.detailDeviceID = nil
        } else {
            collapse()
        }
    }

    func toggle() {
        model.isExpanded ? collapse() : expand(pinned: true)
    }

    func expand(pinned: Bool) {
        cancelCollapse()
        model.pinned = pinned
        guard !model.isExpanded else { return }
        panel.ignoresMouseEvents = false
        panel.orderFrontRegardless()
        model.isExpanded = true
        Task { await store.refresh(force: false) }

        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.store.refresh() }
        }
    }

    func collapse() {
        cancelCollapse()
        expandTask?.cancel()
        expandTask = nil
        guard model.isExpanded else { return }
        model.isExpanded = false
        defer { onCollapse?() }
        model.pinned = false
        model.detailDeviceID = nil
        model.showDevices = false
        suppressHover = notchHoverRect.contains(NSEvent.mouseLocation)
        panel.ignoresMouseEvents = true
        refreshTimer?.invalidate()
        refreshTimer = nil
    }
}
