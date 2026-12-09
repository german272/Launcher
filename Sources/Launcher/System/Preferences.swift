import Foundation

/// UserDefaults keys shared by the code and the SwiftUI settings (`@AppStorage`).
enum Prefs {
    static let mainHotKeyKey = "mainHotKey"
    static let clipboardHotKeyKey = "clipboardHotKey"
    static let filesInRootKey = "filesInRoot"
    static let defaultEngineKey = "defaultEngine"
    static let quicklinksKey = "quicklinks"
    static let clipboardEnabledKey = "clipboardEnabled"
    static let clipboardRetentionKey = "clipboardRetentionDays"
    static let clipboardImagesKey = "clipboardImages"
    static let autoPasteKey = "autoPaste"
    static let imageTextKey = "imageText"

    /// Posted when a hotkey changes or recording starts/stops (`object` = true while recording).
    static let hotKeysChanged = Notification.Name("LauncherHotKeysChanged")
    static let quicklinksChanged = Notification.Name("LauncherQuicklinksChanged")

    private static let defaults = UserDefaults.standard

    static func registerDefaults() {
        defaults.register(defaults: [
            filesInRootKey: true,
            defaultEngineKey: "g",
            clipboardEnabledKey: true,
            clipboardRetentionKey: 0,
            clipboardImagesKey: true,
            autoPasteKey: true,
            imageTextKey: true,
        ])
    }

    static var mainHotKey: HotKeyCombo {
        get { combo(mainHotKeyKey) ?? .optionSpace }
        set { setCombo(newValue, mainHotKeyKey) }
    }

    /// nil = no clipboard hotkey.
    static var clipboardHotKey: HotKeyCombo? {
        get {
            if defaults.object(forKey: clipboardHotKeyKey) == nil { return .optionShiftV }
            return combo(clipboardHotKeyKey)
        }
        set {
            if let newValue { setCombo(newValue, clipboardHotKeyKey) } else { defaults.set(Data(), forKey: clipboardHotKeyKey) }
        }
    }

    static var filesInRoot: Bool { defaults.bool(forKey: filesInRootKey) }
    static var defaultEngine: String { defaults.string(forKey: defaultEngineKey) ?? "g" }
    static var clipboardEnabled: Bool { defaults.bool(forKey: clipboardEnabledKey) }
    /// 0 = keep forever.
    static var clipboardRetentionDays: Int { defaults.integer(forKey: clipboardRetentionKey) }
    static var clipboardImages: Bool { defaults.bool(forKey: clipboardImagesKey) }
    static var autoPaste: Bool { defaults.bool(forKey: autoPasteKey) }
    static var imageText: Bool { defaults.bool(forKey: imageTextKey) }

    static var quicklinks: [Quicklink] {
        get {
            guard let data = defaults.data(forKey: quicklinksKey),
                  let links = try? JSONDecoder().decode([Quicklink].self, from: data) else { return Quicklink.defaults }
            return links
        }
        set {
            defaults.set(try? JSONEncoder().encode(newValue), forKey: quicklinksKey)
            NotificationCenter.default.post(name: quicklinksChanged, object: nil)
        }
    }

    private static func combo(_ key: String) -> HotKeyCombo? {
        guard let data = defaults.data(forKey: key), !data.isEmpty else { return nil }
        return try? JSONDecoder().decode(HotKeyCombo.self, from: data)
    }

    private static func setCombo(_ combo: HotKeyCombo, _ key: String) {
        defaults.set(try? JSONEncoder().encode(combo), forKey: key)
    }
}
