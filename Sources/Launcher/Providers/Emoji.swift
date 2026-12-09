import Foundation

/// Emoji with Russian and English names from the system's own CoreEmoji tables
/// (the same ones the character viewer uses), falling back to Unicode names.
final class EmojiProvider {
    struct Emoji {
        let char: String
        let ru: String
        let en: String
        let searchables: [Searchable]
    }

    private lazy var all: [Emoji] = load()

    func search(_ query: Query) -> [SearchItem] {
        if query.isEmpty {
            let recent = Usage.shared.top(20, matching: "emoji:")
            let recentSet = Set(recent)
            let byID = Dictionary(all.map { ("emoji:" + $0.char, $0) }, uniquingKeysWith: { a, _ in a })
            return recent.compactMap { byID[$0] }.map(makeItem) + all.filter { !recentSet.contains("emoji:" + $0.char) }.map(makeItem)
        }
        return all.compactMap { e in
            guard let first = e.searchables.first,
                  let score = Fuzzy.match(query, title: first, keywords: Array(e.searchables.dropFirst()), subsequence: false)
            else { return nil }
            var item = makeItem(e)
            item.score = score + Usage.shared.bonus(id: item.id, query: query)
            return item
        }
        .sorted { $0.score > $1.score }
    }

    private func makeItem(_ e: Emoji) -> SearchItem {
        let char = e.char
        return SearchItem(id: "emoji:" + char, title: e.ru.capitalizedFirst, subtitle: e.en, icon: .emoji(char), actions: [
            ItemAction(title: "Вставить", symbol: "text.insert") { .paste(.text(char)) },
            ItemAction(title: "Копировать", symbol: "doc.on.doc") { .copy(.text(char)) },
        ])
    }

    private func load() -> [Emoji] {
        let base = "/System/Library/PrivateFrameworks/CoreEmoji.framework/Versions/A/Resources/"
        let ru = NSDictionary(contentsOfFile: base + "ru.lproj/AppleName.strings") as? [String: String] ?? [:]
        let en = NSDictionary(contentsOfFile: base + "en.lproj/AppleName.strings") as? [String: String] ?? [:]
        var chars = Set(ru.keys).union(en.keys)
        if chars.isEmpty { chars = Self.unicodeFallback() }
        return chars
            .filter { !$0.unicodeScalars.contains { (0x1F3FB...0x1F3FF).contains($0.value) } } // no skin-tone variants
            .map { c in
                let enName = en[c] ?? Self.unicodeName(c)
                let ruName = ru[c] ?? enName
                return Emoji(char: c, ru: ruName, en: enName, searchables: [Searchable(ruName), Searchable(enName)])
            }
            .sorted { Self.order($0.char) < Self.order($1.char) }
    }

    /// Smileys first, then people and gestures, then everything else by code point.
    private static func order(_ s: String) -> (Int, UInt32, Int) {
        let v = s.unicodeScalars.first?.value ?? 0
        let rank: Int
        switch v {
        case 0x1F600...0x1F64F, 0x1F910...0x1F92F, 0x1F970...0x1F97F, 0x1FAE0...0x1FAEF, 0x1F976...0x1F97A: rank = 0
        case 0x2764, 0x1F493...0x1F49F, 0x1F9E1, 0x1F90D, 0x1F90E, 0x1FA75...0x1FA77, 0x1F5A4: rank = 1
        case 0x1F44A...0x1F450, 0x1F590...0x1F596, 0x1F918...0x1F91F, 0x1F932...0x1F93A, 0x270A...0x270D, 0x1F64C...0x1F64F, 0x1FAF0...0x1FAF8: rank = 2
        case 0x1F466...0x1F487, 0x1F9D0...0x1F9DF, 0x1F930...0x1F931: rank = 3
        default: rank = 4
        }
        return (rank, v, s.unicodeScalars.count)
    }

    private static func unicodeName(_ s: String) -> String {
        s.applyingTransform(.toUnicodeName, reverse: false)?
            .replacingOccurrences(of: "\\N{", with: "")
            .replacingOccurrences(of: "}", with: " ")
            .lowercased()
            .trimmingCharacters(in: .whitespaces) ?? s
    }

    private static func unicodeFallback() -> Set<String> {
        var set = Set<String>()
        for range in [0x1F600...0x1F64F, 0x1F300...0x1F5FF, 0x1F680...0x1F6FF, 0x1F900...0x1F9FF] {
            for v in range {
                if let scalar = Unicode.Scalar(v), scalar.properties.isEmojiPresentation { set.insert(String(scalar)) }
            }
        }
        return set
    }
}
