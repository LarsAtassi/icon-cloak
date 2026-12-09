import AppKit
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

/// A keyboard shortcut, stored in UserDefaults as a key code plus Carbon modifier flags.
struct Shortcut: Equatable {
    var keyCode: UInt32
    var modifiers: UInt32

    static let `default` = Shortcut(keyCode: UInt32(kVK_ANSI_H), modifiers: UInt32(controlKey | optionKey | cmdKey))

    static var current: Shortcut {
        get {
            let defaults = UserDefaults.standard
            guard defaults.object(forKey: "shortcutKeyCode") != nil else { return .default }
            return Shortcut(keyCode: UInt32(defaults.integer(forKey: "shortcutKeyCode")),
                            modifiers: UInt32(defaults.integer(forKey: "shortcutModifiers")))
        }
        set {
            UserDefaults.standard.set(Int(newValue.keyCode), forKey: "shortcutKeyCode")
            UserDefaults.standard.set(Int(newValue.modifiers), forKey: "shortcutModifiers")
        }
    }

    /// e.g. "⌃⌥⌘H"
    var description: String {
        var text = ""
        if modifiers & UInt32(controlKey) != 0 { text += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { text += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { text += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { text += "⌘" }
        return text + (Self.specialKeyNames[keyCode] ?? Self.layoutKeyName(keyCode) ?? Self.ansiKeyNames[keyCode] ?? "Key \(keyCode)")
    }

    /// Keys that have a symbol or a name instead of a character.
    private static let specialKeyNames: [UInt32: String] = {
        var names: [UInt32: String] = [
            UInt32(kVK_Space): "Space", UInt32(kVK_Return): "↩", UInt32(kVK_ANSI_KeypadEnter): "⌤", UInt32(kVK_Escape): "⎋",
            UInt32(kVK_Tab): "⇥", UInt32(kVK_Delete): "⌫", UInt32(kVK_ForwardDelete): "⌦",
            UInt32(kVK_LeftArrow): "←", UInt32(kVK_RightArrow): "→",
            UInt32(kVK_UpArrow): "↑", UInt32(kVK_DownArrow): "↓",
            UInt32(kVK_Home): "↖", UInt32(kVK_End): "↘", UInt32(kVK_PageUp): "⇞", UInt32(kVK_PageDown): "⇟",
        ]
        let functionKeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
                            kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]
        for (index, code) in functionKeys.enumerated() { names[UInt32(code)] = "F\(index + 1)" }
        return names
    }()

    /// What the key types on the current keyboard layout (key codes are positions: the key
    /// right of T is "Y" on a US keyboard and "Z" on a German or Swiss one).
    private static func layoutKeyName(_ keyCode: UInt32) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let layoutData = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        var deadKeyState: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = layoutData.withUnsafeBytes { bytes -> OSStatus in
            guard let layout = bytes.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return OSStatus(paramErr) }
            return UCKeyTranslate(layout, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeyState, characters.count, &length, &characters)
        }
        guard status == noErr, length > 0 else { return nil }
        let name = String(utf16CodeUnits: characters, count: length)
        guard let first = name.unicodeScalars.first,
              !CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains(first) else { return nil }
        let upper = name.uppercased()
        return upper.count == name.count ? upper : name
    }

    /// Fallback when the layout can't be read: the US layout.
    private static let ansiKeyNames: [UInt32: String] = {
        var names: [UInt32: String] = [:]
        let letterCodes: [UInt32] = [0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6]
        for (code, letter) in zip(letterCodes, "ABCDEFGHIJKLMNOPQRSTUVWXYZ") { names[code] = String(letter) }
        for (digit, code) in zip("1234567890", [18, 19, 20, 21, 23, 22, 26, 28, 25, 29] as [UInt32]) { names[code] = String(digit) }
        return names
    }()

    /// The Carbon modifiers of an NSEvent, or nil when no modifier is held (those would grab the key globally).
    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32? {
        var carbon: UInt32 = 0
        if flags.contains(.control) { carbon |= UInt32(controlKey) }
        if flags.contains(.option) { carbon |= UInt32(optionKey) }
        if flags.contains(.shift) { carbon |= UInt32(shiftKey) }
        if flags.contains(.command) { carbon |= UInt32(cmdKey) }
        return carbon == 0 ? nil : carbon
    }
}

/// Bridges the settings window and the app: the window changes values, the app applies them.
final class SettingsModel: ObservableObject {
    static let shared = SettingsModel()

    var onAutoHideChanged: (() -> Void)?
    var onShortcutChanged: (() -> Void)?
    var onArrangeItems: (() -> Void)?
    var onOpenLog: (() -> Void)?
    var onDisplayModeChanged: (() -> Void)?
    var logMessage: ((String) -> Void)?

    /// Set while `reload` copies stored values into the model: nothing is saved or applied then.
    private var loading = false

    @Published var autoHideEnabled: Bool = SettingsModel.storedAutoHide.enabled {
        didSet { if autoHideEnabled != oldValue { saveAutoHide() } }
    }
    @Published var autoHideSeconds: Int = SettingsModel.storedAutoHide.seconds {
        didSet {
            // The text field accepts anything; keep what's shown and what's stored the same.
            let clamped = min(max(autoHideSeconds, 1), 3600)
            if autoHideSeconds != clamped { autoHideSeconds = clamped }
            if clamped != oldValue { saveAutoHide() }
        }
    }
    @Published var shortcut: Shortcut = .current {
        didSet {
            guard shortcut != oldValue, !loading else { return }
            Shortcut.current = shortcut
            onShortcutChanged?()
        }
    }
    /// Set by the app when the shortcut couldn't be registered.
    @Published var shortcutError: String?
    @Published var launchAtLogin: Bool = SMAppService.mainApp.status == .enabled {
        didSet {
            guard !loading, launchAtLogin != (SMAppService.mainApp.status == .enabled) else { return }
            launchAtLoginError = nil
            do {
                try launchAtLogin ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                // Remembered, so it can be restored when macOS drops it (see restoreLaunchAtLogin).
                UserDefaults.standard.set(launchAtLogin, forKey: "launchAtLogin")
                if launchAtLogin, SMAppService.mainApp.status == .requiresApproval {
                    launchAtLoginError = "Allow IconCloak in System Settings → General → Login Items."
                }
            } catch {
                logMessage?("launch at login failed: \(error)")
                launchAtLoginError = error.localizedDescription
                launchAtLogin = SMAppService.mainApp.status == .enabled
            }
        }
    }
    @Published var launchAtLoginError: String?
    @Published var mainDisplayOnly: Bool = UserDefaults.standard.bool(forKey: "hideOnMainDisplayOnly") {
        didSet {
            guard mainDisplayOnly != oldValue, !loading else { return }
            UserDefaults.standard.set(mainDisplayOnly, forKey: "hideOnMainDisplayOnly")
            onDisplayModeChanged?()
        }
    }
    @Published var builtInDisplayOnly: Bool = UserDefaults.standard.bool(forKey: "builtInDisplayOnly") {
        didSet {
            guard builtInDisplayOnly != oldValue, !loading else { return }
            UserDefaults.standard.set(builtInDisplayOnly, forKey: "builtInDisplayOnly")
            onDisplayModeChanged?()
        }
    }

    /// "autoHideDelay" is what the app uses (0 = off). The seconds are kept separately too, so
    /// they survive switching auto-hide off.
    private static var storedAutoHide: (enabled: Bool, seconds: Int) {
        let delay = UserDefaults.standard.integer(forKey: "autoHideDelay")
        let remembered = UserDefaults.standard.integer(forKey: "autoHideSeconds")
        return (delay > 0, delay > 0 ? delay : (remembered > 0 ? remembered : 5))
    }

    private func saveAutoHide() {
        guard !loading else { return }
        UserDefaults.standard.set(autoHideEnabled ? autoHideSeconds : 0, forKey: "autoHideDelay")
        UserDefaults.standard.set(autoHideSeconds, forKey: "autoHideSeconds")
        onAutoHideChanged?()
    }

    /// macOS forgets the login item when the app bundle is replaced, which is what every update
    /// does. Called at launch: registers it again if the user had switched it on.
    func restoreLaunchAtLogin() {
        let defaults = UserDefaults.standard
        let status = SMAppService.mainApp.status
        guard defaults.object(forKey: "launchAtLogin") != nil else {
            // Switched on in a version that didn't remember it yet.
            if status == .enabled { defaults.set(true, forKey: "launchAtLogin") }
            return
        }
        guard defaults.bool(forKey: "launchAtLogin"), status != .enabled, status != .requiresApproval else { return }
        do {
            try SMAppService.mainApp.register()
            logMessage?("launch at login had been dropped by macOS (app replaced?): registered again")
        } catch {
            logMessage?("launch at login: registering again failed: \(error)")
        }
        reload()
    }

    /// Shows what's stored now: values can change outside the window (login items in System
    /// Settings, `defaults write`).
    func reload() {
        loading = true
        defer { loading = false }
        let autoHide = SettingsModel.storedAutoHide
        autoHideEnabled = autoHide.enabled
        autoHideSeconds = min(max(autoHide.seconds, 1), 3600)
        shortcut = .current
        launchAtLogin = SMAppService.mainApp.status == .enabled
        mainDisplayOnly = UserDefaults.standard.bool(forKey: "hideOnMainDisplayOnly")
        builtInDisplayOnly = UserDefaults.standard.bool(forKey: "builtInDisplayOnly")
    }
}

struct SettingsView: View {
    @ObservedObject var model = SettingsModel.shared
    @State private var recording = false

    var body: some View {
        Form {
            Section {
                Toggle("Hide icons automatically", isOn: $model.autoHideEnabled)
                HStack {
                    Text("After")
                    TextField("", value: $model.autoHideSeconds, format: .number)
                        .frame(width: 50)
                        .multilineTextAlignment(.trailing)
                    Stepper("", value: $model.autoHideSeconds, in: 1...3600).labelsHidden()
                    Text("seconds")
                }
                .disabled(!model.autoHideEnabled)
                .foregroundStyle(model.autoHideEnabled ? .primary : .secondary)
                Text("IconCloak waits while the pointer is on the menu bar or a menu is open.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Only hide icons on the main display", isOn: $model.mainDisplayOnly)
                Text(model.mainDisplayOnly
                     ? "Menu bar items have the same width on every display, so displays the same size as the main one hide the icons too."
                     : "Hiding is set up for the display your pointer is on.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Toggle("Turn off when the main display is an external one", isOn: $model.builtInDisplayOnly)
                Text("With an external display as the main display (or the lid closed), IconCloak shows all icons and removes its own » and |. To get back to these settings then, open IconCloak again from Applications.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Section {
                HStack {
                    Text("Shortcut to hide and show")
                    Spacer()
                    ShortcutRecorder(shortcut: $model.shortcut, recording: $recording)
                        .fixedSize() // as wide as its title, not the whole row
                    Button("Reset") { model.shortcut = .default }
                        .disabled(model.shortcut == .default)
                }
                if let error = model.shortcutError {
                    Text(error).font(.callout).foregroundStyle(.red)
                }
            }
            Section {
                Toggle("Launch at login", isOn: $model.launchAtLogin)
                if let error = model.launchAtLoginError {
                    Text(error).font(.callout).foregroundStyle(.red)
                }
            }
            Section {
                HStack {
                    Button("Move » to the Far Left") { model.onArrangeItems?() }
                    Button("Open Log") { model.onOpenLog?() }
                }
            }
            Section {
                HStack {
                    Text("IconCloak \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Link("GitHub", destination: URL(string: "https://github.com/LarsAtassi/icon-cloak")!)
                }
                .font(.callout)
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Click to record: shows the shortcut and captures the next key combination.
struct ShortcutRecorder: NSViewRepresentable {
    @Binding var shortcut: Shortcut
    @Binding var recording: Bool

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: "", target: context.coordinator, action: #selector(Coordinator.clicked))
        button.bezelStyle = .rounded
        context.coordinator.button = button
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        button.title = recording ? "Press keys…" : shortcut.description
        context.coordinator.parent = self
    }

    static func dismantleNSView(_ button: NSButton, coordinator: Coordinator) {
        coordinator.stop()
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject {
        var parent: ShortcutRecorder
        weak var button: NSButton?
        private var monitor: Any?
        private var windowObserver: NSObjectProtocol?

        init(_ parent: ShortcutRecorder) { self.parent = parent }

        @objc func clicked() {
            guard monitor == nil else { return stop() }
            parent.recording = true
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                if event.keyCode == UInt16(kVK_Escape) { self.stop(); return nil }
                guard let modifiers = Shortcut.carbonModifiers(from: event.modifierFlags) else {
                    NSSound.beep() // a shortcut without modifiers would swallow the key everywhere
                    return nil
                }
                self.parent.shortcut = Shortcut(keyCode: UInt32(event.keyCode), modifiers: modifiers)
                self.stop()
                return nil
            }
            // Recording ends when the window is closed or left; otherwise the monitor would
            // keep swallowing this app's key presses.
            windowObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: button?.window, queue: .main
            ) { [weak self] _ in self?.stop() }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            if let windowObserver { NotificationCenter.default.removeObserver(windowObserver) }
            windowObserver = nil
            if parent.recording { parent.recording = false }
        }
    }
}

/// The settings window; one instance, reused.
final class SettingsWindow {
    static let shared = SettingsWindow()
    private var window: NSWindow?

    func show() {
        if window == nil {
            let controller = NSHostingController(rootView: SettingsView())
            // Keeps the window as tall as the form, also when a text in it appears or changes.
            controller.sizingOptions = [.preferredContentSize]
            let window = NSWindow(contentViewController: controller)
            window.title = "IconCloak Settings"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.setContentSize(controller.view.fittingSize)
            window.center()
            self.window = window
        }
        SettingsModel.shared.reload()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
