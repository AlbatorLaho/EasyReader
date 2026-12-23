import AVFoundation
import AppKit
import Defaults
import SwiftUI
import Testing

@testable import EasyReader

extension IntegrationTests {
    @MainActor
    struct SettingsSpeechViewTests {
        private func show(_ voices: [VoiceSettings]) async -> NSWindow {
            Defaults[.voices] = voices
            let window = makeTestWindow(NSHostingView(rootView: SettingsSpeechView()), frame: NSRect(x: 100, y: 100, width: 800, height: 500))
            await settle(0.3)
            return window
        }

        @Test func checksVoiceInSubmenu() async throws {
            let spanish = try #require(AVSpeechSynthesisVoice(language: "es-ES"))
            let english = try #require(AVSpeechSynthesisVoice(language: "en-US"))
            let window = await show([VoiceSettings(language: "en", voice: spanish.identifier)])
            let button = try #require(firstSubview(NSPopUpButton.self, in: window.contentView))
            let order = button.itemTitles
            let others = try #require(button.menu?.items.last)
            let language = try #require(others.submenu?.items.first { $0.state == .on })
            #expect(others.state == .on)
            #expect(language.title == Language.name(of: "es"))
            #expect(language.submenu?.items.filter { $0.state == .on }.map { $0.representedObject as? String } == [spanish.identifier])
            #expect((button.cell as? NSPopUpButtonCell)?.menuItem?.title.hasPrefix(spanish.name) == true)

            Defaults[.voices][0].voice = english.identifier
            await settle(0.3)
            #expect(others.state == .off)
            #expect(language.state == .off)
            #expect(button.menu?.items.filter { $0.state == .on }.map { $0.representedObject as? String } == [english.identifier])
            #expect(button.itemTitles == order)
        }

        @Test func selectsSeveralLanguages() async throws {
            let window = await show(["en", "fr", "es"].map { VoiceSettings(language: $0) })
            let tableView = try #require(firstSubview(NSTableView.self, in: window.contentView))
            #expect(tableView.allowsMultipleSelection)
            tableView.selectRowIndexes([1, 2], byExtendingSelection: false)
            await settle()
            #expect(tableView.selectedRowIndexes == [1, 2])
            #expect(firstSubview(NSSlider.self, in: window.contentView) == nil, "no single language's settings")
        }
    }
}
