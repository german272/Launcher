import AppKit
import Carbon.HIToolbox

/// Owns the search pipeline and the panel: builds results for the current mode and query, runs actions.
final class LauncherController {
    let model = LauncherModel()
    let apps = AppsProvider()
    let commands = CommandsProvider()
    private let quicklinks = QuicklinksProvider()
    private let files = FileSearch()
    private let emoji = EmojiProvider()
    private let clipboard = ClipboardStore.shared
    private var fileWork: DispatchWorkItem?
    private var observers: [NSObjectProtocol] = []
    /// Frontmost app when the launcher opened: window commands and paste target it.
    private var targetApp: NSRunningApplication?

    private(set) lazy var panel: LauncherPanelController = {
        let panel = LauncherPanelController(model: model)
        panel.onKeyDown = { [weak self] event in self?.handleKey(event) ?? false }
        panel.onResign = { [weak self] in self?.hide() }
        panel.onHover = { [weak self] index in
            guard let self, !self.model.actionsOpen else { return }
            self.model.selectedIndex = index
        }
        panel.onClick = { [weak self] index in
            self?.model.selectedIndex = index
            self?.runAction(0)
        }
        panel.onRunAction = { [weak self] index in self?.runAction(index) }
        panel.onToggleActions = { [weak self] in self?.toggleActions() }
        panel.onBack = { [weak self] in self?.back() }
        panel.onOpenSettings = { [weak self] in
            self?.hide()
            self?.onOpenSettings?()
        }
        return panel
    }()

    var onOpenSettings: (() -> Void)?

    init() {
        commands.targetApp = { [weak self] in self?.targetApp }
        commands.openSettings = { [weak self] in self?.onOpenSettings?() }
        model.onQueryChange = { [weak self] in self?.refresh() }
        apps.scanNow()
        let center = NotificationCenter.default
        for name in [ClipboardStore.changed, Currency.ratesUpdated] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let self, self.panel.isVisible else { return }
                if note.name == ClipboardStore.changed, self.model.mode != .clipboard { return }
                self.refresh(keepSelection: true)
            })
        }
    }

    // MARK: - Showing

    func toggle(mode: Mode = .root) {
        if panel.isVisible {
            if model.mode == mode { hide() } else { open(mode, query: "") }
            return
        }
        show(mode: mode)
    }

    func show(mode: Mode = .root, query: String = "") {
        let front = NSWorkspace.shared.frontmostApplication
        if front?.processIdentifier != ProcessInfo.processInfo.processIdentifier { targetApp = front }
        apps.refreshIfStale()
        Currency.shared.refreshIfNeeded()
        model.setMode(mode, query: query)
        refresh()
        panel.show()
    }

    func hide() {
        guard panel.isVisible else { return }
        panel.hide()
        model.actionsOpen = false
        files.cancel()
        fileWork?.cancel()
    }

    private func open(_ mode: Mode, query: String) {
        model.setMode(mode, query: query)
        refresh()
        panel.focusSearchField()
    }

    private func back() {
        if model.actionsOpen { model.actionsOpen = false; return }
        if model.mode != .root { open(.root, query: ""); return }
        if !model.query.isEmpty { model.query = ""; return }
        hide()
    }

    // MARK: - Results

    func refresh(keepSelection: Bool = false) {
        let query = Query(model.query)
        fileWork?.cancel()
        files.cancel()
        model.loading = false
        switch model.mode {
        case .root: buildRoot(query, keepSelection: keepSelection)
        case .clipboard: model.setSections(clipboard.search(query), keepSelection: keepSelection)
        case .emoji: model.setSections([ResultSection(kind: .emoji, items: emoji.search(query))], keepSelection: keepSelection)
        case .files: buildFiles(query, keepSelection: keepSelection)
        }
    }

    private func buildRoot(_ query: Query, keepSelection: Bool) {
        guard !query.isEmpty else {
            let recent = Usage.shared.top(8, matching: "").compactMap(resolve)
            var sections = [ResultSection(kind: .suggestions, title: "Недавние", items: recent)]
            let shown = Set(recent.map(\.id))
            let starters = commands.starters().filter { !shown.contains($0.id) }
            sections.append(ResultSection(kind: .commands, title: "Команды", items: starters))
            model.setSections(sections, keepSelection: keepSelection)
            return
        }

        var sections: [ResultSection] = []
        if let calc = Calculator.evaluate(query.text) {
            let copy = calc.copyValue
            var actions = [ItemAction]()
            if !copy.isEmpty {
                actions = [
                    ItemAction(title: "Копировать результат", symbol: "doc.on.doc") { .copy(.text(copy)) },
                    ItemAction(title: "Вставить результат", symbol: "text.insert") { .paste(.text(copy)) },
                    ItemAction(title: "Копировать с выражением", symbol: "equal",
                               shortcut: KeyShortcut(keyCode: kVK_ANSI_C, modifiers: [.command, .shift])) {
                        .copy(.text("\(calc.input) = \(calc.output)"))
                    },
                ]
            }
            sections.append(ResultSection(kind: .calculator, items: [
                SearchItem(id: "calc", title: calc.output, subtitle: calc.input, icon: .symbol("equal", .orange),
                           style: .calculator(calc), actions: actions, learns: false),
            ]))
        }

        var results = apps.search(query) + commands.search(query) + quicklinks.search(query)
        for i in results.indices { results[i].score += Usage.shared.bonus(id: results[i].id, query: query) }
        results.sort { $0.score > $1.score }
        sections.append(ResultSection(kind: .results, title: "Результаты", items: Array(results.prefix(40))))
        let fallbacks = quicklinks.fallbacks(query)
        model.setSections(sections + [ResultSection(kind: .fallback, title: "Ещё", items: fallbacks)], keepSelection: keepSelection)

        // Files trickle in afterwards so typing never waits on Spotlight.
        let isIntent = sections.first?.kind == .calculator || results.first.map { $0.score >= 2500 } == true
            || Calculator.looksLikeExpression(query.text)
        guard Prefs.filesInRoot, query.text.count >= 3, !isIntent else { return }
        scheduleFiles(query, limit: 5, content: true) { [weak self] items in
            guard let self else { return }
            var all = sections
            if !items.isEmpty { all.append(ResultSection(kind: .files, title: "Файлы", items: items)) }
            all.append(ResultSection(kind: .fallback, title: "Ещё", items: fallbacks))
            self.model.setSections(all, keepSelection: true)
        }
    }

    private func buildFiles(_ query: Query, keepSelection: Bool) {
        guard query.text.count >= 2 else {
            model.setSections([], keepSelection: keepSelection)
            return
        }
        model.loading = true
        scheduleFiles(query, limit: 60, content: true) { [weak self] items in
            self?.model.setSections([ResultSection(kind: .files, title: "Файлы", items: items)], keepSelection: true)
        }
    }

    private func scheduleFiles(_ query: Query, limit: Int, content: Bool = false, deliver: @escaping ([SearchItem]) -> Void) {
        let text = query.text
        let work = DispatchWorkItem { [weak self] in
            self?.model.loading = true
            self?.files.search(text, limit: limit, content: content) { [weak self] items in
                guard let self, Query(self.model.query).text == text else { return }
                self.model.loading = false
                deliver(items)
            }
        }
        fileWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    private func resolve(_ id: String) -> SearchItem? {
        if id.hasPrefix("app:") { return apps.item(id: id) }
        if id.hasPrefix("cmd:") || id.hasPrefix("win:") || id.hasPrefix("pane:") { return commands.item(id: id) }
        return nil
    }

    // MARK: - Actions

    func runAction(_ index: Int) {
        guard let item = model.selectedItem, item.actions.indices.contains(index) else { return }
        model.actionsOpen = false
        if item.learns { Usage.shared.record(id: item.id, query: model.mode == .root ? model.query : "") }
        perform(item.actions[index].run())
    }

    private func perform(_ result: ActionResult) {
        switch result {
        case .close: hide()
        case .stay: break
        case .toast(let text):
            hide()
            HUD.show(text)
        case .push(let mode, let query): open(mode, query: query)
        case .query(let text):
            model.query = text
            panel.focusSearchField()
        case .reload: refresh(keepSelection: true)
        case .copy(let content):
            hide()
            content.write(to: .general)
            HUD.show("Скопировано")
        case .paste(let content):
            hide()
            content.write(to: .general)
            guard Prefs.autoPaste else { HUD.show("Скопировано"); return }
            guard Permissions.accessibility else {
                HUD.show("Скопировано — для автовставки дайте Универсальный доступ")
                return
            }
            targetApp?.activate()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { Keystroke.pasteIntoFrontApp() }
        }
    }

    private func toggleActions() {
        guard let item = model.selectedItem, !item.actions.isEmpty else { return }
        model.actionsIndex = 0
        model.actionsOpen.toggle()
    }

    // MARK: - Keyboard

    /// Local key monitor while the panel is key. Returns true to swallow the event.
    func handleKey(_ event: NSEvent) -> Bool {
        let key = Int(event.keyCode)
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let ctrl = flags == .control

        if model.actionsOpen {
            switch key {
            case kVK_Escape: model.actionsOpen = false
            case kVK_UpArrow: model.moveActions(-1)
            case kVK_DownArrow: model.moveActions(1)
            case kVK_Return, kVK_ANSI_KeypadEnter: runAction(model.actionsIndex)
            case kVK_ANSI_K where flags == .command: model.actionsOpen = false
            default: _ = runShortcut(event)
            }
            return true
        }

        // Text editing shortcuts: an accessory app gets no Edit menu routing inside a non-activating panel,
        // so send them to the field editor directly (by key code — works in the Russian layout too).
        if flags == .command || flags == [.command, .shift], let action = Self.editActions[key] {
            if key == kVK_ANSI_Z, flags.contains(.shift) {
                NSApp.sendAction(Selector(("redo:")), to: nil, from: nil)
            } else if !flags.contains(.shift) {
                NSApp.sendAction(action, to: nil, from: nil)
            } else {
                return runShortcut(event)
            }
            return true
        }

        switch key {
        case kVK_Escape:
            back()
            return true
        case kVK_UpArrow:
            model.move(model.mode == .emoji ? -LauncherModel.emojiColumns : -1)
            return true
        case kVK_DownArrow:
            model.move(model.mode == .emoji ? LauncherModel.emojiColumns : 1)
            return true
        // ⌘← / ⌘→ turn pages of a selected PDF (otherwise they move the cursor as usual).
        case kVK_LeftArrow where flags == .command && model.selectedIsPDF,
             kVK_RightArrow where flags == .command && model.selectedIsPDF:
            NotificationCenter.default.post(name: FileInfo.turnPage, object: key == kVK_LeftArrow ? -1 : 1)
            return true
        case kVK_LeftArrow where model.mode == .emoji && flags.isEmpty:
            model.move(-1)
            return true
        case kVK_RightArrow where model.mode == .emoji && flags.isEmpty:
            model.move(1)
            return true
        case kVK_ANSI_P where ctrl, kVK_ANSI_K where ctrl:
            model.move(-1)
            return true
        case kVK_ANSI_N where ctrl, kVK_ANSI_J where ctrl:
            model.move(1)
            return true
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if flags.isEmpty { runAction(0); return true }
            if flags == .command { runAction(1); return true }
            return runShortcut(event)
        case kVK_ANSI_K where flags == .command:
            toggleActions()
            return true
        case kVK_ANSI_Comma where flags == .command:
            hide()
            onOpenSettings?()
            return true
        case kVK_Tab where flags.isEmpty:
            autocomplete()
            return true
        case kVK_Delete where model.query.isEmpty && model.mode != .root:
            open(.root, query: "")
            return true
        default:
            break
        }
        // ⌘1…⌘9 run the n-th result.
        if flags == .command, let n = Self.digitKeys.firstIndex(of: key), n < model.items.count {
            model.selectedIndex = n
            runAction(0)
            return true
        }
        return runShortcut(event)
    }

    private static let editActions: [Int: Selector] = [
        kVK_ANSI_A: #selector(NSText.selectAll(_:)),
        kVK_ANSI_C: #selector(NSText.copy(_:)),
        kVK_ANSI_V: #selector(NSText.paste(_:)),
        kVK_ANSI_X: #selector(NSText.cut(_:)),
        kVK_ANSI_Z: Selector(("undo:")),
    ]

    private static let digitKeys = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
                                    kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]

    private func runShortcut(_ event: NSEvent) -> Bool {
        guard let item = model.selectedItem else { return false }
        for i in item.actions.indices where item.shortcut(for: i)?.matches(event) == true {
            runAction(i)
            return true
        }
        return false
    }

    /// Tab: open a mode command, or complete a quicklink keyword.
    private func autocomplete() {
        guard let item = model.selectedItem else { return }
        if item.id.hasPrefix("link:") || ["cmd:clipboard", "cmd:emoji", "cmd:files"].contains(item.id) { runAction(0) }
    }

    // MARK: - Debug

    func debugPrepare(mode: Mode, query: String) {
        model.setMode(mode, query: query)
        refresh()
    }
}
