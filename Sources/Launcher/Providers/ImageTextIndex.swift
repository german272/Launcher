import AppKit
import ImageIO
import Vision

/// Our own "text on photos" index. Spotlight OCRs only a fraction of images (on a typical Mac most
/// JPG/HEIC photos have no text in its index), so photos of documents — a passport, a receipt — can't be found.
/// Launcher runs Apple's on-device Vision OCR (Russian + English) over images in the user's folders, in the
/// background, and keeps the text in ~/Library/Application Support/Launcher/image-text.json. Nothing leaves the Mac.
final class ImageTextIndex {
    static let shared = ImageTextIndex()
    static let changed = Notification.Name("LauncherImageTextChanged")

    struct Entry: Codable {
        var modified: TimeInterval
        var text: String
    }

    struct Hit {
        let path: String
        let modified: TimeInterval
    }

    /// Main-thread copy of the index.
    private(set) var entries: [String: Entry] = [:]
    private(set) var isRunning = false
    private(set) var queued = 0
    private var timer: Timer?
    private var generation = 0
    private let queue = DispatchQueue(label: "local.launcher.ocr", qos: .utility)
    private static let file = "image-text.json"

    private static let extensions: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "webp", "bmp"]
    private static let skippedFolders: Set<String> = [
        "node_modules", "build", "Build", "DerivedData", "Pods", "target", "dist", "venv", "textures", "sprites",
        "icons", "Icons", "AppIcon.appiconset",
    ]
    private static let maxFiles = 30_000

    var withText: Int { entries.values.filter { !$0.text.isEmpty }.count }

    private init() {
        entries = Storage.load([String: Entry].self, from: Self.file) ?? [:]
    }

    /// Starts the background pass a little after launch, then refreshes every 30 minutes.
    func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1800, repeats: true) { [weak self] _ in self?.scan() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in self?.scan() }
    }

    func scan() {
        guard Prefs.imageText, !isRunning else { return }
        isRunning = true
        generation += 1
        let gen = generation
        let known = entries
        notify()
        queue.async { [weak self] in
            let files = Self.collect()
            var index = known.filter { files[$0.key] != nil }    // forget deleted files
            let todo = files.filter { known[$0.key]?.modified != $0.value }.sorted { $0.value > $1.value } // newest first
            DispatchQueue.main.async { self?.queued = todo.count; self?.notify() }

            var done = 0
            for (path, modified) in todo {
                // Stop on the user's switch, on Clear, and in Low Power Mode (the next pass picks up where this one left).
                guard Prefs.imageText, self?.generation == gen, !ProcessInfo.processInfo.isLowPowerModeEnabled else { break }
                let text = autoreleasepool { Self.recognize(URL(fileURLWithPath: path)) }
                index[path] = Entry(modified: modified, text: text)
                done += 1
                if done % 25 == 0 {
                    let snapshot = index
                    Storage.save(snapshot, to: Self.file)
                    DispatchQueue.main.async {
                        guard self?.generation == gen else { return }
                        self?.entries = snapshot
                        self?.queued = todo.count - done
                        self?.notify()
                    }
                }
            }
            let final = index
            if self?.generation == gen { Storage.save(final, to: Self.file) }
            DispatchQueue.main.async {
                guard let self, self.generation == gen else { return }
                self.entries = final
                self.queued = 0
                self.isRunning = false
                self.notify()
            }
        }
    }

    /// Forgets all recognised text (the next pass starts over if the feature stays on).
    func clear() {
        generation += 1
        isRunning = false
        queued = 0
        entries = [:]
        try? FileManager.default.removeItem(at: Storage.url(Self.file))
        notify()
    }

    /// Images whose text contains every word.
    func search(words: [String]) -> [Hit] {
        guard Prefs.imageText, !words.isEmpty else { return [] }
        return entries.compactMap { path, entry in
            guard !entry.text.isEmpty, words.allSatisfy({ entry.text.contains($0) }) else { return nil }
            return Hit(path: path, modified: entry.modified)
        }
    }

    private func notify() {
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    // MARK: - Work (background queue)

    private static var roots: [URL] {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        return ["Desktop", "Documents", "Downloads", "Pictures", "Library/Mobile Documents/com~apple~CloudDocs"]
            .map { home.appendingPathComponent($0) }
    }

    /// path → modification time for every candidate image. Skips hidden files, packages (Photos library, apps),
    /// build/asset folders and iCloud files that aren't downloaded (reading them would start a download).
    private static func collect() -> [String: TimeInterval] {
        var result: [String: TimeInterval] = [:]
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isDirectoryKey, .fileSizeKey,
                                      .ubiquitousItemDownloadingStatusKey]
        for root in roots {
            guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                                  options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in enumerator {
                let values = try? url.resourceValues(forKeys: Set(keys))
                if values?.isDirectory == true {
                    if skippedFolders.contains(url.lastPathComponent) || url.pathExtension == "xcassets" { enumerator.skipDescendants() }
                    continue
                }
                guard extensions.contains(url.pathExtension.lowercased()) else { continue }
                let size = values?.fileSize ?? 0
                guard size > 30_000, size < 80_000_000 else { continue }   // icons/textures are tiny
                if let status = values?.ubiquitousItemDownloadingStatus, status != .current { continue }
                result[url.path] = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
                if result.count >= maxFiles { return result }
            }
        }
        return result
    }

    private static let languages: [String] = {
        let wanted = ["ru-RU", "en-US", "uk-UA"]
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        let supported = (try? request.supportedRecognitionLanguages()) ?? ["en-US"]
        let picked = wanted.filter(supported.contains)
        return picked.isEmpty ? ["en-US"] : picked
    }()

    /// Normalised (lowercased) text found on the image; "" when there is none or the image is too small to matter.
    static func recognize(_ url: URL) -> String {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
              max(w, h) >= 500, min(w, h) >= 250 else { return "" }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,   // respect EXIF rotation of phone photos
            kCGImageSourceThumbnailMaxPixelSize: 2600,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return "" }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = languages
        do { try VNImageRequestHandler(cgImage: image, options: [:]).perform([request]) } catch { return "" }
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        return String(Fuzzy.normalize(lines.joined(separator: " ")).prefix(10_000))
    }
}
