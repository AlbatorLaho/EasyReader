import SwiftUI
import AppKit
import AVFoundation

// A SwiftUI `Picker` with this many items renders slowly (~0.6 s).
struct VoicePicker: View {
    @Binding var selection: String?
    let language: String

    var body: some View {
        let voice = Binding(get: { selection.flatMap(AVSpeechSynthesisVoice.installed(identifier:))?.identifier }, set: { selection = $0 })
        let isSystem = language == Language.system
        SubmenuPicker(selection: voice, defaultSelection: isSystem ? nil : Language.defaultVoice(for: language)?.identifier, languages: [language], menu: menu)
    }

    private func menu() -> NSMenu {
        let menu = NSMenu()
        if language == Language.system {
            let voice = AVSpeechSynthesisVoice.system(for: language).map { " (\($0.name), \($0.language))" } ?? ""
            menu.addItem(withTitle: "System Voice" + voice, action: nil, keyEquivalent: "")
        }
        let voices = Dictionary(grouping: AVSpeechSynthesisVoice.speechVoices()) { $0.languageCode == language }
        add(voices[true] ?? [], to: menu)
        let others = NSMenu()
        let byLanguage = Dictionary(grouping: voices[false] ?? []) { $0.languageCode ?? $0.language }
        for code in Language.sortedByName(Set(byLanguage.keys)) {
            let item = NSMenuItem(title: Language.name(of: code), action: nil, keyEquivalent: "")
            let submenu = NSMenu()
            add(byLanguage[code] ?? [], to: submenu)
            item.submenu = submenu
            others.addItem(item)
        }
        menu.addItem(.separator())
        let item = NSMenuItem(title: "Other Languages", action: nil, keyEquivalent: "")
        item.submenu = others
        menu.addItem(item)
        return menu
    }

    private func add(_ voices: [AVSpeechSynthesisVoice], to menu: NSMenu) {
        let defaults = Set(Set(voices.compactMap(\.languageCode)).compactMap { Language.defaultVoice(for: $0)?.identifier })
        for (heading, voices) in Self.languages(of: voices) {
            if menu.numberOfItems > 0 { menu.addItem(.separator()) }
            addSection(voices, under: heading, defaults: defaults, to: menu)
        }
    }

    private func addSection(_ voices: [AVSpeechSynthesisVoice], under heading: String, defaults: Set<String>, to menu: NSMenu) {
        guard !voices.isEmpty else { return }
        if #available(macOS 14.0, *) {
            menu.addItem(.sectionHeader(title: heading))
        } else {
            let header = NSMenuItem(title: heading, action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
        }
        for voice in voices {
            let item = NSMenuItem(title: voice.name + (defaults.contains(voice.identifier) ? " (default)" : ""), action: nil, keyEquivalent: "")
            item.representedObject = voice.identifier
            menu.addItem(item)
        }
    }

    nonisolated static func languages(
        of voices: [AVSpeechSynthesisVoice], locale: Locale = .current
    ) -> [(language: String, voices: [AVSpeechSynthesisVoice])] {
        let groups = Dictionary(grouping: voices, by: \.language).map { code, voices in
            (language: locale.localizedString(forIdentifier: code) ?? code, voices: voices.sorted { $0.name < $1.name })
        }
        return groups.sorted { $0.language.localizedStandardCompare($1.language) == .orderedAscending }
    }
}
