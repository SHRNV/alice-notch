import AppKit
import SwiftUI

/// Мастер первого запуска: Привет → Яндекс → Квартира → Как пользоваться
@MainActor
final class OnboardingWindowController {
    private var window: NSWindow?
    private let store: HomeStore
    private let plan: PlanLoaderModel
    private let onFinish: () -> Void

    init(store: HomeStore, plan: PlanLoaderModel, onFinish: @escaping () -> Void) {
        self.store = store
        self.plan = plan
        self.onFinish = onFinish
    }

    /// Показать при запуске, если ещё не настроено
    func showIfNeeded() {
        // При каждом запуске, пока мастер не пройден до конца
        guard !Prefs.onboardingDone else { return }
        show()
    }

    func show() {
        plan.message = nil
        // Каждый раз с первого шага
        let controller = NSHostingController(rootView: OnboardingView(
            store: store, plan: plan,
            finish: { [weak self] in self?.finish() },
            close: { [weak self] in self?.window?.close() }
        ))
        if window == nil {
            let window = NSWindow(contentViewController: controller)
            window.title = "Добро пожаловать"
            // Своя шапка: системная прозрачная, кнопки-«светофор» спрятаны
            window.styleMask = [.titled, .closable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isMovableByWindowBackground = true
            for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                window.standardWindowButton(kind)?.isHidden = true
            }
            window.isReleasedWhenClosed = false
            self.window = window
        } else {
            window?.contentViewController = controller
        }
        window?.center()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func finish() {
        Prefs.onboardingDone = true
        window?.close()
        onFinish()
    }
}

struct OnboardingView: View {
    @ObservedObject var store: HomeStore
    @ObservedObject var plan: PlanLoaderModel
    let finish: () -> Void
    let close: () -> Void
    @State private var closeHover = false

    @State private var step = 0
    @State private var error: String?

    private let titles = ["Привет", "Яндекс", "Квартира", "Готово"]

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 18)
                .padding(.top, 12)
                .padding(.bottom, 6)
            progress
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
            Divider()
            ScrollView {
                Group {
                    switch step {
                    case 0: welcome
                    case 1: connect
                    case 2: apartment
                    default: usage
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            footer
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
        }
        .frame(width: 600, height: 640)
        .ignoresSafeArea()
        // План загружен на шаге «Квартира» — через секунду сами переходим к последнему шагу
        .onChange(of: plan.installCount) { _ in
            guard step == 2, !plan.isError else { return }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 900_000_000)
                if step == 2 { withAnimation { step = 3 } }
            }
        }
    }

    // MARK: - Шапка

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "house.circle.fill")
                .font(.system(size: 18))
                .foregroundStyle(NotchLayout.accent)
            Text("Алиса в чёлке")
                .font(.system(size: 13, weight: .semibold))
            Text("· Добро пожаловать")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            Spacer()
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(closeHover ? Color.primary : Color.secondary)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.secondary.opacity(closeHover ? 0.25 : 0.12)))
            }
            .buttonStyle(.plain)
            .onHover { closeHover = $0 }
            .keyboardShortcut(.cancelAction)
            .help("Закрыть (Esc)")
        }
    }

    // MARK: - Прогресс

    private var progress: some View {
        HStack(spacing: 6) {
            ForEach(Array(titles.enumerated()), id: \.offset) { i, title in
                HStack(spacing: 6) {
                    ZStack {
                        Circle().fill(i < step || (i == 1 && store.isConnected && step > 1) ? Color.green
                                      : i == step ? NotchLayout.accent : Color.secondary.opacity(0.25))
                        if i < step {
                            Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                        } else {
                            Text("\(i + 1)").font(.system(size: 11, weight: .bold))
                                .foregroundStyle(i == step ? Color.white : Color.secondary)
                        }
                    }
                    .frame(width: 22, height: 22)
                    Text(title)
                        .font(.system(size: 12, weight: i == step ? .semibold : .regular))
                        .foregroundStyle(i == step ? Color.primary : Color.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }
                .fixedSize()
                if i < titles.count - 1 {
                    Rectangle()
                        .fill(i < step ? Color.green.opacity(0.6) : Color.secondary.opacity(0.25))
                        .frame(minWidth: 12, maxWidth: .infinity)
                        .frame(height: 2)
                }
            }
        }
    }

    // MARK: - Шаг 1. Привет

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(systemName: "house.circle.fill")
                    .font(.system(size: 52))
                    .foregroundStyle(NotchLayout.accent)
                VStack(alignment: .leading, spacing: 4) {
                    Text("«Дом с Алисой» в чёлке MacBook").font(.title2.bold())
                    Text("Наведите курсор на чёлку — выпадет панель с вашим умным домом.")
                        .foregroundStyle(.secondary)
                }
            }
            Feature(icon: "cube.transparent.fill", title: "3D-карта квартиры",
                    text: "Лампы на модели светят своим цветом, клик включает и выключает. Карту можно выключить.")
            Feature(icon: "sparkles", title: "Сценарии",
                    text: "Ваши сценарии из «Дома с Алисой» — одной кнопкой. Тоже можно выключить.")
            Feature(icon: "slider.horizontal.3", title: "Все настройки устройств",
                    text: "Яркость, цвет, режимы, шторы, датчики — без телефона.")
            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Что понадобится").font(.headline)
                    Label("Аккаунт Яндекса с умным домом — около 5 минут на подключение", systemImage: "person.crop.circle")
                    Label("Планировка квартиры — для своей 3D-карты (можно позже, пока будет демо)", systemImage: "square.split.bottomrightquarter")
                }
                .font(.callout)
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: - Шаг 2. Яндекс

    private var connect: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Подключите «Дом с Алисой»").font(.title2.bold())
            Text("Приложение работает через официальный API умного дома Яндекса. Нужен токен доступа — он хранится только в связке ключей этого Mac.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ConnectYandexView(store: store)
        }
    }

    // MARK: - Шаг 3. Квартира

    private var apartment: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Ваша квартира в 3D").font(.title2.bold())
            if plan.hasCustomPlan {
                Label("Ваш план загружен — карта уже показывает вашу квартиру", systemImage: "checkmark.seal.fill")
                    .foregroundStyle(.green)
                Text("Чтобы заменить план, перетащите новый файл ниже.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                PlanDropZone(model: plan, height: 110)
            } else {
                Text("Сейчас на карте демо-квартира. Свою соберёт любой ИИ-ассистент (Claude, ChatGPT) — по планировке и списку устройств.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Step(number: 1, title: "Сохраните список устройств") {
                    Button("Сохранить список устройств…") { plan.exportDevices() }
                        .disabled(!store.isConnected)
                }
                Step(number: 2, title: "Скопируйте промт для ИИ") {
                    Button {
                        plan.copyPrompt()
                    } label: {
                        Label(plan.copied ? "Скопировано" : "Скопировать промт",
                              systemImage: plan.copied ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(NotchLayout.accent)
                }
                Step(number: 3, title: "Отправьте ИИ") {
                    Text("Вставьте промт в чат и приложите: планировку с размерами (план БТИ или застройщика, файл SketchUp, набросок), фото комнат, список устройств и пару строк, где что висит. Ответьте на вопросы ИИ и сохраните полученный JSON в файл.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Step(number: 4, title: "Загрузите plan.json") {
                    PlanDropZone(model: plan, height: 110)
                }
                Text("Можно пропустить и вернуться позже: настройки → «Квартира». А если карта не нужна вовсе — выключите её на следующем шаге.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let message = plan.message {
                Label(message, systemImage: plan.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(plan.isError ? Color.red : Color.green)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Шаг 4. Как пользоваться

    private var usage: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Как пользоваться").font(.title2.bold())
            Feature(icon: "laptopcomputer", title: "Наведите курсор на чёлку",
                    text: "Панель выпадет. Уведите курсор, нажмите Esc или кликните мимо — спрячется.")
            Feature(icon: "cursorarrow.click.2", title: "Карта квартиры",
                    text: "Клик по лампе — вкл/выкл, правый клик — яркость, цвет и остальное. Тяните мышью — квартира повернётся; кнопки в углу — вид сверху и исходный ракурс.")
            Feature(icon: "square.grid.2x2.fill", title: "Сценарии ✦ и устройства ▦",
                    text: "Переключатель в правой части панели. На устройствах плитка: клик — вкл/выкл, ⚙︎ при наведении — все настройки.")
            Feature(icon: "house.fill", title: "Меню-домик в строке меню",
                    text: "Устройства, сценарии, план квартиры, настройки и эта инструкция («Как начать…»).")

            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Что показывать в панели").font(.headline)
                    PanelTogglesView()
                    LaunchAtLoginToggle(error: $error)
                    Text("Всё это можно поменять позже: шестерёнка в панели или «Настройки…» в меню-домике")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .font(.callout)
            }
        }
    }

    // MARK: - Кнопки

    private var footer: some View {
        HStack {
            if step > 0 {
                Button("Назад") { withAnimation { step -= 1 } }
            }
            Spacer()
            switch step {
            case 1 where !store.isConnected:
                Button("Подключу позже") { withAnimation { step += 1 } }
            case 2 where !plan.hasCustomPlan:
                Button("Пропустить — пока демо") { withAnimation { step += 1 } }
                    .keyboardShortcut(.defaultAction)
            case 3:
                Button("Открыть панель") { finish() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .tint(NotchLayout.accent)
            default:
                Button(step == 0 ? "Начать" : "Далее") { withAnimation { step += 1 } }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .tint(NotchLayout.accent)
            }
        }
    }
}

private struct Feature: View {
    let icon: String
    let title: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(NotchLayout.accent)
                .frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(NotchLayout.accent.opacity(0.12)))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
