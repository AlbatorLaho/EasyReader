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

        @Test func languageMenuListsEnabledLanguagesFirst() async throws {
            Defaults[.voices] = ["fr", "es", "en"].map { VoiceSettings(language: $0) } + [VoiceSettings(language: "de", enabled: false)]
            Defaults[.pronunciations][0].language = "de"
            tableView.selectRowIndexes([0], byExtendingSelection: false)
            await settle(0.3)
            let button = try #require(
                firstSubview(NSPopUpButton.self, in: window.contentView) { $0.menu?.items.first?.title == "All Languages" })
            let enabled = Language.sortedByName(["fr", "es", "en"]).map { Language.name(of: $0) + ($0 == "fr" ? " (default)" : "") }
            let expected = ["All Languages"] + enabled + ["Other Languages"]
            let titles = button.itemTitles.filter { !$0.isEmpty }
            #expect(titles == expected)
            let others = try #require(button.menu?.items.last)
            #expect(others.state == .on)
            #expect(others.submenu?.items.filter { $0.state == .on }.map(\.title) == [Language.name(of: "de")])
            #expect(others.submenu?.items.contains { $0.representedObject as? String == "fr" } == false)
            #expect(button.title == Language.name(of: "de"))

            let other = try #require(others.submenu?.items.first { $0.representedObject as? String == "it" })
            others.submenu?.performActionForItem(at: others.submenu?.index(of: other) ?? 0)
            await settle(0.3)
            #expect(Defaults[.pronunciations][0].language == "it")
            #expect(button.title == Language.name(of: "it"))
            button.selectItem(at: 0)
            button.sendAction(button.action, to: button.target)
            await settle(0.3)
            #expect(Defaults[.pronunciations][0].language == nil)
            #expect(button.title == "All Languages")
        }

        @Test func scrollBarTakesNoFocus() async throws {
            Defaults[.pronunciations] = (0..<20).map { Pronunciation(search: "word\($0)", replace: "x") }
            await settle(0.3)
            let scroller = try #require(tableView.enclosingScrollView?.verticalScroller)
            #expect(!scroller.canBecomeKeyView)
        }
    }
}
