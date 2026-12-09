import AppKit
import Carbon.HIToolbox

/// File search over the Spotlight index (NSMetadataQuery), ranked by name match and recent use.
/// With `content`, it also finds words inside documents and text on images — the same full-text index
/// (kMDItemTextContent, including the system's Live Text OCR) that Spotlight itself uses.
final class FileSearch: NSObject {
    private var query: NSMetadataQuery?
    private var completion: (([SearchItem]) -> Void)?
    private var searchText = ""
    private var limit = 6
    private var words: [String] = []
    private var content = false
    private var observers: [NSObjectProtocol] = []

    func search(_ text: String, limit: Int, content: Bool = false, completion: @escaping ([SearchItem]) -> Void) {
        cancel()
        // Brackets and other punctuation around a word ("(20usd", "eur)") are not part of what's searched.
        let words = text.split(separator: " ").map { $0.trimmingCharacters(in: .punctuationCharacters.union(.symbols)) }
            .filter { !$0.isEmpty }
        guard !words.isEmpty else { completion([]); return }
        searchText = text
        self.words = words.map(Fuzzy.normalize)
        self.content = content
        self.limit = limit
        self.completion = completion

        let q = NSMetadataQuery()
        // Raw Spotlight query syntax: every word must be in the name, or (with `content`) start a word in the text.
        // Short words and bare numbers ("to", "20") are looked up in names only: in text they match hundreds of
        // thousands of files, and gathering those made typing stutter.
        let parts = words.map { word -> String in
            let w = Self.escape(word)
            let name = "kMDItemFSName == \"*\(w)*\"cd"
            let inText = content && word.count >= 3 && word.contains(where: \.isLetter)
            return inText ? "(\(name) || kMDItemTextContent == \"\(w)*\"cdw)" : name
        }
        guard let predicate = NSPredicate(fromMetadataQueryString: parts.joined(separator: " && ")) else { completion([]); return }
        q.predicate = predicate
        q.searchScopes = [NSMetadataQueryUserHomeScope]
        q.notificationBatchingInterval = 0.15
        let center = NotificationCenter.default
        for name in [Notification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryGatheringProgress] {
            observers.append(center.addObserver(forName: name, object: q, queue: .main) { [weak self] note in
                self?.deliver(final: note.name == .NSMetadataQueryDidFinishGathering)
            })
        }
        query = q
        q.start()
    }

    func cancel() {
        query?.stop()
        query = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        completion = nil
    }

    private struct Candidate {
        let path: String
        let used: Date?
        let note: String?
        let score: Double
    }

    private func deliver(final: Bool) {
        guard let q = query else { return }
        q.disableUpdates()
        let count = min(q.resultCount, 3000)
        let target = Query(searchText)
        // Scored on what the query already has; the items (which touch the disk) are made only for the few shown.
        var scored: [Candidate] = []    // name matches
        var inside: [Candidate] = []    // found by text inside a document
        var onImage: [Candidate] = []   // found by text on a picture
        var seen = Set<String>()
        for i in 0..<count {
            guard let item = q.result(at: i) as? NSMetadataItem,
                  let path = item.value(forAttribute: NSMetadataItemPathKey) as? String,
                  !Self.isNoise(path) else { continue }
            seen.insert(path)
            let name = (path as NSString).lastPathComponent
            let lowered = Fuzzy.normalize(name)
            let used = (item.value(forAttribute: "kMDItemLastUsedDate") as? Date)
                ?? (item.value(forAttribute: NSMetadataItemFSContentChangeDateKey) as? Date)
            let days = used.map { max(0, -$0.timeIntervalSinceNow / 86400) } ?? 3650
            let recency = 200 / (1 + days / 7) - Double(path.count) * 0.05
            if words.allSatisfy({ lowered.contains($0) }) {
                let match = Fuzzy.match(target, title: Searchable(name)) ?? 500
                scored.append(Candidate(path: path, used: used, note: nil, score: match + recency))
            } else {
                // Found by what's inside: below name matches, newest first.
                let types = item.value(forAttribute: "kMDItemContentTypeTree") as? [String] ?? []
                let isImage = types.contains("public.image")
                let entry = Candidate(path: path, used: used, note: isImage ? "текст на картинке" : "в тексте файла",
                                      score: 250 + recency)
                if isImage { onImage.append(entry) } else { inside.append(entry) }
            }
        }
        q.enableUpdates()
        // Photos Spotlight never OCR'd: our own Vision index fills the gap.
        if content {
            for hit in ImageTextIndex.shared.search(words: words) where !seen.contains(hit.path) && !Self.isNoise(hit.path) {
                let date = Date(timeIntervalSince1970: hit.modified)
                let days = max(0, -date.timeIntervalSinceNow / 86400)
                onImage.append(Candidate(path: hit.path, used: date, note: "текст на фото", score: 250 + 200 / (1 + days / 7)))
            }
        }
        // Names first, then content. A short list (the root search) keeps one slot for the best photo and one for
        // the best document found by text — otherwise a photo of a passport would never show up next to files that
        // merely have "паспорт" in their name.
        let byScore: ([Candidate]) -> [Candidate] = { $0.sorted { $0.score > $1.score } }
        let names = byScore(scored), docs = byScore(inside), images = byScore(onImage)
        let picked: [Candidate]
        if limit <= 8 {
            let reserved = Array(images.prefix(1)) + Array(docs.prefix(1))
            let rest = byScore(Array(images.dropFirst()) + Array(docs.dropFirst()))
            picked = Array(names.prefix(limit - reserved.count)) + byScore(reserved) + rest
        } else {
            picked = names + byScore(docs + images)
        }
        let items = picked.prefix(limit).map { c -> SearchItem in
            var i = Self.makeItem(URL(fileURLWithPath: c.path), used: c.used, note: c.note)
            i.score = c.score
            return i
        }
        completion?(Array(items))
        if final { q.stop() }
    }

    private static func isNoise(_ path: String) -> Bool {
        let home = NSHomeDirectory()
        // ~/Library is app data — except iCloud Drive, which lives in ~/Library/Mobile Documents.
        if path.hasPrefix(home + "/Library/") && !path.hasPrefix(home + "/Library/Mobile Documents/") { return true }
        for bad in ["/.", "/node_modules/", ".app/", "/DerivedData/", "/.build/", "/build/", "/Build/", "/Pods/", ".xcassets/", "/target/", "/dist/", "/venv/"] where path.contains(bad) {
            return true
        }
        return path.hasSuffix(".app")
    }

    private static func escape(_ word: String) -> String {
        word.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "*", with: "\\*")
    }

    static func makeItem(_ url: URL, used: Date?, note: String? = nil) -> SearchItem {
        // Two last folders ("spotlight/scripts") tell same-named files apart even in the narrow list next to the
        // preview; the full path is in the preview's details.
        let folders = (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath.split(separator: "/")
        let parent = folders.suffix(2).joined(separator: "/")
        let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
        return SearchItem(id: "file:" + url.path, title: url.lastPathComponent, subtitle: parent,
                          icon: !isDir && Thumbnails.wantsRowThumbnail(url) ? .thumbnail(url) : .file(url),
                          accessory: note ?? (isDir ? "Папка" : used.map(relative) ?? "Файл"),
                          preview: .file(url), details: note.map { [("Найдено", $0)] } ?? [], actions: [
                              ItemAction(title: "Открыть", symbol: "arrow.up.forward.square") {
                                  NSWorkspace.shared.open(url); return .close
                              },
                              ItemAction(title: "Показать в Finder", symbol: "folder") {
                                  NSWorkspace.shared.activateFileViewerSelecting([url]); return .close
                              },
                              ItemAction(title: "Копировать файл", symbol: "doc.on.doc") {
                                  .copy(.files([url]))
                              },
                              ItemAction(title: "Копировать путь", symbol: "link",
                                         shortcut: KeyShortcut(keyCode: kVK_ANSI_C, modifiers: [.command, .shift])) {
                                  .copy(.text(url.path))
                              },
                              ItemAction(title: "Вставить путь", symbol: "text.insert") { .paste(.text(url.path)) },
                          ], learns: false)
    }

    static func relative(_ date: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f.localizedString(for: date, relativeTo: Date())
    }
}
