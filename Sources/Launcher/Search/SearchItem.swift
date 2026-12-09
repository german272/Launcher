import AppKit
import Carbon.HIToolbox
import SwiftUI

enum Mode: Equatable {
    case root, clipboard, emoji, files

    var title: String {
        switch self {
        case .root: "Launcher"
        case .clipboard: "Буфер обмена"
        case .emoji: "Эмодзи"
        case .files: "Файлы"
        }
    }

    var placeholder: String {
        switch self {
        case .root: "Приложения, команды, расчёты, поиск…"
        case .clipboard: "Поиск по истории буфера обмена…"
        case .emoji: "Поиск эмодзи по-русски или по-английски…"
        case .files: "Имя файла, текст внутри или на картинке…"
        }
    }

    var symbol: String {
        switch self {
        case .root: "sparkle.magnifyingglass"
        case .clipboard: "doc.on.clipboard"
        case .emoji: "face.smiling"
        case .files: "folder"
        }
    }
}

enum ItemIcon {
    case file(URL)                    // app, file or folder icon from the workspace
    case symbol(String, Color)        // SF Symbol on a coloured rounded square
    case emoji(String)
    case image(URL)                   // clipboard image thumbnail
    case thumbnail(URL)               // Quick Look thumbnail of a photo or PDF, file icon until it's ready
    case badged(URL, String)          // app icon with a small SF Symbol badge: browser + 🔍 = web search
}

/// Real app icons say more than coloured squares: the default browser for web things, Finder for files.
enum AppIcons {
    static let finder = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")

    static var browser: URL {
        NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!)
            ?? URL(fileURLWithPath: "/Applications/Safari.app")
    }

    /// The app that opens this URL (maps:// → Maps, https → default browser).
    static func handler(for url: URL?) -> URL {
        url.flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) } ?? browser
    }

    static let webSearch = ItemIcon.badged(browser, "magnifyingglass")
    static let fileSearch = ItemIcon.badged(finder, "magnifyingglass")
}

/// What a finished action asks the launcher to do next.
enum ActionResult {
    case close
    case stay
    case toast(String)          // close and show a short HUD
    case push(Mode, String)     // open a sub-mode with an initial query
    case query(String)          // replace the search text (autocomplete)
    case reload
    case paste(PasteContent)    // close, put on the pasteboard, ⌘V into the app underneath
    case copy(PasteContent)     // close, put on the pasteboard
}

enum PasteContent {
    case text(String)
    case image(URL)
    case files([URL])

    func write(to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        switch self {
        case .text(let s): pasteboard.setString(s, forType: .string)
        case .image(let url):
            if let image = NSImage(contentsOf: url) { pasteboard.writeObjects([image]) }
        case .files(let urls): pasteboard.writeObjects(urls as [NSURL])
        }
    }
}

/// Layout-independent shortcut (matched by key code, so it works with the Russian layout too).
struct KeyShortcut: Equatable {
    let keyCode: Int
    let modifiers: NSEvent.ModifierFlags

    static func cmd(_ code: Int) -> KeyShortcut { KeyShortcut(keyCode: code, modifiers: .command) }
    static let cmdReturn = KeyShortcut.cmd(kVK_Return)

    var display: String {
        var s = ""
        if modifiers.contains(.control) { s += "⌃" }
        if modifiers.contains(.option) { s += "⌥" }
        if modifiers.contains(.shift) { s += "⇧" }
        if modifiers.contains(.command) { s += "⌘" }
        switch keyCode {
        case kVK_Return: s += "↩"
        case kVK_Delete: s += "⌫"
        default: s += HotKeyCombo.keyName(UInt32(keyCode))
        }
        return s
    }

    func matches(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        return Int(event.keyCode) == keyCode && flags == modifiers
    }
}

struct ItemAction: Identifiable {
    var id: String { title }
    let title: String
    let symbol: String
    var shortcut: KeyShortcut?
    var destructive = false
    let run: () -> ActionResult
}

enum ItemPreview {
    case text(String)
    case image(URL)
    case files([URL])
    case file(URL)      // a search result: Quick Look picture / PDF page / text, plus file info
}

enum ItemStyle {
    case row
    case calculator(CalcResult)
}

enum SectionKind: Int {
    case calculator, suggestions, results, files, fallback, pinned, history, emoji, commands

    var title: String? {
        switch self {
        case .calculator, .emoji: nil
        case .suggestions: "Недавние"
        case .results: "Результаты"
        case .files: "Файлы"
        case .fallback: "Ещё"
        case .pinned: "Закреплённые"
        case .history: "История"
        case .commands: "Команды"
        }
    }
}

struct SearchItem: Identifiable {
    /// Stable id: frecency is keyed by it ("app:com.apple.Safari", "cmd:lock", …).
    let id: String
    var title: String
    var subtitle: String?
    var icon: ItemIcon
    var accessory: String?
    var isRunning = false
    var style: ItemStyle = .row
    var preview: ItemPreview?
    var details: [(String, String)] = []
    /// The first action runs on ↩, the second on ⌘↩ unless it has its own shortcut. The rest live in ⌘K.
    var actions: [ItemAction]
    var score: Double = 0
    /// Whether picking it should teach frecency (not for clipboard rows or one-off results).
    var learns = true

    var primary: ItemAction? { actions.first }

    /// ⌘↩ goes to the second action when it has no shortcut of its own.
    func shortcut(for index: Int) -> KeyShortcut? {
        guard actions.indices.contains(index) else { return nil }
        if let s = actions[index].shortcut { return s }
        return index == 1 ? .cmdReturn : nil
    }
}

struct ResultSection: Identifiable {
    let kind: SectionKind
    var title: String?
    var items: [SearchItem]
    var start = 0
    var id: Int { kind.rawValue }
}

/// A search string plus the variant typed in the wrong keyboard layout ("ыфафкш" → "safari").
struct Query {
    let raw: String
    let text: String
    let norm: String
    let alt: String?

    init(_ raw: String) {
        self.raw = raw
        text = raw.trimmingCharacters(in: .whitespaces)
        norm = Fuzzy.normalize(text)
        let switched = Layout.switchLayout(norm)
        alt = switched == norm ? nil : switched
    }

    var isEmpty: Bool { text.isEmpty }
}
