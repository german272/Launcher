import AppKit
import Carbon.HIToolbox

/// Installed applications, with localized and English names as search keys.
final class AppsProvider {
    struct App {
        let url: URL
        let bundleID: String
        let name: String
        let title: Searchable
        let keywords: [Searchable]
    }

    private(set) var apps: [App] = []
    private var lastScan = Date.distantPast
    private var scanning = false
    private let queue = DispatchQueue(label: "local.launcher.apps", qos: .userInitiated)

    private static let roots = [
        "/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
        NSHomeDirectory() + "/Applications", "/System/Library/CoreServices/Applications",
    ]
    private static let extras = ["/System/Library/CoreServices/Finder.app"]

    func scanNow() {
        apps = Self.scan()
        lastScan = Date()
    }

    /// Rescans in the background when the list is older than 30 s; new apps show up on the next keystroke.
    func refreshIfStale() {
        guard !scanning, Date().timeIntervalSince(lastScan) > 30 else { return }
        scanning = true
        queue.async { [weak self] in
            let apps = Self.scan()
            DispatchQueue.main.async {
                self?.apps = apps
                self?.lastScan = Date()
                self?.scanning = false
            }
        }
    }

    private static func scan() -> [App] {
        let fm = FileManager.default
        var urls: [URL] = extras.map { URL(fileURLWithPath: $0) }
        for root in roots {
            guard let names = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for name in names where !name.hasPrefix(".") {
                let url = URL(fileURLWithPath: root).appendingPathComponent(name)
                if name.hasSuffix(".app") {
                    urls.append(url)
                } else if root == "/Applications", !["Utilities"].contains(name),
                          let inner = try? fm.contentsOfDirectory(atPath: url.path) {
                    // Vendor folders: /Applications/Adobe Photoshop 2025/Adobe Photoshop 2025.app
                    urls += inner.filter { $0.hasSuffix(".app") }.map { url.appendingPathComponent($0) }
                }
            }
        }
        var seen = Set<String>()
        var result: [App] = []
        for url in urls {
            guard let bundle = Bundle(url: url) else { continue }
            let id = bundle.bundleIdentifier ?? url.path
            guard seen.insert(id).inserted else { continue }
            let display = (fm.displayName(atPath: url.path) as NSString).deletingPathExtension
            let info = bundle.localizedInfoDictionary ?? [:]
            let base = bundle.infoDictionary ?? [:]
            var names = Set<String>()
            for key in ["CFBundleDisplayName", "CFBundleName"] {
                if let n = info[key] as? String { names.insert(n) }
                if let n = base[key] as? String { names.insert(n) }
            }
            names.insert(url.deletingPathExtension().lastPathComponent)
            names.remove(display)
            var keywords = names.map(Searchable.init)
            keywords += (aliases[id] ?? []).map(Searchable.init)
            result.append(App(url: url, bundleID: id, name: display, title: Searchable(display), keywords: keywords))
        }
        return result
    }

    /// Extra names people actually type.
    private static let aliases: [String: [String]] = [
        "com.apple.systempreferences": ["settings", "preferences", "настройки"],
        "com.apple.ActivityMonitor": ["task manager", "диспетчер задач", "процессы"],
        "com.apple.Terminal": ["console", "консоль", "shell"],
        "com.microsoft.VSCode": ["vscode", "code"],
        "com.apple.finder": ["files", "файлы", "проводник"],
        "com.apple.calculator": ["calc", "калькулятор"],
        "com.apple.Safari": ["browser", "браузер"],
        "com.google.Chrome": ["browser", "браузер"],
        "com.apple.mail": ["email", "почта"],
        "ru.keepcoder.Telegram": ["tg", "телега", "телеграм"],
        "com.tdesktop.Telegram": ["tg", "телега", "телеграм"],
        "com.apple.iCal": ["calendar", "календарь"],
        "com.apple.Notes": ["notes", "заметки"],
        "com.apple.reminders": ["todo", "напоминания"],
        "com.apple.AppStore": ["appstore", "магазин"],
        "com.apple.dt.Xcode": ["xcode"],
        "com.apple.Passwords": ["passwords", "пароли", "keychain"],
    ]

    func search(_ query: Query) -> [SearchItem] {
        let running = runningApps()
        return apps.compactMap { app in
            guard let score = Fuzzy.match(query, title: app.title, keywords: app.keywords) else { return nil }
            var item = makeItem(app, running: running[app.bundleID])
            item.score = score + 40
            return item
        }
    }

    func item(id: String) -> SearchItem? {
        guard let app = apps.first(where: { "app:" + $0.bundleID == id }) else { return nil }
        return makeItem(app, running: runningApps()[app.bundleID])
    }

    private func runningApps() -> [String: NSRunningApplication] {
        var map: [String: NSRunningApplication] = [:]
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            if let id = app.bundleIdentifier { map[id] = app }
        }
        return map
    }

    private func makeItem(_ app: App, running: NSRunningApplication?) -> SearchItem {
        let url = app.url
        var actions = [
            ItemAction(title: "Открыть", symbol: "arrow.up.forward.app") {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
                return .close
            },
            ItemAction(title: "Показать в Finder", symbol: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting([url])
                return .close
            },
            ItemAction(title: "Копировать путь", symbol: "doc.on.doc", shortcut: KeyShortcut(keyCode: kVK_ANSI_C, modifiers: [.command, .shift])) {
                .copy(.text(url.path))
            },
        ]
        if let running {
            actions.append(ItemAction(title: running.isHidden ? "Показать" : "Скрыть", symbol: "eye.slash",
                                      shortcut: .cmd(kVK_ANSI_H)) {
                if running.isHidden { running.unhide() } else { running.hide() }
                return .close
            })
            actions.append(ItemAction(title: "Завершить", symbol: "xmark.circle", destructive: true) {
                running.terminate()
                return .toast("\(app.name) завершается")
            })
            actions.append(ItemAction(title: "Завершить принудительно", symbol: "bolt.circle", destructive: true) {
                running.forceTerminate()
                return .toast("\(app.name) завершён")
            })
        }
        return SearchItem(id: "app:" + app.bundleID, title: app.name, subtitle: nil, icon: .file(url),
                          accessory: "Приложение", isRunning: running != nil, actions: actions)
    }
}
