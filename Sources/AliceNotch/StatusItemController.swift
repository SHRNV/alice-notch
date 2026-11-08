import AppKit
import Combine
import UniformTypeIdentifiers

/// Иконка в строке меню: запасной способ управления (и для Mac без чёлки).
@MainActor
final class StatusItemController: NSObject {
    private let statusItem: NSStatusItem
    private let store: HomeStore
    private let notch: NotchController
    private let openSettings: () -> Void
    private var cancellables = Set<AnyCancellable>()
    private lazy var planLoader = PlanLoaderWindowController(
        onPlanChanged: { [weak self] in
            self?.notch.reloadPlan()
            self?.rebuildMenu()
        },
        onExportDevices: { [weak self] in self?.exportDevices() },
        openPanel: { [weak self] in self?.notch.expand(pinned: true) }
    )
    private lazy var onboarding = OnboardingWindowController(
        store: store, plan: planLoader.model,
        onFinish: { [weak self] in self?.notch.expand(pinned: true) }
    )

    /// Мастер первого запуска — если Яндекс не подключён или нет своего плана
    func showOnboardingIfNeeded() {
        onboarding.showIfNeeded()
    }

    init(store: HomeStore, notch: NotchController, openSettings: @escaping () -> Void) {
        self.store = store
        self.notch = notch
        self.openSettings = openSettings
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        if let button = statusItem.button {
            let image = NSImage(systemSymbolName: "house.fill", accessibilityDescription: "Дом с Алисой")
            image?.isTemplate = true
            button.image = image
        }
        rebuildMenu()

        // @Published шлёт значение до изменения — перестраиваем меню на следующем такте
        store.$devices.map { _ in () }
            .merge(with: store.$isConnected.map { _ in () }, store.$pending.map { _ in () }, store.$groups.map { _ in () }, store.$scenarios.map { _ in () })
            .sink { [weak self] _ in
                Task { @MainActor in self?.rebuildMenu() }
            }
            .store(in: &cancellables)

        // Переключили сценарии в настройках — перестраиваем меню
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .sink { [weak self] _ in
                Task { @MainActor in self?.rebuildMenu() }
            }
            .store(in: &cancellables)
    }

    private func rebuildMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false

        menu.addItem(item("Открыть панель", #selector(togglePanel), key: ""))
        menu.addItem(.separator())

        if !store.isConnected {
            menu.addItem(item("Подключить Яндекс…", #selector(showSettings)))
        } else if store.switchableDevices.isEmpty {
            let empty = NSMenuItem(title: store.isLoading ? "Загрузка…" : "Нет устройств", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        } else {
            var isFirst = true
            var lastRoom: String?
            for device in store.switchableDevices {
                if isFirst || lastRoom != device.roomID {
                    if !isFirst { menu.addItem(.separator()) }
                    let header = NSMenuItem(title: device.roomName ?? "Без комнаты", action: nil, keyEquivalent: "")
                    header.isEnabled = false
                    menu.addItem(header)
                    lastRoom = device.roomID
                    isFirst = false
                }
                let entry = item(device.name, #selector(toggleDevice(_:)))
                if device.stateless {
                    // Пульт: без галочки; с двумя кнопками — подменю
                    if device.split {
                        entry.action = nil
                        let sub = NSMenu()
                        for (title, on) in [(device.actionWords.on, true), (device.actionWords.off, false)] {
                            let cmd = item(title, #selector(pressDevice(_:)))
                            cmd.representedObject = [device.id, on ? "on" : "off"]
                            sub.addItem(cmd)
                        }
                        entry.submenu = sub
                    } else {
                        entry.action = #selector(pressDevice(_:))
                    }
                } else {
                    entry.state = device.isOn == true ? .on : .off
                }
                entry.representedObject = device.stateless && !device.split ? ([device.id, "on"] as Any) : (device.id as Any)
                entry.isEnabled = !store.isPending(device.id)
                if let image = NSImage(systemSymbolName: device.tileIcon, accessibilityDescription: nil) {
                    image.isTemplate = true
                    entry.image = image
                }
                entry.indentationLevel = 1
                menu.addItem(entry)
            }
            // Быстрый доступ — закреплённые сценарии прямо в меню
            let pinned = Prefs.showScenarios
                ? Prefs.pinnedScenarios.compactMap { id in store.scenarios.first { $0.id == id } }
                : []
            if !pinned.isEmpty {
                menu.addItem(.separator())
                for sc in pinned {
                    let entry = item(sc.name, #selector(runScenario(_:)))
                    entry.representedObject = sc.id
                    entry.isEnabled = sc.isActive
                    entry.image = NSImage(systemSymbolName: ScenarioRow.icon(for: sc.name), accessibilityDescription: nil)
                    menu.addItem(entry)
                }
            }
            if Prefs.showScenarios, !store.scenarios.isEmpty {
                menu.addItem(.separator())
                let parent = NSMenuItem(title: "Сценарии", action: nil, keyEquivalent: "")
                parent.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
                let sub = NSMenu()
                for sc in store.scenarios {
                    let entry = item(sc.name, #selector(runScenario(_:)))
                    entry.representedObject = sc.id
                    entry.isEnabled = sc.isActive
                    sub.addItem(entry)
                }
                parent.submenu = sub
                menu.addItem(parent)
            }
            menu.addItem(.separator())
            let off = item("Выключить всё", #selector(turnAllOff))
            off.isEnabled = store.displayDevices.contains { $0.isOn == true && $0.turnsOffWithAll }
            menu.addItem(off)
            menu.addItem(item("Обновить", #selector(refresh), key: "r"))
            menu.addItem(item("Сохранить список устройств…", #selector(exportDevices)))
        }

        menu.addItem(.separator())
        let planItem = NSMenuItem(title: "План квартиры", action: nil, keyEquivalent: "")
        planItem.image = NSImage(systemSymbolName: "square.split.bottomrightquarter", accessibilityDescription: nil)
        let planMenu = NSMenu()
        planMenu.addItem(item("Загрузить план…", #selector(loadPlan)))
        if PlanStore.hasCustomPlan {
            planMenu.addItem(item("Показать файл плана в Finder", #selector(revealPlan)))
            planMenu.addItem(item("Вернуть демо-квартиру", #selector(resetPlan)))
        } else {
            let demo = NSMenuItem(title: "Сейчас показана демо-квартира", action: nil, keyEquivalent: "")
            demo.isEnabled = false
            planMenu.addItem(demo)
        }
        planItem.submenu = planMenu
        menu.addItem(planItem)
        menu.addItem(item("Настройки…", #selector(showSettings), key: ","))
        menu.addItem(item("Как начать…", #selector(showOnboarding)))
        menu.addItem(item("Выйти", #selector(quit), key: "q"))
        statusItem.menu = menu
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func togglePanel() { notch.toggle() }
    @objc private func showSettings() { openSettings() }
    @objc private func refresh() { Task { await store.refresh() } }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func exportDevices() {
        Task {
            guard let data = await store.exportDevicesJSON() else {
                store.errorMessage = "Не удалось получить список устройств."
                return
            }
            NSApp.activate(ignoringOtherApps: true)
            let panel = NSSavePanel()
            panel.title = "Список устройств"
            panel.nameFieldStringValue = "alice-devices.json"
            // Папка проекта, если есть (оттуда список читает Claude), иначе рабочий стол
            let project = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Claude/Projects/Умный дом", isDirectory: true)
            panel.directoryURL = FileManager.default.fileExists(atPath: project.path)
                ? project
                : FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            guard panel.runModal() == .OK, let url = panel.url else { return }
            do {
                try data.write(to: url)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                store.errorMessage = "Не удалось сохранить: \(error.localizedDescription)"
            }
        }
    }

    @objc private func turnAllOff() {
        Task { await store.turnOffAll() }
    }

    @objc private func showOnboarding() {
        onboarding.show()
    }

    @objc private func loadPlan() {
        planLoader.show()
    }

    @objc private func revealPlan() {
        NSWorkspace.shared.activateFileViewerSelecting([PlanStore.fileURL])
    }

    @objc private func resetPlan() {
        PlanStore.resetToDemo()
        notch.reloadPlan()
        rebuildMenu()
    }

    @objc private func runScenario(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        Task { await store.runScenario(id) }
    }

    @objc private func toggleDevice(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        // Открыть замок из меню — только после подтверждения
        if let device = store.device(id), device.isLock, device.isOn != true {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "Открыть «\(device.name)»?"
            alert.informativeText = "Замок откроется сразу."
            alert.addButton(withTitle: "Открыть")
            alert.addButton(withTitle: "Отмена")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        Task { await store.toggle(id) }
    }

    @objc private func pressDevice(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String], pair.count == 2 else { return }
        Task { await store.press(pair[0], on: pair[1] == "on") }
    }
}
