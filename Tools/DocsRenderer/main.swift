import AppKit
import SceneKit
import SwiftUI
import WidgetKit

// Рисует картинки для README из настоящих видов приложения. Запускать через scripts/render-docs.sh.
// Аргументы: <папка для PNG> <папка для кадров ролика>

// MARK: - Съёмка своих окон

/// Снимок собственного окна вместе с 3D-сценой. Разрешение «Запись экрана» для своих окон не нужно.
/// Функция помечена устаревшей и скрыта из SDK, поэтому берём её по имени.
private typealias WindowImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
private let windowImage: WindowImage = {
    guard let symbol = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage") else {
        fatalError("CGWindowListCreateImage недоступна в этой версии macOS")
    }
    return unsafeBitCast(symbol, to: WindowImage.self)
}()

/// Вне экрана SCNView сам кадры не рисует: рендерим его сцену отдельно и кладём картинку поверх его слоя
@MainActor
private final class MapPainter {
    static let shared = MapPainter()
    private let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
    private let picture = CALayer()

    func paint(in window: NSWindow) {
        guard let view = window.contentView.flatMap(find), view.bounds.width > 1, let host = view.layer else { return }
        renderer.scene = view.scene
        renderer.pointOfView = view.pointOfView
        let size = CGSize(width: view.bounds.width * 2, height: view.bounds.height * 2)
        let image = renderer.snapshot(atTime: CACurrentMediaTime(), with: size, antialiasingMode: .multisampling4X)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if picture.superlayer !== host { host.addSublayer(picture) }
        picture.frame = host.bounds
        picture.contents = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        CATransaction.commit()
        CATransaction.flush()
    }

    private func find(_ view: NSView) -> MapSCNView? {
        (view as? MapSCNView) ?? view.subviews.lazy.compactMap { self.find($0) }.first
    }
}

@MainActor
private func capture(_ window: NSWindow) -> CGImage? {
    MapPainter.shared.paint(in: window)
    // optionIncludingWindow = 8; boundsIgnoreFraming | bestResolution = 1 | 8
    return windowImage(.null, 8, UInt32(window.windowNumber), 9)?.takeRetainedValue()
}

private func half(_ image: CGImage) -> CGImage? {
    let context = CGContext(data: nil, width: image.width / 2, height: image.height / 2, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    context?.interpolationQuality = .high
    context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width / 2, height: image.height / 2))
    return context?.makeImage()
}

private func write(_ image: CGImage?, to url: URL) {
    guard let image, let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
        fatalError("Не удалось снять \(url.lastPathComponent)")
    }
    try! png.write(to: url)
}

private func pause(_ seconds: Double) async {
    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
}

/// Окно за пределами экрана: ничего не мелькает перед глазами
private final class OffscreenWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override var canBecomeKey: Bool { true }
}

@MainActor
private func show<V: View>(_ view: V, size: CGSize, titled: Bool = false) -> NSWindow {
    let window = OffscreenWindow(contentRect: NSRect(origin: .zero, size: size),
                                 styleMask: titled ? [.titled, .closable, .miniaturizable, .resizable] : [.borderless],
                                 backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.title = "Алиса в чёлке"
    window.hasShadow = false
    window.isOpaque = false
    window.backgroundColor = titled ? .windowBackgroundColor : .clear
    window.appearance = NSAppearance(named: titled ? .aqua : .darkAqua)
    let hosting = NSHostingView(rootView: view.frame(maxWidth: .infinity, maxHeight: .infinity))
    hosting.sizingOptions = []   // размер задаёт окно, а не содержимое
    window.contentView = hosting
    window.setContentSize(size)
    window.setFrameOrigin(NSPoint(x: -20_000, y: 0))
    window.orderFrontRegardless()
    return window
}

// MARK: - Декорации

private struct Wallpaper: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.20, green: 0.15, blue: 0.42), Color(red: 0.42, green: 0.29, blue: 0.66)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
}

/// Верх экрана MacBook: обои, строка меню и чёлка с панелью
private struct Stage: View {
    let model: NotchModel
    let store: HomeStore
    let home: HomeScene

    var body: some View {
        ZStack(alignment: .top) {
            Wallpaper()
            HStack(spacing: 16) {
                Image(systemName: "apple.logo")
                Spacer()
                Text("21:30")
            }
            .font(.system(size: 13))
            .foregroundStyle(.white)
            .padding(.horizontal, 18)
            .frame(height: 32)
            .background(Color.black.opacity(0.18))
            NotchRootView(model: model, store: store, home: home, openSettings: {})
        }
        .frame(width: 960, height: 460)
        .clipped()
    }
}

private struct WidgetFrame<Content: View>: View {
    let size: CGSize
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(14)
            .frame(width: size.width, height: size.height)
            .background(LinearGradient(colors: [Color(red: 0.13, green: 0.10, blue: 0.20), Color(red: 0.05, green: 0.04, blue: 0.08)],
                                       startPoint: .top, endPoint: .bottom))
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
    }
}

private struct WidgetsStage: View {
    let entry: HomeEntry

    var body: some View {
        ZStack {
            Wallpaper()
            HStack(alignment: .top, spacing: 20) {
                WidgetFrame(size: CGSize(width: 348, height: 344)) {
                    MapWidgetView(entry: entry).environment(\.docsWidgetFamily, .systemLarge)
                }
                VStack(spacing: 20) {
                    WidgetFrame(size: CGSize(width: 348, height: 162)) {
                        DevicesWidgetView(entry: entry).environment(\.docsWidgetFamily, .systemMedium)
                    }
                    WidgetFrame(size: CGSize(width: 348, height: 162)) {
                        ScenariosWidgetView(entry: entry).environment(\.docsWidgetFamily, .systemMedium)
                    }
                }
            }
        }
        .environment(\.colorScheme, .dark)
    }
}

// MARK: - Сценарий съёмки

@MainActor
private func render(images: URL, frames: URL) async {
    let store = HomeStore()
    store.saveFast(DemoHome.fast)
    Prefs.pinnedScenarios = ["sc-movie", "sc-home"]
    await store.refresh()
    precondition(store.devices.count == 12, "Демо-дом не загрузился: \(store.errorMessage ?? "?")")

    guard let home = HomeScene(store: store), home.isDemo else { fatalError("Нужна встроенная демо-квартира") }
    NotchLayout.mapEnabled = true
    let model = NotchModel()
    model.notchSize = CGSize(width: 190, height: 32)
    let stage = show(Stage(model: model, store: store, home: home), size: CGSize(width: 960, height: 460))
    /// Анимации сцены идут, только пока её рисуют, поэтому перед снимком прогоняем несколько кадров
    func shoot(_ name: String) async {
        for _ in 0..<25 { _ = capture(stage); await pause(0.04) }
        write(capture(stage), to: images.appendingPathComponent(name))
    }
    func ui(_ change: () -> Void) { withAnimation(.spring(response: 0.45, dampingFraction: 0.85), change) }

    await pause(1)
    model.isExpanded = true
    await pause(1)
    await shoot("panel-scenarios.png")
    ui { model.showDevices = true }
    await shoot("panel-devices.png")
    ui { model.openDetail("tv-strip") }
    await shoot("panel-detail.png")
    model.detailDeviceID = nil
    model.showDevices = false
    home.toggleTopView()
    await shoot("panel-top-view.png")
    home.resetView()
    model.isExpanded = false
    await pause(1.5)

    // Ролик: кадры с отметкой времени, склеивает make-demo.py
    var filming = true
    let started = Date()
    let film = Task { @MainActor in
        while filming {
            let tick = Date()
            if let image = capture(stage) {
                write(half(image), to: frames.appendingPathComponent(String(format: "%06d.png", Int(tick.timeIntervalSince(started) * 1000))))
            }
            await pause(max(0.002, 1.0 / 15 - Date().timeIntervalSince(tick)))
        }
    }
    await pause(0.7)
    model.isExpanded = true
    await pause(1.3)
    for _ in 0..<70 { home.rotate(by: 2 * .pi / 70); await pause(0.04) }
    await pause(0.4)
    await store.turnOffAll()
    await pause(1)
    for id in ["chandelier", "tv-strip", "kitchen-strip", "bedroom-light", "hall-light", "bath-light"] {
        await store.setPower(id, on: true)
        await pause(0.45)
    }
    await pause(0.5)
    ui { model.showDevices = true }
    await pause(1.2)
    ui { model.openDetail("tv-strip") }
    await pause(0.9)
    for hue in [200.0, 120, 30, 320] {
        await store.setColor("tv-strip", .hsv(h: hue, s: 90, v: 100))
        await pause(0.55)
    }
    ui { model.detailDeviceID = nil; model.showDevices = false }
    await pause(0.9)
    await store.setRange("curtains", instance: "open", value: 100)
    await pause(0.9)
    model.isExpanded = false
    await pause(0.8)
    filming = false
    await film.value
    stage.close()

    // Главное окно
    let windowModel = MainWindowModel()
    let plan = PlanLoaderModel(onPlanChanged: {}, onExportDevices: {})
    let main = show(MainView(store: store, model: windowModel, plan: plan, planInstalled: {}, showOnboarding: {}),
                    size: CGSize(width: 900, height: 640), titled: true)
    windowModel.draft = DemoHome.fast
    await pause(1.5)
    write(capture(main), to: images.appendingPathComponent("window-fast.png"))
    windowModel.draft = nil
    windowModel.section = .plan
    await pause(1.5)
    write(capture(main), to: images.appendingPathComponent("window-plan.png"))
    main.close()

    // Виджеты: данные пишет настоящий WidgetBridge
    let bridge = WidgetBridge(store: store)
    bridge.renderMap = { home.widgetSnapshot(size: $0) }
    await pause(2.5)
    guard let snapshot = WidgetSnapshot.load(), snapshot.map != nil else { fatalError("Нет данных для виджетов") }
    let entry = HomeEntry(date: Date(), snapshot: snapshot, doneID: nil, isPreview: false)
    let widgets = show(WidgetsStage(entry: entry), size: CGSize(width: 796, height: 424))
    await pause(1.5)
    write(capture(widgets), to: images.appendingPathComponent("widgets.png"))
    widgets.close()
    withExtendedLifetime(bridge) {}
}

// MARK: - Запуск

let arguments = CommandLine.arguments
guard arguments.count >= 3, let sandbox = ProcessInfo.processInfo.environment["ALICENOTCH_DOCS_HOME"] else {
    fatalError("Запускайте через scripts/render-docs.sh")
}
// Страховка: настоящие настройки, план и фасты пользователя трогать нельзя
let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
precondition(support.resolvingSymlinksInPath().path.hasPrefix(URL(fileURLWithPath: sandbox).resolvingSymlinksInPath().path),
             "Домашняя папка не изолирована: \(support.path)")
URLProtocol.registerClass(OfflineAPI.self)

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
Task { @MainActor in
    await render(images: URL(fileURLWithPath: arguments[1]), frames: URL(fileURLWithPath: arguments[2]))
    exit(0)
}
app.run()
