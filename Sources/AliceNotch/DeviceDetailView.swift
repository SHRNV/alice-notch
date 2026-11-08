import SwiftUI

private struct DetailHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// Карточка устройства внутри панели: все регуляторы и показания.
struct DeviceDetailView: View {
    @ObservedObject var store: HomeStore
    @ObservedObject var model: NotchModel
    let deviceID: String

    var body: some View {
        if let device = store.device(deviceID) {
            VStack(alignment: .leading, spacing: NotchLayout.sectionSpacing) {
                header(device).frame(height: NotchLayout.headerHeight)
                ScrollView(.vertical, showsIndicators: model.detailContentHeight > NotchLayout.maxDetailHeight) {
                    sections(device)
                        .background(GeometryReader { geo in
                            Color.clear.preference(key: DetailHeightKey.self, value: geo.size.height)
                        })
                }
                .frame(height: min(model.detailContentHeight, NotchLayout.maxDetailHeight))
                .onPreferenceChange(DetailHeightKey.self) { [model] height in
                    Task { @MainActor in
                        if abs(model.detailContentHeight - height) > 0.5 { model.detailContentHeight = height }
                    }
                }
            }
        }
    }

    // MARK: Шапка

    private func header(_ device: HomeStore.DeviceItem) -> some View {
        HStack(spacing: 10) {
            HeaderButton(symbol: "chevron.left", help: "Назад") { model.detailDeviceID = nil }
            Image(systemName: device.tileIcon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(device.isOn == true ? (device.lightColor ?? NotchLayout.accent) : .white.opacity(0.7))
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 0) {
                Text(device.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if let room = device.roomName {
                    Text(room)
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.5))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if device.stateless {
                // Пульт: состояния нет — кнопки команд
                if store.isPending(device.id) {
                    ProgressView().controlSize(.small).scaleEffect(0.7)
                }
                let words = device.actionWords
                if device.split {
                    CommandButton(title: words.on, prominent: true) { Task { await store.press(device.id, on: true) } }
                    CommandButton(title: words.off, prominent: false) { Task { await store.press(device.id, on: false) } }
                } else {
                    CommandButton(title: "Нажать", prominent: true) { Task { await store.press(device.id, on: true) } }
                }
            } else if let isOn = device.isOn {
                if store.isPending(device.id) {
                    ProgressView().controlSize(.small).scaleEffect(0.7)
                }
                Toggle("", isOn: Binding(
                    get: { isOn },
                    set: { value in Task { await store.setPower(device.id, on: value) } }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(NotchLayout.accent)
                .help(isOn ? "Выключить" : "Включить")
            }
        }
    }

    // MARK: Секции

    @ViewBuilder
    private func sections(_ device: HomeStore.DeviceItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(device.controls) { control in
                switch control {
                case .range(let r):
                    RangeRow(control: r, busy: store.isBusy(device.id, control.id),
                             onCommit: { v in Task { await store.setRange(device.id, instance: r.instance, value: v) } },
                             onStep: { d in Task { await store.stepRange(device.id, instance: r.instance, delta: d) } })
                case .color(let c):
                    ColorSection(control: c, busy: store.isBusy(device.id, control.id)) { value in
                        Task { await store.setColor(device.id, value) }
                    }
                case .mode(let m):
                    ModeSection(control: m, busy: store.isBusy(device.id, control.id)) { value in
                        Task { await store.setMode(device.id, instance: m.instance, value: value) }
                    }
                case .toggle(let t):
                    ToggleRow(control: t, busy: store.isBusy(device.id, control.id)) { value in
                        Task { await store.setToggle(device.id, instance: t.instance, value: value) }
                    }
                }
            }
            if !device.sensors.isEmpty {
                SensorsSection(sensors: device.sensors)
            }
            if device.controls.isEmpty && device.sensors.isEmpty {
                Text("У устройства нет дополнительных настроек")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.5))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
            }
        }
        .padding(.bottom, 2)
    }
}

// MARK: - Карточка секции

struct DetailCard<Content: View>: View {
    let title: String
    let icon: String
    var trailing: String? = nil
    var busy: Bool = false
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.6))
                    .frame(width: 14)
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
                Spacer(minLength: 0)
                if busy {
                    ProgressView().controlSize(.small).scaleEffect(0.5).frame(width: 12, height: 12)
                }
                if let trailing {
                    Text(trailing)
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                }
            }
            content
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.07)))
    }
}

// MARK: - Диапазон (яркость, влажность, температура, громкость…)

struct RangeRow: View {
    let control: RangeControl
    let busy: Bool
    let onCommit: (Double) -> Void
    let onStep: (Double) -> Void
    @State private var draft: Double? = nil

    var body: some View {
        DetailCard(title: control.title, icon: control.icon,
                   trailing: control.format(draft.map(control.clamp) ?? control.value), busy: busy) {
            if control.isSlider, let lo = control.min, let hi = control.max {
                Slider(
                    value: Binding(
                        get: { draft ?? control.value ?? lo },
                        set: { draft = $0 }
                    ),
                    in: lo...hi,
                    onEditingChanged: { editing in
                        if !editing, let d = draft {
                            onCommit(control.clamp(d))
                            draft = nil
                        }
                    }
                )
                .tint(NotchLayout.accent)
                .controlSize(.small)
            } else {
                HStack(spacing: 8) {
                    StepButton(symbol: "minus") { onStep(-control.step) }
                    Text(control.format(control.value))
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                    StepButton(symbol: "plus") { onStep(control.step) }
                }
            }
        }
    }
}

struct StepButton: View {
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 26)
                .background(Capsule().fill(Color.white.opacity(0.12)))
        }
        .buttonStyle(PressableStyle())
    }
}

// MARK: - Цвет, белый свет, сцены

struct ColorSection: View {
    let control: ColorControl
    let busy: Bool
    let onSelect: (ColorValue) -> Void

    var body: some View {
        DetailCard(title: "Цвет", icon: "paintpalette.fill", busy: busy) {
            VStack(alignment: .leading, spacing: 10) {
                if control.supportsColor {
                    HStack(spacing: 7) {
                        ForEach(Array(Palette.colorPresets.enumerated()), id: \.offset) { _, preset in
                            Swatch(color: Color(hue: preset.h / 360, saturation: preset.s / 100, brightness: 1),
                                   selected: isSelected(hue: preset.h, saturation: preset.s)) {
                                onSelect(control.colorValue(hue: preset.h, saturation: preset.s))
                            }
                        }
                    }
                    HueBar(hue: control.current?.hue) { hue in
                        onSelect(control.colorValue(hue: hue))
                    }
                }
                if !control.temperaturePresets.isEmpty {
                    HStack(spacing: 7) {
                        Text("Белый")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.white.opacity(0.5))
                            .frame(width: 40, alignment: .leading)
                        ForEach(control.temperaturePresets, id: \.self) { k in
                            Swatch(color: Palette.kelvinColor(k), selected: control.current == .temperature(k)) {
                                onSelect(.temperature(k))
                            }
                            .help("\(Int(k)) K")
                        }
                    }
                }
                if !control.scenes.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 86), spacing: 6)], spacing: 6) {
                        ForEach(control.scenes, id: \.self) { scene in
                            Chip(title: Names.scene[scene] ?? scene, selected: control.current == .scene(scene)) {
                                onSelect(.scene(scene))
                            }
                        }
                    }
                }
            }
        }
    }

    private func isSelected(hue: Double, saturation: Double) -> Bool {
        guard let current = control.current, let h = current.hue else { return false }
        var sat: Double = 100
        if case .hsv(_, let s, _) = current { sat = s }
        if case .rgb(let v) = current {
            sat = Palette.hsv(r: Double((v >> 16) & 0xFF) / 255, g: Double((v >> 8) & 0xFF) / 255, b: Double(v & 0xFF) / 255).s
        }
        let dh = min(abs(h - hue), 360 - abs(h - hue))
        return dh < 6 && abs(sat - saturation) < 8
    }
}

struct Swatch: View {
    let color: Color
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(color)
                .frame(width: 24, height: 24)
                .overlay(Circle().stroke(Color.white, lineWidth: selected ? 2.5 : 0))
                .overlay(Circle().stroke(Color.black.opacity(0.4), lineWidth: selected ? 1 : 0).padding(2.5))
        }
        .buttonStyle(PressableStyle())
    }
}

/// Полоса оттенков: тянем — видим цвет, отпускаем — отправляем.
struct HueBar: View {
    let hue: Double?
    let onCommit: (Double) -> Void
    @State private var dragHue: Double? = nil

    private static let colors: [Color] = stride(from: 0.0, through: 360.0, by: 30.0).map {
        Color(hue: $0 / 360, saturation: 1, brightness: 1)
    }

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let knob: CGFloat = 18
            let shown = dragHue ?? hue
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(LinearGradient(colors: Self.colors, startPoint: .leading, endPoint: .trailing))
                    .frame(height: 10)
                if let shown {
                    Circle()
                        .fill(Color(hue: shown / 360, saturation: 1, brightness: 1))
                        .overlay(Circle().stroke(Color.white, lineWidth: 2.5))
                        .shadow(color: .black.opacity(0.4), radius: 2)
                        .frame(width: knob, height: knob)
                        .offset(x: CGFloat(shown / 360) * (width - knob))
                }
            }
            .frame(height: knob)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        dragHue = Double(min(max(value.location.x / width, 0), 1)) * 360
                    }
                    .onEnded { value in
                        let h = Double(min(max(value.location.x / width, 0), 1)) * 360
                        dragHue = nil
                        onCommit(min(h, 359))
                    }
            )
        }
        .frame(height: 18)
    }
}

// MARK: - Режимы

struct ModeSection: View {
    let control: ModeControl
    let busy: Bool
    let onSelect: (String) -> Void

    var body: some View {
        DetailCard(title: control.title, icon: "dial.medium.fill", busy: busy) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 86), spacing: 6)], spacing: 6) {
                ForEach(control.modes, id: \.self) { mode in
                    Chip(title: Names.mode[mode] ?? mode, selected: control.value == mode) {
                        onSelect(mode)
                    }
                }
            }
        }
    }
}

struct Chip: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(selected ? Color.white : Color.white.opacity(0.8))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity)
                .frame(height: 26)
                .background(
                    Capsule().fill(selected ? AnyShapeStyle(NotchLayout.accent) : AnyShapeStyle(Color.white.opacity(0.1)))
                )
        }
        .buttonStyle(PressableStyle())
    }
}

// MARK: - Переключатели

struct ToggleRow: View {
    let control: ToggleControl
    let busy: Bool
    let onChange: (Bool) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: control.icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.6))
                .frame(width: 14)
            Text(control.title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.85))
            Spacer(minLength: 0)
            if busy {
                ProgressView().controlSize(.small).scaleEffect(0.5).frame(width: 12, height: 12)
            }
            Toggle("", isOn: Binding(get: { control.value }, set: { onChange($0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(NotchLayout.accent)
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.07)))
    }
}

// MARK: - Датчики

struct SensorsSection: View {
    let sensors: [SensorReading]

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
            ForEach(sensors) { sensor in
                VStack(alignment: .leading, spacing: 3) {
                    Image(systemName: sensor.icon)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(sensor.isAlert ? Color(red: 1, green: 0.45, blue: 0.4) : .white.opacity(0.7))
                    Text(sensor.valueText)
                        .font(.system(size: 15, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Text(sensor.title)
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.5))
                        .lineLimit(1)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(sensor.isAlert ? Color.red.opacity(0.22) : Color.white.opacity(0.07))
                )
            }
        }
    }
}

/// Кнопка команды для пульта (без состояния)
struct CommandButton: View {
    let title: String
    let prominent: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: 24)
                .background(Capsule().fill(prominent
                    ? AnyShapeStyle(NotchLayout.accent.opacity(hovering ? 1 : 0.85))
                    : AnyShapeStyle(Color.white.opacity(hovering ? 0.2 : 0.12))))
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
    }
}
