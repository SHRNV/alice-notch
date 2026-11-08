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

    /// Режим разработки: если рядом лежат исходники, сохраняем туда снимки 3D-карты
    private func writeDevPreviews() {
        let dev = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Claude/Projects/Умный дом/AliceNotch", isDirectory: true)
        guard home != nil, FileManager.default.fileExists(atPath: dev.path) else { return }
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
        model.pinned = false
        model.detailDeviceID = nil
        model.showDevices = false
        suppressHover = notchHoverRect.contains(NSEvent.mouseLocation)
        panel.ignoresMouseEvents = true
        refreshTimer?.invalidate()
        refreshTimer = nil
    }
}
