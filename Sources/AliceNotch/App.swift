import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store: HomeStore
    private var settings: SettingsWindowController!
    private var notch: NotchController!
    private var statusItem: StatusItemController!

    override init() {
        store = HomeStore()
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        settings = SettingsWindowController(store: store)
        let openSettings: () -> Void = { [weak self] in self?.settings.show() }
        notch = NotchController(store: store, openSettings: openSettings)
        statusItem = StatusItemController(store: store, notch: notch, openSettings: openSettings)

        if store.isConnected {
            Task { await store.refresh() }
        }
        statusItem.showOnboardingIfNeeded()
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
