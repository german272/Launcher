import AppKit
import ApplicationServices

/// Maps an Accessibility window element to its CGWindowID (exported by HIServices).
@_silgen_name("_AXUIElementGetWindow") @discardableResult
func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

/// Snaps the focused window of the app under the launcher (needs Accessibility).
enum WindowManager {
    enum Layout: String, CaseIterable {
        case leftHalf, rightHalf, topHalf, bottomHalf, maximize, almostMaximize, center
        case leftThird, centerThird, rightThird, leftTwoThirds, rightTwoThirds
        case topLeft, topRight, bottomLeft, bottomRight, nextScreen, restore

        var title: String {
            switch self {
            case .leftHalf: "Левая половина"
            case .rightHalf: "Правая половина"
            case .topHalf: "Верхняя половина"
            case .bottomHalf: "Нижняя половина"
            case .maximize: "Развернуть окно"
            case .almostMaximize: "Почти на весь экран"
            case .center: "Окно по центру"
            case .leftThird: "Левая треть"
            case .centerThird: "Центральная треть"
            case .rightThird: "Правая треть"
            case .leftTwoThirds: "Левые две трети"
            case .rightTwoThirds: "Правые две трети"
            case .topLeft: "Верхняя левая четверть"
            case .topRight: "Верхняя правая четверть"
            case .bottomLeft: "Нижняя левая четверть"
            case .bottomRight: "Нижняя правая четверть"
            case .nextScreen: "Окно на следующий монитор"
            case .restore: "Вернуть прежний размер окна"
            }
        }

        var keywords: [String] {
            switch self {
            case .leftHalf: ["left half", "окно влево", "слева"]
            case .rightHalf: ["right half", "окно вправо", "справа"]
            case .topHalf: ["top half", "вверх"]
            case .bottomHalf: ["bottom half", "вниз"]
            case .maximize: ["maximize", "fullscreen", "максимизировать", "на весь экран"]
            case .almostMaximize: ["almost maximize"]
            case .center: ["center", "центр"]
            case .leftThird: ["left third"]
            case .centerThird: ["center third"]
            case .rightThird: ["right third"]
            case .leftTwoThirds: ["left two thirds"]
            case .rightTwoThirds: ["right two thirds"]
            case .topLeft: ["top left quarter"]
            case .topRight: ["top right quarter"]
            case .bottomLeft: ["bottom left quarter"]
            case .bottomRight: ["bottom right quarter"]
            case .nextScreen: ["next display", "next screen", "другой монитор", "второй экран"]
            case .restore: ["restore", "undo", "отменить"]
            }
        }

        var symbol: String {
            switch self {
            case .leftHalf: "rectangle.lefthalf.filled"
            case .rightHalf: "rectangle.righthalf.filled"
            case .topHalf: "rectangle.tophalf.filled"
            case .bottomHalf: "rectangle.bottomhalf.filled"
            case .maximize: "rectangle.fill"
            case .almostMaximize: "rectangle.inset.filled"
            case .center: "rectangle.center.inset.filled"
            case .leftThird: "rectangle.leadingthird.inset.filled"
            case .centerThird: "rectangle.center.inset.filled"
            case .rightThird: "rectangle.trailingthird.inset.filled"
            case .leftTwoThirds: "rectangle.split.2x1.fill"
            case .rightTwoThirds: "rectangle.split.2x1.fill"
            case .topLeft: "rectangle.inset.topleft.filled"
            case .topRight: "rectangle.inset.topright.filled"
            case .bottomLeft: "rectangle.inset.bottomleft.filled"
            case .bottomRight: "rectangle.inset.bottomright.filled"
            case .nextScreen: "display.2"
            case .restore: "arrow.uturn.backward"
            }
        }
    }

    private static var previousFrames: [CGWindowID: CGRect] = [:]

    /// Returns an error message for the HUD, or nil on success.
    static func apply(_ layout: Layout, to app: NSRunningApplication?) -> String? {
        guard Permissions.accessibility else {
            Permissions.requestAccessibility()
            return "Нужен Универсальный доступ"
        }
        guard let app, let window = focusedWindow(of: app.processIdentifier), let frame = frame(of: window) else {
            return "Нет активного окна"
        }
        var wid: CGWindowID = 0
        _AXUIElementGetWindow(window, &wid)

        if layout == .restore {
            guard let old = previousFrames[wid] else { return "Нечего возвращать" }
            setFrame(old, of: window)
            previousFrames[wid] = nil
            return nil
        }

        let screens = NSScreen.screens
        guard let primary = screens.first else { return nil }
        // AX uses a top-left origin on the primary display; NSScreen uses bottom-left.
        let cocoaFrame = CGRect(x: frame.minX, y: primary.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
        let current = screens.max { a, b in
            a.frame.intersection(cocoaFrame).area < b.frame.intersection(cocoaFrame).area
        } ?? primary
        var target: CGRect
        if layout == .nextScreen {
            guard screens.count > 1, let index = screens.firstIndex(of: current) else { return "Один монитор" }
            let next = screens[(index + 1) % screens.count].visibleFrame
            let from = current.visibleFrame
            let rx = (cocoaFrame.minX - from.minX) / from.width, ry = (cocoaFrame.minY - from.minY) / from.height
            let w = min(cocoaFrame.width / from.width * next.width, next.width)
            let h = min(cocoaFrame.height / from.height * next.height, next.height)
            target = CGRect(x: next.minX + rx * next.width, y: next.minY + ry * next.height, width: w, height: h)
        } else {
            target = rect(for: layout, in: current.visibleFrame, current: cocoaFrame)
        }
        target = target.integral
        let axTarget = CGRect(x: target.minX, y: primary.frame.maxY - target.maxY, width: target.width, height: target.height)
        // Remember the size from before the first snap, so "restore" undoes a whole series of snaps.
        if previousFrames[wid] == nil { previousFrames[wid] = frame }
        setFrame(axTarget, of: window)
        return nil
    }

    private static func rect(for layout: Layout, in v: CGRect, current: CGRect) -> CGRect {
        let w = v.width, h = v.height
        switch layout {
        case .leftHalf: return CGRect(x: v.minX, y: v.minY, width: w / 2, height: h)
        case .rightHalf: return CGRect(x: v.midX, y: v.minY, width: w / 2, height: h)
        case .topHalf: return CGRect(x: v.minX, y: v.midY, width: w, height: h / 2)
        case .bottomHalf: return CGRect(x: v.minX, y: v.minY, width: w, height: h / 2)
        case .maximize: return v
        case .almostMaximize: return v.insetBy(dx: w * 0.05, dy: h * 0.05)
        case .center:
            let size = CGSize(width: min(current.width, w), height: min(current.height, h))
            return CGRect(x: v.midX - size.width / 2, y: v.midY - size.height / 2, width: size.width, height: size.height)
        case .leftThird: return CGRect(x: v.minX, y: v.minY, width: w / 3, height: h)
        case .centerThird: return CGRect(x: v.minX + w / 3, y: v.minY, width: w / 3, height: h)
        case .rightThird: return CGRect(x: v.minX + 2 * w / 3, y: v.minY, width: w / 3, height: h)
        case .leftTwoThirds: return CGRect(x: v.minX, y: v.minY, width: 2 * w / 3, height: h)
        case .rightTwoThirds: return CGRect(x: v.minX + w / 3, y: v.minY, width: 2 * w / 3, height: h)
        case .topLeft: return CGRect(x: v.minX, y: v.midY, width: w / 2, height: h / 2)
        case .topRight: return CGRect(x: v.midX, y: v.midY, width: w / 2, height: h / 2)
        case .bottomLeft: return CGRect(x: v.minX, y: v.minY, width: w / 2, height: h / 2)
        case .bottomRight: return CGRect(x: v.midX, y: v.minY, width: w / 2, height: h / 2)
        case .nextScreen, .restore: return current
        }
    }

    private static func focusedWindow(of pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(app, attribute as CFString, &value) == .success, let value {
                return (value as! AXUIElement)
            }
        }
        return nil
    }

    private static func frame(of window: AXUIElement) -> CGRect? {
        var posValue: CFTypeRef?, sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &posValue) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeValue) == .success else { return nil }
        var point = CGPoint.zero, size = CGSize.zero
        AXValueGetValue(posValue as! AXValue, .cgPoint, &point)
        AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
        return CGRect(origin: point, size: size)
    }

    /// Size → position → size: moving between displays can clamp the size against the old one.
    private static func setFrame(_ rect: CGRect, of window: AXUIElement) {
        var size = rect.size, point = rect.origin
        if let s = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, s) }
        if let p = AXValueCreate(.cgPoint, &point) { AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, p) }
        if let s = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, s) }
    }
}

private extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }
}
