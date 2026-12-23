import AVFoundation
import Defaults
import SwiftUI

struct SettingsSpeechView: View {
    @Default(.voices) private var stored
    @State private var selection: Set<String> = [VoiceSettings.all[0].id]

    private var voices: [VoiceSettings] { VoiceSettings.listed(VoiceSettings.all(stored: stored)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 0) {
                        List(selection: $selection) {
                            ForEach(voices) { VoiceRow(settings: $0, isDefault: $0.id == voices[0].id) }
                        }
                        .settingsListStyle()
                        .frame(width: 180)
                        Divider()
                        detail
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: selection.count == 1 ? .top : .center)
                    }
                    .frame(height: 330)
                    .border(Color(.separatorColor))

                    HStack(spacing: 4) {
                        Menu {
                            ForEach(Language.withVoices.filter { code in !voices.contains { $0.id == code } }, id: \.self) { code in
                                Button(Language.name(of: code)) { add(code) }
                            }
                        } label: {
                            Image(systemName: "plus").frame(width: 14)
                        }
                        .withoutMenuIndicator()
                        .fixedSize()
                        .help("Add a language")
                        Button(action: confirmDeletion) { Image(systemName: "minus").frame(width: 14) }
                            .disabled(selection.subtracting([voices[0].id]).isEmpty)
                            .help("Delete the selected languages")
                        Spacer()
                        Text("Languages not enabled are read with the default language.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .info(
                                "Which voice reads what.",
                                "Each language you enable has its own voice, volume, speed and pitch. Text in any other language is read with the default language's settings.",
                                "The language is detected for each sentence or paragraph, going by the text outside quotes. If one is too short to tell, it's read with the same language as the one before it."
                            )
                    }
                }
            } label: {
                Label("Voices", systemImage: "waveform")
            }

            SettingsFooter {
                ResetDefaultsButton(for: "speech") {
                    Defaults.reset(.voices)
                    selection = [voices[0].id]
                }
            }
        }
    }

    @ViewBuilder private var detail: some View {
        if selection.count == 1, let settings = voices.first(where: { selection.contains($0.id) }) {
            VoiceDetail(settings: binding(for: settings), isDefault: settings.id == voices[0].id, makeDefault: { makeDefault(settings) })
                .id(settings.id)
        } else {
            Text(selection.count > 1 ? "\(selection.count) languages selected" : "Select a language, or click + to add one.")
                .foregroundColor(.secondary)
        }
    }

    private func binding(for settings: VoiceSettings) -> Binding<VoiceSettings> {
        Binding(
            get: { voices.first { $0.id == settings.id } ?? settings },
            set: { newValue in
                var voices = voices
                guard let index = voices.firstIndex(where: { $0.id == settings.id }) else { return }
                voices[index] = newValue
                stored = voices
            })
    }

    private func add(_ language: String) {
        let first = voices[0]
        stored = voices + [VoiceSettings(language: language, volume: first.volume, rate: first.rate, pitch: first.pitch)]
        selection = [language]
    }

    private func confirmDeletion() {
        let languages = selection.subtracting([voices[0].id])
        guard let language = languages.first else { return }
        ResetDefaultsButton.Confirmation(
            title: languages.count == 1 ? "Delete \(Language.name(of: language))?" : "Delete \(languages.count) languages?",
            message: "\(languages.count == 1 ? "Its" : "Their") voice, volume, speed and pitch settings are lost."
                + (selection.contains(voices[0].id) ? " The default language stays." : ""),
            button: "Delete", action: { delete(languages) }
        ).ask()
    }

    private func delete(_ languages: Set<String>) {
        guard let index = voices.firstIndex(where: { languages.contains($0.id) }) else { return }
        let rest = voices.filter { !languages.contains($0.id) }
        selection = [rest[min(index, rest.count - 1)].id]
        stored = rest
    }

    private func makeDefault(_ settings: VoiceSettings) {
        stored = [settings] + voices.filter { $0.id != settings.id }
    }
}

extension View {
    @ViewBuilder fileprivate func withoutMenuIndicator() -> some View {
        if #available(macOS 12.0, *) { menuIndicator(.hidden) } else { self }
    }
}

private struct VoiceRow: View {
    let settings: VoiceSettings
    let isDefault: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(Language.name(of: settings.language) + (isDefault ? " (default)" : ""))
            Text(verbatim: voiceName).font(.caption).foregroundColor(.secondary)
        }
        .lineLimit(1)
        .opacity(settings.enabled ? 1 : 0.4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsRow()
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(settings.enabled ? "" : "Disabled"))
    }

    private var voiceName: String {
        if settings.language == Language.system, settings.chosenVoice == nil { return "System Voice" }
        return settings.speechVoice?.name ?? ""
    }
}

private struct VoiceDetail: View {
    @Binding var settings: VoiceSettings
    let isDefault: Bool
    let makeDefault: () -> Void

    private static var spokenContentPath: String {
        if #available(macOS 13.0, *) { "System Settings → Accessibility → Spoken Content" } else { "System Preferences → Accessibility → Spoken Content" }
    }

    private var voiceInfo: [String] {
        let systemVoice =
            "System Voice should be the one set in \(Self.spokenContentPath), but it may not always match correctly."
        return (settings.language == Language.system ? [systemVoice] : []) + [
            "The voice marked default is the one macOS picks for \(Language.name(of: settings.language)).",
            "For more voices (like the Enhanced and Premium ones), use the System Voice menu in Spoken Content: Manage Voices… (Customize… on older macOS).",
        ]
    }

    var body: some View {
        Form {
            HStack {
                Toggle("Enabled", isOn: $settings.enabled)
                    .disabled(isDefault)
                    .help(isDefault ? "The default language is always on" : "Off: read with the default language")
                Button("Make Default", action: makeDefault)
                    .disabled(isDefault || !settings.enabled)
                    .help(
                        isDefault
                            ? "This is the default language"
                            : settings.enabled ? "Read languages that aren't enabled with this one" : "Turn this language on to make it the default")
            }
            .formLabel(Text(""))

            VoicePicker(selection: $settings.voice, language: settings.language)
                .info(
                    "The voice \(Language.name(of: settings.language)) is read with."
                ) { InfoText(paragraphs: voiceInfo) }
                .formLabel(Text("Voice:"))

            SliderControls(value: $settings.volume, in: 0...1, step: 0.1, max: 1, format: .percent) {
                Text("Volume:")
            } minimumValueLabel: {
                Image(systemName: "speaker.fill")
            } maximumValueLabel: {
                Image(systemName: "speaker.wave.3.fill")
            }

            SliderControls(
                value: Binding(
                    get: { SpeechRate.multiplier(forRate: settings.rate) },
                    set: { newValue in
                        settings.rate = SpeechRate.clamped(SpeechRate.rate(forMultiplier: newValue))
                    }
                ), in: SpeechRate.minimumMultiplier...SpeechRate.maximumMultiplier, step: SpeechRate.step, max: 4, fractionDigits: 1...2
            ) {
                Text("Speed:")
            } minimumValueLabel: {
                Text("0.5×")
            } maximumValueLabel: {
                Text("4×")
            }
            .info(
                "How fast the voice talks; 1.0 is the voice's normal speed.",
                "1.0 is the voice's normal speed, 2.0 about twice as fast. Some voices run a little faster or slower than others.",
                "The faster/slower shortcuts (General) and Now Playing change the speed of every voice by as much until reading stops, without changing this setting. The normal speed shortcut goes back to it right away."
            )

            SliderControls(value: $settings.pitch, in: 0.5...2, step: 0.1, min: 0.5, max: 2, fractionDigits: 1...1) {
                Text("Pitch:")
            } minimumValueLabel: {
                Text("0.5×")
            } maximumValueLabel: {
                Text("2×")
            }
            .info(
                "How high or low the voice sounds.",
                "1.0 is the voice's own pitch. Some voices change only a little, or not at all."
            )
        }
        .padding(12)
    }
}
