import AppKit
import Defaults

/// The Fonts window, changing the Reader window's font settings while open.
@MainActor
final class ReaderFontPanel: NSObject, NSFontChanging {
    private static let shared = ReaderFontPanel()

    static func show() {
        let manager = NSFontManager.shared
        let panel = NSFontPanel.shared
        // Else a reader window's text view would change its text's font instead.
        manager.target = shared
        NotificationCenter.default.removeObserver(shared)
        NotificationCenter.default.addObserver(shared, selector: #selector(panelWillClose), name: NSWindow.willCloseNotification, object: panel)
        manager.setSelectedFont(ReaderFont.current.font, isMultiple: false)
        panel.makeKeyAndOrderFront(nil)
    }

    func changeFont(_ sender: NSFontManager?) {
        guard let sender else { return }
        ReaderFont.choose(sender.convert(ReaderFont.current.font))
    }

    func validModesForFontPanel(_ fontPanel: NSFontPanel) -> NSFontPanel.ModeMask { [.collection, .face, .size] }

    @objc private func panelWillClose() {
        NSFontManager.shared.target = nil
    }
}
