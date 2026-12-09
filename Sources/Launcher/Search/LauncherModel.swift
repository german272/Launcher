import AppKit
import Combine

final class LauncherModel: ObservableObject {
    @Published var query = "" {
        didSet { if query != oldValue { onQueryChange?() } }
    }
    @Published private(set) var mode: Mode = .root
    @Published private(set) var sections: [ResultSection] = []
    @Published var selectedIndex = 0
    @Published var actionsOpen = false
    @Published var actionsIndex = 0
    @Published var loading = false
    /// Bumped to make the view scroll the selection into view (keyboard moves only).
    @Published var scrollTarget: Int?

    var onQueryChange: (() -> Void)?

    private(set) var items: [SearchItem] = []

    static let emojiColumns = 10

    var selectedItem: SearchItem? { items.indices.contains(selectedIndex) ? items[selectedIndex] : nil }
    /// False when the screen has no room beside the panel: the preview then goes inside it, next to a narrower list.
    @Published var sidePreviewAllowed = true

    /// The file whose preview the side card shows (nil hides the card). The clipboard keeps its preview inside the panel.
    var sidePreviewItem: SearchItem? {
        guard sidePreviewAllowed, mode != .clipboard, mode != .emoji, let item = selectedItem,
              case .file = item.preview else { return nil }
        return item
    }

    var selectedIsPDF: Bool {
        if case .file(let url) = selectedItem?.preview { return FileInfo.isPDF(url) }
        return false
    }

    func setMode(_ mode: Mode, query: String) {
        let callback = onQueryChange
        onQueryChange = nil
        self.mode = mode
        self.query = query
        onQueryChange = callback
        actionsOpen = false
    }

    func setSections(_ newSections: [ResultSection], keepSelection: Bool = false) {
        let keepID = keepSelection ? selectedItem?.id : nil
        var start = 0
        var flat: [SearchItem] = []
        sections = newSections.filter { !$0.items.isEmpty }.map { section in
            var s = section
            s.start = start
            start += s.items.count
            flat += s.items
            return s
        }
        items = flat
        if let keepID, let index = flat.firstIndex(where: { $0.id == keepID }) {
            selectedIndex = index
        } else if keepSelection {
            selectedIndex = min(selectedIndex, max(flat.count - 1, 0))
        } else {
            selectedIndex = 0
            scrollTarget = 0
        }
        if actionsOpen, selectedItem == nil { actionsOpen = false }
    }

    func move(_ delta: Int) {
        guard !items.isEmpty else { return }
        let n = items.count
        if mode == .emoji {
            let target = selectedIndex + delta
            guard (0..<n).contains(target) else { return }
            selectedIndex = target
        } else {
            selectedIndex = ((selectedIndex + delta) % n + n) % n
        }
        scrollTarget = selectedIndex
    }

    func moveActions(_ delta: Int) {
        let count = selectedItem?.actions.count ?? 0
        guard count > 0 else { return }
        actionsIndex = ((actionsIndex + delta) % count + count) % count
    }
}
