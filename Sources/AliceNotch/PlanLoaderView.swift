import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class PlanLoaderModel: ObservableObject {
    @Published var message: String?
    @Published var isError = false
    @Published var copied = false
    @Published private(set) var hasCustomPlan = PlanStore.hasCustomPlan
    /// Растёт после каждой успешной загрузки — на это реагируют окна
    @Published private(set) var installCount = 0
    /// Вызывается после успешной загрузки плана (окно «План квартиры» закрывается и открывает панель)
    var onInstalled: (() -> Void)?

    private let onPlanChanged: () -> Void
    private let onExportDevices: () -> Void

    init(onPlanChanged: @escaping () -> Void, onExportDevices: @escaping () -> Void) {
        self.onPlanChanged = onPlanChanged
        self.onExportDevices = onExportDevices
    }

    func install(_ url: URL) {
        do {
            try PlanStore.install(from: url)
            hasCustomPlan = true
            isError = false
            message = "План «\(url.lastPathComponent)» загружен — 3D-карта обновлена"
            onPlanChanged()
            installCount += 1
            onInstalled?()
        } catch {
            isError = true
            message = error.localizedDescription
        }
    }

    func chooseFile() {
        let panel = NSOpenPanel()
        panel.title = "План квартиры"
        panel.message = "Выберите файл плана (.json)"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        install(url)
    }

    func copyPrompt() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(PlanPrompt.text, forType: .string)
        copied = true
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            self?.copied = false
        }
    }

    func exportDevices() { onExportDevices() }

    func reveal() {
        NSWorkspace.shared.activateFileViewerSelecting([PlanStore.fileURL])
    }

    func resetToDemo() {
        PlanStore.resetToDemo()
        hasCustomPlan = false
        isError = false
        message = "Включена демо-квартира"
        onPlanChanged()
    }
}

@MainActor
final class PlanLoaderWindowController {
    private var window: NSWindow?
    let model: PlanLoaderModel

    private let openPanel: () -> Void

    init(onPlanChanged: @escaping () -> Void, onExportDevices: @escaping () -> Void,
         openPanel: @escaping () -> Void) {
        model = PlanLoaderModel(onPlanChanged: onPlanChanged, onExportDevices: onExportDevices)
        self.openPanel = openPanel
        model.onInstalled = { [weak self] in self?.planInstalled() }
    }

    /// План загружен из этого окна: даём секунду увидеть «загружен», закрываем окно и показываем панель с картой
    private func planInstalled() {
        guard let window, window.isVisible else { return }  // загрузка была из мастера — он сам ведёт дальше
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard let self, let window = self.window, window.isVisible else { return }
            window.close()
            self.openPanel()
        }
    }

    func show() {
        model.message = nil
        if window == nil {
            let controller = NSHostingController(rootView: PlanLoaderView(model: model))
            let window = NSWindow(contentViewController: controller)
            window.title = "План квартиры"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct PlanLoaderView: View {
    @ObservedObject var model: PlanLoaderModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: "square.split.bottomrightquarter.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(NotchLayout.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("План квартиры").font(.title2.bold())
                    Text(model.hasCustomPlan ? "Сейчас загружен ваш план" : "Сейчас показана демо-квартира")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Нет файла плана? Его соберёт ИИ")
                        .font(.headline)
                    Text("Скопируйте промт и вставьте в чат с ИИ (Claude, ChatGPT) вместе с планировкой, фото комнат, списком устройств и описанием, где что висит. Ответ сохраните в файл .json и загрузите ниже.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button {
                            model.copyPrompt()
                        } label: {
                            Label(model.copied ? "Скопировано" : "Скопировать промт",
                                  systemImage: model.copied ? "checkmark" : "doc.on.doc")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(NotchLayout.accent)
                        Button("Сохранить список устройств…") { model.exportDevices() }
                    }
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            dropZone

            if let message = model.message {
                Label(message, systemImage: model.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(model.isError ? Color.red : Color.green)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if model.hasCustomPlan {
                HStack {
                    Button("Показать файл плана в Finder") { model.reveal() }
                    Spacer()
                    Button("Вернуть демо-квартиру", role: .destructive) { model.resetToDemo() }
                }
                .font(.callout)
            }
        }
        .padding(24)
        .frame(width: 520)
    }

    private var dropZone: some View {
        PlanDropZone(model: model, height: 160)
    }
}

/// Поле «перетащите plan.json сюда»
struct PlanDropZone: View {
    @ObservedObject var model: PlanLoaderModel
    var height: CGFloat = 160
    @State private var dropTargeted = false

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "arrow.down.doc.fill")
                .font(.system(size: height > 120 ? 30 : 22))
                .foregroundStyle(dropTargeted ? NotchLayout.accent : Color.secondary)
            Text("Перетащите сюда plan.json")
                .font(.headline)
            Button("Выбрать файл…") { model.chooseFile() }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(dropTargeted ? NotchLayout.accent.opacity(0.12) : Color.secondary.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                .foregroundStyle(dropTargeted ? NotchLayout.accent : Color.secondary.opacity(0.4))
        )
        .onDrop(of: [UTType.fileURL], isTargeted: $dropTargeted) { providers in
            guard let provider = providers.first else { return false }
            let model = self.model
            _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                guard let data, let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                Task { @MainActor in model.install(url) }
            }
            return true
        }
    }
}
