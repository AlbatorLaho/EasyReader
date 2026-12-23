import AppKit
import SwiftUI

/// A pop-up button that can show and check items in submenus. The first item stands for nil.
struct SubmenuPicker: NSViewRepresentable {
    @Binding var selection: String?
    var defaultSelection: String?
    let languages: [String]
    let menu: () -> NSMenu

    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.target = context.coordinator
        button.action = #selector(Coordinator.choose(_:))
        let cell = button.cell as? NSPopUpButtonCell
        cell?.usesItemFromMenu = false
        cell?.altersStateOfSelectedItem = false
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        let coordinator = context.coordinator
        coordinator.selection = $selection
        if coordinator.languages != languages {
            coordinator.languages = languages
            coordinator.checked = []
            let menu = menu()
            // AppKit enables the headings before macOS 14 without this.
            menu.autoenablesItems = false
            for item in menu.items { item.submenu.map(coordinator.handleItems) }
            button.menu = menu
        }
        guard let menu = button.menu, let first = menu.items.first else { return }
        let path = (selection ?? defaultSelection).flatMap { Self.path(to: $0, in: menu) } ?? [first]
        for item in coordinator.checked { item.state = .off }
        for item in path { item.state = .on }
        coordinator.checked = path
        button.select(path[0])
        (button.cell as? NSPopUpButtonCell)?.menuItem = NSMenuItem(title: path[path.count - 1].title, action: nil, keyEquivalent: "")
    }

    private static func path(to value: String, in menu: NSMenu) -> [NSMenuItem]? {
        for item in menu.items {
            if item.representedObject as? String == value { return [item] }
            if let path = item.submenu.flatMap({ path(to: value, in: $0) }) { return [item] + path }
        }
        return nil
    }

    @MainActor final class Coordinator: NSObject {
        var selection: Binding<String?>
        var languages: [String]?
        var checked: [NSMenuItem] = []

        init(selection: Binding<String?>) {
            self.selection = selection
        }

        func handleItems(of submenu: NSMenu) {
            submenu.autoenablesItems = false
            for item in submenu.items {
                if let submenu = item.submenu {
                    handleItems(of: submenu)
                } else if item.representedObject != nil {
                    item.target = self
                    item.action = #selector(chooseInSubmenu(_:))
                }
            }
        }

        @objc func choose(_ sender: NSPopUpButton) {
            selection.wrappedValue = sender.selectedItem?.representedObject as? String
        }

        @objc func chooseInSubmenu(_ item: NSMenuItem) {
            selection.wrappedValue = item.representedObject as? String
        }
    }
}
