import AppKit
import SceneKit
import SwiftUI

/// SCNView, который сам обрабатывает мышь: клик, перетаскивание, наведение.
final class MapSCNView: SCNView {
    var onClick: ((NSPoint, Int) -> Void)?
    /// Нажатие: вернуть true, если дальше тянем (штору)
    var onPress: ((NSPoint) -> Bool)?
    var onPressDrag: ((NSPoint) -> Void)?
    var onPressEnd: ((NSPoint, Bool) -> Void)?
    var onDrag: ((CGFloat) -> Void)?
    var onDragEnd: ((CGFloat) -> Void)?
    private var velocity: CGFloat = 0
    private var lastDragTime: TimeInterval = 0
    private var capturing = false
    var onHover: ((NSPoint?) -> Void)?
    var onResize: ((CGSize) -> Void)?
    private var downPoint: NSPoint?
    private var dragged = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        downPoint = point
        dragged = false
        velocity = 0
        lastDragTime = 0
        capturing = event.modifierFlags.intersection([.option, .command, .control]).isEmpty && (onPress?(point) ?? false)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = downPoint else { return }
        let point = convert(event.locationInWindow, from: nil)
        if !dragged, abs(point.x - start.x) + abs(point.y - start.y) > 3 { dragged = true }
        if dragged, capturing { onPressDrag?(point) }
        if dragged, !capturing {
            onDrag?(event.deltaX)
            let dt = max(event.timestamp - lastDragTime, 0.001)
            if lastDragTime > 0 { velocity = 0.6 * velocity + 0.4 * event.deltaX / CGFloat(dt) }
            lastDragTime = event.timestamp
            NSCursor.closedHand.set()
        }
    }

    override func mouseUp(with event: NSEvent) {
        if capturing {
            capturing = false
            let start = downPoint ?? convert(event.locationInWindow, from: nil)
            downPoint = nil
            onPressEnd?(start, dragged)
            dragged = false
            return
        }
        // ⌥ или ⌘ + клик — как правый клик: открыть настройки устройства
        let alt = !event.modifierFlags.intersection([.option, .command, .control]).isEmpty
        if !dragged, let start = downPoint { onClick?(start, alt ? 2 : 1) }
        // Бросок: если мышь ещё двигалась в момент отпускания — докручиваем по инерции
        if dragged, event.timestamp - lastDragTime < 0.08 { onDragEnd?(velocity) }
        downPoint = nil
        dragged = false
    }

    override func rightMouseUp(with event: NSEvent) {
        onClick?(convert(event.locationInWindow, from: nil), 2)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: bounds,
                                       options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        onHover?(convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        onHover?(nil)
        NSCursor.arrow.set()
    }

    override func layout() {
        super.layout()
        onResize?(bounds.size)
    }
}

@MainActor
struct HomeSceneView: NSViewRepresentable {
    let home: HomeScene
    let openDetail: (String) -> Void

    func makeNSView(context: Context) -> MapSCNView {
        let view = MapSCNView(frame: .zero, options: nil)
        view.scene = home.scene
        view.pointOfView = home.cameraNode
        view.backgroundColor = .clear
        view.allowsCameraControl = false
        view.antialiasingMode = .multisampling4X
        view.preferredFramesPerSecond = 60
        view.isPlaying = true
        view.rendersContinuously = false

        let home = self.home
        let openDetail = self.openDetail
        view.onClick = { [weak view] point, clicks in
            guard let view else { return }
            let results = view.hitTest(point, options: nil)
            if clicks >= 2, let id = home.open(results) {
                openDetail(id)
            } else if clicks < 2 {
                home.click(results, openDetail: openDetail)
            }
        }
        view.onDrag = { dx in home.rotate(by: Double(dx) * 0.012) }
        view.onDragEnd = { v in home.fling(velocity: Double(v)) }
        // Шторы: тянем от середины к краю — открываем, к середине — закрываем
        final class DragState { var curtain: Int? }
        let drag = DragState()
        view.onPress = { [weak view] point in
            guard let view, let i = home.curtainIndex(for: view.hitTest(point, options: nil)) else { return false }
            drag.curtain = i
            return true
        }
        view.onPressDrag = { [weak view] point in
            guard let view, let i = drag.curtain, let (a, b) = home.curtainEnds(i) else { return }
            let pa = view.projectPoint(a), pb = view.projectPoint(b)
            let center = (pa.x + pb.x) / 2, half = max(abs(pb.x - pa.x) / 2, 1)
            home.dragCurtain(i, fraction: Double(min(1, max(0, abs(point.x - center) / half))))
            NSCursor.resizeLeftRight.set()
        }
        view.onPressEnd = { [weak view] point, dragged in
            guard let i = drag.curtain else { return }
            drag.curtain = nil
            if dragged {
                home.endCurtainDrag(i)
            } else if let view {
                home.click(view.hitTest(point, options: nil), openDetail: openDetail)
            }
        }
        view.onHover = { [weak view] point in
            guard let view, let point else {
                home.setHover(device: nil, room: nil)
                return
            }
            let results = view.hitTest(point, options: nil)
            let index = home.deviceIndex(for: results)
            let room = index == nil ? home.roomName(for: results) : nil
            home.setHover(device: index, room: room)
            if let index, home.isCurtain(index) {
                NSCursor.resizeLeftRight.set()
            } else {
                (index != nil || room != nil ? NSCursor.pointingHand : NSCursor.arrow).set()
            }
        }
        view.onResize = { size in
            guard size.height > 0 else { return }
            home.setAspect(size.width / size.height)
        }
        return view
    }

    func updateNSView(_ nsView: MapSCNView, context: Context) {}
}

/// Карта квартиры с подсказками поверх
struct HomeMapPanel: View {
    @ObservedObject var home: HomeScene
    @ObservedObject var store: HomeStore
    @ObservedObject var model: NotchModel

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(RadialGradient(colors: [Color(red: 0.16, green: 0.15, blue: 0.24), Color(red: 0.06, green: 0.06, blue: 0.09)],
                                     center: .center, startRadius: 10, endRadius: 260))
            HomeSceneView(home: home) { id in model.openDetail(store.displayID(for: id)) }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                if let i = home.hovered {
                    Text(home.label(for: i))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .frame(height: 22)
                        .background(Capsule().fill(Color.black.opacity(0.55)))
                        .transition(.opacity)
                } else if let room = home.hoveredRoom {
                    Text(room)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .frame(height: 22)
                        .background(Capsule().fill(Color.black.opacity(0.55)))
                } else if let room = store.rooms.first(where: { $0.id == store.selectedRoomID }) {
                    Text(room.name)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .frame(height: 22)
                        .background(Capsule().fill(NotchLayout.accent.opacity(0.8)))
                }
            }
            .padding(10)
            .animation(.easeOut(duration: 0.12), value: home.hovered)
            .animation(.easeOut(duration: 0.12), value: home.hoveredRoom)
            .allowsHitTesting(false)

            HStack(spacing: 6) {
                Spacer()
                MapButton(symbol: home.topView ? "cube" : "square.grid.3x3.square",
                          help: home.topView ? "Объёмный вид" : "Вид сверху") { home.toggleTopView() }
                MapButton(symbol: "arrow.counterclockwise", help: "Вернуть ракурс") { home.resetView() }
            }
            .padding(8)

            // Внизу карты — фасты маленькими кнопками
            VStack(spacing: 6) {
                if home.isDemo {
                    Text("демо-квартира · свой план: настройки → «Квартира»")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.white.opacity(0.35))
                        .allowsHitTesting(false)
                }
                FastDock(store: store)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, 10)
        }
    }
}

/// Под картой: фасты и выбранные сценарии Алисы — маленькие круглые кнопки, запуск в один клик
struct FastDock: View {
    @ObservedObject var store: HomeStore
    @AppStorage(Prefs.dockScenariosKey) private var dockRaw = ""
    @State private var hovered: String?

    /// Сколько кнопок помещается под картой
    private let limit = 8

    var body: some View {
        let docked = Prefs.parsePinned(dockRaw)
        let fasts = store.scenarios.filter(\.isFast)
        let alice = docked.compactMap { id in store.scenarios.first { $0.id == id && !$0.isFast } }
        let all = fasts + alice
        let shown = Array(all.prefix(limit))
        let addable = store.scenarios.filter { !$0.isFast && !docked.contains($0.id) }

        VStack(spacing: 5) {
            if let id = hovered, let item = all.first(where: { $0.id == id }) {
                Text(item.name.isEmpty ? "Фаст" : item.name)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(Capsule().fill(Color.black.opacity(0.6)))
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
            HStack(spacing: 6) {
                ForEach(shown) { item in
                    FastDockButton(
                        icon: item.symbol,
                        isFast: item.isFast,
                        active: item.isActive,
                        running: store.runningScenario == item.id,
                        done: store.lastRunScenario == item.id,
                        busy: store.runningScenario != nil
                    ) {
                        if store.runningScenario == item.id && item.isFast {
                            store.cancelFast()
                        } else {
                            Task { await store.runScenario(item.id) }
                        }
                    }
                    .onHover { inside in
                        if inside {
                            hovered = item.id
                        } else if hovered == item.id {
                            hovered = nil
                        }
                    }
                    .contextMenu {
                        if item.isFast {
                            Button("Изменить фаст…") { MainWindowController.request(item.id) }
                            Button("Удалить фаст", role: .destructive) {
                                store.deleteFast(String(item.id.dropFirst(Fast.scenarioPrefix.count)))
                            }
                        } else {
                            Button("Убрать из-под карты") { Prefs.toggleDock(item.id) }
                        }
                    }
                }
                Menu {
                    Button("Новый фаст…") { MainWindowController.request("fast:new") }
                    if all.count > limit {
                        Button("Все фасты…") { MainWindowController.request(MainSection.fasts.rawValue) }
                    }
                    if !addable.isEmpty {
                        Divider()
                        Section("Сценарий Алисы под карту") {
                            ForEach(addable) { sc in
                                Button(sc.name) { Prefs.toggleDock(sc.id) }
                            }
                        }
                    }
                } label: {
                    Image(systemName: all.count > limit ? "ellipsis" : "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.8))
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.black.opacity(0.45)))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Новый фаст или сценарий Алисы под карту")
            }
        }
        .animation(.easeOut(duration: 0.12), value: hovered)
    }
}

struct FastDockButton: View {
    let icon: String
    /// Фаст — с фиолетовой обводкой; сценарий Алисы — с белой
    let isFast: Bool
    let active: Bool
    let running: Bool
    let done: Bool
    /// Сейчас выполняется какой-то сценарий — новые не запускаем
    let busy: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(done
                    ? AnyShapeStyle(LinearGradient(colors: [NotchLayout.accent, NotchLayout.accentDeep],
                                                   startPoint: .topLeading, endPoint: .bottomTrailing))
                    : AnyShapeStyle(Color.black.opacity(hovering ? 0.7 : 0.5)))
                Circle().strokeBorder((isFast ? NotchLayout.accent : Color.white).opacity(hovering ? 0.95 : 0.45), lineWidth: 1)
                if running {
                    ProgressView().controlSize(.small).scaleEffect(0.55)
                } else {
                    Image(systemName: done ? "checkmark" : icon)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(hovering || done ? 1 : 0.85))
                }
            }
            .frame(width: 30, height: 30)
            .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        .disabled((busy && !(running && isFast)) || !active)
        .help(running && isFast ? "Остановить" : "")
        .opacity(active ? 1 : 0.4)
        .onHover { hovering = $0 }
    }
}

struct MapButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(hovering ? 1 : 0.75))
                .frame(width: 26, height: 26)
                .background(Circle().fill(Color.black.opacity(hovering ? 0.6 : 0.4)))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}
