import AVFoundation
import Defaults
import SwiftUI
import UniformTypeIdentifiers

struct SettingsPronunciationsView: View {
    @Default(.pronunciations) private var pronunciations
    @State private var selection: Set<Pronunciation.ID> = []
    @State private var previewText = "In room 204 we use LaTeX v2.09 for pages 3–5."
    @State private var importResult: ImportResult?
    @State private var picker: PronunciationPicker.Request?

    @MainActor private static let previewSynthesizer = AVSpeechSynthesizer()

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            GroupBox {
                VStack(alignment: .leading, spacing: 0) {
                    BackportTable($pronunciations, selection: $selection) {
                        BackportTableColumn("On", value: { $0.enabled ? 0 : 1 }) { $rule in
                            Toggle("Enabled", isOn: $rule.enabled).labelsHidden()
                        }
                        .width(32)
                        BackportTableColumn("Text", value: \.search) { $rule in
                            HStack(spacing: 4) {
                                TextField("Text", text: $rule.search).textFieldStyle(.plain)
                                if !rule.isRegex {
                                    PlayButton(help: "Speak this text as it sounds without the pronunciation") {
                                        Self.speak(SpokenText(rule.search, applying: []))
                                    }
                                    .controlSize(.small)
                                    .disabled(rule.search.isEmpty)
                                }
                            }
                        }
                        .width(min: 100, ideal: 280)
                        BackportTableColumn("Speak As", value: \.replace) { $rule in
                            HStack(spacing: 4) {
                                TextField(rule.isPhonetic ? "IPA" : "Replacement", text: $rule.replace).textFieldStyle(.plain)
                                if !rule.isRegex {
                                    PlayButton(help: "Speak this text with the pronunciation") {
                                        Self.speak(SpokenText(rule.search, applying: [rule]))
                                    }
                                    .controlSize(.small)
                                    .disabled(rule.search.isEmpty)
                                }
                            }
                        }
                        .width(min: 100, ideal: 200)
                        BackportTableColumn("App", value: { $0.appDomain.map(AppMenu.name(of:)) ?? "" }) { $rule in
                            AppMenu(bundleID: $rule.appDomain)
                        }
                        .width(min: 80, cap: 120) { $0.appDomain.map(AppMenu.name(of:)) ?? "" }
                    }
                    .onMove { pronunciations.move(fromOffsets: $0, toOffset: $1) }
                    .frame(minHeight: 150)

                    HStack(spacing: 4) {
                        Button(action: add) { Image(systemName: "plus").frame(width: 14) }
                            .help("Add a pronunciation")
                        Button(action: removeSelected) { Image(systemName: "minus").frame(width: 14) }
                            .disabled(selection.isEmpty)
                            .help("Remove the selected pronunciations")
                        Spacer()
                        Menu("Import") {
                            Button("Examples…", action: importExamples)
                            Button("From VoiceOver…", action: importFromVoiceOver)
                            Button("From File…", action: importFromFile)
                        }
                        .fixedSize()
                        Button("Export…", action: export)
                            .disabled(pronunciations.isEmpty)
                    }
                    .alert(item: $importResult) { result in
                        Alert(title: Text(result.title), message: result.message.map(Text.init))
                    }
                    .sheet(item: $picker) { PronunciationPicker($0) }
                    .padding(.top, 6)
                }
            } label: {
                Label("Pronunciations", systemImage: "character.bubble")
            }

            GroupBox {
                // Always shown so selecting doesn't shift the layout.
                RuleOptions(rule: binding(for: selectedID))
            } label: {
                Label("Options", systemImage: "slider.horizontal.3")
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        TextField("Sample text", text: $previewText)
                        PlayButton(help: "Speak the preview with the current voice settings", action: speakPreview)
                    }
                    Text(previewSpoken.text.isEmpty ? " " : previewSpoken.text)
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

    /// The one selected rule; nil while several are.
    private var selectedID: Pronunciation.ID? { selection.count == 1 ? selection.first : nil }

    private var previewRules: [Pronunciation] {
        let domain = binding(for: selectedID)?.wrappedValue.appDomain
        return pronunciations.filter { $0.enabled && ($0.appDomain == nil || $0.appDomain == domain) }
    }

    private var previewSpoken: SpokenText {
        SpokenText(previewText, applying: previewRules)
    }

    private var previewTitle: String {
        guard let domain = binding(for: selectedID)?.wrappedValue.appDomain else { return "Preview" }
        return "Preview in \(AppMenu.name(of: domain))"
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

    private func removeSelected() {
        guard let index = pronunciations.firstIndex(where: { selection.contains($0.id) }) else { return }
        pronunciations.removeAll { selection.contains($0.id) }
        selection = pronunciations.isEmpty ? [] : [pronunciations[min(index, pronunciations.count - 1)].id]
    }

    private func importExamples() {
        let examples = PronunciationExample.all
        var notes: [Pronunciation.ID: String] = [:]
        for example in examples { notes[example.rule.id] = example.name }
        let alternatives = Set(examples.filter(\.isAlternative).map(\.rule.id))
        offerImport(of: examples.map(\.rule), from: "Examples", notes: notes, unchecked: alternatives)
    }

    private func importFromVoiceOver() {
        guard let rules = Pronunciation.voiceOverPronunciations() else {
            importResult = ImportResult(title: "Couldn't Read VoiceOver Pronunciations", message: "VoiceOver's preferences weren't found.")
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
            perform: { add($0.map(\.withNewID)) })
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
        Self.speak(previewSpoken)
    }

    private static func speak(_ spoken: SpokenText) {
        previewSynthesizer.stopSpeaking(at: .immediate)
        previewSynthesizer.speak(AVSpeechUtterance(spoken, settings: .reading(nil)))
    }

    private struct ImportResult: Identifiable {
        let id = UUID()
        let title: String
        let message: String?
    }
}

private struct PlayButton: View {
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { Image(systemName: "play.fill") }
            .help(help)
    }
}

private struct RuleOptions: View {
    let rule: Binding<Pronunciation>?

    private static let placeholder = Pronunciation(search: "", replace: "")

    var body: some View {
        let rule = self.rule ?? .constant(Self.placeholder)
        let isEnabled = self.rule != nil
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 20) {
                Toggle("Ignore case", isOn: rule.ignoreCase)
                    .disabled(!isEnabled)
                Toggle("Whole words only", isOn: rule.wholeWord)
                    .help("Don't match inside words, e.g. “GUI” in “GUIDE”")
                    .disabled(!isEnabled)
                Toggle("Regex", isOn: rule.isRegex)
                    .disabled(!isEnabled)
                    .info("Use regex to match patterns of text.") {
                        Text("Regex (Regular Expression)").font(.headline)
                        Text(
                            "Text is an ICU regular expression. Speak As can use $1, $2… for the groups it captures, or stay empty to skip what matches. Import › Examples… has some of both."
                        )
                    }
                Toggle("Phonetic (IPA)", isOn: rule.isPhonetic)
                    .disabled(!isEnabled)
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
                        Text(
                            "Most dictionaries list a word's IPA between slashes, e.g. /təˈmɑːtəʊ/ on Wiktionary; copy it without the slashes. ˈ marks the stressed syllable. Use the preview's play button to check how it sounds with your voice."
                        )
                        .foregroundColor(.secondary)
                    }
            }
            // One line in every state, so the box keeps its height.
            Group {
                if !isEnabled {
                    Text("Select one pronunciation to change its options.")
                        .foregroundColor(.secondary)
                } else if let error = regexError(rule.wrappedValue) {
                    Text("\(Image(systemName: "exclamationmark.triangle.fill")) \(error)")
                        .foregroundColor(.red)
                } else {
                    Text(hint(rule.wrappedValue))
                        .foregroundColor(.secondary)
                }
            }
            .font(.caption)
            .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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

    private func hint(_ rule: Pronunciation) -> String {
        rule.isPhonetic
            ? "Speak As holds IPA; the matched text is kept (and highlighted) as is, just pronounced from it."
            : "Matches are replaced in one pass: the earliest, then longest match wins."
    }
}

struct AppMenu: View {
    @Binding var bundleID: String?

    // LaunchServices lookups cost ~15 ms each, and every row's menu lists every app.
    private static var names: [String: String] = [:]
    private static var cachedApps: [String]?

    var body: some View {
        Menu {
            Button("All Apps") { bundleID = nil }
            Divider()
            ForEach(Self.runningApps(), id: \.self) { id in
                Button(Self.name(of: id)) { bundleID = id }
            }
            Divider()
            Button("Other…", action: chooseApp)
        } label: {
            Text(bundleID.map(Self.name(of:)) ?? "All Apps")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier else { return }
        bundleID = id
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

    /// Sorted by name; kept for one main-actor turn, in which every row's menu asks.
    static func runningApps() -> [String] {
        if let cachedApps { return cachedApps }
        let ids = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap(\.bundleIdentifier)
        let apps = Array(Set(ids)).sorted { name(of: $0).localizedStandardCompare(name(of: $1)) == .orderedAscending }
        cachedApps = apps
        DispatchQueue.main.async { cachedApps = nil }
        return apps
    }
}
