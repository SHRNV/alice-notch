import AppKit
import ServiceManagement
import SwiftUI

@MainActor
final class SettingsWindowController {
    private let store: HomeStore
    private var window: NSWindow?

    init(store: HomeStore) {
        self.store = store
    }

    func show() {
        if window == nil {
            let controller = NSHostingController(rootView: SettingsView(store: store))
            let window = NSWindow(contentViewController: controller)
            window.title = "Алиса в чёлке"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct SettingsView: View {
    @ObservedObject var store: HomeStore
    @State private var error: String?
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @AppStorage(Prefs.showScenariosKey) private var showScenarios = true
    @AppStorage(Prefs.showMapKey) private var showMap = true

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: "house.circle.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(NotchLayout.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Дом с Алисой на Mac").font(.title2.bold())
                    Text("Наведите курсор на чёлку, чтобы открыть панель")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            ConnectYandexView(store: store)

            Divider()

            PanelTogglesView()

            LaunchAtLoginToggle(error: $error)

            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(24)
        .frame(width: 500)
    }
}

// MARK: - Подключение Яндекса (используется в настройках и в мастере первого запуска)

struct ConnectYandexView: View {
    @ObservedObject var store: HomeStore
    @AppStorage("yandexClientID") private var clientID = ""
    @State private var token = ""
    @State private var busy = false
    @State private var error: String?

    static let callbackURL = "https://oauth.yandex.ru/verification_code"

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if store.isConnected {
                GroupBox {
                    HStack {
                        Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                        VStack(alignment: .leading) {
                            Text("Яндекс подключён").bold()
                            Text("Устройств: \(store.devices.count) · сценариев: \(store.scenarios.count)")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Отключить", role: .destructive) { store.disconnect() }
                    }
                    .padding(6)
                }
            } else {
                Step(number: 1, title: "Создайте приложение в Яндекс OAuth") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Платформа: «Для доступа к API или отладки». В поле «Доступ к данным» напечатайте iot и выберите iot:view и iot:control. Redirect URI:")
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Text(Self.callbackURL)
                                .font(.system(.callout, design: .monospaced))
                                .textSelection(.enabled)
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(Self.callbackURL, forType: .string)
                            } label: { Image(systemName: "doc.on.doc") }
                            .buttonStyle(.borderless)
                            .help("Скопировать")
                        }
                        Button("Открыть oauth.yandex.ru") { open("https://oauth.yandex.ru/client/new") }
                    }
                }

                Step(number: 2, title: "Вставьте ClientID и получите токен") {
                    HStack {
                        TextField("ClientID", text: $clientID)
                            .textFieldStyle(.roundedBorder)
                        Button("Получить токен") {
                            let id = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
                            open("https://oauth.yandex.ru/authorize?response_type=token&client_id=\(id)")
                        }
                        .disabled(clientID.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }

                Step(number: 3, title: "Скопируйте токен со страницы Яндекса") {
                    HStack {
                        SecureField("OAuth-токен", text: $token)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit(connect)
                        Button(action: connect) {
                            if busy { ProgressView().controlSize(.small) } else { Text("Подключить") }
                        }
                        .keyboardShortcut(.defaultAction)
                        .disabled(token.isEmpty || busy)
                    }
                }
            }

            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func connect() {
        guard !token.isEmpty, !busy else { return }
        busy = true
        error = nil
        Task {
            do {
                try await store.connect(token: token)
                token = ""
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }

    private func open(_ string: String) {
        if let url = URL(string: string) { NSWorkspace.shared.open(url) }
    }
}

/// Фича-тоглы панели: 3D-карта и сценарии
struct PanelTogglesView: View {
    @AppStorage(Prefs.showMapKey) private var showMap = true
    @AppStorage(Prefs.showScenariosKey) private var showScenarios = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Toggle("Показывать 3D-карту квартиры", isOn: $showMap)
                Text("Модель квартиры слева в панели: клик по лампе — вкл/выкл. Без неё панель уже и проще")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 20)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Toggle("Показывать сценарии", isOn: $showScenarios)
                Text("Сценарии из «Дома с Алисой» в панели и в меню-домике; без них панель сразу открывается со списком устройств")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 20)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct LaunchAtLoginToggle: View {
    @Binding var error: String?
    @State private var enabled = SMAppService.mainApp.status == .enabled

    var body: some View {
        Toggle("Запускать при входе в систему", isOn: Binding(
            get: { enabled },
            set: { set($0) }
        ))
    }

    private func set(_ value: Bool) {
        do {
            if value {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            enabled = value
        } catch {
            self.error = "Автозапуск: \(error.localizedDescription). Переместите приложение в «Программы» и попробуйте снова."
        }
    }
}

struct Step<Content: View>: View {
    let number: Int
    let title: String
    var done: Bool = false
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle().fill(done ? Color.green : NotchLayout.accent)
                if done {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                } else {
                    Text("\(number)")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                content
            }
        }
    }
}
