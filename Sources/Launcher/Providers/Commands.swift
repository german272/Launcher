import AppKit
import SwiftUI

/// Built-in commands: launcher modes, system actions, window layouts and System Settings panes.
final class CommandsProvider {
    struct Command {
        let id: String
        let title: String
        var subtitle: String?
        let symbol: String
        let color: Color
        var icon: ItemIcon?
        var accessory = "Команда"
        var keywords: [String] = []
        let run: () -> ActionResult
    }

    /// The app that was in front when the launcher opened — window commands act on it.
    var targetApp: () -> NSRunningApplication? = { nil }
    var openSettings: () -> Void = {}

    private lazy var commands: [Command] = build()
    private lazy var searchables: [String: (Searchable, [Searchable])] = Dictionary(
        uniqueKeysWithValues: commands.map { ($0.id, (Searchable($0.title), $0.keywords.map(Searchable.init))) })

    func search(_ query: Query) -> [SearchItem] {
        commands.compactMap { command in
            guard let (title, keywords) = searchables[command.id],
                  let score = Fuzzy.match(query, title: title, keywords: keywords) else { return nil }
            var item = makeItem(command)
            item.score = score + (command.accessory == "Настройки" ? 0 : 20)
            return item
        }
    }

    func item(id: String) -> SearchItem? {
        commands.first { $0.id == id }.map(makeItem)
    }

    /// Shown under suggestions when nothing has been used yet.
    func starters() -> [SearchItem] {
        ["cmd:clipboard", "cmd:emoji", "cmd:files", "win:leftHalf", "cmd:lock", "cmd:settings"].compactMap(item(id:))
    }

    private func makeItem(_ c: Command) -> SearchItem {
        var subtitle = c.subtitle
        if c.id == "cmd:caffeinate" { subtitle = Caffeinate.isOn ? "Включено — Mac не уснёт" : "Не давать Mac засыпать" }
        return SearchItem(id: c.id, title: c.title, subtitle: subtitle, icon: c.icon ?? .symbol(c.symbol, c.color),
                          accessory: c.accessory, actions: [ItemAction(title: "Выполнить", symbol: "return", run: c.run)])
    }

    private func build() -> [Command] {
        var list: [Command] = [
            Command(id: "cmd:clipboard", title: "История буфера обмена", subtitle: "Всё, что вы копировали",
                    symbol: "doc.on.clipboard", color: .orange, keywords: ["clipboard history", "буфер", "clipboard", "вставить"]) {
                .push(.clipboard, "")
            },
            Command(id: "cmd:emoji", title: "Эмодзи", subtitle: "Найти и вставить эмодзи", symbol: "face.smiling",
                    color: .yellow, keywords: ["emoji", "смайлик", "смайлы"]) { .push(.emoji, "") },
            Command(id: "cmd:files", title: "Поиск файлов", subtitle: "По имени, тексту внутри и на картинках",
                    symbol: "doc.text.magnifyingglass", color: .blue, icon: AppIcons.fileSearch,
                    keywords: ["search files", "find file", "найти файл", "содержимое"]) { .push(.files, "") },

            Command(id: "cmd:lock", title: "Заблокировать экран", symbol: "lock.fill", color: .gray,
                    keywords: ["lock screen", "блокировка"]) {
                SystemActions.lockScreen(); return .close
            },
            Command(id: "cmd:sleep", title: "Сон", subtitle: "Перевести Mac в режим сна", symbol: "moon.zzz.fill", color: .indigo,
                    keywords: ["sleep", "спать", "уснуть"]) {
                Shell.run("/usr/bin/pmset", ["sleepnow"]); return .close
            },
            Command(id: "cmd:displaysleep", title: "Выключить дисплей", symbol: "display", color: .indigo,
                    keywords: ["display sleep", "погасить экран"]) {
                Shell.run("/usr/bin/pmset", ["displaysleepnow"]); return .close
            },
            Command(id: "cmd:restart", title: "Перезагрузить…", symbol: "arrow.clockwise.circle.fill", color: .red,
                    keywords: ["restart", "reboot", "перезагрузка"]) {
                Shell.appleScript("tell application \"loginwindow\" to «event aevtrrst»"); return .close
            },
            Command(id: "cmd:shutdown", title: "Выключить…", symbol: "power.circle.fill", color: .red,
                    keywords: ["shut down", "power off", "выключение"]) {
                Shell.appleScript("tell application \"loginwindow\" to «event aevtrsdn»"); return .close
            },
            Command(id: "cmd:logout", title: "Выйти из системы…", symbol: "rectangle.portrait.and.arrow.right", color: .red,
                    keywords: ["log out", "logout", "сменить пользователя"]) {
                Shell.appleScript("tell application \"loginwindow\" to «event aevtlogo»"); return .close
            },
            Command(id: "cmd:emptytrash", title: "Очистить корзину", symbol: "trash.fill", color: .gray,
                    keywords: ["empty trash", "корзина", "удалить"]) {
                SystemActions.emptyTrash(); return .close
            },
            Command(id: "cmd:darkmode", title: "Переключить тёмную тему", symbol: "circle.lefthalf.filled", color: .purple,
                    keywords: ["dark mode", "toggle appearance", "светлая тема", "темная"]) {
                Shell.appleScript("tell application \"System Events\" to tell appearance preferences to set dark mode to not dark mode")
                return .close
            },
            Command(id: "cmd:mute", title: "Выключить / включить звук", symbol: "speaker.slash.fill", color: .pink,
                    keywords: ["mute", "unmute", "тишина", "без звука"]) {
                Shell.appleScript("set volume output muted not (output muted of (get volume settings))")
                return .toast("Звук переключён")
            },
            Command(id: "cmd:eject", title: "Извлечь все диски", symbol: "eject.fill", color: .gray,
                    keywords: ["eject all", "unmount", "флешка"]) {
                Shell.appleScript("tell application \"Finder\" to eject (every disk whose ejectable is true)")
                return .toast("Диски извлекаются")
            },
            Command(id: "cmd:screenshot", title: "Снимок области в буфер", symbol: "camera.viewfinder", color: .teal,
                    keywords: ["screenshot", "скриншот", "снимок экрана"]) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { Shell.run("/usr/sbin/screencapture", ["-i", "-c"]) }
                return .close
            },
            Command(id: "cmd:caffeinate", title: "Не засыпать", symbol: "cup.and.saucer.fill", color: .brown,
                    keywords: ["caffeinate", "amphetamine", "keep awake", "кофеин", "не спать"]) {
                Caffeinate.toggle()
                return .toast(Caffeinate.isOn ? "Mac не уснёт" : "Обычный режим сна")
            },
            Command(id: "cmd:hideothers", title: "Скрыть остальные приложения", symbol: "eye.slash.fill", color: .gray,
                    keywords: ["hide others", "hide all", "спрятать"]) { [weak self] in
                let keep = self?.targetApp()?.processIdentifier
                for app in NSWorkspace.shared.runningApplications
                where app.activationPolicy == .regular && app.processIdentifier != keep { app.hide() }
                return .close
            },
            Command(id: "cmd:settings", title: "Настройки Launcher", symbol: "gearshape.fill", color: .gray,
                    keywords: ["preferences", "settings", "launcher"]) { [weak self] in
                self?.openSettings(); return .close
            },
            Command(id: "cmd:quit", title: "Выйти из Launcher", symbol: "xmark.circle.fill", color: .gray,
                    keywords: ["quit launcher"]) {
                DispatchQueue.main.async { NSApp.terminate(nil) }; return .close
            },
        ]

        for layout in WindowManager.Layout.allCases {
            list.append(Command(id: "win:\(layout.rawValue)", title: layout.title, subtitle: nil, symbol: layout.symbol,
                                color: .cyan, accessory: "Окно", keywords: layout.keywords + ["window", "окно"]) { [weak self] in
                if let error = WindowManager.apply(layout, to: self?.targetApp()) { return .toast(error) }
                return .close
            })
        }

        for pane in Self.panes {
            list.append(Command(id: "pane:\(pane.id)", title: pane.title, subtitle: "Системные настройки", symbol: pane.symbol,
                                color: pane.color, accessory: "Настройки", keywords: pane.keywords) {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:\(pane.id)")!)
                return .close
            })
        }
        return list
    }

    private struct Pane {
        let id: String
        let title: String
        let symbol: String
        let color: Color
        var icon: ItemIcon?
        let keywords: [String]
    }

    private static let panes: [Pane] = [
        Pane(id: "com.apple.wifi-settings-extension", title: "Wi‑Fi", symbol: "wifi", color: .blue, keywords: ["wifi", "вайфай", "интернет"]),
        Pane(id: "com.apple.BluetoothSettings", title: "Bluetooth", symbol: "dot.radiowaves.left.and.right", color: .blue, keywords: ["блютуз", "наушники"]),
        Pane(id: "com.apple.Network-Settings.extension", title: "Сеть", symbol: "network", color: .blue, keywords: ["network", "vpn"]),
        Pane(id: "com.apple.Sound-Settings.extension", title: "Звук", symbol: "speaker.wave.2.fill", color: .pink, keywords: ["sound", "audio", "микрофон"]),
        Pane(id: "com.apple.Displays-Settings.extension", title: "Дисплеи", symbol: "display", color: .blue, keywords: ["displays", "монитор", "разрешение", "экран"]),
        Pane(id: "com.apple.Battery-Settings.extension", title: "Аккумулятор", symbol: "battery.100", color: .green, keywords: ["battery", "батарея", "энергия"]),
        Pane(id: "com.apple.Keyboard-Settings.extension", title: "Клавиатура", symbol: "keyboard", color: .gray, keywords: ["keyboard", "раскладка", "сочетания"]),
        Pane(id: "com.apple.Trackpad-Settings.extension", title: "Трекпад", symbol: "rectangle.and.hand.point.up.left", color: .gray, keywords: ["trackpad", "жесты"]),
        Pane(id: "com.apple.Mouse-Settings.extension", title: "Мышь", symbol: "computermouse", color: .gray, keywords: ["mouse"]),
        Pane(id: "com.apple.settings.PrivacySecurity.extension", title: "Конфиденциальность и безопасность", symbol: "hand.raised.fill", color: .blue, keywords: ["privacy", "security", "разрешения"]),
        Pane(id: "com.apple.systempreferences.GeneralSettings", title: "Основные", symbol: "gearshape", color: .gray, keywords: ["general"]),
        Pane(id: "com.apple.Software-Update-Settings.extension", title: "Обновление ПО", symbol: "arrow.down.circle", color: .gray, keywords: ["software update", "обновления"]),
        Pane(id: "com.apple.Desktop-Settings.extension", title: "Рабочий стол и Dock", symbol: "dock.rectangle", color: .gray, keywords: ["dock", "desktop", "stage manager"]),
        Pane(id: "com.apple.Notifications-Settings.extension", title: "Уведомления", symbol: "bell.badge.fill", color: .red, keywords: ["notifications"]),
        Pane(id: "com.apple.Focus-Settings.extension", title: "Фокусирование", symbol: "moon.fill", color: .indigo, keywords: ["focus", "не беспокоить", "dnd"]),
        Pane(id: "com.apple.Wallpaper-Settings.extension", title: "Обои", symbol: "photo.fill", color: .cyan, keywords: ["wallpaper"]),
        Pane(id: "com.apple.Appearance-Settings.extension", title: "Оформление", symbol: "paintpalette.fill", color: .purple, keywords: ["appearance", "тема", "акцент"]),
        Pane(id: "com.apple.Accessibility-Settings.extension", title: "Универсальный доступ", symbol: "accessibility", color: .blue, keywords: ["accessibility"]),
        Pane(id: "com.apple.Users-Groups-Settings.extension", title: "Пользователи и группы", symbol: "person.2.fill", color: .gray, keywords: ["users"]),
        Pane(id: "com.apple.Screen-Time-Settings.extension", title: "Экранное время", symbol: "hourglass", color: .indigo, keywords: ["screen time"]),
        Pane(id: "com.apple.settings.Storage", title: "Хранилище", symbol: "internaldrive.fill", color: .gray, keywords: ["storage", "диск", "место"]),
        Pane(id: "com.apple.Passwords-Settings.extension", title: "Пароли", symbol: "key.fill", color: .gray, keywords: ["passwords"]),
        Pane(id: "com.apple.Lock-Screen-Settings.extension", title: "Экран блокировки", symbol: "lock.display", color: .gray, keywords: ["lock screen", "заставка"]),
    ]
}

enum SystemActions {
    static func lockScreen() {
        // SACLockScreenImmediate from login.framework; fallback: the system ⌃⌘Q shortcut.
        typealias Lock = @convention(c) () -> Void
        if let lib = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
           let sym = dlsym(lib, "SACLockScreenImmediate") {
            unsafeBitCast(sym, to: Lock.self)()
        } else {
            Keystroke.post(key: 12, flags: [.maskCommand, .maskControl]) // Q
        }
    }

    /// Emptying the Trash can't be undone, so it always asks first.
    static func emptyTrash() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Очистить корзину?"
        alert.informativeText = "Файлы будут удалены навсегда, это нельзя отменить."
        alert.addButton(withTitle: "Очистить")
        alert.addButton(withTitle: "Отмена")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Shell.appleScript("tell application \"Finder\" to empty trash")
    }
}

/// "Keep awake" without Amphetamine: an IOKit power assertion via ProcessInfo.
enum Caffeinate {
    private static var activity: NSObjectProtocol?
    static var isOn: Bool { activity != nil }
    static let changed = Notification.Name("LauncherCaffeinateChanged")

    static func toggle() {
        if let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        } else {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.idleSystemSleepDisabled, .idleDisplaySleepDisabled, .userInitiated],
                reason: "Launcher: не засыпать")
        }
        NotificationCenter.default.post(name: changed, object: nil)
    }
}
