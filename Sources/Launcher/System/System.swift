import AppKit
import ApplicationServices
import Carbon
import ServiceManagement
import os

enum Log {
    /// `log stream --predicate 'subsystem == "local.launcher.app"'`
    static let main = Logger(subsystem: "local.launcher.app", category: "launcher")
}

/// ~/Library/Application Support/Launcher — history, usage stats, cached rates. Nothing leaves the Mac.
enum Storage {
    static let directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Launcher", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static func url(_ name: String) -> URL { directory.appendingPathComponent(name) }

    static func load<T: Decodable>(_ type: T.Type, from name: String) -> T? {
        guard let data = try? Data(contentsOf: url(name)) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func save<T: Encodable>(_ value: T, to name: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: url(name), options: .atomic)
    }
}

/// Turns on "launch at login" once, on the first run; the user can switch it off in Settings and it stays off.
enum LoginItem {
    static func enableOnce() {
        let key = "loginItemConfigured"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        guard SMAppService.mainApp.status != .enabled else { return }
        do { try SMAppService.mainApp.register() } catch { Log.main.error("Launch at login: \(error)") }
    }
}

enum Permissions {
    static var accessibility: Bool { AXIsProcessTrusted() }
    static var launchAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    static func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    static func openAccessibilitySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
}

/// Runtime switch for system shortcuts (Spotlight's ⌘Space). Not persisted: the system restores them at logout anyway.
enum SymbolicHotKeys {
    static let spotlight: Int32 = 64        // ⌘Space
    static let finderSearch: Int32 = 65     // ⌥⌘Space

    private typealias SetEnabled = @convention(c) (Int32, Bool) -> CGError
    private static let setEnabled: SetEnabled? = {
        let lib = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        for name in ["SLSSetSymbolicHotKeyEnabled", "CGSSetSymbolicHotKeyEnabled"] {
            if let ptr = dlsym(lib, name) { return unsafeBitCast(ptr, to: SetEnabled.self) }
        }
        return nil
    }()

    static var available: Bool { setEnabled != nil }

    static func set(_ id: Int32, enabled: Bool) { _ = setEnabled?(id, enabled) }

    /// The system shortcut a hotkey would collide with, if we know how to switch it off.
    static func conflicting(_ combo: HotKeyCombo) -> Int32? {
        guard combo.keyCode == UInt32(kVK_Space) else { return nil }
        if combo.modifiers == UInt32(cmdKey) { return spotlight }
        if combo.modifiers == UInt32(cmdKey | optionKey) { return finderSearch }
        return nil
    }
}

/// Simulated keystrokes into the app under the launcher (needs Accessibility).
enum Keystroke {
    static func pasteIntoFrontApp() {
        post(key: CGKeyCode(kVK_ANSI_V), flags: .maskCommand)
    }

    static func post(key: CGKeyCode, flags: CGEventFlags) {
        let source = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false)
        down?.flags = flags
        up?.flags = flags
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }
}

enum Shell {
    /// Fire-and-forget command; output is ignored.
    static func run(_ path: String, _ args: [String]) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        do { try process.run() } catch { Log.main.error("\(path): \(error)") }
    }

    /// Runs AppleScript off the main thread; reports an error message on the main thread.
    static func appleScript(_ source: String, completion: ((String?) -> Void)? = nil) {
        DispatchQueue.global(qos: .userInitiated).async {
            var error: NSDictionary?
            NSAppleScript(source: source)?.executeAndReturnError(&error)
            let message = error?[NSAppleScript.errorMessage] as? String
            if let message { Log.main.error("AppleScript: \(message)") }
            DispatchQueue.main.async { completion?(message) }
        }
    }
}
