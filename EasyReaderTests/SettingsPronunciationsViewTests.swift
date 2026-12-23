import AppKit
import Defaults
import SwiftUI
import Testing

@testable import EasyReader

extension IntegrationTests {
    @MainActor
    struct SettingsPronunciationsViewTests {
        private let window: NSWindow
        private let tableView: NSTableView
        private let rules = [
            Pronunciation(search: "GUI", replace: "gooey"),
            Pronunciation(search: "(", replace: "x", isRegex: true),
            Pronunciation(search: "tomato", replace: "təˈmɑːtəʊ", isPhonetic: true),
        ]

        init() async throws {
            Defaults[.pronunciations] = rules
            window = makeTestWindow(NSHostingView(rootView: SettingsPronunciationsView()), frame: NSRect(x: 100, y: 100, width: 800, height: 500))
            await settle(0.3)
            tableView = try #require(firstSubview(NSTableView.self, in: window.contentView))
        }

        private var tableFrame: NSRect {
            tableView.enclosingScrollView.map { $0.convert($0.bounds, to: nil) } ?? .zero
        }

        private func isEditing(_ rule: Pronunciation) -> Bool {
            [rule.search, rule.replace].allSatisfy { text in
                firstSubview(NSTextField.self, in: window.contentView) { $0.isEditable && $0.stringValue == text } != nil
            }
        }

        @Test func selectingShowsDetailsAndKeepsLayout() async throws {
            let unselected = tableFrame
            #expect(unselected.height > 100)
            for row in [0, 1, 2, 0] {
                tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                await settle()
                #expect(tableFrame == unselected, "row \(row) (\(rules[row].search))")
                #expect(isEditing(rules[row]), "row \(row)")
            }
            tableView.deselectAll(nil)
            await settle()
            #expect(tableFrame == unselected)
            #expect(!rules.contains(where: isEditing))
        }

        @Test func scrollBarTakesNoFocus() async throws {
            Defaults[.pronunciations] = (0..<20).map { Pronunciation(search: "word\($0)", replace: "x") }
            await settle(0.3)
            let scroller = try #require(tableView.enclosingScrollView?.verticalScroller)
            #expect(!scroller.canBecomeKeyView)
        }
    }
}
