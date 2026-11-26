import AppKit
import Carbon.HIToolbox
import KeyboardShortcuts
import Testing

@testable import EasyReader

extension IntegrationTests {
    /// The package stores in `UserDefaults.standard`: these use a name of their own.
    @MainActor
    struct ShortcutRecorderTests {
        private let name = KeyboardShortcuts.Name("EasyReaderTestsRecorder")
        private let shortcut = KeyboardShortcuts.Shortcut(.k, modifiers: [.control, .option, .shift, .command])
        private let window = makeTestWindow()

        init() {
            let name = name
            KeyboardShortcuts.setShortcut(nil, for: name)
            Teardown.add { KeyboardShortcuts.setShortcut(nil, for: name) }
        }

        private func makeRecording() -> ShortcutRecording {
            let recording = ShortcutRecording(name: name)
            Teardown.add { recording.stop() }
            return recording
        }

        private func key(_ code: Int, _ modifiers: NSEvent.ModifierFlags = [], characters: String = "k") -> NSEvent {
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: UInt16(code))!
        }

        private func mouse(_ type: NSEvent.EventType, click: Int) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: click,
                clickCount: 1, pressure: 1)!
        }

        @Test func clickRecordsTypedShortcut() {
            let recording = makeRecording()
            #expect(recording.displayedTitle == "Record Shortcut")
            recording.toggle(after: mouse(.leftMouseUp, click: 1))
            #expect(recording.isRecording)
            #expect(recording.displayedTitle == "Type Shortcut")
            #expect(!recording.handle(key(kVK_ANSI_K, [.control, .option, .shift, .command])))
            #expect(KeyboardShortcuts.getShortcut(for: name) == shortcut)
            #expect(recording.shortcut == shortcut)
            #expect(!recording.isRecording)
            #expect(recording.displayedTitle == "\(shortcut)")
        }

        @Test func clickOnFieldWhileRecordingStops() {
            let recording = makeRecording()
            recording.start(in: window)
            #expect(recording.handle(mouse(.leftMouseDown, click: 2)))
            recording.toggle(after: mouse(.leftMouseUp, click: 2))
            #expect(!recording.isRecording)
        }

        @Test func clickElsewhereStops() {
            let recording = makeRecording()
            recording.start(in: window)
            #expect(recording.handle(mouse(.leftMouseDown, click: 3)))
            #expect(!recording.isRecording)
        }

        @Test func escapeCancels() {
            KeyboardShortcuts.setShortcut(shortcut, for: name)
            let recording = makeRecording()
            recording.start(in: window)
            #expect(!recording.handle(key(kVK_Escape, characters: "\u{1B}")))
            #expect(!recording.isRecording)
            #expect(KeyboardShortcuts.getShortcut(for: name) == shortcut)
        }

        @Test func deleteClears() {
            KeyboardShortcuts.setShortcut(shortcut, for: name)
            let recording = makeRecording()
            recording.start(in: window)
            #expect(!recording.handle(key(kVK_Delete, characters: "\u{7F}")))
            #expect(!recording.isRecording)
            #expect(KeyboardShortcuts.getShortcut(for: name) == nil)
            #expect(recording.displayedTitle == "Record Shortcut")
        }

        @Test func clearClears() {
            KeyboardShortcuts.setShortcut(shortcut, for: name)
            let recording = makeRecording()
            recording.clear()
            #expect(KeyboardShortcuts.getShortcut(for: name) == nil)
            #expect(recording.shortcut == nil)
        }

        /// Shift alone doesn't count.
        @Test(arguments: [[], [.shift]] as [NSEvent.ModifierFlags])
        func keyWithoutModifierKeepsRecording(modifiers: NSEvent.ModifierFlags) {
            let recording = makeRecording()
            recording.start(in: window)
            #expect(!recording.handle(key(kVK_ANSI_K, modifiers)))
            #expect(recording.isRecording)
            #expect(KeyboardShortcuts.getShortcut(for: name) == nil)
        }

        @Test func functionKeyAloneIsTaken() {
            let recording = makeRecording()
            recording.start(in: window)
            let f19 = String(UnicodeScalar(UInt16(NSF19FunctionKey))!)
            #expect(!recording.handle(key(kVK_F19, characters: f19)))
            #expect(KeyboardShortcuts.getShortcut(for: name) == KeyboardShortcuts.Shortcut(.f19))
        }

        @Test func tabStopsAndPassesOn() {
            let recording = makeRecording()
            recording.start(in: window)
            #expect(recording.handle(key(kVK_Tab, characters: "\t")))
            #expect(!recording.isRecording)
        }

        @Test func windowResigningKeyStops() {
            let recording = makeRecording()
            recording.start(in: window)
            NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
            #expect(!recording.isRecording)
        }

        @Test func onlyOneRecords() {
            let first = makeRecording()
            let second = makeRecording()
            first.start(in: window)
            second.start(in: window)
            #expect(!first.isRecording)
            #expect(second.isRecording)
        }

        @Test func globalShortcutIsOffWhileRecording() {
            let name = name
            KeyboardShortcuts.onKeyDown(for: name) {}
            Teardown.add { KeyboardShortcuts.removeHandler(for: name) }
            KeyboardShortcuts.setShortcut(shortcut, for: name)
            #expect(KeyboardShortcuts.isEnabled(for: name))
            let recording = makeRecording()
            recording.start(in: window)
            #expect(!KeyboardShortcuts.isEnabled(for: name))
            recording.stop()
            #expect(KeyboardShortcuts.isEnabled(for: name))
        }

        @Test func showsChangesMadeElsewhere() {
            let recording = makeRecording()
            KeyboardShortcuts.setShortcut(shortcut, for: name)
            #expect(recording.displayedTitle == "\(shortcut)")
        }

        @Test func menuItemConflicts() {
            let menu = NSMenu()
            let submenu = NSMenu()
            submenu.addItem(NSMenuItem(title: "Plain", action: nil, keyEquivalent: "j"))
            submenu.addItem(NSMenuItem(title: "Shifted", action: nil, keyEquivalent: "K"))
            let parent = NSMenuItem(title: "File", action: nil, keyEquivalent: "")
            parent.submenu = submenu
            menu.addItem(parent)
            #expect(ShortcutRecording.conflict(for: .init(.j, modifiers: .command), in: menu) == .menuItem("Plain"))
            #expect(ShortcutRecording.conflict(for: .init(.k, modifiers: [.command, .shift]), in: menu) == .menuItem("Shifted"))
            #expect(ShortcutRecording.conflict(for: .init(.k, modifiers: .command), in: menu) == nil)
            #expect(ShortcutRecording.conflict(for: .init(.j, modifiers: [.command, .option]), in: menu) == nil)
        }

        /// macOS 12 focuses the first key view when Settings opens.
        @Test func settingsRecordersWaitForClick() async throws {
            Teardown.add { SettingsOpener.window?.close() }
            SettingsOpener.open()
            try await waitUntil(timeout: 5, "Settings window") { SettingsOpener.window?.isVisible == true }
            let settings = try #require(SettingsOpener.window)
            try await waitUntil(timeout: 2, "key") { settings.isKeyWindow }
            await settle(0.2)
            #expect(ShortcutRecording.current == nil)
        }
    }
}
