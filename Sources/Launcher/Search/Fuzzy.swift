import Foundation

/// QWERTY ⇄ ЙЦУКЕН: lets "ыфафкш" find Safari and "gfhjkm" find "пароль".
enum Layout {
    private static let en = Array("qwertyuiop[]asdfghjkl;'zxcvbnm,.`")
    private static let enToRu: [Character: Character] = {
        var map: [Character: Character] = [:]
        for (e, r) in zip(en, ruOrdered) { map[e] = r }
        return map
    }()
    private static let ruToEn: [Character: Character] = {
        var map: [Character: Character] = [:]
        for (e, r) in zip(en, ruOrdered) { map[r] = e }
        return map
    }()
    /// Same physical keys as `en`, in order (ё sits on `, б/ю on , and .).
    private static let ruOrdered = Array("йцукенгшщзхъфывапролджэячсмитьбюё")

    /// Converts whichever layout dominates the string into the other one.
    static func switchLayout(_ s: String) -> String {
        var cyr = 0, lat = 0
        for ch in s {
            if ruToEn[ch] != nil { cyr += 1 } else if ch.isASCII && ch.isLetter { lat += 1 }
        }
        if cyr == 0 && lat == 0 { return s }
        let map = cyr > lat ? ruToEn : enToRu
        return String(s.map { map[$0] ?? $0 })
    }
}

/// Precomputed candidate text: lowercased characters plus word-start flags
/// (after spaces/punctuation and on camelCase humps, so "vsc" → Visual Studio Code, "pc" → PyCharm).
struct Searchable {
    let chars: [Character]
    let starts: [Bool]
    let lowered: String

    init(_ text: String) {
        let original = Array(text)
        lowered = Fuzzy.normalize(text)
        chars = Array(lowered)
        var starts = [Bool](repeating: false, count: chars.count)
        if chars.count == original.count {
            for i in original.indices {
                let c = original[i]
                if i == 0 { starts[i] = c.isLetter || c.isNumber; continue }
                let prev = original[i - 1]
                let boundary = !(prev.isLetter || prev.isNumber) && (c.isLetter || c.isNumber)
                let hump = c.isUppercase && prev.isLowercase
                let digitStart = c.isNumber && !prev.isNumber
                starts[i] = boundary || hump || digitStart
            }
        } else if !starts.isEmpty {
            starts[0] = true
        }
        self.starts = starts
    }
}

enum Fuzzy {
    static func normalize(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: "ё", with: "е")
    }

    /// Best score of the query (or its wrong-layout twin) against a title and its keywords.
    static func match(_ query: Query, title: Searchable, keywords: [Searchable] = [], subsequence: Bool = true) -> Double? {
        var best: Double?
        func consider(_ q: String, _ factor: Double) {
            if let s = score(q, title, subsequence: subsequence) { best = max(best ?? 0, s * factor) }
            for k in keywords {
                if let s = score(q, k, subsequence: subsequence) { best = max(best ?? 0, s * factor * 0.92) }
            }
        }
        consider(query.norm, 1)
        if let alt = query.alt { consider(alt, 0.96) }
        return best
    }

    static func score(_ q: String, _ c: Searchable, subsequence: Bool = true) -> Double? {
        guard !q.isEmpty, !c.chars.isEmpty else { return nil }
        if c.lowered == q { return 1000 }
        if c.lowered.hasPrefix(q) { return 900 - Double(min(c.chars.count - q.count, 60)) }

        let qa = Array(q)
        // Prefix of a later word: "code" → "Visual Studio Code".
        for i in c.chars.indices where c.starts[i] && i > 0 {
            if c.chars.count - i >= qa.count && Array(c.chars[i..<(i + qa.count)]) == qa {
                return 800 - Double(i) * 0.5
            }
        }
        // Several query words, each starting some word: "set sys" → "System Settings".
        let words = q.split(separator: " ").map(Array.init)
        if words.count > 1 {
            let cWords = c.lowered.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(Array.init)
            if words.allSatisfy({ w in cWords.contains { $0.starts(with: w) } }) { return 720 }
        }
        // Initials: "vsc", "сн" → "Системные настройки".
        let initials = c.chars.indices.filter { c.starts[$0] }.map { c.chars[$0] }
        if qa.count >= 2, initials.starts(with: qa) { return 760 - Double(initials.count - qa.count) }
        // Plain substring.
        if let r = c.lowered.range(of: q) {
            return 600 - Double(c.lowered.distance(from: c.lowered.startIndex, to: r.lowerBound)) * 0.5
        }
        guard subsequence, qa.count >= 2 else { return nil }
        return subsequenceScore(qa, c)
    }

    /// Characters in order; must start at a word start. Rewards word starts and runs, penalises gaps.
    private static func subsequenceScore(_ q: [Character], _ c: Searchable) -> Double? {
        var qi = 0
        var score = 300.0
        var last = -1
        var first = -1
        for i in c.chars.indices where qi < q.count && c.chars[i] == q[qi] {
            if first < 0 {
                guard c.starts[i] else { continue }
                first = i
            }
            if c.starts[i] { score += 12 }
            if last >= 0 { score += (i == last + 1) ? 8 : -Double(min(i - last - 1, 10)) }
            last = i
            qi += 1
        }
        guard qi == q.count else { return nil }
        return max(score - Double(first) * 2, 200)
    }
}

/// Frecency: how often and how recently each item was picked, plus which items a typed prefix led to.
final class Usage {
    static let shared = Usage()

    private struct Entry: Codable {
        var count: Double
        var last: Date
    }

    private struct State: Codable {
        var items: [String: Entry] = [:]
        var queries: [String: [String: Double]] = [:]
    }

    private var state: State
    private var saveWork: DispatchWorkItem?

    private init() {
        state = Storage.load(State.self, from: "usage.json") ?? State()
    }

    func record(id: String, query: String) {
        var entry = state.items[id] ?? Entry(count: 0, last: Date())
        entry.count += 1
        entry.last = Date()
        state.items[id] = entry
        // Every prefix of what was typed learns this pick: "s", "sa", "saf" → Safari.
        let q = Fuzzy.normalize(query.trimmingCharacters(in: .whitespaces))
        if !q.isEmpty {
            for length in 1...min(q.count, 12) {
                let prefix = String(q.prefix(length))
                state.queries[prefix, default: [:]][id, default: 0] += 1
            }
        }
        scheduleSave()
    }

    func bonus(id: String, query: Query) -> Double {
        var bonus = 0.0
        if let e = state.items[id] {
            let days = max(0, -e.last.timeIntervalSinceNow / 86400)
            bonus += min(180, 60 * log2(1 + e.count)) / (1 + days / 10)
        }
        if !query.isEmpty, let hits = state.queries[query.norm]?[id] {
            let total = state.queries[query.norm]?.values.reduce(0, +) ?? hits
            bonus += 420 * hits / max(total, 1) + min(120, 30 * hits)
        }
        return bonus
    }

    /// Most frecent ids, for the empty-query suggestions.
    func top(_ limit: Int, matching prefix: String) -> [String] {
        state.items
            .filter { $0.key.hasPrefix(prefix) }
            .map { ($0.key, frecency($0.value)) }
            .sorted { $0.1 > $1.1 }
            .prefix(limit)
            .map(\.0)
    }

    func forget(id: String) {
        state.items[id] = nil
        for key in state.queries.keys { state.queries[key]?[id] = nil }
        scheduleSave()
    }

    private func frecency(_ e: Entry) -> Double {
        let days = max(0, -e.last.timeIntervalSinceNow / 86400)
        return log2(1 + e.count) / (1 + days / 7)
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.state.queries.count > 4000 { self.state.queries = self.state.queries.filter { $0.key.count <= 4 } }
            Storage.save(self.state, to: "usage.json")
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }
}
