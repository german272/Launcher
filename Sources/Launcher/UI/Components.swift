import AppKit
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

// Shared look with WindowSwitcher, VolumeMixer and DropShelf: popover glass, 14pt continuous corners,
// hairline border, 26pt icon buttons with a soft hover fill, accent capsule badges.

struct VisualEffectBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// Debug snapshots on top of a wallpaper: the real material can't be rendered off-screen,
/// so a translucent tint stands in for it over a pre-blurred backdrop.
enum SnapshotChrome {
    static var translucent: Color?
}

private struct ChromeBackground: View {
    var body: some View {
        if let tint = SnapshotChrome.translucent { tint } else { VisualEffectBackground() }
    }
}

extension View {
    func panelChrome() -> some View {
        background(ChromeBackground())
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
            )
    }
}

struct IconButton: View {
    let systemName: String
    let help: String
    var tint: Color?
    let action: () -> Void
    @State private var hovering = false

    init(systemName: String, help: String, tint: Color? = nil, action: @escaping () -> Void) {
        self.systemName = systemName
        self.help = help
        self.tint = tint
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13))
                .frame(width: 26, height: 26)
                .foregroundStyle(tint ?? Color.secondary)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(hovering ? 0.08 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

struct Badge: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 10))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(Color.accentColor.opacity(0.15)))
            .foregroundStyle(Color.accentColor)
            .lineLimit(1)
            .fixedSize()
    }
}

/// A key cap plus what it does, for the footer.
struct KeyHint: View {
    let key: String
    let label: String
    var body: some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.system(size: 10, weight: .medium).monospaced())
                .frame(minWidth: 16, minHeight: 16)
                .padding(.horizontal, 2)
                .background(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5))
            Text(label)
        }
        .font(.system(size: 11))
        .foregroundStyle(.tertiary)
    }
}

/// Key caps for a shortcut string like "⌘⇧C" — one cap per symbol, the trailing key name as one cap.
struct KeyCaps: View {
    let text: String

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                Text(part)
                    .font(.system(size: 10, weight: .medium))
                    .frame(minWidth: 16, minHeight: 16)
                    .padding(.horizontal, part.count > 1 ? 4 : 1)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.07)))
            }
        }
        .foregroundStyle(.secondary)
    }

    private var parts: [String] {
        var result: [String] = []
        var rest = Substring(text)
        while let first = rest.first, "⌃⌥⇧⌘".contains(first) {
            result.append(String(first))
            rest = rest.dropFirst()
        }
        if !rest.isEmpty { result.append(String(rest)) }
        return result
    }
}

/// Icon for a result row: app/file icon, SF Symbol tile, emoji or image thumbnail.
struct ItemIconView: View {
    let icon: ItemIcon
    let size: CGFloat

    var body: some View {
        switch icon {
        case .file(let url):
            Image(nsImage: IconCache.icon(for: url))
                .resizable().interpolation(.high).frame(width: size, height: size)
        case .symbol(let name, let color):
            RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                .fill(color.gradient)
                .overlay(Image(systemName: name).font(.system(size: size * 0.5, weight: .semibold)).foregroundStyle(.white))
                .frame(width: size, height: size)
        case .badged(let url, let symbol):
            Image(nsImage: IconCache.icon(for: url))
                .resizable().interpolation(.high).frame(width: size, height: size)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: symbol)
                        .font(.system(size: size * 0.3, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: size * 0.5, height: size * 0.5)
                        .background(Circle().fill(Color.accentColor))
                        .overlay(Circle().strokeBorder(Color.black.opacity(0.15), lineWidth: 0.5))
                        .offset(x: size * 0.1, y: size * 0.1)
                }
        case .emoji(let s):
            Text(s).font(.system(size: size * 0.82)).frame(width: size, height: size)
        case .thumbnail(let url):
            ThumbnailView(url: url, side: 96, fill: true)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        case .image(let url):
            if let image = IconCache.thumbnail(for: url) {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            } else {
                Image(systemName: "photo").frame(width: size, height: size).foregroundStyle(.secondary)
            }
        }
    }
}

enum IconCache {
    private static var icons: [String: NSImage] = [:]
    private static var thumbnails: [String: NSImage] = [:]

    static func icon(for url: URL) -> NSImage {
        if let cached = icons[url.path] { return cached }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        if icons.count > 2000 { icons.removeAll() }
        icons[url.path] = image
        return image
    }

    static func thumbnail(for url: URL) -> NSImage? {
        if let cached = thumbnails[url.path] { return cached }
        guard let image = NSImage(contentsOf: url) else { return nil }
        if thumbnails.count > 200 { thumbnails.removeAll() }
        thumbnails[url.path] = image
        return image
    }
}

// MARK: - Thumbnails

/// Quick Look thumbnails (photos, PDFs, Office/Pages documents, videos), generated off the main thread and cached.
enum Thumbnails {
    private static let cache: NSCache<NSString, NSImage> = { let c = NSCache<NSString, NSImage>(); c.countLimit = 300; return c }()

    private static func key(_ url: URL, _ side: CGFloat) -> NSString { "\(Int(side))|\(url.path)" as NSString }

    static func cached(_ url: URL, side: CGFloat) -> NSImage? { cache.object(forKey: key(url, side)) }

    static func load(_ url: URL, side: CGFloat) async -> NSImage? {
        if let image = cached(url, side: side) { return image }
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: side, height: side),
                                                   scale: NSScreen.main?.backingScaleFactor ?? 2,
                                                   representationTypes: .thumbnail)
        guard let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) else { return nil }
        cache.setObject(rep.nsImage, forKey: key(url, side))
        return rep.nsImage
    }

    /// Files whose content is the point: a photo or a PDF shows itself in the row instead of a generic icon.
    static func wantsRowThumbnail(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .image) || type.conforms(to: .pdf)
    }
}

/// Quick Look thumbnail with the file icon as a placeholder (and as the fallback for files without one).
struct ThumbnailView: View {
    let url: URL
    let side: CGFloat
    var fill = false
    @State private var image: NSImage?
    @State private var loadedFor: URL?

    var body: some View {
        Group {
            if let image, loadedFor == url {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: fill ? .fill : .fit)
            } else {
                Image(nsImage: IconCache.icon(for: url)).resizable().interpolation(.high).aspectRatio(1, contentMode: .fit)
            }
        }
        .task(id: url) {
            let target = url
            let result = await Thumbnails.load(target, side: side)
            guard target == url else { return }
            image = result
            loadedFor = target
        }
    }
}
