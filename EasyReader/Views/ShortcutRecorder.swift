import AppKit
import Carbon.HIToolbox
import KeyboardShortcuts
import SwiftUI

/// A global shortcut recorder that records only when clicked, never on getting focus.
struct ShortcutRecorder: View {
    private let title: String
    private var info: (summary: String, paragraphs: [String])?
    @StateObject private var recording: ShortcutRecording

    init(_ title: String, name: KeyboardShortcuts.Name) {
        self.title = title
        _recording = StateObject(wrappedValue: ShortcutRecording(name: name))
    }

    /// Puts the ⓘ inside the row: `View.info` around it breaks the form's label column.
    func info(_ summary: String, _ paragraphs: String...) -> Self {
        var recorder = self
        recorder.info = (summary, paragraphs)
        return recorder
    }

    var body: some View {
        let outline = recording.isRecording ? Color.accentColor : .secondary
        let clearable = recording.shortcut != nil
        let clearWidth: CGFloat = 24
        HStack(spacing: 4) {
            // One button so the focus ring wraps it all; the × is click-only, Delete clears from the keyboard.
            Button {
                recording.toggle()
            } label: {
                HStack(spacing: 0) {
                    Text(recording.displayedTitle)
                        .foregroundColor(recording.isRecording && recording.heldModifiers.isEmpty ? .secondary : .primary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if clearable {
                        Rectangle().fill(outline).frame(width: 1)
                        Color.clear.frame(width: clearWidth)
                    }
                }
                .frame(width: 130, height: 22)
                .background(recording.isRecording ? Color.accentColor.opacity(0.15) : .clear)
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(outline))
                .contentShape(Rectangle())
            }
            .accessibilityLabel(Text("\(title) \(recording.displayedTitle)"))
            .onDeleteCommand { if clearable { recording.clear() } }
            .overlay(
                Button {
                    recording.clear()
                } label: {
                    Image(systemName: "xmark")
                        .foregroundColor(.secondary)
                        .frame(width: clearWidth)
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .focusable(false)
                .accessibilityLabel(Text("Clear"))
                .opacity(clearable ? 1 : 0)
                .disabled(!clearable),
                alignment: .trailing
            )
            .buttonStyle(.plain)
            .font(.callout)
            if let info {
                InfoButton(info.summary) { InfoText(paragraphs: info.paragraphs) }
            }
        }
        .formLabel(Text(title))
        .onDisappear { recording.stop() }
    }
}

@MainActor
final class ShortcutRecording: NSObject, ObservableObject {
    private(set) static weak var current: ShortcutRecording?

    let name: KeyboardShortcuts.Name
    @Published private(set) var shortcut: KeyboardShortcuts.Shortcut?
    @Published private(set) var isRecording = false
    @Published private(set) var heldModifiers: NSEvent.ModifierFlags = []
    private var monitor: Any?
    private var pausedNames: Set<KeyboardShortcuts.Name> = []
    private var isShowingAlert = false
    // The click that stopped recording, so its mouse-up on the field doesn't start it again.
    private var stoppingClick: Int?

    init(name: KeyboardShortcuts.Name) {
        self.name = name
        shortcut = KeyboardShortcuts.getShortcut(for: name)
        super.init()
        NotificationCenter.default.addObserver(
            self, selector: #selector(shortcutDidChange), name: Notification.Name("KeyboardShortcuts_shortcutByNameDidChange"), object: nil)
    }

    var displayedTitle: String {
        if isRecording { return heldModifiers.isEmpty ? "Type Shortcut" : heldModifiers.ks_symbolicRepresentation }
        return shortcut.map { "\($0)" } ?? "Record Shortcut"
    }

    @objc private func shortcutDidChange() { shortcut = KeyboardShortcuts.getShortcut(for: name) }

    @objc private func windowDidResignKey() {
        if !isShowingAlert { stop() }
    }

    func toggle(after event: NSEvent? = NSApp.currentEvent) {
        if let event, event.type == .leftMouseUp, event.eventNumber == stoppingClick {
            stoppingClick = nil
            return
        }
        isRecording ? stop() : start()
    }

    func clear() {
        stop()
        KeyboardShortcuts.setShortcut(nil, for: name)
    }

    func start(in window: NSWindow? = NSApp.keyWindow) {
        guard !isRecording else { return }
        Self.current?.stop()
        Self.current = self
        isRecording = true
        stoppingClick = nil
        heldModifiers = NSEvent.modifierFlags.intersection(Self.shownModifiers)
        // Hotkeys would take the keys before the monitor.
        pausedNames = Set(KeyboardShortcuts.Name.all + [name])
        KeyboardShortcuts.disable(Array(pausedNames))
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) ?? true } ? event : nil
        }
        NotificationCenter.default.addObserver(self, selector: #selector(windowDidResignKey), name: NSWindow.didResignKeyNotification, object: window)
    }

    func stop() {
        guard isRecording else { return }
        isRecording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        KeyboardShortcuts.enable(Array(pausedNames))
        pausedNames = []
        if Self.current === self { Self.current = nil }
    }

    /// Returns true to pass the event on.
    func handle(_ event: NSEvent) -> Bool {
        guard isRecording, !isShowingAlert else { return true }
        switch event.type {
            case .leftMouseDown, .rightMouseDown:
                stop()
                stoppingClick = event.eventNumber
                return true
            case .flagsChanged:
                heldModifiers = event.modifierFlags.intersection(Self.shownModifiers)
                return false
            case .keyDown:
                return keyDown(event)
            default:
                return true
        }
    }

    private func keyDown(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(Self.shownModifiers)
        if modifiers.isSubset(of: .shift), event.specialKey == .tab || event.specialKey == .backTab {
            stop()
            return true
        }
        if modifiers.isEmpty {
            switch event.specialKey {
                case .delete?, .deleteForward?, .backspace?:
                    clear()
                    return false
                default:
                    if event.keyCode == kVK_Escape {
                        stop()
                        return false
                    }
            }
        }
        // Shift alone doesn't make a global shortcut work.
        guard !modifiers.subtracting(.shift).isEmpty || Self.isFunctionKey(event), let shortcut = KeyboardShortcuts.Shortcut(event: event) else {
            NSSound.beep()
            return false
        }
        if shortcut != KeyboardShortcuts.getShortcut(for: name), let conflict = Self.conflict(for: shortcut), !allows(shortcut, despite: conflict) {
            return false
        }
        KeyboardShortcuts.setShortcut(shortcut, for: name)
        stop()
        return false
    }

    private func allows(_ shortcut: KeyboardShortcuts.Shortcut, despite conflict: Conflict) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        switch conflict {
            case .menuItem(let item):
                alert.messageText = "\(shortcut) is used by the menu item “\(item)”."
                alert.informativeText = "Choose another shortcut."
            case .system:
                alert.messageText = "\(shortcut) is a system-wide shortcut."
                let settings = if #available(macOS 13.0, *) { "System Settings" } else { "System Preferences" }
                alert.informativeText = "Most system-wide shortcuts can be changed in \(settings) → Keyboard → Keyboard Shortcuts."
                alert.addButton(withTitle: "OK")
                alert.addButton(withTitle: "Use Anyway")
        }
        isShowingAlert = true
        defer { isShowingAlert = false }
        return alert.runModal() == .alertSecondButtonReturn
    }

    private static let shownModifiers: NSEvent.ModifierFlags = [.control, .option, .shift, .command]

    private static func isFunctionKey(_ event: NSEvent) -> Bool {
        guard let key = event.specialKey else { return false }
        return (NSEvent.SpecialKey.f1.rawValue...NSEvent.SpecialKey.f35.rawValue).contains(key.rawValue)
    }

    enum Conflict: Equatable {
        case menuItem(String)
        case system
    }

    static func conflict(for shortcut: KeyboardShortcuts.Shortcut, in menu: NSMenu? = NSApp.mainMenu) -> Conflict? {
        if let title = menu.flatMap({ menuItemTitle(for: shortcut, in: $0) }) { return .menuItem(title) }
        return shortcut.isTakenBySystem ? .system : nil
    }

    private static func menuItemTitle(for shortcut: KeyboardShortcuts.Shortcut, in menu: NSMenu) -> String? {
        for item in menu.items {
            if !item.keyEquivalent.isEmpty, matches(item, shortcut) { return item.title }
            if let submenu = item.submenu, let title = menuItemTitle(for: shortcut, in: submenu) { return title }
        }
        return nil
    }

    /// Compared via `setShortcut`, the way the package sets menu items.
    private static func matches(_ item: NSMenuItem, _ shortcut: KeyboardShortcuts.Shortcut) -> Bool {
        let probe = NSMenuItem()
        probe.setShortcut(shortcut)
        func normalized(_ item: NSMenuItem) -> (String, NSEvent.ModifierFlags) {
            let key = item.keyEquivalent
            var modifiers = item.keyEquivalentModifierMask.intersection(shownModifiers)
            if key.lowercased() != key { modifiers.insert(.shift) }
            return (key.lowercased(), modifiers)
        }
        return normalized(item) == normalized(probe)
    }
}
