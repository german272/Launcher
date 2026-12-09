import AppKit
import SwiftUI

enum LauncherLayout {
    static let width: CGFloat = 760
    static let height: CGFloat = 476
    static let rowHeight: CGFloat = 42
    static let previewWidth: CGFloat = 400
    static let previewGap: CGFloat = 10
}

struct LauncherCallbacks {
    var hover: (Int) -> Void = { _ in }
    var click: (Int) -> Void = { _ in }
    var runAction: (Int) -> Void = { _ in }
    var toggleActions: () -> Void = {}
    var back: () -> Void = {}
    var openSettings: () -> Void = {}
}

struct LauncherView: View {
    @ObservedObject var model: LauncherModel
    var callbacks: LauncherCallbacks

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer
        }
        .frame(width: LauncherLayout.width, height: LauncherLayout.height)
        .panelChrome()
        .overlay(alignment: .bottomTrailing) {
            if model.actionsOpen, let item = model.selectedItem {
                ActionsMenu(item: item, selected: model.actionsIndex, run: callbacks.runAction)
                    .padding(.trailing, 10)
                    .padding(.bottom, 42)
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .bottomTrailing)))
            }
        }
        .animation(.easeOut(duration: 0.12), value: model.actionsOpen)
    }

    // MARK: Search bar

    private var searchBar: some View {
        HStack(spacing: 10) {
            if model.mode == .root {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 26)
            } else {
                IconButton(systemName: "chevron.left", help: "Назад (Esc)", action: callbacks.back)
                HStack(spacing: 5) {
                    Image(systemName: model.mode.symbol).font(.system(size: 11, weight: .semibold))
                    Text(model.mode.title).font(.system(size: 12, weight: .medium))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                .foregroundStyle(Color.accentColor)
            }
            SearchField(text: $model.query, placeholder: model.mode.placeholder)
                .frame(height: 28)
            if model.loading {
                ProgressView().controlSize(.small).scaleEffect(0.8)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 56)
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if model.items.isEmpty {
            emptyState
        } else {
            switch model.mode {
            case .emoji:
                EmojiGrid(model: model, callbacks: callbacks)
            default:
                // The list keeps its identity when the preview comes and goes, so scrolling doesn't jump.
                HStack(spacing: 0) {
                    ResultList(model: model, callbacks: callbacks)
                        .frame(width: showsPreview ? 340 : nil)
                    if showsPreview {
                        Divider()
                        PreviewPane(item: model.selectedItem, query: model.query)
                    }
                }
            }
        }
    }

    /// The clipboard keeps its preview inside the panel. Files get a separate card beside the panel, so the list
    /// never narrows — only on a screen without room for the card does the preview come inside, as a fallback.
    private var showsPreview: Bool {
        if model.mode == .clipboard { return true }
        guard !model.sidePreviewAllowed, model.mode != .emoji else { return false }
        if case .file = model.selectedItem?.preview { return true }
        return false
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: emptySymbol)
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.tertiary)
            Text(emptyTitle)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            if let hint = emptyHint {
                Text(hint).font(.system(size: 12)).foregroundStyle(.tertiary)
            }
        }
    }

    private var emptySymbol: String {
        switch model.mode {
        case .clipboard: "doc.on.clipboard"
        case .files: "doc.text.magnifyingglass"
        default: "magnifyingglass"
        }
    }

    private var emptyTitle: String {
        switch model.mode {
        case .clipboard: model.query.isEmpty ? "История пуста" : "Ничего не найдено"
        case .files: model.query.count < 2 ? "Начните вводить имя файла" : (model.loading ? "Ищу…" : "Ничего не найдено")
        default: "Ничего не найдено"
        }
    }

    private var emptyHint: String? {
        switch model.mode {
        case .clipboard: model.query.isEmpty ? "Скопируйте что-нибудь — оно появится здесь" : nil
        case .files: "По имени, тексту в документах и тексту на картинках (индекс Spotlight)"
        default: nil
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkle.magnifyingglass")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.tertiary)
            Text(footerTitle)
                .font(.system(size: 11.5))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
            Spacer(minLength: 8)
            if let item = model.selectedItem, let primary = item.primary {
                FooterButton(title: primary.title, keys: "↩") { callbacks.runAction(0) }
                if item.actions.count > 1 {
                    Divider().frame(height: 14)
                    FooterButton(title: "Действия", keys: "⌘K", action: callbacks.toggleActions)
                }
            }
            IconButton(systemName: "gearshape", help: "Настройки (⌘,)", action: callbacks.openSettings)
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .frame(height: 38)
    }

    private var footerTitle: String {
        switch model.mode {
        case .root: "Launcher"
        case .clipboard: "Буфер обмена · \(ClipboardStore.shared.entries.count)"
        case .emoji: model.selectedItem.map { "\($0.title) · \($0.subtitle ?? "")" } ?? "Эмодзи"
        case .files: "Файлы · \(model.items.count)"
        }
    }
}

// MARK: - Result list

private struct ResultList: View {
    @ObservedObject var model: LauncherModel
    var callbacks: LauncherCallbacks

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(model.sections) { section in
                        if let title = section.title {
                            Text(title)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 10)
                                .padding(.top, 8)
                                .padding(.bottom, 3)
                        }
                        ForEach(0..<section.items.count, id: \.self) { offset in
                            let index = section.start + offset
                            let item = section.items[offset]
                            Group {
                                switch item.style {
                                case .calculator(let calc):
                                    CalculatorCard(calc: calc, selected: index == model.selectedIndex)
                                case .row:
                                    ResultRow(item: item, selected: index == model.selectedIndex,
                                              number: index < 9 && model.mode == .root ? index + 1 : nil)
                                }
                            }
                            .id(index)
                            .contentShape(Rectangle())
                            .onContinuousHover { phase in
                                if case .active = phase, index != model.selectedIndex { callbacks.hover(index) }
                            }
                            .onTapGesture { callbacks.click(index) }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            .onChange(of: model.scrollTarget) { _, target in
                guard let target else { return }
                proxy.scrollTo(target)
                model.scrollTarget = nil
            }
        }
    }
}

private struct ResultRow: View {
    let item: SearchItem
    let selected: Bool
    let number: Int?

    var body: some View {
        HStack(spacing: 10) {
            ItemIconView(icon: item.icon, size: item.id.hasPrefix("file:") ? 28 : 24)
            if item.id.hasPrefix("file:") {
                // Files: the folder goes under the name, so same-named files stay distinguishable in the narrow list.
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let subtitle = item.subtitle {
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    Text(item.title)
                        .font(.system(size: 13.5, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .layoutPriority(1)
                    if let subtitle = item.subtitle {
                        Text(subtitle)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }
            Spacer(minLength: 8)
            if item.isRunning {
                Circle().fill(Color.green.opacity(0.8)).frame(width: 5, height: 5).help("Запущено")
            }
            if let accessory = item.accessory {
                Text(accessory)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .fixedSize()
            }
            if let number, selected == false {
                Text("⌘\(number)")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.quaternary)
                    .frame(width: 22, alignment: .trailing)
            } else if number != nil {
                Image(systemName: "return")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, alignment: .trailing)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: LauncherLayout.rowHeight)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(selected ? Color.accentColor.opacity(0.16) : .clear)
        )
    }
}

private struct CalculatorCard: View {
    let calc: CalcResult
    let selected: Bool

    var body: some View {
        HStack(spacing: 0) {
            side(calc.input, calc.inputLabel, weight: .regular)
            Image(systemName: "arrow.right")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.tertiary)
                .frame(width: 40)
            side(calc.output, calc.outputLabel, weight: .semibold, swatch: calc.swatch)
        }
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(selected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(selected ? Color.accentColor.opacity(0.85) : .clear, lineWidth: 1.5)
        )
        .padding(.vertical, 4)
    }

    private func side(_ value: String, _ label: String, weight: Font.Weight, swatch: [Double]? = nil) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                if let swatch, swatch.count == 3 {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color(red: swatch[0], green: swatch[1], blue: swatch[2]))
                        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5))
                        .frame(width: 22, height: 22)
                }
                Text(value)
                    .font(.system(size: 24, weight: weight, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .textSelection(.enabled)
            }
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.primary.opacity(0.06)))
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 12)
    }
}

// MARK: - Emoji grid

private struct EmojiGrid: View {
    @ObservedObject var model: LauncherModel
    var callbacks: LauncherCallbacks

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: LauncherModel.emojiColumns)

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVGrid(columns: columns, spacing: 4) {
                    ForEach(0..<model.items.count, id: \.self) { index in
                        if case .emoji(let char) = model.items[index].icon {
                            Text(char)
                                .font(.system(size: 34))
                                .frame(maxWidth: .infinity)
                                .frame(height: 62)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(index == model.selectedIndex ? Color.accentColor.opacity(0.18) : .clear)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(index == model.selectedIndex ? Color.accentColor.opacity(0.85) : .clear,
                                                      lineWidth: 1.5)
                                )
                                .id(index)
                                .contentShape(Rectangle())
                                .help(model.items[index].title)
                                .onContinuousHover { phase in
                                    if case .active = phase, index != model.selectedIndex { callbacks.hover(index) }
                                }
                                .onTapGesture { callbacks.click(index) }
                        }
                    }
                }
                .padding(10)
            }
            .onChange(of: model.scrollTarget) { _, target in
                guard let target else { return }
                proxy.scrollTo(target)
                model.scrollTarget = nil
            }
        }
    }
}

// MARK: - Preview pane (clipboard entries and files)

/// The card beside the panel: file name, preview, details.
struct PreviewCard: View {
    @ObservedObject var model: LauncherModel

    var body: some View {
        VStack(spacing: 0) {
            if let item = model.sidePreviewItem {
                HStack(spacing: 8) {
                    if case .file(let url) = item.preview { ItemIconView(icon: .file(url), size: 20) }
                    Text(item.title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .frame(height: 44)
                Divider()
                PreviewPane(item: item, query: model.query)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .panelChrome()
    }
}

struct PreviewPane: View {
    let item: SearchItem?
    let query: String

    private var details: [(String, String)] {
        guard let item else { return [] }
        if case .file(let url) = item.preview { return item.details + FileInfo.details(url) }
        return item.details
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                switch item?.preview {
                case .text(let text):
                    ScrollView {
                        Text(text.count > 20000 ? String(text.prefix(20000)) + "…" : text)
                            .font(.system(size: 12.5, design: looksLikeCode(text) ? .monospaced : .default))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                            .padding(14)
                    }
                case .image(let url):
                    if let image = IconCache.thumbnail(for: url) {
                        Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
                            .padding(14)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                case .files(let urls):
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(urls, id: \.self) { url in
                                HStack(spacing: 8) {
                                    ItemIconView(icon: .file(url), size: 28)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(url.lastPathComponent).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                                        Text((url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                                            .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                    }
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                    }
                case .file(let url):
                    FilePreview(url: url, query: query)
                case nil:
                    Color.clear
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if !details.isEmpty {
                Divider()
                VStack(spacing: 5) {
                    ForEach(Array(details.enumerated()), id: \.offset) { _, detail in
                        HStack {
                            Text(detail.0).foregroundStyle(.secondary)
                            Spacer()
                            Text(detail.1).lineLimit(1).truncationMode(.middle)
                        }
                        .font(.system(size: 11.5))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
    }

    private func looksLikeCode(_ text: String) -> Bool {
        let markers = ["{", "}", "();", "=>", "func ", "def ", "const ", "import ", "</", "#!/"]
        return markers.contains { text.contains($0) }
    }
}

// MARK: - Actions menu and footer

private struct ActionsMenu: View {
    let item: SearchItem
    let selected: Int
    let run: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(item.title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .padding(.bottom, 4)
            ForEach(Array(item.actions.enumerated()), id: \.offset) { index, action in
                ActionRow(action: action, shortcut: index == 0 ? "↩" : item.shortcut(for: index)?.display,
                          selected: index == selected)
                    .contentShape(Rectangle())
                    .onTapGesture { run(index) }
            }
        }
        .padding(5)
        .frame(width: 300)
        .panelChrome()
        .shadow(color: .black.opacity(0.25), radius: 16, y: 6)
    }
}

private struct ActionRow: View {
    let action: ItemAction
    let shortcut: String?
    let selected: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: action.symbol)
                .font(.system(size: 12))
                .frame(width: 18)
                .foregroundStyle(action.destructive ? Color.red : Color.secondary)
            Text(action.title)
                .font(.system(size: 13))
                .foregroundStyle(action.destructive ? Color.red : Color.primary)
            Spacer()
            if let shortcut { KeyCaps(text: shortcut) }
        }
        .padding(.horizontal, 8)
        .frame(height: 30)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(selected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(hovering ? 0.05 : 0))
        )
        .onHover { hovering = $0 }
    }
}

private struct FooterButton: View {
    let title: String
    let keys: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                KeyCaps(text: keys)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(hovering ? 0.07 : 0)))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

// MARK: - Search field

/// NSTextField wrapper: lets the panel make it first responder right when it appears.
struct SearchField: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String

    static weak var current: NSTextField?

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 20, weight: .regular)
        field.placeholderString = placeholder
        field.delegate = context.coordinator
        field.cell?.usesSingleLineMode = true
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.lineBreakMode = .byClipping
        Self.current = field
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.binding = $text
        if field.stringValue != text {
            field.stringValue = text
            if let editor = field.currentEditor() {
                editor.selectedRange = NSRange(location: (text as NSString).length, length: 0)
            }
        }
        if field.placeholderString != placeholder { field.placeholderString = placeholder }
    }

    func makeCoordinator() -> Coordinator { Coordinator(binding: $text) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var binding: Binding<String>
        init(binding: Binding<String>) { self.binding = binding }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            binding.wrappedValue = field.stringValue
        }
    }
}
