import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store: HomeStore
    private var mainWindow: MainWindowController!
    private var notch: NotchController!
    private var statusItem: StatusItemController!
    /// Виджет «Сценарии»: файл с данными, запуск сценариев из виджета, ссылки alicenotch://
    private let widgets: WidgetBridge

    override init() {
        store = HomeStore()
        widgets = WidgetBridge(store: store)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()
        let openSettings: () -> Void = { [weak self] in self?.mainWindow.show() }
        notch = NotchController(store: store, openSettings: openSettings)
        statusItem = StatusItemController(store: store, notch: notch, openSettings: openSettings)
        mainWindow = MainWindowController(
            store: store,
            planModel: { [unowned self] in self.statusItem.planModel },
            openPanel: { [weak self] in self?.notch.expand(pinned: true) },
            closePanel: { [weak self] in self?.notch.collapse() },
            showOnboarding: { [weak self] in self?.statusItem.showOnboarding() }
        )
        widgets.openPanel = { [weak self] in self?.notch.expand(pinned: true) }
        notch.onCollapse = { [weak self] in self?.widgets.panelCollapsed() }
        notch.onPlanChanged = { [weak self] in self?.widgets.invalidateMap() }
        widgets.renderMap = { [weak self] size in self?.notch.widgetMapSnapshot(size: size) }
        widgets.runDemo = { [weak self] in self?.notch.runDemo() }

        if store.isConnected {
            Task { await store.refresh() }
        }
        statusItem.showOnboardingIfNeeded()
    }

    /// Повторный запуск уже работающего приложения (клик по иконке в «Программах» или Dock) — открываем главное окно
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        mainWindow.show()
        return false
    }

    @objc private func showMainWindow() {
        mainWindow.show()
    }

    /// Главное меню: видно, пока открыто главное окно. Без него в полях ввода не работают ⌘C/⌘V, а окно не закрыть по ⌘W.
    private func installMainMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        let settings = NSMenuItem(title: "Настройки…", action: #selector(showMainWindow), keyEquivalent: ",")
        settings.target = self
        appMenu.addItem(settings)
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "Скрыть", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"))
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "Завершить «Алиса в чёлке»", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Правка")
        editMenu.addItem(NSMenuItem(title: "Отменить", action: Selector(("undo:")), keyEquivalent: "z"))
        editMenu.addItem(NSMenuItem(title: "Повторить", action: Selector(("redo:")), keyEquivalent: "Z"))
        editMenu.addItem(.separator())
        editMenu.addItem(NSMenuItem(title: "Вырезать", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "Скопировать", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "Вставить", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "Выбрать всё", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editItem.submenu = editMenu
        main.addItem(editItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Окно")
        windowMenu.addItem(NSMenuItem(title: "Закрыть", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        windowMenu.addItem(NSMenuItem(title: "Свернуть", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        windowItem.submenu = windowMenu
        main.addItem(windowItem)

        NSApp.mainMenu = main
        NSApp.windowsMenu = windowMenu
    }

    /// Ссылки из виджета: alicenotch://run/<id> — запустить сценарий, alicenotch://open — открыть панель
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { widgets.handle(url) }
    }
}

@main
@MainActor
enum AliceNotchApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)   // без иконки в Dock
        app.run()
        withExtendedLifetime(delegate) {}
    }
}
