import AppKit
import Combine
import SwiftUI

final class LauncherPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// The preview card never takes the keyboard: typing stays in the search field, and clicking it doesn't close Launcher.
final class PreviewCardPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Floating, non-activating panel: takes the keyboard without pulling focus away from the app you're in,
/// so pasting and window commands land in that app.
final class LauncherPanelController: NSObject {
    private let model: LauncherModel
    private let panel: LauncherPanel
    private let card: PreviewCardPanel
    private var cardFrame = NSRect.zero
    private var modelObserver: AnyCancellable?
    private var keyMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var mouseAtShow = NSPoint.zero
    private(set) var isVisible = false

    var onKeyDown: ((NSEvent) -> Bool)?
    var onResign: (() -> Void)?
    var onHover: ((Int) -> Void)?
    var onClick: ((Int) -> Void)?
    var onRunAction: ((Int) -> Void)?
    var onToggleActions: (() -> Void)?
    var onBack: (() -> Void)?
    var onOpenSettings: (() -> Void)?

    init(model: LauncherModel) {
        self.model = model
        panel = LauncherPanel(contentRect: NSRect(x: 0, y: 0, width: LauncherLayout.width, height: LauncherLayout.height),
                              styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
                              backing: .buffered, defer: false)
        card = PreviewCardPanel(contentRect: NSRect(x: 0, y: 0, width: LauncherLayout.previewWidth, height: LauncherLayout.height),
                                styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
                                backing: .buffered, defer: false)
        super.init()

        var callbacks = LauncherCallbacks()
        callbacks.hover = { [weak self] index in self?.hover(index) }
        callbacks.click = { [weak self] index in self?.onClick?(index) }
        callbacks.runAction = { [weak self] index in self?.onRunAction?(index) }
        callbacks.toggleActions = { [weak self] in self?.onToggleActions?() }
        callbacks.back = { [weak self] in self?.onBack?() }
        callbacks.openSettings = { [weak self] in self?.onOpenSettings?() }

        let hosting = NSHostingView(rootView: LauncherView(model: model, callbacks: callbacks))
        hosting.frame = NSRect(x: 0, y: 0, width: LauncherLayout.width, height: LauncherLayout.height)
        panel.contentView = hosting
        panel.isFloatingPanel = true
        panel.level = .modalPanel
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.isMovableByWindowBackground = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]

        card.contentView = NSHostingView(rootView: PreviewCard(model: model))
        card.level = .modalPanel
        card.backgroundColor = .clear
        card.isOpaque = false
        card.hasShadow = true
        card.hidesOnDeactivate = false
        card.isReleasedWhenClosed = false
        card.animationBehavior = .none
        card.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        // objectWillChange fires before the change: look one run-loop turn later.
        modelObserver = model.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateCard() }
    }

    func show() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        let visible = screen.visibleFrame
        // Upper third, like Spotlight: the list grows down into free space.
        let origin = NSPoint(x: (visible.midX - LauncherLayout.width / 2).rounded(),
                             y: (visible.maxY - visible.height * 0.18 - LauncherLayout.height).rounded())
        panel.setFrameOrigin(NSPoint(x: origin.x, y: max(origin.y, visible.minY + 20)))
        placeCard(in: visible)
        mouseAtShow = mouse
        isVisible = true

        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        focusSearchField()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.1
            panel.animator().alphaValue = 1
        }
        installMonitors()
    }

    func hide() {
        guard isVisible else { return }
        isVisible = false
        removeMonitors()
        hideCard()
        panel.orderOut(nil)
    }

    /// The card goes to the right of the panel, or to the left when the right side is short; with no room on
    /// either side the preview falls back to inside the panel.
    private func placeCard(in visible: NSRect) {
        let frame = panel.frame, gap = LauncherLayout.previewGap, minWidth: CGFloat = 300
        let right = visible.maxX - frame.maxX - gap - 8
        let left = frame.minX - visible.minX - gap - 8
        if right >= minWidth {
            let width = min(LauncherLayout.previewWidth, right)
            cardFrame = NSRect(x: frame.maxX + gap, y: frame.minY, width: width, height: frame.height)
        } else if left >= minWidth {
            let width = min(LauncherLayout.previewWidth, left)
            cardFrame = NSRect(x: frame.minX - gap - width, y: frame.minY, width: width, height: frame.height)
        } else {
            cardFrame = .zero
        }
        let allowed = cardFrame != .zero
        if model.sidePreviewAllowed != allowed { model.sidePreviewAllowed = allowed }
    }

    private func updateCard() {
        guard isVisible, model.sidePreviewItem != nil, cardFrame != .zero else { hideCard(); return }
        guard !card.isVisible else { return }
        card.setFrame(cardFrame, display: false)
        card.alphaValue = 0
        panel.addChildWindow(card, ordered: .above)
        card.orderFront(nil)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.08
            card.animator().alphaValue = 1
        }
    }

    private func hideCard() {
        guard card.isVisible || card.parent != nil else { return }
        panel.removeChildWindow(card)
        card.orderOut(nil)
    }

    func focusSearchField() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let field = SearchField.current, field.window === self.panel else { return }
            self.panel.makeFirstResponder(field)
            field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
        }
    }

    /// Debug: renders what the panel currently shows.
    func renderPNG(to url: URL) {
        guard let view = panel.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    /// Hover selects only after the mouse actually moved: a cursor resting where the panel appears must not steal the selection.
    private func hover(_ index: Int) {
        let mouse = NSEvent.mouseLocation
        guard hypot(mouse.x - mouseAtShow.x, mouse.y - mouseAtShow.y) > 3 else { return }
        onHover?(index)
    }

    private func installMonitors() {
        removeMonitors()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.panel else { return event }
            return self.onKeyDown?(event) == true ? nil : event
        }
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel,
                                                                queue: .main) { [weak self] _ in self?.onResign?() }
    }

    private func removeMonitors() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        keyMonitor = nil
        resignObserver = nil
    }
}

/// Short confirmation pill near the bottom of the screen ("Скопировано").
enum HUD {
    private static var window: NSPanel?
    private static var hideWork: DispatchWorkItem?

    static func show(_ text: String) {
        let view = NSHostingView(rootView: HUDView(text: text))
        let size = view.fittingSize
        let panel = window ?? {
            let p = NSPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
            p.level = .statusBar
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = true
            p.ignoresMouseEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            window = p
            return p
        }()
        panel.contentView = view
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        let frame = screen.visibleFrame
        panel.setFrame(NSRect(x: frame.midX - size.width / 2, y: frame.minY + frame.height * 0.12,
                              width: size.width, height: size.height), display: true)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        hideWork?.cancel()
        let work = DispatchWorkItem {
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; panel.animator().alphaValue = 0 },
                                                 completionHandler: { panel.orderOut(nil) })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3, execute: work)
    }
}

private struct HUDView: View {
    let text: String
    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
            Text(text).font(.system(size: 13, weight: .medium))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(VisualEffectBackground())
        .clipShape(Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        .padding(1)
    }
}
