import AppKit
import SwiftUI

/// `Launcher --snapshot out.png [--query "2+2"] [--mode clipboard|emoji|files] [--select N] [--actions] [--light]`
/// Runs the real search pipeline, renders the panel off-screen into a PNG and prints the results, then quits.
enum DebugSnapshot {
    static func run() {
        let args = CommandLine.arguments
        func value(_ flag: String) -> String? {
            args.firstIndex(of: flag).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
        }
        let out = value("--snapshot") ?? "/tmp/launcher-snapshot.png"
        let mode: Mode = switch value("--mode") {
        case "clipboard": .clipboard
        case "emoji": .emoji
        case "files": .files
        default: .root
        }

        if args.contains("--settings") {
            let hosting = NSHostingController(rootView: SettingsView())
            let window = NSWindow(contentViewController: hosting)
            window.styleMask = [.titled, .closable]
            window.setContentSize(NSSize(width: 560, height: 680))
            window.appearance = NSAppearance(named: args.contains("--light") ? .aqua : .darkAqua)
            window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
            window.orderFrontRegardless()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                let view = hosting.view
                print("settings content: \(Int(view.bounds.width))×\(Int(view.bounds.height))")
                if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                }
                exit(0)
            }
            return
        }

        let controller = LauncherController()
        controller.debugPrepare(mode: mode, query: value("--query") ?? "")

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            let model = controller.model
            // `--file <path>`: show that file as the only result, to check its preview without the Spotlight index.
            if let path = value("--file") {
                model.setSections([ResultSection(kind: .files, title: "Файлы",
                                                 items: [FileSearch.makeItem(URL(fileURLWithPath: path), used: nil)])])
            }
            if let n = value("--select").flatMap(Int.init) { model.selectedIndex = min(n, max(model.items.count - 1, 0)); model.scrollTarget = model.selectedIndex }
            if args.contains("--actions") { model.actionsOpen = true }
            for section in model.sections {
                print("## \(section.title ?? "-")")
                for item in section.items {
                    print("  \(item.title)\t\(item.subtitle ?? "")\t\(item.accessory ?? "")\t\(Int(item.score))")
                }
            }
            let light = args.contains("--light")
            if let desktop = value("--desktop") {
                SnapshotChrome.translucent = light ? Color(white: 0.97).opacity(0.62) : Color(white: 0.11).opacity(0.62)
                renderOnDesktop(model: model, light: light, out: desktop)
                return
            }
            let view = NSHostingView(rootView: HStack(alignment: .top, spacing: LauncherLayout.previewGap) {
                LauncherView(model: model, callbacks: LauncherCallbacks())
                if model.sidePreviewItem != nil {
                    PreviewCard(model: model).frame(width: LauncherLayout.previewWidth, height: LauncherLayout.height)
                }
            }
                .padding(30)
                .background(Color.clear))
            let size = view.fittingSize
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                                  backing: .buffered, defer: false)
            window.contentView = view
            window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
            view.frame = NSRect(origin: .zero, size: size)
            // Lazy stacks inside a ScrollView only lay out in a window that is on screen — put it far off to the side.
            window.isOpaque = false
            window.backgroundColor = .clear
            window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
            window.orderFrontRegardless()
            view.layoutSubtreeIfNeeded()
            if let turn = value("--turn").flatMap(Int.init) {   // leaf a previewed PDF before the shot
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                    NotificationCenter.default.post(name: FileInfo.turnPage, object: turn)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {   // time for async thumbnails
                if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                    print("snapshot: \(out)")
                }
                exit(0)
            }
        }
    }

    /// `--desktop out.png`: the panel where it really opens, over the current wallpaper with a blurred backdrop.
    private static func renderOnDesktop(model: LauncherModel, light: Bool, out: String) {
        guard let screen = NSScreen.main, let wallURL = NSWorkspace.shared.desktopImageURL(for: screen),
              let wallpaper = CIImage(contentsOf: wallURL) else { print("no wallpaper"); return }
        let scale: CGFloat = 2
        let size = screen.frame.size
        let px = CGSize(width: size.width * scale, height: size.height * scale)

        // Aspect-fill the wallpaper onto the screen.
        let fill = max(px.width / wallpaper.extent.width, px.height / wallpaper.extent.height)
        var wall = wallpaper.transformed(by: CGAffineTransform(scaleX: fill, y: fill))
        wall = wall.transformed(by: CGAffineTransform(translationX: (px.width - wall.extent.width) / 2 - wall.extent.minX,
                                                      y: (px.height - wall.extent.height) / 2 - wall.extent.minY))
        let screenRect = CGRect(origin: .zero, size: px)
        wall = wall.cropped(to: screenRect)
        let blurred = wall.clampedToExtent()
            .applyingGaussianBlur(sigma: 30)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.5])
            .cropped(to: screenRect)

        // Same placement as LauncherPanelController.show(): centred, upper third of the visible frame.
        let visible = screen.visibleFrame.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
        let panel = CGRect(x: (visible.midX - LauncherLayout.width / 2).rounded(),
                           y: (visible.maxY - visible.height * 0.18 - LauncherLayout.height).rounded(),
                           width: LauncherLayout.width, height: LauncherLayout.height)
        let panelPx = CGRect(x: panel.minX * scale, y: panel.minY * scale, width: panel.width * scale, height: panel.height * scale)

        let context = CIContext()
        guard let wallCG = context.createCGImage(wall, from: screenRect),
              let blurCG = context.createCGImage(blurred, from: screenRect) else { return }

        let view = NSHostingView(rootView: LauncherView(model: model, callbacks: LauncherCallbacks()))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: panel.size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = view
        window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        view.frame = NSRect(origin: .zero, size: panel.size)
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.orderFrontRegardless()
        view.layoutSubtreeIfNeeded()
        // The view only exists now, so scroll the selection into view once it is on "screen".
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { model.scrollTarget = model.selectedIndex }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            guard let panelCG = rep.cgImage,
                  let ctx = CGContext(data: nil, width: Int(px.width), height: Int(px.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return }
            ctx.draw(wallCG, in: screenRect)
            let corner = 14 * scale
            let shape = CGPath(roundedRect: panelPx, cornerWidth: corner, cornerHeight: corner, transform: nil)
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -18 * scale), blur: 60 * scale, color: NSColor.black.withAlphaComponent(0.45).cgColor)
            ctx.addPath(shape)
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.3).cgColor)
            ctx.fillPath()
            ctx.restoreGState()
            ctx.saveGState()
            ctx.addPath(shape)
            ctx.clip()
            ctx.draw(blurCG, in: screenRect)
            ctx.draw(panelCG, in: panelPx)
            ctx.restoreGState()
            guard let image = ctx.makeImage() else { return }
            try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
            print("desktop: \(out) (wallpaper \(wallURL.lastPathComponent))")
            exit(0)
        }
    }
}
