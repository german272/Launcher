import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: LauncherController!
    private var settings: SettingsWindowController!
    private var statusItem: NSStatusItem!
    private var mainHotKey: HotKey?
    private var clipboardHotKey: HotKey?
    private var disabledSymbolic: Int32?
    private var signalSources: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        Prefs.registerDefaults()
        // Debug: `--ocr <image>` prints what the image-text index would store for it.
        if let i = CommandLine.arguments.firstIndex(of: "--ocr"), CommandLine.arguments.indices.contains(i + 1) {
            print(ImageTextIndex.recognize(URL(fileURLWithPath: CommandLine.arguments[i + 1])))
            exit(0)
        }
        // Debug: `--calc "expr" …` prints the calculator card for each expression (and whether files would be skipped).
        if let i = CommandLine.arguments.firstIndex(of: "--calc") {
            Currency.shared.refreshIfNeeded()
            let deadline = Date().addingTimeInterval(5)
            while Currency.shared.rate("BTC") == nil, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
            for expr in CommandLine.arguments.dropFirst(i + 1) {
                let skip = Calculator.looksLikeExpression(expr) ? " [no files]" : ""
                if let r = Calculator.evaluate(expr) {
                    print("\(expr)  ⇒  \(r.input) (\(r.inputLabel)) → \(r.output) (\(r.outputLabel)) copy=\(r.copyValue)\(skip)")
                } else {
                    print("\(expr)  ⇒  —\(skip)")
                }
            }
            exit(0)
        }
        if CommandLine.arguments.contains("--snapshot") {
            DebugSnapshot.run()
            return
        }
        installEditMenu()
        controller = LauncherController()
        settings = SettingsWindowController()
        controller.onOpenSettings = { [weak self] in self?.settings.show() }
        ClipboardStore.shared.start()
        Currency.shared.refreshIfNeeded()
        ImageTextIndex.shared.start()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        updateStatusIcon()
        NotificationCenter.default.addObserver(forName: Caffeinate.changed, object: nil, queue: .main) { [weak self] _ in
            self?.updateStatusIcon()
        }

        LoginItem.enableOnce()
        installRestoreHandlers()
        applyHotKeys()
        NotificationCenter.default.addObserver(forName: Prefs.hotKeysChanged, object: nil, queue: .main) { [weak self] note in
            if note.object as? Bool == true { self?.suspendHotKeys() } else { self?.applyHotKeys() }
        }

        // Debug: `--demo-show [query] [clipboard|emoji|files]` opens the real panel right away.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--demo-show") {
            let query = args.indices.contains(i + 1) ? args[i + 1] : ""
            let mode: Mode = args.contains("clipboard") ? .clipboard : args.contains("emoji") ? .emoji : args.contains("files") ? .files : .root
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.controller.show(mode: mode, query: query) }
            return
        }

        if !UserDefaults.standard.bool(forKey: "didLaunchBefore") {
            UserDefaults.standard.set(true, forKey: "didLaunchBefore")
            settings.show()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.controller.show() }
        }
    }

    /// Never shown (accessory app), but routes ⌘A/⌘C/⌘V/⌘X/⌘Z in the Settings window's text fields.
    private func installEditMenu() {
        let main = NSMenu()
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Правка")
        edit.addItem(withTitle: "Отменить", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Повторить", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Вырезать", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Копировать", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Вставить", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Выбрать все", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        let windowItem = NSMenuItem()
        let window = NSMenu(title: "Окно")
        window.addItem(withTitle: "Закрыть", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = window
        main.addItem(windowItem)
        NSApp.mainMenu = main
    }

    // MARK: - Hotkeys

    private func applyHotKeys() {
        suspendHotKeys()
        let main = Prefs.mainHotKey
        // ⌘Space belongs to Spotlight: switch the system shortcut off while we hold it.
        if let symbolic = SymbolicHotKeys.conflicting(main) {
            SymbolicHotKeys.set(symbolic, enabled: false)
            disabledSymbolic = symbolic
        }
        mainHotKey = HotKey(main) { [weak self] in self?.controller.toggle() }
        if mainHotKey == nil { Log.main.error("Main hotkey \(main.display) is taken") }
        if let clip = Prefs.clipboardHotKey {
            clipboardHotKey = HotKey(clip) { [weak self] in self?.controller.toggle(mode: .clipboard) }
        }
    }

    private func suspendHotKeys() {
        mainHotKey = nil
        clipboardHotKey = nil
        restoreSymbolic()
    }

    private func restoreSymbolic() {
        if let id = disabledSymbolic { SymbolicHotKeys.set(id, enabled: true) }
        disabledSymbolic = nil
    }

    /// Whatever happens to this process, the user must get Spotlight's ⌘Space back.
    private func installRestoreHandlers() {
        atexit {
            SymbolicHotKeys.set(SymbolicHotKeys.spotlight, enabled: true)
            SymbolicHotKeys.set(SymbolicHotKeys.finderSearch, enabled: true)
        }
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { exit(0) }
            source.resume()
            signalSources.append(source)
        }
        for sig in [SIGSEGV, SIGBUS, SIGILL, SIGABRT, SIGTRAP, SIGFPE] {
            signal(sig) { s in
                SymbolicHotKeys.set(SymbolicHotKeys.spotlight, enabled: true)
                SymbolicHotKeys.set(SymbolicHotKeys.finderSearch, enabled: true)
                signal(s, SIG_DFL)
                raise(s)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        restoreSymbolic()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        controller.show()
        return false
    }

    // MARK: - Menu bar

    private func updateStatusIcon() {
        let name = Caffeinate.isOn ? "cup.and.saucer.fill" : "sparkle.magnifyingglass"
        statusItem.button?.image = NSImage(systemSymbolName: name, accessibilityDescription: "Launcher")
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            let menu = NSMenu()
            let open = menu.addItem(withTitle: "Открыть Launcher  \(Prefs.mainHotKey.display)", action: #selector(showLauncher), keyEquivalent: "")
            open.target = self
            menu.addItem(withTitle: "Буфер обмена", action: #selector(showClipboard), keyEquivalent: "").target = self
            if Caffeinate.isOn {
                menu.addItem(withTitle: "Выключить «Не засыпать»", action: #selector(toggleCaffeinate), keyEquivalent: "").target = self
            }
            menu.addItem(withTitle: "Настройки…", action: #selector(openSettings), keyEquivalent: ",").target = self
            menu.addItem(.separator())
            menu.addItem(withTitle: "Выйти", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            statusItem.menu = menu
            sender.performClick(nil)
            statusItem.menu = nil
            return
        }
        controller.toggle()
    }

    @objc private func showLauncher() { controller.show() }
    @objc private func showClipboard() { controller.show(mode: .clipboard) }
    @objc private func toggleCaffeinate() { Caffeinate.toggle() }
    @objc private func openSettings() { settings.show() }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
