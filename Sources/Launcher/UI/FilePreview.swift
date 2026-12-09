import AppKit
import ImageIO
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// Right-hand preview of a file result, so you can tell which "паспорт" is which without opening each one:
/// photos and documents as a picture (a PDF jumps to the page with the searched word), text files as text,
/// recognised photo text with the match highlighted, and the basics (type, size, resolution/pages, date).
struct FilePreview: View {
    let url: URL
    let query: String

    var body: some View {
        VStack(spacing: 10) {
            Group {
                if FileInfo.isText(url) {
                    TextFilePreview(url: url)
                } else if FileInfo.isPDF(url) {
                    PDFPagePreview(url: url, query: query)
                } else {
                    ThumbnailView(url: url, side: 900)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .shadow(color: .black.opacity(0.25), radius: 4, y: 1)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let snippet = FileInfo.recognisedSnippet(url, query: query) {
                VStack(alignment: .leading, spacing: 3) {
                    Label("Текст на фото", systemImage: "text.viewfinder")
                        .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
                    Text(snippet).font(.system(size: 11.5)).lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.05)))
            }
        }
        .padding(14)
    }
}

private struct TextFilePreview: View {
    let url: URL

    var body: some View {
        ScrollView {
            Text(FileInfo.text(url) ?? "")
                .font(.system(size: 11, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(10)
        }
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.05)))
    }
}

/// A PDF page with ‹ › (and ⌘← ⌘→) to leaf through; opens on the page where the query occurs.
private struct PDFPagePreview: View {
    let url: URL
    let query: String
    @State private var count = 0
    @State private var index = 0
    @State private var image: NSImage?
    @State private var shownKey = ""

    private var key: String { url.path + "|" + query }

    var body: some View {
        VStack(spacing: 6) {
            Group {
                if let image, shownKey == key {
                    Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .shadow(color: .black.opacity(0.25), radius: 4, y: 1)
                } else {
                    ThumbnailView(url: url, side: 900)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if count > 1, shownKey == key {
                HStack(spacing: 6) {
                    IconButton(systemName: "chevron.left", help: "Предыдущая страница (⌘←)") { turn(-1) }
                        .disabled(index == 0).opacity(index == 0 ? 0.35 : 1)
                    Text("стр. \(index + 1) из \(count)")
                        .font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(.secondary)
                        .frame(minWidth: 84)
                    IconButton(systemName: "chevron.right", help: "Следующая страница (⌘→)") { turn(1) }
                        .disabled(index >= count - 1).opacity(index >= count - 1 ? 0.35 : 1)
                }
            } else if count == 1, shownKey == key {
                Text("1 страница").font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .task(id: key) {
            let target = key, url = url, words = FileInfo.words(query)
            let found = await Task.detached(priority: .userInitiated) { FileInfo.pdfStart(url, words: words) }.value
            guard target == key, let found else { return }
            count = found.count
            index = found.index
            image = await FileInfo.pdfImage(url, page: found.index)
            shownKey = target
        }
        .onReceive(NotificationCenter.default.publisher(for: FileInfo.turnPage)) { note in
            if let delta = note.object as? Int { turn(delta) }
        }
    }

    private func turn(_ delta: Int) {
        let next = min(max(index + delta, 0), count - 1)
        guard next != index, shownKey == key else { return }
        index = next
        let target = key, url = url
        Task {
            let rendered = await FileInfo.pdfImage(url, page: next)
            guard target == key, index == next else { return }
            image = rendered
        }
    }
}

enum FileInfo {
    private static var detailsCache: [String: [(String, String)]] = [:]

    static func type(_ url: URL) -> UTType? { UTType(filenameExtension: url.pathExtension) }

    static func isPDF(_ url: URL) -> Bool { type(url)?.conforms(to: .pdf) ?? false }

    static func isText(_ url: URL) -> Bool {
        guard let t = type(url) else { return false }
        return [UTType.plainText, .sourceCode, .json, .xml, .yaml, .commaSeparatedText, .propertyList].contains { t.conforms(to: $0) }
            && !t.conforms(to: .rtf)
    }

    static func words(_ query: String) -> [String] {
        Fuzzy.normalize(query).split(separator: " ").map(String.init).filter { $0.count >= 2 }
    }

    static func text(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: 40_000)) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// A slice of the photo's recognised text around the first searched word, with the words highlighted.
    static func recognisedSnippet(_ url: URL, query: String) -> AttributedString? {
        guard let text = ImageTextIndex.shared.entries[url.path]?.text, !text.isEmpty else { return nil }
        let words = words(query)
        let anchor = words.lazy.compactMap { text.range(of: $0) }.first
        var start = text.startIndex, end = text.endIndex
        if let anchor {
            start = text.index(anchor.lowerBound, offsetBy: -60, limitedBy: text.startIndex) ?? text.startIndex
            end = text.index(anchor.upperBound, offsetBy: 160, limitedBy: text.endIndex) ?? text.endIndex
        } else {
            end = text.index(text.startIndex, offsetBy: 220, limitedBy: text.endIndex) ?? text.endIndex
        }
        var slice = String(text[start..<end])
        if start > text.startIndex { slice = "…" + slice }
        if end < text.endIndex { slice += "…" }
        var result = AttributedString(slice)
        for word in words {
            var searchStart = result.startIndex
            while let range = result[searchStart...].range(of: word) {
                result[range].font = .system(size: 11.5, weight: .bold)
                result[range].backgroundColor = Color.accentColor.opacity(0.28)
                searchStart = range.upperBound
            }
        }
        return result
    }

    /// Posted with ±1 by ⌘← / ⌘→ to turn the previewed PDF's page.
    static let turnPage = Notification.Name("LauncherPreviewTurnPage")

    private static let pdfImages: NSCache<NSString, NSImage> = { let c = NSCache<NSString, NSImage>(); c.countLimit = 60; return c }()

    /// Page count and the first page containing the query (0 when none).
    static func pdfStart(_ url: URL, words: [String]) -> (index: Int, count: Int)? {
        guard let doc = PDFDocument(url: url), doc.pageCount > 0 else { return nil }
        var index = 0
        if let word = words.first, let hit = doc.findString(word, withOptions: [.caseInsensitive, .diacriticInsensitive]).first,
           let page = hit.pages.first {
            index = doc.index(for: page)
        }
        return (index, doc.pageCount)
    }

    static func pdfImage(_ url: URL, page: Int) async -> NSImage? {
        let key = "\(page)|\(url.path)" as NSString
        if let cached = pdfImages.object(forKey: key) { return cached }
        let image = await Task.detached(priority: .userInitiated) { () -> NSImage? in
            guard let doc = PDFDocument(url: url), let p = doc.page(at: page) else { return nil }
            return p.thumbnail(of: CGSize(width: 900, height: 900), for: .cropBox)
        }.value
        if let image { pdfImages.setObject(image, forKey: key) }
        return image
    }

    /// Type, size, resolution or page count, dates and folder.
    static func details(_ url: URL) -> [(String, String)] {
        if let cached = detailsCache[url.path] { return cached }
        let values = try? url.resourceValues(forKeys: [.localizedTypeDescriptionKey, .fileSizeKey, .isDirectoryKey,
                                                       .contentModificationDateKey, .creationDateKey])
        var rows: [(String, String)] = []
        if let kind = values?.localizedTypeDescription { rows.append(("Тип", kind)) }
        if values?.isDirectory != true, let size = values?.fileSize {
            rows.append(("Размер", ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)))
        }
        if type(url)?.conforms(to: .image) == true, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int {
            rows.append(("Разрешение", "\(w)×\(h)"))
        }
        if let created = values?.creationDate { rows.append(("Создан", dateFormatter.string(from: created))) }
        if let modified = values?.contentModificationDate { rows.append(("Изменён", dateFormatter.string(from: modified))) }
        rows.append(("Где", (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath))
        if detailsCache.count > 500 { detailsCache.removeAll() }
        detailsCache[url.path] = rows
        return rows
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f
    }()
}
