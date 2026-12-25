import AppKit
import SwiftUI

// Главное окно приложения: фасты, панель и виджеты, план квартиры, подключение Яндекса.
// Пока окно открыто, приложение видно в Dock и по ⌘Tab; закрыли — снова живёт только в чёлке и строке меню.

enum MainSection: String, CaseIterable, Identifiable {
    case fasts, panel, plan, yandex

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fasts: return "Фасты"
        case .panel: return "Панель и виджеты"
        case .plan: return "Квартира"
        case .yandex: return "Яндекс"
        }
    }

    var icon: String {
        switch self {
        case .fasts: return "bolt.fill"
        case .panel: return "macwindow"
        case .plan: return "square.split.bottomrightquarter.fill"
        case .yandex: return "link"
        }
    }
}

@MainActor
final class MainWindowModel: ObservableObject {
    @Published var section: MainSection = .fasts
    /// Фаст, открытый в редакторе (nil — список фастов)
    @Published var draft: Fast?
}

private let openMainWindowNotification = Notification.Name("dev.alicenotch.openMainWindow")

@MainActor
final class MainWindowController: NSObject, NSWindowDelegate {
    /// Открыть окно из любого места приложения.
    /// target: "fasts" | "panel" | "plan" | "yandex" — раздел; "fast:new" — новый фаст; "fast:<id>" — редактор фаста
    nonisolated static func request(_ target: String?) {
        NotificationCenter.default.post(name: openMainWindowNotification, object: target)
    }

    private let store: HomeStore
    private let model = MainWindowModel()
    private var window: NSWindow?
    private let planModel: () -> PlanLoaderModel
    private let openPanel: () -> Void
    private let closePanel: () -> Void
    private let showOnboarding: () -> Void
    private var observer: NSObjectProtocol?

    init(store: HomeStore, planModel: @escaping () -> PlanLoaderModel,
         openPanel: @escaping () -> Void, closePanel: @escaping () -> Void,
         showOnboarding: @escaping () -> Void) {
        self.store = store
        self.planModel = planModel
        self.openPanel = openPanel
        self.closePanel = closePanel
        self.showOnboarding = showOnboarding
        super.init()
        observer = NotificationCenter.default.addObserver(
            forName: openMainWindowNotification, object: nil, queue: .main
        ) { [weak self] note in
            let target = note.object as? String
            Task { @MainActor in self?.show(target) }
        }
    }

    var isVisible: Bool { window?.isVisible == true }

    func show(_ target: String? = nil) {
        closePanel()   // панель в чёлке не должна висеть поверх окна
        route(target)
        if window == nil {
            let root = MainView(
                store: store, model: model, plan: planModel(),
                planInstalled: { [weak self] in self?.planInstalled() },
                showOnboarding: showOnboarding
            )
            let window = NSWindow(contentViewController: NSHostingController(rootView: root))
            window.title = "Алиса в чёлке"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.setContentSize(NSSize(width: 900, height: 640))
            window.center()
            window.setFrameAutosaveName("AliceMainWindow")
            self.window = window
        }
        // Обычное окно: с иконкой в Dock и переключением по ⌘Tab
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func route(_ target: String?) {
        guard let target else {
            if !store.isConnected { model.section = .yandex }
            return
        }
        if target == "fast:new" {
            model.section = .fasts
            model.draft = Fast.blank()
        } else if target.hasPrefix(Fast.scenarioPrefix) {
            model.section = .fasts
            if let fast = store.fasts.first(where: { $0.scenarioID == target }) { model.draft = fast }
        } else if let section = MainSection(rawValue: target) {
            model.section = section
        }
    }

    /// План загружен в разделе «Квартира» — показываем результат в панели
    private func planInstalled() {
        guard isVisible, model.section == .plan else { return }   // загрузка из мастера — он ведёт дальше сам
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 700_000_000)
            self?.openPanel()
        }
    }

    func windowWillClose(_ notification: Notification) {
        // Окно закрыли — приложение снова без иконки в Dock
        NSApp.setActivationPolicy(.accessory)
    }
}

// MARK: - Вид окна

struct MainView: View {
    @ObservedObject var store: HomeStore
    @ObservedObject var model: MainWindowModel
    @ObservedObject var plan: PlanLoaderModel
    let planInstalled: () -> Void
    let showOnboarding: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(minWidth: 800, idealWidth: 900, minHeight: 560, idealHeight: 640)
        .onChange(of: plan.installCount) { _ in planInstalled() }
    }

    // MARK: Боковая колонка

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Image(systemName: "house.circle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(NotchLayout.accent)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Алиса в чёлке").font(.headline)
                    Text("Дом с Алисой на Mac")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 14)

            ForEach(MainSection.allCases) { section in
                SidebarButton(section: section, selected: model.section == section) {
                    model.section = section
                }
            }

            Divider().padding(.vertical, 8).padding(.horizontal, 8)

            Button(action: showOnboarding) {
                HStack(spacing: 9) {
                    Image(systemName: "questionmark.circle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(NotchLayout.accent)
                        .frame(width: 20)
                    Text("Как начать")
                        .font(.system(size: 13))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .frame(height: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Пошаговый мастер: подключение Яндекса, план квартиры, как пользоваться")

            Spacer(minLength: 12)

            HStack(spacing: 6) {
                Circle()
                    .fill(store.isConnected ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                Text(store.isConnected ? "Яндекс подключён" : "Яндекс не подключён")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 18)
        .frame(width: 210)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color.primary.opacity(0.04))
    }

    // MARK: Разделы

    @ViewBuilder
    private var content: some View {
        switch model.section {
        case .fasts:
            FastsSection(store: store, model: model)
        case .panel:
            ScrollView {
                PanelSection(showOnboarding: showOnboarding)
                    .padding(28)
                    .frame(maxWidth: 620, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .plan:
            ScrollView {
                PlanLoaderView(model: plan)
                    .padding(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .yandex:
            ScrollView {
                YandexSection(store: store, exportDevices: { plan.exportDevices() })
                    .padding(28)
                    .frame(maxWidth: 620, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

private struct SidebarButton: View {
    let section: MainSection
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: section.icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(selected ? Color.white : NotchLayout.accent)
                    .frame(width: 20)
                Text(section.title)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color.white : Color.primary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(selected ? NotchLayout.accent : Color.primary.opacity(hovering ? 0.07 : 0))
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Заголовок раздела
struct SectionTitle: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.title2.bold())
            Text(subtitle)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Панель и виджеты

private struct PanelSection: View {
    let showOnboarding: () -> Void
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SectionTitle(title: "Панель и виджеты",
                         subtitle: "Панель выезжает из чёлки, когда наводите на неё курсор. Здесь — что в ней показывать.")

            GroupBox {
                VStack(alignment: .leading, spacing: 14) {
                    PanelTogglesView()
                    Divider()
                    LaunchAtLoginToggle(error: $error)
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Виджеты на рабочем столе", systemImage: "square.grid.2x2.fill")
                        .font(.headline)
                    Text("Правый клик по рабочему столу → «Изменить виджеты…» → «Алиса в чёлке». Есть три виджета: «Квартира», «Устройства» и «Сценарии» (в нём же фасты).")
                    Text("Какие устройства показывать в виджете: правый клик по плитке в панели → «Показывать в виджете». Какие сценарии и фасты идут первыми: булавка в списке сценариев.")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

        }
    }
}

// MARK: - Яндекс

private struct YandexSection: View {
    @ObservedObject var store: HomeStore
    let exportDevices: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SectionTitle(title: "Яндекс",
                         subtitle: "Приложение управляет устройствами через ваш аккаунт «Дома с Алисой». Токен хранится в связке ключей этого Mac.")

            ConnectYandexView(store: store)

            if store.isConnected {
                HStack {
                    Button("Обновить устройства") { Task { await store.refresh() } }
                    Button("Сохранить список устройств…", action: exportDevices)
                }
            }
        }
    }
}
