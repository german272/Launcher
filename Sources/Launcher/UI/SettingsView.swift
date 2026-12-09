import AppKit
import ServiceManagement
import SwiftUI

final class SettingsWindowController {
    private var window: NSWindow?

    func show() {
        if window == nil {
            let hosting = NSHostingController(rootView: SettingsView())
            let window = NSWindow(contentViewController: hosting)
            window.title = "Настройки Launcher"
            window.styleMask = [.titled, .closable]
            window.setContentSize(NSSize(width: 560, height: 680))
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(nil) // don't start with the first quicklink field selected
    }
}

/// Polls states that have no change notifications.
private final class SystemState: ObservableObject {
    @Published var accessibility = false
    @Published var launchAtLogin = false
    @Published var historyCount = 0
    @Published var imagesWithText = 0
    @Published var imagesQueued = 0
    @Published var imagesRunning = false
    private var timer: Timer?

    init() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in self?.refresh() }
    }

    deinit { timer?.invalidate() }

    func refresh() {
        accessibility = Permissions.accessibility
        launchAtLogin = Permissions.launchAtLogin
        historyCount = ClipboardStore.shared.entries.count
        imagesWithText = ImageTextIndex.shared.withText
        imagesQueued = ImageTextIndex.shared.queued
        imagesRunning = ImageTextIndex.shared.isRunning
    }
}

struct SettingsView: View {
    @StateObject private var state = SystemState()
    @State private var loginError: String?
    @State private var mainHotKey = Prefs.mainHotKey
    @State private var clipboardHotKey = Prefs.clipboardHotKey
    @State private var links = Prefs.quicklinks
    @State private var confirmClear = false

    @AppStorage(Prefs.filesInRootKey) private var filesInRoot = true
    @AppStorage(Prefs.defaultEngineKey) private var defaultEngine = "g"
    @AppStorage(Prefs.clipboardEnabledKey) private var clipboardEnabled = true
    @AppStorage(Prefs.clipboardRetentionKey) private var retention = 0
    @AppStorage(Prefs.clipboardImagesKey) private var clipboardImages = true
    @AppStorage(Prefs.autoPasteKey) private var autoPaste = true
    @AppStorage(Prefs.imageTextKey) private var imageText = true

    var body: some View {
        Form {
            Section("Общие") {
                Toggle("Запускать при входе в систему", isOn: Binding(
                    get: { state.launchAtLogin },
                    set: { setLaunchAtLogin($0) }
                ))
                if let loginError { Text(loginError).font(.caption).foregroundStyle(.red) }

                LabeledContent("Открыть Launcher") {
                    HotKeyRecorder(combo: Binding(get: { mainHotKey }, set: { mainHotKey = $0 ?? .optionSpace }),
                                   allowsClear: false) { combo in
                        Prefs.mainHotKey = combo ?? .optionSpace
                        NotificationCenter.default.post(name: Prefs.hotKeysChanged, object: false)
                    }
                }
                if SymbolicHotKeys.conflicting(mainHotKey) == SymbolicHotKeys.spotlight {
                    Text("Системный Spotlight на ⌘Пробел отключается, пока Launcher запущен, и возвращается при выходе.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Хотите вместо Spotlight — назначьте ⌘Пробел: системное сочетание отключится само.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                LabeledContent("Буфер обмена") {
                    HotKeyRecorder(combo: $clipboardHotKey, allowsClear: true) { combo in
                        Prefs.clipboardHotKey = combo
                        NotificationCenter.default.post(name: Prefs.hotKeysChanged, object: false)
                    }
                }
                PermissionRow(
                    title: "Универсальный доступ",
                    detail: "Для автовставки из буфера и эмодзи и для команд управления окнами. Без него — просто копирование.",
                    granted: state.accessibility,
                    action: {
                        Permissions.requestAccessibility()
                        Permissions.openAccessibilitySettings()
                    }
                )
            }

            Section("Поиск") {
                Toggle("Показывать файлы в общем поиске", isOn: $filesInRoot)
                Picker("Поиск в интернете по умолчанию", selection: $defaultEngine) {
                    ForEach(links.filter(\.takesQuery)) { Text($0.name).tag($0.keyword) }
                }
                Toggle("Распознавать текст на фото и картинках", isOn: $imageText)
                    .onChange(of: imageText) { _, on in if on { ImageTextIndex.shared.scan() } }
                HStack(alignment: .top) {
                    Text(imageTextStatus)
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Очистить") { ImageTextIndex.shared.clear(); state.refresh() }
                        .controlSize(.small)
                        .disabled(state.imagesWithText == 0 && !state.imagesRunning)
                }
                Text("Ошибся раскладкой — не страшно: «ыфафкш» найдёт Safari. Частые запросы запоминаются и поднимаются выше.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                ForEach($links) { $link in
                    HStack(spacing: 6) {
                        TextField("Название", text: $link.name).frame(width: 110)
                        TextField("Ключ", text: $link.keyword).frame(width: 52)
                        TextField("https://…{query}", text: $link.url)
                        IconButton(systemName: "minus.circle", help: "Удалить") {
                            links.removeAll { $0.id == link.id }
                        }
                    }
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                }
                HStack {
                    Button("Добавить") { links.append(Quicklink(name: "", keyword: "", url: "https://")) }
                    Button("По умолчанию") { links = Quicklink.defaults }
                    Spacer()
                    Text("Ключ + пробел + запрос: «yt котики»").font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("Быстрые ссылки")
            } footer: {
                Text("{query} в адресе заменяется на запрос. Без {query} — обычная закладка.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .onChange(of: links) { _, newValue in
                Prefs.quicklinks = newValue.filter { !$0.keyword.isEmpty && !$0.url.isEmpty }
            }

            Section("Буфер обмена") {
                Toggle("Сохранять историю буфера обмена", isOn: $clipboardEnabled)
                Toggle("Сохранять картинки", isOn: $clipboardImages).disabled(!clipboardEnabled)
                Toggle("Вставлять сразу (иначе только копировать)", isOn: $autoPaste)
                Picker("Хранить", selection: $retention) {
                    Text("Неделю").tag(7)
                    Text("Месяц").tag(30)
                    Text("3 месяца").tag(90)
                    Text("Год").tag(365)
                    Text("Всегда").tag(0)
                }
                HStack {
                    Text("Записей: \(state.historyCount). Хранится только на этом Mac, пароли из менеджеров паролей пропускаются.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Очистить…") { confirmClear = true }
                }
            }
            .confirmationDialog("Очистить историю буфера обмена?", isPresented: $confirmClear) {
                Button("Очистить", role: .destructive) { ClipboardStore.shared.clearHistory(); state.refresh() }
            } message: {
                Text("Закреплённые записи останутся.")
            }

            Section("Управление") {
                VStack(alignment: .leading, spacing: 6) {
                    ShortcutLine(keys: "↩ / ⌘↩", text: "основное / второе действие")
                    ShortcutLine(keys: "⌘K", text: "все действия: в Finder, копировать путь, завершить приложение…")
                    ShortcutLine(keys: "⌘1 … ⌘9", text: "сразу открыть результат по номеру")
                    ShortcutLine(keys: "⇥", text: "войти в команду или дописать ключ быстрой ссылки")
                    ShortcutLine(keys: "Esc", text: "назад, очистить, закрыть")
                    ShortcutLine(keys: "⌘⇧P  ⌃X", text: "в буфере: закрепить, удалить")
                }
                .padding(.vertical, 2)
            }
        }
        .formStyle(.grouped)
        // A grouped Form scrolls and has no ideal height of its own: without a fixed size the window collapses.
        .frame(width: 560, height: 680)
        .onAppear { state.refresh() }
    }

    private var imageTextStatus: String {
        var s = "Встроенный OCR macOS (рус/англ) проходит Рабочий стол, Документы, Загрузки, Изображения и iCloud Drive — "
            + "так находятся фото документов, которые Spotlight не распознал. Текст хранится только на этом Mac."
        if state.imagesRunning {
            s += state.imagesQueued > 0 ? " Распознаю… осталось \(state.imagesQueued)." : " Ищу картинки…"
        }
        if state.imagesWithText > 0 { s += " С текстом: \(state.imagesWithText)." }
        return s
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = error.localizedDescription
        }
        state.refresh()
    }
}

/// Click, then press the shortcut. Esc cancels, ⌫ clears (when allowed).
private struct HotKeyRecorder: View {
    @Binding var combo: HotKeyCombo?
    let allowsClear: Bool
    let onChange: (HotKeyCombo?) -> Void
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 4) {
            Button(action: toggle) {
                Text(recording ? "Нажмите сочетание…" : (combo?.display ?? "Не задано"))
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .frame(minWidth: 130)
            }
            .buttonStyle(.bordered)
            .tint(recording ? .accentColor : nil)
            if allowsClear, combo != nil, !recording {
                IconButton(systemName: "xmark.circle.fill", help: "Убрать") { set(nil) }
            }
        }
        .onDisappear(perform: stop)
    }

    private func toggle() { recording ? stop() : start() }

    private func start() {
        recording = true
        // Free the current hotkeys so pressing them gets recorded instead of firing.
        NotificationCenter.default.post(name: Prefs.hotKeysChanged, object: true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { stop(); return nil }                          // Esc
            if event.keyCode == 51, allowsClear { set(nil); stop(); return nil }  // ⌫
            if let new = HotKeyCombo(event: event) { set(new); stop() } else { NSSound.beep() }
            return nil
        }
    }

    private func stop() {
        guard recording else { return }
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        NotificationCenter.default.post(name: Prefs.hotKeysChanged, object: false)
    }

    private func set(_ value: HotKeyCombo?) {
        combo = value
        onChange(value)
    }
}

private struct ShortcutLine: View {
    let keys: String
    let text: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(keys).font(.system(size: 12, weight: .medium, design: .rounded)).frame(width: 96, alignment: .leading)
            Text(text).font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct PermissionRow: View {
    let title: String
    let detail: String
    let granted: Bool
    let action: () -> Void

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if granted {
                Label("Есть", systemImage: "checkmark.circle.fill").foregroundStyle(.green).labelStyle(.titleAndIcon)
            } else {
                Button("Разрешить", action: action)
            }
        }
    }
}
