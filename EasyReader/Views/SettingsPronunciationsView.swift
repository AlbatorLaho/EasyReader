import AVFoundation
import Defaults
import SwiftUI
import UniformTypeIdentifiers

struct SettingsPronunciationsView: View {
    @Default(.pronunciations) private var pronunciations
    @Default(.voices) private var storedVoices
    @State private var selection: Set<Pronunciation.ID> = []
    @State private var previewText = "In room 204 we use LaTeX v2.09 for pages 3–5."
    @State private var importResult: ImportResult?
    @State private var picker: PronunciationPicker.Request?

    @MainActor private static let previewSynthesizer = AVSpeechSynthesizer()

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            GroupBox {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 0) {
                        List(selection: $selection) {
                            ForEach(pronunciations) { rule in
                                RuleRow(rule: rule)
                            }
                            .onMove { pronunciations.move(fromOffsets: $0, toOffset: $1) }
                        }
                        .settingsListStyle()
                        .frame(width: 220)
                        Divider()
                        detail
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(minHeight: 230)
                    .border(Color(.separatorColor))

                    HStack(spacing: 4) {
                        Button(action: add) { Image(systemName: "plus").frame(width: 14) }
                            .help("Add a pronunciation")
                        Button(action: confirmDeletion) { Image(systemName: "minus").frame(width: 14) }
                            .disabled(selection.isEmpty)
                            .help("Delete the selected pronunciations")
                        Spacer()
                        Menu("Import") {
                            Button("Examples…", action: importExamples)
                            if #available(macOS 15.0, *) {
                                Button("From System Settings…", action: importFromSpokenContent)
                            }
                            Button("From VoiceOver…", action: importFromVoiceOver)
                            Button("From File…", action: importFromFile)
                        }
                        .fixedSize()
                        Button("Export…", action: export)
                            .disabled(pronunciations.isEmpty)
                    }
                    .alert(item: $importResult) { result in
                        if result.offersSpokenContent {
                            Alert(
                                title: Text(result.title), message: result.message.map(Text.init),
                                primaryButton: .default(Text("Open System Settings"), action: openSpokenContentSettings),
                                secondaryButton: .cancel())
                        } else {
                            Alert(title: Text(result.title), message: result.message.map(Text.init))
                        }
                    }
                    .sheet(item: $picker) { PronunciationPicker($0) }
                    .padding(.top, 6)
                }
            } label: {
                Label("Pronunciations", systemImage: "character.bubble")
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        TextField("Sample text", text: $previewText)
                        PlayButton(help: "Speak the preview with the current voice settings", action: speakPreview)
                    }
                    let preview = previewSpoken.text
                    Text(preview.isEmpty ? " " : preview)
                        .foregroundColor(.secondary)
                }
            } label: {
                Label(previewTitle, systemImage: "text.bubble")
            }

            SettingsFooter {
                ResetDefaultsButton(
                    "Delete All Pronunciations…",
                    confirmation: .init(
                        title: "Delete all pronunciations?",
                        message:
                            "\(pronunciations.count == 1 ? "The pronunciation is" : "All \(pronunciations.count) pronunciations are") deleted. This can't be undone.",
                        button: "Delete All Pronunciations",
                        action: {
                            selection = []
                            Defaults.reset(.pronunciations)
                        }),
                    isEnabled: !pronunciations.isEmpty)
            }
        }
    }

    @ViewBuilder private var detail: some View {
        if let rule = binding(for: selectedID) {
            RuleDetail(
                rule: rule, voiceLanguages: voices.map(\.language),
                speak: { Self.speak($0, language: rule.wrappedValue.language) }
            )
            .id(rule.wrappedValue.id)
        } else {
            Text(selection.count > 1 ? "\(selection.count) pronunciations selected" : "Select a pronunciation, or click + to add one.")
                .foregroundColor(.secondary)
        }
    }

    /// The one selected rule; nil while several are.
    private var selectedID: Pronunciation.ID? { selection.count == 1 ? selection.first : nil }

    private var voices: [VoiceSettings] { VoiceSettings.all(stored: storedVoices).filter(\.enabled) }

    private var previewLanguage: String {
        VoiceSettings.reading(voices.count > 1 ? Language.detect(in: previewText) : nil, in: voices).language
    }

    private var previewRules: [Pronunciation] {
        let domain = binding(for: selectedID)?.wrappedValue.appDomain
        let language = previewLanguage
        return pronunciations.filter { $0.enabled && $0.applies(in: domain, language: language) }
    }

    private var previewSpoken: SpokenText {
        SpokenText(previewText, applying: previewRules)
    }

    private var previewTitle: String {
        guard let domain = binding(for: selectedID)?.wrappedValue.appDomain else { return "Preview" }
        return "Preview in \(AppPicker.name(of: domain))"
    }

    private func binding(for id: Pronunciation.ID?) -> Binding<Pronunciation>? {
        guard let id, let current = pronunciations.first(where: { $0.id == id }) else { return nil }
        return Binding(
            get: { pronunciations.first { $0.id == id } ?? current },
            set: { newValue in
                guard let index = pronunciations.firstIndex(where: { $0.id == id }) else { return }
                pronunciations[index] = newValue
            }
        )
    }

    private func add() {
        let rule = Pronunciation(search: "", replace: "")
        pronunciations.append(rule)
        selection = [rule.id]
    }

    private func confirmDeletion() {
        let ids = selection
        let rules = pronunciations.filter { ids.contains($0.id) }
        guard rules.contains(where: { !$0.search.isEmpty || !$0.replace.isEmpty }) else { return delete(ids) }
        ResetDefaultsButton.Confirmation(
            title: rules.count == 1 ? "Delete “\(rules[0].search.truncated(to: 40))”?" : "Delete \(rules.count) pronunciations?",
            message: "This can't be undone.", button: "Delete", action: { delete(ids) }
        ).ask()
    }

    private func delete(_ ids: Set<Pronunciation.ID>) {
        guard let index = pronunciations.firstIndex(where: { ids.contains($0.id) }) else { return }
        let rest = pronunciations.filter { !ids.contains($0.id) }
        pronunciations = rest
        // Later: the list clears the selection as its last row goes.
        DispatchQueue.main.async { selection = rest.isEmpty ? [] : [rest[min(index, rest.count - 1)].id] }
    }

    private func importExamples() {
        let examples = PronunciationExample.all
        var notes: [Pronunciation.ID: String] = [:]
        for example in examples { notes[example.rule.id] = example.name }
        let alternatives = Set(examples.filter(\.isAlternative).map(\.rule.id))
        offerImport(of: examples.map(\.rule), from: "Examples", notes: notes, unchecked: alternatives)
    }

    private func importFromSpokenContent() {
        guard let imported = Pronunciation.spokenContentPronunciations() else {
            importResult = ImportResult(
                title: "Couldn't Import Pronunciations",
                message: "This version of macOS may save its pronunciations differently.")
            return
        }
        guard !imported.isEmpty else {
            importResult = ImportResult(
                title: "No Pronunciations",
                message: "Pronunciations you add in System Settings → Accessibility can be imported here.",
                offersSpokenContent: true)
            return
        }
        offerImport(of: imported, from: "System Settings")
    }

    private func openSpokenContentSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?SpokenContent")!)
    }

    private func importFromVoiceOver() {
        guard let rules = Pronunciation.voiceOverPronunciations() else {
            importResult = ImportResult(title: "Couldn't Import Pronunciations", message: "VoiceOver's preferences weren't found.")
            return
        }
        offerImport(of: rules, from: "VoiceOver")
    }

    private func importFromFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            offerImport(of: try Pronunciation.imported(from: Data(contentsOf: url)), from: url.lastPathComponent)
        } catch {
            importResult = ImportResult(title: "Couldn't Import Pronunciations", message: "“\(url.lastPathComponent)” isn't a pronunciations file.")
        }
    }

    private func offerImport(
        of rules: [Pronunciation], from source: String, notes: [Pronunciation.ID: String] = [:],
        unchecked: Set<Pronunciation.ID> = []
    ) {
        guard !rules.isEmpty else {
            importResult = ImportResult(title: "No Pronunciations", message: "\(source) has no pronunciations.")
            return
        }
        let listed = Set(rules.filter { rule in pronunciations.contains { $0.matchesRule(of: rule) } }.map(\.id))
        picker = .init(
            title: source == "Examples" ? "Import Examples" : "Import from \(source)", action: "Import", rules: rules,
            notes: notes, listed: listed, unchecked: unchecked,
            perform: add)
    }

    private func add(_ rules: [Pronunciation]) {
        pronunciations.append(contentsOf: rules)
        selection = Set(rules.map(\.id))
    }

    private func export() {
        picker = .init(
            title: "Export Pronunciations", action: "Export…", rules: pronunciations,
            perform: { rules in DispatchQueue.main.async { save(rules) } })
    }

    private func save(_ rules: [Pronunciation]) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Pronunciations.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Pronunciation.exportData(rules).write(to: url, options: .atomic)
        } catch {
            importResult = ImportResult(title: "Couldn't Export Pronunciations", message: error.localizedDescription)
        }
    }

    private func speakPreview() {
        Self.speak(previewSpoken, language: previewLanguage)
    }

    private static func speak(_ spoken: SpokenText, language: String?) {
        previewSynthesizer.stopSpeaking(at: .immediate)
        previewSynthesizer.speak(AVSpeechUtterance(spoken, settings: .reading(language)))
    }

    private struct ImportResult: Identifiable {
        let id = UUID()
        let title: String
        let message: String?
        var offersSpokenContent = false
    }
}

extension String {
    fileprivate func truncated(to length: Int) -> String { count > length ? prefix(length) + "…" : self }
}

private struct PlayButton: View {
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { Image(systemName: "play.fill") }
            .help(help)
    }
}

private struct RuleRow: View {
    let rule: Pronunciation

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            if rule.search.isEmpty {
                Text("New Pronunciation").italic()
            } else {
                Text(verbatim: rule.search)
            }
            Text(verbatim: rule.summary).font(.caption).foregroundColor(.secondary)
        }
        .lineLimit(1)
        .opacity(rule.enabled ? 1 : 0.4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsRow()
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(rule.enabled ? "" : "Disabled"))
    }
}

extension Pronunciation {
    @MainActor var summary: String {
        let spoken = replace.isEmpty ? (isPhonetic ? "(no IPA)" : "(skipped)") : replace
        return [spoken, language.map(Language.name(of:)), appDomain.map(AppPicker.name(of:))]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

private struct RuleDetail: View {
    @Binding var rule: Pronunciation
    let voiceLanguages: [String]
    let speak: (SpokenText) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            row("") { Toggle("Enabled", isOn: $rule.enabled) }
            row("Text:") {
                HStack {
                    TextField("Text", text: $rule.search)
                    playButton("Speak this text as it sounds without the pronunciation", applying: [])
                }
            }
            row("Speak As:") {
                HStack {
                    TextField(rule.isPhonetic ? "IPA" : "Nothing (skipped)", text: $rule.replace)
                    playButton("Speak this text with the pronunciation", applying: [rule])
                }
            }
            row("Language:") { LanguagePicker(language: $rule.language, voiceLanguages: voiceLanguages) }
            row("App:") { AppPicker(bundleID: $rule.appDomain).labelsHidden() }
            row("") {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Ignore case", isOn: $rule.ignoreCase)
                    Toggle("Whole words only", isOn: $rule.wholeWord)
                        .help("Don't match inside words, e.g. “GUI” in “GUIDE”")
                    Toggle("Regex", isOn: $rule.isRegex)
                        .info("Use regex to match patterns of text.") {
                            Text("Regex (Regular Expression)").font(.headline)
                            Text(
                                "Text is an ICU regular expression. Speak As can use $1, $2… for the groups it captures, or stay empty to skip what matches. Import › Examples… has some of both."
                            )
                        }
                    Toggle("Phonetic (IPA)", isOn: $rule.isPhonetic)
                        .info("IPA spells out exactly how the matched text should sound.") {
                            Text("IPA (International Phonetic Alphabet)").font(.headline)
                            Text(
                                "IPA writes down exactly how a word sounds, one symbol per sound. With this option on, Speak As holds IPA instead of replacement text, and the voice pronounces the matched text from it. Useful for names and words a voice gets wrong."
                            )
                            VStack(alignment: .leading, spacing: 2) {
                                Text("tomato  →  təˈmɑːtəʊ  (British)")
                                Text("tomato  →  təˈmeɪɾoʊ  (American)")
                            }
                            .font(.system(.body, design: .monospaced))
                            Text("Not all voices support IPA (most Eloquence ones don't), and some skip sounds that aren't in their language.")
                            Text(
                                "Most dictionaries list a word's IPA between slashes, e.g. /təˈmɑːtəʊ/ on Wiktionary; copy it without the slashes. ˈ marks the stressed syllable. Use the preview's play button to check how it sounds with your voice."
                            )
                            .foregroundColor(.secondary)
                        }
                }
            }
            Group {
                if let error = regexError(rule) {
                    Text("\(Image(systemName: "exclamationmark.triangle.fill")) \(error)")
                        .foregroundColor(.red)
                } else if rule.isPhonetic, isUsed, let warning = Self.ipaWarning {
                    Text("\(Image(systemName: "exclamationmark.triangle.fill")) \(warning)")
                        .foregroundColor(.secondary)
                } else {
                    Text(hint(rule))
                        .foregroundColor(.secondary)
                }
            }
            .font(.caption)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
    }

    private func row<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).frame(width: 68, alignment: .trailing)
            content()
        }
    }

    @ViewBuilder private func playButton(_ help: String, applying rules: [Pronunciation]) -> some View {
        if !rule.isRegex {
            PlayButton(help: help) { speak(SpokenText(rule.search, applying: rules)) }
                .disabled(rule.search.isEmpty)
        }
    }

    private func regexError(_ rule: Pronunciation) -> String? {
        guard rule.isRegex, !rule.search.isEmpty else { return nil }
        do {
            _ = try rule.regularExpression()
            return nil
        } catch {
            return "Invalid regular expression"
        }
    }

    private static var ipaWarning: String? {
        if #available(macOS 13.0, *) { return nil }
        return "IPA doesn't seem to work on this version of macOS. Turn off Phonetic and use normal letters instead, like “gooey” for “GUI”."
    }

    private var isUsed: Bool { rule.language.map(voiceLanguages.contains) ?? true }

    private func hint(_ rule: Pronunciation) -> String {
        if let language = rule.language, !isUsed {
            return "Not used: \(Language.name(of: language)) isn't one of the languages turned on in Speech."
        }
        return rule.isPhonetic
            ? "Speak As holds IPA; the matched text is kept (and highlighted) as is, just pronounced from it."
            : "Matches are replaced in one pass: the earliest, then longest match wins."
    }
}

private struct LanguagePicker: View {
    @Binding var language: String?
    let voiceLanguages: [String]

    var body: some View {
        SubmenuPicker(selection: $language, languages: voiceLanguages, menu: menu)
            .accessibilityLabel(Text("Language"))
            .help("Only use this pronunciation when reading text as this language")
    }

    private func menu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: "All Languages", action: nil, keyEquivalent: "")
        menu.addItem(.separator())
        add(Set(voiceLanguages), to: menu)
        menu.addItem(.separator())
        let others = NSMenuItem(title: "Other Languages", action: nil, keyEquivalent: "")
        others.submenu = NSMenu()
        add(Set(Language.withVoices + [language].compactMap { $0 }).subtracting(voiceLanguages), to: others.submenu!)
        menu.addItem(others)
        return menu
    }

    private func add(_ languages: Set<String>, to menu: NSMenu) {
        for code in Language.sortedByName(languages) {
            let title = Language.name(of: code) + (code == voiceLanguages.first ? " (default)" : "")
            menu.addItem(withTitle: title, action: nil, keyEquivalent: "").representedObject = code
        }
    }
}

struct AppPicker: View {
    @Binding var bundleID: String?

    // LaunchServices lookups cost ~15 ms each.
    private static var names: [String: String] = [:]
    private static var icons: [String: NSImage] = [:]
    private static let other = "other"

    var body: some View {
        Picker("App:", selection: Binding(get: { bundleID }, set: { if $0 == Self.other { chooseApp() } else { bundleID = $0 } })) {
            Text("All Apps").tag(String?.none)
            Divider()
            ForEach(apps, id: \.self) { app in
                HStack {
                    Image(nsImage: Self.icon(of: app))
                    Text(Self.name(of: app))
                }
                .tag(Optional(app))
            }
            Divider()
            Text("Other…").tag(Optional(Self.other))
        }
        .help("Only use this pronunciation in this app")
    }

    private var apps: [String] {
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.bundleIdentifier)
        return Set(running + (bundleID.map { [$0] } ?? []))
            .sorted { Self.name(of: $0).localizedStandardCompare(Self.name(of: $1)) == .orderedAscending }
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier else { return }
        bundleID = id
    }

    static func icon(of bundleID: String) -> NSImage {
        if let icon = icons[bundleID] { return icon }
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        let icon = url.map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSWorkspace.shared.icon(for: .application)
        icon.size = NSSize(width: 16, height: 16)
        icons[bundleID] = icon
        return icon
    }

    static func name(of bundleID: String) -> String {
        if let name = names[bundleID] { return name }
        var name = bundleID
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            name = FileManager.default.displayName(atPath: url.path)
            if name.hasSuffix(".app") { name.removeLast(4) }
        }
        names[bundleID] = name
        return name
    }
}
