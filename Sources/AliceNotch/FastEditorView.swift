import AppKit
import SwiftUI

// Раздел «Фасты» главного окна: список своих сценариев и редактор шагов.

struct FastsSection: View {
    @ObservedObject var store: HomeStore
    @ObservedObject var model: MainWindowModel
    @AppStorage(Prefs.pinnedScenariosKey) private var pinnedRaw = ""

    var body: some View {
        if let draft = model.draft {
            FastEditorView(
                store: store,
                fast: Binding(get: { model.draft ?? draft }, set: { model.draft = $0 }),
                isNew: !store.fasts.contains { $0.id == draft.id },
                onClose: { model.draft = nil }
            )
            .id(draft.id)
        } else {
            list
        }
    }

    private var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top) {
                    SectionTitle(title: "Фасты",
                                 subtitle: "Свои сценарии: выбираете устройства и что с ними сделать, приложение выполняет всё по порядку. Запускаются кнопками под 3D-картой в панели, из виджета «Сценарии» и меню-домика.")
                    Spacer(minLength: 16)
                    Button {
                        model.draft = Fast.blank()
                    } label: {
                        Label("Новый фаст", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(NotchLayout.accent)
                    .controlSize(.large)
                }

                if !store.isConnected {
                    GroupBox {
                        HStack {
                            Label("Сначала подключите Яндекс — без него не из чего собирать шаги.",
                                  systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Spacer()
                            Button("Подключить") { model.section = .yandex }
                        }
                        .padding(6)
                    }
                }

                if store.fasts.isEmpty {
                    emptyState
                } else {
                    let pinned = Prefs.parsePinned(pinnedRaw)
                    ForEach(store.fasts) { fast in
                        FastCard(store: store, fast: fast,
                                 pinned: pinned.contains(fast.scenarioID),
                                 canPin: pinned.count < Prefs.maxPinned,
                                 onEdit: { model.draft = fast })
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "bolt.fill")
                .font(.system(size: 28))
                .foregroundStyle(NotchLayout.accent)
            Text("Фастов пока нет").font(.headline)
            Text("Например, «Вечерний просмотр»: включить бра → выключить основной свет → подсветка на 30% и тёплый белый → закрыть шторы → включить увлажнитель.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 460)
            Button("Создать первый фаст") { model.draft = Fast.blank() }
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
    }
}

// MARK: - Карточка фаста в списке

private struct FastCard: View {
    @ObservedObject var store: HomeStore
    let fast: Fast
    let pinned: Bool
    let canPin: Bool
    let onEdit: () -> Void
    @State private var confirmDelete = false

    var body: some View {
        let running = store.runningScenario == fast.scenarioID
        let done = store.lastRunScenario == fast.scenarioID
        HStack(spacing: 14) {
            Image(systemName: fast.icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 42, height: 42)
                .background(Circle().fill(LinearGradient(colors: [NotchLayout.accent, NotchLayout.accentDeep],
                                                         startPoint: .topLeading, endPoint: .bottomTrailing)))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(fast.name.isEmpty ? "Без названия" : fast.name)
                        .font(.headline)
                    if pinned {
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .help("В быстром доступе")
                    }
                }
                Text(fast.steps.isEmpty
                     ? "Пока пусто"
                     : FastCatalog.outline(fast, store: store))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            if running {
                Text(store.fastProgress ?? "")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                ProgressView().controlSize(.small)
            } else if done {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
            if running {
                Button {
                    store.cancelFast()
                } label: {
                    Label("Остановить", systemImage: "stop.fill")
                }
            } else {
                Button {
                    Task { await store.runFast(fast) }
                } label: {
                    Label("Запустить", systemImage: "play.fill")
                }
                .disabled(fast.steps.isEmpty || store.runningScenario != nil || !store.isConnected)
            }
            Button("Изменить", action: onEdit)
            Menu {
                Button(pinned ? "Убрать из быстрого доступа" : "В быстрый доступ") {
                    Prefs.togglePin(fast.scenarioID)
                }
                .disabled(!pinned && !canPin)
                Button("Дублировать") { duplicate() }
                Divider()
                Button("Удалить…", role: .destructive) { confirmDelete = true }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
        .confirmationDialog("Удалить фаст «\(fast.name)»?", isPresented: $confirmDelete) {
            Button("Удалить", role: .destructive) { store.deleteFast(fast.id) }
            Button("Отмена", role: .cancel) {}
        }
    }

    private func duplicate() {
        var copy = fast
        copy.id = UUID().uuidString
        copy.name = fast.name + " — копия"
        copy.steps = fast.steps.map { step in
            var s = step
            s.id = UUID().uuidString
            return s
        }
        store.saveFast(copy)
    }
}

// MARK: - Редактор фаста

/// Устройства одной комнаты — для меню «Добавить шаг»
private struct RoomDevices: Identifiable {
    let room: String
    var devices: [HomeStore.DeviceItem]
    var id: String { room }
}

struct FastEditorView: View {
    @ObservedObject var store: HomeStore
    @Binding var fast: Fast
    let isNew: Bool
    let onClose: () -> Void
    @State private var showIcons = false
    @State private var confirmDelete = false

    private var trimmedName: String { fast.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Button(action: onClose) {
                        Label("Все фасты", systemImage: "chevron.left")
                    }
                    .buttonStyle(.borderless)

                    nameRow
                    stepsBlock
                }
                .padding(28)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .clipped()
            Divider()
            footer
        }
    }

    // MARK: Название и иконка

    private var nameRow: some View {
        HStack(spacing: 14) {
            Button {
                showIcons.toggle()
            } label: {
                Image(systemName: fast.icon)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 48)
                    .background(Circle().fill(LinearGradient(colors: [NotchLayout.accent, NotchLayout.accentDeep],
                                                             startPoint: .topLeading, endPoint: .bottomTrailing)))
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "pencil.circle.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(Color.gray)
                            .background(Circle().fill(Color.white).padding(2))
                    }
            }
            .buttonStyle(.plain)
            .help("Выбрать иконку")
            .popover(isPresented: $showIcons, arrowEdge: .bottom) { iconGrid }

            VStack(alignment: .leading, spacing: 4) {
                Text(isNew ? "Новый фаст" : "Фаст")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Название, например «Вечерний просмотр»", text: $fast.name)
                    .textFieldStyle(.roundedBorder)
                    .font(.title3)
            }
        }
    }

    private var iconGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(36), spacing: 6), count: 7), spacing: 6) {
            ForEach(FastCatalog.icons, id: \.self) { symbol in
                Button {
                    fast.icon = symbol
                    showIcons = false
                } label: {
                    Image(systemName: symbol)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(fast.icon == symbol ? Color.white : Color.primary)
                        .frame(width: 36, height: 36)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(fast.icon == symbol ? NotchLayout.accent : Color.primary.opacity(0.06))
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
    }

    // MARK: Шаги

    private var stepsBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Устройства").font(.headline)
                Text("Блоки выполняются сверху вниз. В блоке — все настройки одного устройства: отметьте, что менять.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ForEach(Array(fast.steps.enumerated()), id: \.element.id) { index, step in
                FastDeviceBlock(
                    number: index + 1,
                    step: binding(for: step.id),
                    device: step.isPause ? nil : store.device(step.deviceID),
                    isFirst: index == 0,
                    isLast: index == fast.steps.count - 1,
                    onMove: { move(step.id, by: $0) },
                    onDelete: { fast.steps.removeAll { $0.id == step.id } }
                )
            }

            addControls
        }
    }

    @ViewBuilder
    private var addControls: some View {
        let rooms = roomDevices
        if rooms.isEmpty {
            Label(store.isConnected ? "Устройства ещё загружаются…" : "Подключите Яндекс, чтобы добавить устройства",
                  systemImage: "info.circle")
                .font(.callout)
                .foregroundStyle(.secondary)
        } else {
            HStack(spacing: 8) {
                Menu {
                    ForEach(rooms) { group in
                        Section(header: Text(group.room)) {
                            ForEach(group.devices) { device in
                                Button(device.name) { addStep(for: device) }
                            }
                        }
                    }
                } label: {
                    Label("Добавить устройство", systemImage: "plus")
                }
                .menuStyle(.borderedButton)
                .fixedSize()

                Button {
                    fast.steps.append(.pause())
                } label: {
                    Label("Пауза", systemImage: "hourglass")
                }
                .help("Подождать несколько секунд перед следующим устройством")
            }
            .padding(.top, 4)
        }
    }

    /// Устройства, с которыми можно что-то сделать, по комнатам
    private var roomDevices: [RoomDevices] {
        var out: [RoomDevices] = []
        for device in store.displayDevices where FastCatalog.isUsable(device) {
            let room = device.roomName ?? "Без комнаты"
            if let i = out.firstIndex(where: { $0.room == room }) {
                out[i].devices.append(device)
            } else {
                out.append(RoomDevices(room: room, devices: [device]))
            }
        }
        return out
    }

    private func binding(for id: String) -> Binding<FastStep> {
        Binding(
            get: { fast.steps.first { $0.id == id } ?? FastStep.pause() },
            set: { new in
                if let i = fast.steps.firstIndex(where: { $0.id == id }) { fast.steps[i] = new }
            }
        )
    }

    private func move(_ id: String, by delta: Int) {
        guard let i = fast.steps.firstIndex(where: { $0.id == id }) else { return }
        let j = i + delta
        guard fast.steps.indices.contains(j) else { return }
        var steps = fast.steps
        steps.swapAt(i, j)
        withAnimation(.easeOut(duration: 0.15)) { fast.steps = steps }
    }

    private func addStep(for device: HomeStore.DeviceItem) {
        guard let step = FastCatalog.newStep(for: device) else { return }
        fast.steps.append(step)
    }

    // MARK: Низ окна: проверить, сохранить

    private var footer: some View {
        HStack(spacing: 10) {
            if store.runningScenario == fast.scenarioID {
                Button {
                    store.cancelFast()
                } label: {
                    Label("Остановить", systemImage: "stop.fill")
                }
            } else {
                Button {
                    Task { await store.runFast(fast) }
                } label: {
                    Label("Проверить", systemImage: "play.fill")
                }
                .disabled(fast.steps.isEmpty || store.runningScenario != nil || !store.isConnected)
                .help("Выполнить фаст прямо сейчас, не сохраняя")
            }

            runStatus

            Spacer(minLength: 8)

            if !isNew {
                Button("Удалить…", role: .destructive) { confirmDelete = true }
            }
            Button("Отмена", action: onClose)
                .keyboardShortcut(.cancelAction)
            Button("Сохранить") {
                var saved = fast
                saved.name = trimmedName
                store.saveFast(saved)
                onClose()
            }
            .buttonStyle(.borderedProminent)
            .tint(NotchLayout.accent)
            .disabled(trimmedName.isEmpty || fast.steps.isEmpty)
            .help(trimmedName.isEmpty ? "Дайте фасту название" : fast.steps.isEmpty ? "Добавьте хотя бы одно устройство" : "Сохранить фаст")
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 14)
        .confirmationDialog("Удалить фаст «\(fast.name)»?", isPresented: $confirmDelete) {
            Button("Удалить", role: .destructive) {
                store.deleteFast(fast.id)
                onClose()
            }
            Button("Отмена", role: .cancel) {}
        }
    }

    @ViewBuilder
    private var runStatus: some View {
        if store.runningScenario == fast.scenarioID {
            ProgressView().controlSize(.small)
            Text("Блок \(store.fastProgress ?? "")")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
        } else if store.lastRunScenario == fast.scenarioID {
            Label("Готово", systemImage: "checkmark.circle.fill")
                .font(.callout)
                .foregroundStyle(.green)
        } else if let error = store.errorMessage {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(.red)
                .lineLimit(2)
                .help(error)
        }
    }
}

// MARK: - Блок устройства: все его настройки сразу

private struct FastDeviceBlock: View {
    let number: Int
    @Binding var step: FastStep
    /// Устройство блока; nil — пауза или устройство пропало из «Дома с Алисой»
    let device: HomeStore.DeviceItem?
    let isFirst: Bool
    let isLast: Bool
    let onMove: (Int) -> Void
    let onDelete: () -> Void

    private let labelWidth: CGFloat = 130

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if step.isPause {
                pauseRow
            } else if let device {
                VStack(alignment: .leading, spacing: 9) {
                    if device.isOn != nil { powerRow(device) }
                    ForEach(FastCatalog.settings(for: device)) { option in
                        settingRow(option, device: device)
                    }
                }
                .padding(.leading, 34)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Устройство не найдено в «Доме с Алисой» — блок будет пропущен", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text("Было задано: \(FastCatalog.summary(step, device: nil))")
                        .foregroundStyle(.secondary)
                }
                .font(.callout)
                .padding(.leading, 34)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("\(number)")
                .font(.system(size: 12, weight: .bold).monospacedDigit())
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Circle().fill(NotchLayout.accent))
                .padding(.trailing, 4)
            Image(systemName: step.isPause ? "hourglass" : (device?.icon ?? "questionmark.circle"))
                .foregroundStyle(.secondary)
                .frame(width: 18)
            Text(step.deviceName)
                .font(.system(size: 14, weight: .semibold))
            if let room = step.roomName {
                Text(room)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            iconButton("chevron.up", help: "Выше") { onMove(-1) }
                .disabled(isFirst)
            iconButton("chevron.down", help: "Ниже") { onMove(1) }
                .disabled(isLast)
            iconButton("trash", help: "Убрать из фаста", action: onDelete)
        }
    }

    /// Пауза: число и единица (секунды, минуты, часы), без верхнего предела
    private var pauseRow: some View {
        let seconds = step.pauseSeconds ?? 2
        let unit: Double = seconds >= 3600 && seconds.truncatingRemainder(dividingBy: 3600) == 0 ? 3600
            : seconds >= 60 && seconds.truncatingRemainder(dividingBy: 60) == 0 ? 60 : 1
        let amount = Binding<Double>(
            get: { (step.pauseSeconds ?? 2) / unit },
            set: { step.actions = [.pause(seconds: max(1, $0.rounded()) * unit)] }
        )
        return HStack(spacing: 8) {
            Text("Подождать")
            TextField("", value: amount, format: .number)
                .textFieldStyle(.roundedBorder)
                .frame(width: 70)
                .multilineTextAlignment(.trailing)
            Stepper("", value: amount, in: 1...100_000, step: 1)
                .labelsHidden()
            Picker("Единица", selection: Binding<Double>(
                get: { unit },
                set: { newUnit in
                    let value = max(1, ((step.pauseSeconds ?? 2) / unit).rounded())
                    step.actions = [.pause(seconds: value * newUnit)]
                }
            )) {
                Text("сек").tag(1.0)
                Text("мин").tag(60.0)
                Text("ч").tag(3600.0)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
        }
        .font(.system(size: 13, weight: .medium))
        .padding(.leading, 34)
    }

    /// Включить, выключить или не трогать
    private func powerRow(_ device: HomeStore.DeviceItem) -> some View {
        let words = device.actionWords
        let pressOnly = device.stateless && !device.split
        return HStack(spacing: 10) {
            Text(pressOnly ? "Команда" : device.isOpenable ? "Состояние" : "Питание")
                .frame(width: labelWidth, alignment: .leading)
            Picker("Питание", selection: Binding(
                get: { () -> String in
                    if case .power(let on)? = step.action(family: "power") { return on ? "on" : "off" }
                    return "none"
                },
                set: { key in
                    switch key {
                    case "on": step.set(.power(on: true))
                    case "off": step.set(.power(on: false))
                    default: step.remove(family: "power")
                    }
                }
            )) {
                Text("Не менять").tag("none")
                Text(pressOnly ? "Нажать" : words.on).tag("on")
                if !pressOnly {
                    Text(words.off).tag("off")
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
        }
    }

    /// Одна настройка: галочка «менять» и значение
    private func settingRow(_ option: FastOption, device: HomeStore.DeviceItem) -> some View {
        let family = option.action.family
        let current = step.action(family: family)
        return HStack(alignment: .top, spacing: 10) {
            Toggle(option.title, isOn: Binding(
                get: { step.action(family: family) != nil },
                set: { on in
                    if on { step.set(option.action) } else { step.remove(family: family) }
                }
            ))
            .toggleStyle(.checkbox)
            .frame(width: labelWidth, height: 24, alignment: .leading)

            if let current {
                valueEditor(current, device: device)
            } else {
                Text("не менять")
                    .font(.callout)
                    .foregroundStyle(.tertiary)
                    .frame(height: 24)
            }
            Spacer(minLength: 0)
        }
    }

    /// Значение настройки: ползунок, цвет, режим
    @ViewBuilder
    private func valueEditor(_ action: FastAction, device: HomeStore.DeviceItem) -> some View {
        switch action {
        case .range(let instance, let value):
            if let r = FastCatalog.rangeControl(device, instance), let lo = r.min, let hi = r.max, hi > lo {
                HStack(spacing: 10) {
                    Slider(value: Binding(
                        get: { Swift.min(Swift.max(value, lo), hi) },
                        set: { step.set(.range(instance: instance, value: r.clamp($0))) }
                    ), in: lo...hi)
                    .frame(minWidth: 140, maxWidth: 260)
                    Text(r.format(value))
                        .font(.system(size: 13, weight: .medium).monospacedDigit())
                        .frame(width: 60, alignment: .leading)
                }
            } else {
                fallbackText(action, device: device)
            }
        case .white, .color, .scene:
            if let control = device.color {
                FastColorPicker(control: control, action: Binding(
                    get: { step.action(family: "color") ?? action },
                    set: { step.set($0) }
                ))
            } else {
                fallbackText(action, device: device)
            }
        case .mode(let instance, let value):
            if let m = FastCatalog.modeControl(device, instance) {
                Picker("Значение", selection: Binding(
                    get: { value },
                    set: { step.set(.mode(instance: instance, value: $0)) }
                )) {
                    ForEach(m.modes, id: \.self) { mode in
                        Text(Names.mode[mode] ?? mode).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            } else {
                fallbackText(action, device: device)
            }
        case .toggle(let instance, let on):
            Picker("Значение", selection: Binding(
                get: { on },
                set: { step.set(.toggle(instance: instance, on: $0)) }
            )) {
                Text("Включить").tag(true)
                Text("Выключить").tag(false)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
        case .power, .pause:
            EmptyView()
        }
    }

    private func fallbackText(_ action: FastAction, device: HomeStore.DeviceItem) -> some View {
        Text(FastCatalog.describe(action, device: device))
            .font(.callout)
            .foregroundStyle(.secondary)
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(help)
    }
}

// MARK: - Выбор цвета

private struct FastColorPicker: View {
    let control: ColorControl
    @Binding var action: FastAction

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !control.temperaturePresets.isEmpty {
                HStack(spacing: 2) {
                    ForEach(control.temperaturePresets, id: \.self) { kelvin in
                        swatch(Palette.kelvinColor(kelvin), selected: isWhite(kelvin),
                               help: FastCatalog.whiteName(kelvin)) {
                            action = .white(kelvin: kelvin)
                        }
                    }
                }
            }
            if let range = control.temperatureRange, range.upperBound > range.lowerBound {
                let steps = stride(from: 0.0, through: 1.0, by: 0.125).map {
                    Palette.kelvinColor(range.lowerBound + (range.upperBound - range.lowerBound) * $0)
                }
                ScaleBar(colors: steps,
                         fraction: whiteKelvin.map { ($0 - range.lowerBound) / (range.upperBound - range.lowerBound) },
                         knobColor: { Palette.kelvinColor(range.lowerBound + (range.upperBound - range.lowerBound) * $0) }) { f in
                    let k = range.lowerBound + (range.upperBound - range.lowerBound) * f
                    action = .white(kelvin: (k / 100).rounded() * 100)
                }
                .help("Белый: от тёплого к холодному")
                .padding(.bottom, 4)
            }
            if control.supportsColor {
                HStack(spacing: 2) {
                    ForEach(FastCatalog.hues.indices, id: \.self) { i in
                        let item = FastCatalog.hues[i]
                        swatch(Color(hue: item.hue / 360, saturation: 0.9, brightness: 1),
                               selected: isHue(item.hue), help: item.name) {
                            action = .color(hue: item.hue)
                        }
                    }
                }
            }
            if control.supportsColor {
                ScaleBar(colors: stride(from: 0.0, through: 360.0, by: 30.0).map { Color(hue: $0 / 360, saturation: 1, brightness: 1) },
                         fraction: colorHue.map { $0 / 360 },
                         knobColor: { Color(hue: $0, saturation: 1, brightness: 1) }) { f in
                    action = .color(hue: min((f * 360).rounded(), 359))
                }
                .help("Любой цвет")
            }
            if !control.scenes.isEmpty {
                Menu {
                    ForEach(control.scenes, id: \.self) { scene in
                        Button(Names.scene[scene] ?? scene) { action = .scene(id: scene) }
                    }
                } label: {
                    Text("Сцена…")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .padding(.top, 2)
            }
            Text(title)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var title: String {
        switch action {
        case .white(let kelvin): return "\(FastCatalog.whiteName(kelvin)) · \(Format.number(kelvin)) K"
        case .color(let hue): return FastCatalog.hueName(hue)
        case .scene(let id): return "Сцена «\(Names.scene[id] ?? id)»"
        default: return ""
        }
    }

    private var whiteKelvin: Double? {
        if case .white(let k) = action { return k }
        return nil
    }

    private var colorHue: Double? {
        if case .color(let h) = action { return h }
        return nil
    }

    private func isWhite(_ kelvin: Double) -> Bool {
        if case .white(let k) = action { return k == kelvin }
        return false
    }

    private func isHue(_ hue: Double) -> Bool {
        if case .color(let h) = action { return h == hue }
        return false
    }

    private func swatch(_ color: Color, selected: Bool, help: String, onTap: @escaping () -> Void) -> some View {
        Button(action: onTap) {
            Circle()
                .fill(color)
                .frame(width: 22, height: 22)
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.18), lineWidth: 1))
                .padding(3)
                .overlay(Circle().strokeBorder(selected ? NotchLayout.accent : Color.clear, lineWidth: 2.5))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

// MARK: - Шкала (цвет, белый)

/// Градиентная полоска с ползунком: значение меняется сразу при перетаскивании
private struct ScaleBar: View {
    let colors: [Color]
    /// Положение ползунка 0…1; nil — значение задано не шкалой (ползунок скрыт)
    let fraction: Double?
    let knobColor: (Double) -> Color
    let onChange: (Double) -> Void

    private let knob: CGFloat = 18

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
                    .frame(height: 10)
                if let f = fraction {
                    let x = min(max(f, 0), 1)
                    Circle()
                        .fill(knobColor(x))
                        .overlay(Circle().stroke(Color.white, lineWidth: 2.5))
                        .shadow(color: .black.opacity(0.4), radius: 2)
                        .frame(width: knob, height: knob)
                        .offset(x: CGFloat(x) * (width - knob))
                }
            }
            .frame(height: knob)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        onChange(Double(min(max((value.location.x - knob / 2) / (width - knob), 0), 1)))
                    }
            )
        }
        .frame(width: 280, height: knob)
    }
}
