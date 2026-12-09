import AppKit
import Carbon.HIToolbox
import SwiftUI

/// A web search or bookmark: "yt котики" → YouTube. `{query}` in the URL is replaced with what follows the keyword.
struct Quicklink: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var keyword: String
    var url: String

    var takesQuery: Bool { url.contains("{query}") }

    func url(for query: String) -> URL? {
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&+=?#"))) ?? query
        return URL(string: url.replacingOccurrences(of: "{query}", with: encoded))
    }

    static let defaults: [Quicklink] = [
        Quicklink(name: "Google", keyword: "g", url: "https://www.google.com/search?q={query}"),
        Quicklink(name: "Яндекс", keyword: "y", url: "https://yandex.ru/search/?text={query}"),
        Quicklink(name: "YouTube", keyword: "yt", url: "https://www.youtube.com/results?search_query={query}"),
        Quicklink(name: "GitHub", keyword: "gh", url: "https://github.com/search?q={query}"),
        Quicklink(name: "Переводчик", keyword: "tr", url: "https://translate.google.com/?sl=auto&tl=ru&text={query}"),
        Quicklink(name: "Википедия", keyword: "w", url: "https://ru.wikipedia.org/w/index.php?search={query}"),
        Quicklink(name: "Карты", keyword: "map", url: "maps://?q={query}"),
        Quicklink(name: "ChatGPT", keyword: "gpt", url: "https://chatgpt.com/?q={query}"),
    ]
}

final class QuicklinksProvider {
    private var links: [Quicklink] = Prefs.quicklinks
    private var observer: NSObjectProtocol?

    init() {
        observer = NotificationCenter.default.addObserver(forName: Prefs.quicklinksChanged, object: nil, queue: .main) {
            [weak self] _ in self?.links = Prefs.quicklinks
        }
    }

    func search(_ query: Query) -> [SearchItem] {
        var items: [SearchItem] = []
        let lower = query.text.lowercased()

        // "yt котики" → search YouTube right away.
        for link in links where link.takesQuery {
            let kw = link.keyword.lowercased() + " "
            if lower.hasPrefix(kw) {
                let rest = String(query.text.dropFirst(kw.count)).trimmingCharacters(in: .whitespaces)
                guard !rest.isEmpty else { continue }
                var item = searchItem(link, rest)
                item.score = 3000
                items.append(item)
            }
        }

        if let url = Self.directURL(query.text) {
            items.append(SearchItem(id: "url", title: "Открыть \(query.text)", subtitle: nil, icon: .file(AppIcons.handler(for: url)),
                                    accessory: "Ссылка", actions: [
                                        ItemAction(title: "Открыть", symbol: "safari") { NSWorkspace.shared.open(url); return .close },
                                        ItemAction(title: "Копировать", symbol: "doc.on.doc") { .copy(.text(url.absoluteString)) },
                                    ], score: 2500, learns: false))
        }

        for link in links {
            let title = Searchable(link.name)
            let keyword = Searchable(link.keyword)
            guard var score = Fuzzy.match(query, title: title, keywords: [keyword]) else { continue }
            if query.norm == link.keyword.lowercased() { score = max(score, 950) }
            let kw = link.keyword
            var actions: [ItemAction] = []
            if link.takesQuery {
                actions.append(ItemAction(title: "Ввести запрос", symbol: "text.cursor") { .query(kw + " ") })
            } else if let url = link.url(for: "") {
                actions.append(ItemAction(title: "Открыть", symbol: "safari") { NSWorkspace.shared.open(url); return .close })
            }
            items.append(SearchItem(id: "link:\(link.keyword)", title: link.name,
                                    subtitle: link.takesQuery ? "\(link.keyword) + запрос" : link.url,
                                    icon: .badged(AppIcons.handler(for: link.url(for: "x")), link.takesQuery ? "magnifyingglass" : "link"),
                                    accessory: "Быстрая ссылка", actions: actions, score: score))
        }
        return items
    }

    /// The bottom section for any text: search the web, search files.
    func fallbacks(_ query: Query) -> [SearchItem] {
        guard !query.isEmpty else { return [] }
        var items: [SearchItem] = []
        let engine = links.first { $0.keyword == Prefs.defaultEngine && $0.takesQuery } ?? links.first { $0.takesQuery }
        if let engine { items.append(searchItem(engine, query.text)) }
        let text = query.text
        items.append(SearchItem(id: "fallback:files", title: "Найти файлы «\(text)»", subtitle: "по имени и содержимому",
                                icon: AppIcons.fileSearch, accessory: "Файлы",
                                actions: [ItemAction(title: "Искать", symbol: "magnifyingglass") { .push(.files, text) }],
                                learns: false))
        return items
    }

    private func searchItem(_ link: Quicklink, _ text: String) -> SearchItem {
        let url = link.url(for: text)
        return SearchItem(id: "search:\(link.keyword)", title: "\(link.name): \(text)", subtitle: nil,
                          icon: .badged(AppIcons.handler(for: url), "magnifyingglass"), accessory: "Поиск в интернете", actions: [
                              ItemAction(title: "Искать", symbol: "safari") {
                                  if let url { NSWorkspace.shared.open(url) }
                                  return .close
                              },
                              ItemAction(title: "Копировать ссылку", symbol: "link") { .copy(.text(url?.absoluteString ?? "")) },
                          ], learns: false)
    }

    /// "github.com", "https://…", "localhost:3000" — something to open as is.
    static func directURL(_ text: String) -> URL? {
        guard !text.contains(" "), text.count >= 4 else { return nil }
        if text.hasPrefix("http://") || text.hasPrefix("https://") { return URL(string: text) }
        let pattern = #"^(localhost(:\d+)?|[\w-]+(\.[\w-]+)*\.[a-zа-я]{2,}(:\d+)?)(/\S*)?$"#
        guard text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil,
              text.last != ".", Double(text.replacingOccurrences(of: ",", with: ".")) == nil else { return nil }
        return URL(string: (text.hasPrefix("localhost") ? "http://" : "https://") + text)
    }
}
