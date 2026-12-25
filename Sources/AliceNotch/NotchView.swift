import SwiftUI

// MARK: - Размеры

enum NotchLayout {
    /// Есть ли 3D-карта квартиры (выставляется при запуске)
    static var mapEnabled = false
    static let mapWidth: CGFloat = 360
    static let mapMinHeight: CGFloat = 300
    /// Ширина панели: с картой узкая (сценарии) или широкая (устройства)
    static func panelWidth(wide: Bool) -> CGFloat {
        guard mapEnabled else { return 520 }
        return wide ? 820 : 620
    }
    static let scenarioRowHeight: CGFloat = 40
    static var columns: Int { mapEnabled ? 3 : 4 }
    static let tileHeight: CGFloat = 78
    static let spacing: CGFloat = 10
    static let headerHeight: CGFloat = 30
    static let sectionSpacing: CGFloat = 12
    static let maxRows = 4
    static let maxDetailHeight: CGFloat = 380
    static let horizontalPadding: CGFloat = 18
    static let topGap: CGFloat = 8
    static let bottomPadding: CGFloat = 16
    static let errorHeight: CGFloat = 16

    static let collapsedTopRadius: CGFloat = 6
    static let collapsedBottomRadius: CGFloat = 12
    static let expandedTopRadius: CGFloat = 14
    static let expandedBottomRadius: CGFloat = 28

    static let accent = Color(red: 0.49, green: 0.33, blue: 0.98)       // фиолетовый «Алисы»
    static let accentDeep = Color(red: 0.36, green: 0.22, blue: 0.86)

    static func gridHeight(count: Int) -> CGFloat {
        let rows = max(1, Int(ceil(Double(count) / Double(columns))))
        let shown = min(rows, maxRows)
        return CGFloat(shown) * tileHeight + CGFloat(shown - 1) * spacing
    }

    /// Высота содержимого под чёлкой.
    @MainActor
    static func bodyHeight(store: HomeStore, model: NotchModel) -> CGFloat {
        guard store.isConnected else { return 132 }
        let error = store.errorMessage == nil ? 0 : errorHeight + sectionSpacing
        let inner: CGFloat
        if let id = model.detailDeviceID, store.device(id) != nil {
            inner = headerHeight + sectionSpacing + min(model.detailContentHeight, maxDetailHeight) + error
        } else if !model.devicesMode {
            inner = headerHeight + sectionSpacing + scenarioListHeight(count: scenarioRows(store)) + error
        } else {
            let count = store.visibleDevices.count
            let content = count == 0 ? 96 : gridHeight(count: count)
            inner = headerHeight + sectionSpacing + content + error
        }
        return mapEnabled ? max(mapMinHeight, inner) : inner
    }

    @MainActor
    static func expandedHeight(notchHeight: CGFloat, store: HomeStore, model: NotchModel) -> CGFloat {
        notchHeight + topGap + bodyHeight(store: store, model: model) + bottomPadding
    }

    /// Полная ширина фигуры (с «ушками» сверху).
    static func shapeWidth(expanded: Bool, notchWidth: CGFloat, wide: Bool = true) -> CGFloat {
        expanded
            ? panelWidth(wide: wide) + 2 * expandedTopRadius
            : notchWidth + 2 * collapsedTopRadius
    }

    /// Сколько строк в списке сценариев (0 — пустой список). С 3D-картой фасты показаны иконками под ней,
    /// без карты — строками в списке, и в конце добавляется строка «Новый фаст».
    @MainActor
    static func scenarioRows(_ store: HomeStore) -> Int {
        let count = store.listScenarios.count
        if count == 0 { return 0 }
        return mapEnabled ? count : count + 1
    }

    static func scenarioListHeight(count: Int) -> CGFloat {
        guard count > 0 else { return 96 }
        let rows = CGFloat(count)
        return min(rows * scenarioRowHeight + (rows - 1) * 8, CGFloat(maxRows) * tileHeight + CGFloat(maxRows - 1) * spacing)
    }
}

// MARK: - Фигура «чёлки»: вогнутые углы сверху, скруглённые снизу

struct NotchShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set { topRadius = newValue.first; bottomRadius = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let t = topRadius
        let b = min(bottomRadius, (rect.width - 2 * t) / 2, rect.height / 2)
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addQuadCurve(to: CGPoint(x: rect.minX + t, y: rect.minY + t),
                       control: CGPoint(x: rect.minX + t, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX + t, y: rect.maxY - b))
        p.addQuadCurve(to: CGPoint(x: rect.minX + t + b, y: rect.maxY),
                       control: CGPoint(x: rect.minX + t, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - t - b, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: rect.maxX - t, y: rect.maxY - b),
                       control: CGPoint(x: rect.maxX - t, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - t, y: rect.minY + t))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY),
                       control: CGPoint(x: rect.maxX - t, y: rect.minY))
        p.closeSubpath()
        return p
    }
}

// MARK: - Настройки

enum Prefs {
    static let showScenariosKey = "showScenarios"
    static let showMapKey = "showMap"
    static let onboardingDoneKey = "onboardingDone"
    static let pinnedScenariosKey = "pinnedScenarios"
    /// Сколько сценариев помещается в быстрый доступ
    static let maxPinned = 4

    /// Закреплённые сценарии (id по порядку закрепления)
    static var pinnedScenarios: [String] {
        get { parsePinned(UserDefaults.standard.string(forKey: pinnedScenariosKey) ?? "") }
        set { UserDefaults.standard.set(newValue.joined(separator: ","), forKey: pinnedScenariosKey) }
    }

    static func parsePinned(_ raw: String) -> [String] {
        raw.split(separator: ",").map(String.init)
    }

    static let dockScenariosKey = "dockScenarios"

    /// Сценарии «Дома с Алисой», вынесенные кнопками под 3D-карту рядом с фастами
    static var dockScenarios: [String] {
        get { parsePinned(UserDefaults.standard.string(forKey: dockScenariosKey) ?? "") }
        set { UserDefaults.standard.set(newValue.joined(separator: ","), forKey: dockScenariosKey) }
    }

    static func toggleDock(_ id: String) {
        var list = dockScenarios
        if let i = list.firstIndex(of: id) { list.remove(at: i) } else { list.append(id) }
        dockScenarios = list
    }

    static let pinnedDevicesKey = "pinnedDevices"
    /// Сколько устройств помещается в большой виджет
    static let maxPinnedDevices = 12

    /// Устройства, закреплённые для виджета «Устройства» (id плиток по порядку)
    static var pinnedDevices: [String] {
        get { parsePinned(UserDefaults.standard.string(forKey: pinnedDevicesKey) ?? "") }
        set { UserDefaults.standard.set(newValue.joined(separator: ","), forKey: pinnedDevicesKey) }
    }

    static func togglePinDevice(_ id: String) {
        var pinned = pinnedDevices
        if let i = pinned.firstIndex(of: id) {
            pinned.remove(at: i)
        } else if pinned.count < maxPinnedDevices {
            pinned.append(id)
        }
        pinnedDevices = pinned
    }

    /// Закрепить или открепить сценарий
    static func togglePin(_ id: String) {
        var pinned = pinnedScenarios
        if let i = pinned.firstIndex(of: id) {
            pinned.remove(at: i)
        } else if pinned.count < maxPinned {
            pinned.append(id)
        }
        pinnedScenarios = pinned
    }

    /// Фича-тогл: 3D-карта квартиры в панели (по умолчанию включена)
    static var showMap: Bool {
        UserDefaults.standard.object(forKey: showMapKey) as? Bool ?? true
    }

    static var onboardingDone: Bool {
        get { UserDefaults.standard.bool(forKey: onboardingDoneKey) }
        set { UserDefaults.standard.set(newValue, forKey: onboardingDoneKey) }
    }

    /// Фича-тогл: блок сценариев в панели (по умолчанию включён)
    static var showScenarios: Bool {
        UserDefaults.standard.object(forKey: showScenariosKey) as? Bool ?? true
    }
}

// MARK: - Модель панели

@MainActor
final class NotchModel: ObservableObject {
    @Published var isExpanded = false
    @Published var notchSize = CGSize(width: 200, height: 32)
    /// Открытая карточка устройства (nil — сетка плиток)
    @Published var detailDeviceID: String?
    /// Измеренная высота содержимого карточки
    @Published var detailContentHeight: CGFloat = 0
    /// Справа: false — сценарии (узкая панель), true — устройства (широкая)
    @Published var showDevices = false

    /// Сейчас показываются устройства (выбраны вручную или сценарии отключены в настройках)
    var devicesMode: Bool { showDevices || !Prefs.showScenarios }

    var isWide: Bool { devicesMode || detailDeviceID != nil }

    /// Открыть карточку устройства (панель раздвигается)
    func openDetail(_ id: String) {
        showDevices = true
        detailDeviceID = id
    }
    var pinned = false
}

// MARK: - Корневой вид

struct NotchRootView: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var store: HomeStore
    let home: HomeScene?
    let openSettings: () -> Void

    var body: some View {
        let expanded = model.isExpanded
        let topR = expanded ? NotchLayout.expandedTopRadius : NotchLayout.collapsedTopRadius
        let bottomR = expanded ? NotchLayout.expandedBottomRadius : NotchLayout.collapsedBottomRadius
        let width = NotchLayout.shapeWidth(expanded: expanded, notchWidth: model.notchSize.width, wide: model.isWide)
        let height = expanded
            ? NotchLayout.expandedHeight(notchHeight: model.notchSize.height, store: store, model: model)
            : model.notchSize.height

        ZStack(alignment: .top) {
            NotchShape(topRadius: topR, bottomRadius: bottomR)
                .fill(Color.black)

            if expanded {
                ExpandedView(store: store, model: model, home: home, openSettings: openSettings)
                    .padding(.top, model.notchSize.height + NotchLayout.topGap)
                    .padding(.horizontal, topR + NotchLayout.horizontalPadding)
                    .padding(.bottom, NotchLayout.bottomPadding)
                    .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .top)))
            }
        }
        .frame(width: width, height: height, alignment: .top)
        .clipShape(NotchShape(topRadius: topR, bottomRadius: bottomR))
        .shadow(color: .black.opacity(expanded ? 0.45 : 0), radius: 18, y: 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(.spring(response: 0.42, dampingFraction: 0.8), value: expanded)
        .animation(.spring(response: 0.35, dampingFraction: 0.86), value: height)
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: width)
        .environment(\.colorScheme, .dark)
    }
}

// MARK: - Развёрнутая панель

struct ExpandedView: View {
    @ObservedObject var store: HomeStore
    @ObservedObject var model: NotchModel
    let home: HomeScene?
    let openSettings: () -> Void

    var body: some View {
        if store.isConnected {
            HStack(alignment: .top, spacing: 14) {
                if let home {
                    HomeMapPanel(home: home, store: store, model: model)
                        .frame(width: NotchLayout.mapWidth, height: NotchLayout.bodyHeight(store: store, model: model))
                }
                controls
            }
        } else {
            ConnectPrompt(openSettings: openSettings)
        }
    }

    private var controls: some View {
            VStack(alignment: .leading, spacing: NotchLayout.sectionSpacing) {
                if let id = model.detailDeviceID, store.device(id) != nil {
                    DeviceDetailView(store: store, model: model, deviceID: id)
                        .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                                removal: .opacity))
                } else {
                    header.frame(height: NotchLayout.headerHeight)
                    content
                }
                if let error = store.errorMessage {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color(red: 1, green: 0.55, blue: 0.5))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(height: NotchLayout.errorHeight)
                        .help(error)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .animation(.spring(response: 0.32, dampingFraction: 0.88), value: model.detailDeviceID)
    }

    private var header: some View {
        HStack(spacing: 8) {
            if Prefs.showScenarios {
                ModeSwitch(showDevices: model.showDevices) { devices in
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { model.showDevices = devices }
                }
            }
            if model.devicesMode {
                if Prefs.showScenarios {
                    QuickScenarios(store: store)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        RoomChip(title: "Весь дом", selected: store.selectedRoomID == nil) {
                            store.selectedRoomID = nil
                        }
                        ForEach(store.rooms) { room in
                            RoomChip(title: room.name, selected: store.selectedRoomID == room.id) {
                                store.selectedRoomID = room.id
                            }
                        }
                    }
                }
            } else {
                Text("Сценарии")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
            if model.devicesMode && store.anyVisibleOn {
                HeaderButton(symbol: "power", help: "Выключить всё") {
                    Task { await store.turnOffVisible() }
                }
            }
            if store.isLoading {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.7)
                    .frame(width: 26, height: 26)
            } else {
                HeaderButton(symbol: "arrow.clockwise", help: "Обновить") {
                    Task { await store.refresh() }
                }
            }
            HeaderButton(symbol: "gearshape.fill", help: "Настройки") { openSettings() }
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.devicesMode {
            deviceGrid
        } else {
            ScenarioList(store: store)
                .frame(height: NotchLayout.scenarioListHeight(count: NotchLayout.scenarioRows(store)))
                .transition(.opacity)
        }
    }

    @ViewBuilder
    private var deviceGrid: some View {
        let devices = store.visibleDevices
        if devices.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: store.isLoading ? "hourglass" : "house")
                    .font(.system(size: 22))
                    .foregroundStyle(.white.opacity(0.5))
                Text(store.isLoading ? "Загружаю устройства…" : "Нет устройств")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.6))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 96)
        } else {
            let grid = LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: NotchLayout.spacing), count: NotchLayout.columns),
                spacing: NotchLayout.spacing
            ) {
                ForEach(devices) { device in
                    DeviceTile(device: device,
                               showRoom: store.selectedRoomID == nil,
                               pending: store.isPending(device.id),
                               onTap: { Task { await store.toggle(device.id) } },
                               onOpen: { model.openDetail(device.id) })
                    .contextMenu { WidgetPinMenu(deviceID: device.id) }
                }
            }
            let rows = Int(ceil(Double(devices.count) / Double(NotchLayout.columns)))
            if rows > NotchLayout.maxRows {
                ScrollView(.vertical, showsIndicators: false) { grid }
                    .frame(height: NotchLayout.gridHeight(count: devices.count))
            } else {
                grid
            }
        }
    }
}

// MARK: - Плитка устройства

struct DeviceTile: View {
    let device: HomeStore.DeviceItem
    let showRoom: Bool
    let pending: Bool
    let onTap: () -> Void
    let onOpen: () -> Void
    @State private var hovering = false
    /// Замок: первое нажатие только «взводит», открывает второе
    @State private var armed = false

    private var isOn: Bool { device.isOn == true && !device.stateless }
    private var isSensor: Bool { device.isOn == nil }
    private var hasAlert: Bool { device.sensors.contains(where: \.isAlert) }

    private func tap() {
        if isSensor || (device.stateless && device.split) {
            onOpen()     // датчик — показания; пульт с двумя кнопками — выбрать «вкл» или «выкл»
            return
        }
        if device.isLock && !isOn && !armed {
            armed = true
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                armed = false
            }
            return
        }
        armed = false
        onTap()
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button(action: tap) { tile }
                .buttonStyle(PressableStyle())

            if device.hasDetails && hovering && !pending {
                Button(action: onOpen) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(Color.black.opacity(0.4)))
                }
                .buttonStyle(.plain)
                .padding(6)
                .help("Настройки устройства")
                .transition(.opacity)
            }
        }
        .scaleEffect(hovering ? 1.03 : 1)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .animation(.easeOut(duration: 0.2), value: device.isOn)
        .help(helpText)
    }

    private var tile: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                Image(systemName: device.tileIcon)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(isOn || hasAlert || armed ? Color.white : Color.white.opacity(0.75))
                    .frame(width: 22, height: 22)
                Spacer(minLength: 0)
                if pending {
                    ProgressView().controlSize(.small).scaleEffect(0.55).frame(width: 14, height: 14)
                } else if !isSensor && !device.stateless && !(hovering && device.hasDetails) {
                    Circle()
                        .fill(isOn ? (device.lightColor ?? .white) : Color.white.opacity(0.18))
                        .overlay(Circle().stroke(Color.white.opacity(isOn ? 0.6 : 0), lineWidth: 1))
                        .frame(width: 9, height: 9)
                        .padding(3)
                }
            }
            Spacer(minLength: 4)
            Text(device.name)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
            Text(subtitle)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(isOn || hasAlert ? 0.85 : 0.5))
                .lineLimit(1)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: NotchLayout.tileHeight)
        .background(background)
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var subtitle: String {
        if armed { return "Ещё раз — открыть" }
        var parts: [String] = []
        if device.stateless {
            // Пульт: состояние неизвестно, показываем, что можно сделать
            let words = device.actionWords
            parts.append(device.split ? "\(words.on) / \(words.off)" : "Нажать")
        } else if let on = device.isOn {
            if on, let b = device.brightness {
                parts.append("\(Format.number(b))%")
            } else {
                parts.append(on ? device.stateWords.on : device.stateWords.off)
            }
        }
        let readings = device.sensors.prefix(device.isOn == nil ? 2 : 1).map(\.valueText)
        parts.append(contentsOf: readings)
        if showRoom, let room = device.roomName { parts.append(room) }
        return parts.joined(separator: " · ")
    }

    private var helpText: String {
        if isSensor { return "Показания «\(device.name)»" }
        let words = device.actionWords
        if device.stateless {
            return device.split ? "\(words.on) или \(words.off.lowercased()) «\(device.name)»"
                                : "Отправить команду «\(device.name)»"
        }
        if device.isLock && !isOn { return "Открыть замок — нажмите дважды" }
        return isOn ? "\(words.off) «\(device.name)»" : "\(words.on) «\(device.name)»"
    }

    @ViewBuilder
    private var background: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        if armed {
            shape.fill(LinearGradient(colors: [Color(red: 0.95, green: 0.55, blue: 0.15), Color(red: 0.75, green: 0.35, blue: 0.1)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing))
        } else if hasAlert {
            shape.fill(LinearGradient(colors: [Color(red: 0.85, green: 0.25, blue: 0.25), Color(red: 0.6, green: 0.12, blue: 0.15)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing))
        } else if isOn {
            shape.fill(LinearGradient(colors: [NotchLayout.accent, NotchLayout.accentDeep],
                                      startPoint: .topLeading, endPoint: .bottomTrailing))
        } else {
            shape.fill(Color.white.opacity(hovering ? 0.14 : 0.08))
        }
    }
}

struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

// MARK: - Мелкие элементы

struct RoomChip: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(selected ? Color.black : Color.white.opacity(0.8))
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(Capsule().fill(selected ? Color.white : Color.white.opacity(0.1)))
        }
        .buttonStyle(.plain)
    }
}

struct HeaderButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(hovering ? 1 : 0.75))
                .frame(width: 26, height: 26)
                .background(Circle().fill(Color.white.opacity(hovering ? 0.18 : 0.1)))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

struct ConnectPrompt: View {
    let openSettings: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "house.circle.fill")
                .font(.system(size: 30))
                .foregroundStyle(NotchLayout.accent)
            Text("Подключите «Дом с Алисой»")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
            Button(action: openSettings) {
                Text("Войти через Яндекс")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .frame(height: 28)
                    .background(Capsule().fill(NotchLayout.accent))
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 132)
    }
}

// MARK: - Переключатель «Сценарии / Устройства»

struct ModeSwitch: View {
    let showDevices: Bool
    let onChange: (Bool) -> Void

    var body: some View {
        HStack(spacing: 2) {
            segment(symbol: "sparkles", selected: !showDevices, help: "Сценарии") { onChange(false) }
            segment(symbol: "square.grid.2x2.fill", selected: showDevices, help: "Устройства") { onChange(true) }
        }
        .padding(2)
        .background(Capsule().fill(Color.white.opacity(0.1)))
    }

    private func segment(symbol: String, selected: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(selected ? Color.black : Color.white.opacity(0.75))
                .frame(width: 30, height: 22)
                .background(Capsule().fill(selected ? Color.white : Color.clear))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

// MARK: - Сценарии

struct ScenarioList: View {
    @ObservedObject var store: HomeStore
    @AppStorage(Prefs.pinnedScenariosKey) private var pinnedRaw = ""

    var body: some View {
        let scenarios = store.listScenarios
        if scenarios.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 20))
                    .foregroundStyle(.white.opacity(0.5))
                Text(store.isLoading ? "Загружаю…"
                     : NotchLayout.mapEnabled ? "Сценариев пока нет — создайте их в «Доме с Алисой»" : "Сценариев пока нет")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.6))
                    .multilineTextAlignment(.center)
                if !store.isLoading && !NotchLayout.mapEnabled {
                    Button { MainWindowController.request("fast:new") } label: {
                        Label("Создать фаст", systemImage: "plus")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .frame(height: 24)
                            .background(Capsule().fill(NotchLayout.accent))
                    }
                    .buttonStyle(.plain)
                    .help("Фаст — свой сценарий: шаги с устройствами по порядку")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let pinned = Prefs.parsePinned(pinnedRaw)
            // Закреплённые — сверху, в порядке закрепления; остальные — как в «Доме с Алисой»
            let ordered = scenarios.filter { pinned.contains($0.id) }
                .sorted { (pinned.firstIndex(of: $0.id) ?? 0) < (pinned.firstIndex(of: $1.id) ?? 0) }
                + scenarios.filter { !pinned.contains($0.id) }
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 8) {
                    ForEach(ordered) { scenario in
                        ScenarioRow(scenario: scenario,
                                    running: store.runningScenario == scenario.id,
                                    done: store.lastRunScenario == scenario.id,
                                    progress: scenario.isFast && store.runningScenario == scenario.id ? store.fastProgress : nil,
                                    pinned: pinned.contains(scenario.id),
                                    canPin: pinned.count < Prefs.maxPinned,
                                    onPin: {
                                        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                                            Prefs.togglePin(scenario.id)
                                        }
                                    },
                                    onEdit: scenario.isFast ? { MainWindowController.request(scenario.id) } : nil,
                                    onDelete: scenario.isFast
                                        ? { store.deleteFast(String(scenario.id.dropFirst(Fast.scenarioPrefix.count))) }
                                        : nil) {
                            Task { await store.runScenario(scenario.id) }
                        }
                    }
                    if !NotchLayout.mapEnabled { AddFastRow() }
                }
            }
        }
    }
}

struct ScenarioRow: View {
    let scenario: HomeStore.ScenarioItem
    let running: Bool
    let done: Bool
    /// Какой шаг фаста выполняется: «3/7»
    var progress: String? = nil
    let pinned: Bool
    let canPin: Bool
    let onPin: () -> Void
    /// Только у фастов: открыть редактор и удалить
    var onEdit: (() -> Void)? = nil
    var onDelete: (() -> Void)? = nil
    let action: () -> Void
    @State private var hovering = false
    @State private var pinHover = false
    @State private var editHover = false

    var body: some View {
        HStack(spacing: 0) {
            runButton
            editButton
            pinButton
        }
        .padding(.horizontal, 8)
        .frame(height: NotchLayout.scenarioRowHeight)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(done ? AnyShapeStyle(LinearGradient(colors: [NotchLayout.accent, NotchLayout.accentDeep],
                                                          startPoint: .topLeading, endPoint: .bottomTrailing))
                      : AnyShapeStyle(Color.white.opacity(hovering ? 0.14 : 0.08)))
        )
        .opacity(scenario.isActive ? 1 : 0.4)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.2), value: done)
        .contextMenu {
            Button(pinned ? "Убрать из быстрого доступа" : "В быстрый доступ", action: onPin)
                .disabled(!pinned && !canPin)
            if !scenario.isFast && NotchLayout.mapEnabled {
                Button(Prefs.dockScenarios.contains(scenario.id) ? "Убрать из-под карты" : "Под карту, рядом с фастами") {
                    Prefs.toggleDock(scenario.id)
                }
            }
            if let onEdit {
                Divider()
                Button("Изменить фаст…", action: onEdit)
            }
            if let onDelete {
                Button("Удалить фаст", role: .destructive, action: onDelete)
            }
        }
    }

    /// Карандаш у фастов: открыть редактор (виден при наведении)
    @ViewBuilder
    private var editButton: some View {
        if hovering, let onEdit {
            Button(action: onEdit) {
                Image(systemName: "pencil")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.white.opacity(editHover ? 0.95 : 0.55))
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.white.opacity(editHover ? 0.14 : 0)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { editHover = $0 }
            .help("Изменить фаст")
            .padding(.leading, 4)
        }
    }

    /// Кнопка-булавка: видна при наведении, у закреплённых — всегда
    @ViewBuilder
    private var pinButton: some View {
        if hovering || pinned {
            Button(action: onPin) {
                Image(systemName: pinned ? "pin.fill" : "pin")
                    .font(.system(size: 10, weight: .semibold))
                    .rotationEffect(.degrees(45))
                    .foregroundStyle(pinned ? (done ? Color.white : NotchLayout.accent) : Color.white.opacity(pinHover ? 0.95 : 0.55))
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.white.opacity(pinHover ? 0.14 : 0)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!pinned && !canPin)
            .onHover { pinHover = $0 }
            .help(pinned ? "Убрать из быстрого доступа"
                  : canPin ? "В быстрый доступ — кнопкой в шапке панели"
                  : "В быстрый доступ помещается до \(Prefs.maxPinned) сценариев")
            .padding(.leading, 4)
        }
    }

    private var runButton: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: scenario.symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(done ? Color.white : NotchLayout.accent)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(done ? Color.white.opacity(0.2) : NotchLayout.accent.opacity(0.18)))
                Text(scenario.name)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                if running {
                    if let progress {
                        Text(progress)
                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.7))
                    }
                    ProgressView().controlSize(.small).scaleEffect(0.6).frame(width: 16, height: 16)
                } else if done {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                } else if hovering && scenario.isActive {
                    Image(systemName: "play.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .disabled(!scenario.isActive || running)
        .help(scenario.isActive ? "Запустить «\(scenario.name)»"
              : scenario.isFast ? "В фасте пока нет шагов" : "Сценарий выключен в «Доме с Алисой»")
    }

    /// Иконка по названию сценария
    static func icon(for name: String) -> String {
        let n = name.lowercased()
        let table: [([String], String)] = [
            (["кино", "фильм", "сериал", "тв"], "film.fill"),
            (["ноч", "сон", "спать", "отбой"], "moon.fill"),
            (["утр", "подъ", "просып", "будиль"], "sunrise.fill"),
            (["уш", "ухож", "выход", "никого"], "figure.walk"),
            (["приш", "приход", "вернул", "дома"], "house.fill"),
            (["уют", "вечер", "романт"], "flame.fill"),
            (["работ", "фокус"], "laptopcomputer"),
            (["ярк", "свет", "всё вкл", "все вкл"], "lightbulb.fill"),
            (["выкл", "погас"], "power"),
            (["музык", "вечерин", "party"], "music.note"),
            (["уборк", "пылесос"], "sparkles"),
        ]
        for (keys, symbol) in table where keys.contains(where: n.contains) { return symbol }
        return "wand.and.stars"
    }
}

extension HomeStore {
    /// Сценарии для списка в панели: с 3D-картой фасты показаны иконками под ней, в списке — только сценарии Алисы
    var listScenarios: [ScenarioItem] {
        NotchLayout.mapEnabled ? scenarios.filter { !$0.isFast } : scenarios
    }
}

extension HomeStore.ScenarioItem {
    /// Иконка: своя у фаста, по названию — у сценария Алисы
    var symbol: String { icon ?? ScenarioRow.icon(for: name) }
}

/// Строка «Новый фаст» в конце списка сценариев
struct AddFastRow: View {
    @State private var hovering = false

    var body: some View {
        Button { MainWindowController.request("fast:new") } label: {
            HStack(spacing: 10) {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white.opacity(hovering ? 0.95 : 0.6))
                    .frame(width: 26, height: 26)
                    .background(Circle().strokeBorder(Color.white.opacity(hovering ? 0.5 : 0.25),
                                                      style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
                Text("Новый фаст")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(hovering ? 0.95 : 0.6))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: NotchLayout.scenarioRowHeight)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(hovering ? 0.08 : 0))
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .help("Фаст — свой сценарий: шаги с устройствами по порядку")
    }
}

// MARK: - Быстрый доступ: закреплённые сценарии кнопками в шапке

struct QuickScenarios: View {
    @ObservedObject var store: HomeStore
    @AppStorage(Prefs.pinnedScenariosKey) private var pinnedRaw = ""

    var body: some View {
        let pinned = Prefs.parsePinned(pinnedRaw)
        let items = pinned.compactMap { id in store.scenarios.first { $0.id == id } }
        if !items.isEmpty {
            HStack(spacing: 4) {
                ForEach(items) { scenario in
                    QuickScenarioButton(scenario: scenario,
                                        running: store.runningScenario == scenario.id,
                                        done: store.lastRunScenario == scenario.id) {
                        Task { await store.runScenario(scenario.id) }
                    }
                    .contextMenu {
                        Button("Убрать из быстрого доступа") {
                            withAnimation { Prefs.togglePin(scenario.id) }
                        }
                    }
                }
                Rectangle()
                    .fill(Color.white.opacity(0.15))
                    .frame(width: 1, height: 16)
                    .padding(.leading, 2)
            }
            .transition(.opacity.combined(with: .scale(scale: 0.9)))
        }
    }
}

struct QuickScenarioButton: View {
    let scenario: HomeStore.ScenarioItem
    let running: Bool
    let done: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(done
                    ? AnyShapeStyle(LinearGradient(colors: [NotchLayout.accent, NotchLayout.accentDeep],
                                                   startPoint: .topLeading, endPoint: .bottomTrailing))
                    : AnyShapeStyle(NotchLayout.accent.opacity(hovering ? 0.34 : 0.2)))
                if running {
                    ProgressView().controlSize(.small).scaleEffect(0.55)
                } else {
                    Image(systemName: done ? "checkmark" : scenario.symbol)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(done ? Color.white : (hovering ? Color.white : NotchLayout.accent))
                }
            }
            .frame(width: 26, height: 26)
        }
        .buttonStyle(PressableStyle())
        .disabled(!scenario.isActive || running)
        .opacity(scenario.isActive ? 1 : 0.4)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.2), value: done)
        .help(scenario.isActive ? scenario.name : "«\(scenario.name)» выключен в «Доме с Алисой»")
    }
}

/// Пункт контекстного меню плитки: показывать устройство в виджете «Устройства»
struct WidgetPinMenu: View {
    let deviceID: String
    @AppStorage(Prefs.pinnedDevicesKey) private var pinnedRaw = ""

    var body: some View {
        let pinned = Prefs.parsePinned(pinnedRaw)
        if pinned.contains(deviceID) {
            Button("Убрать из виджета") { Prefs.togglePinDevice(deviceID) }
        } else {
            Button("Показывать в виджете") { Prefs.togglePinDevice(deviceID) }
                .disabled(pinned.count >= Prefs.maxPinnedDevices)
        }
    }
}
