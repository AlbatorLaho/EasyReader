import SwiftUI

struct PronunciationPicker: View {
    struct Request: Identifiable {
        let id = UUID()
        let title: String
        let action: String
        let rules: [Pronunciation]
        var notes: [Pronunciation.ID: String] = [:]
        /// Rules the list already has: shown unchecked, with a warning.
        var listed: Set<Pronunciation.ID> = []
        /// Rules that start unchecked for another reason.
        var unchecked: Set<Pronunciation.ID> = []
        let perform: ([Pronunciation]) -> Void
    }

    struct Choice: Identifiable {
        var rule: Pronunciation
        var isChosen: Bool
        var id: Pronunciation.ID { rule.id }
    }

    let request: Request
    @State private var choices: [Choice]
    @State private var selection: Pronunciation.ID?
    @Environment(\.presentationMode) private var presentationMode

    init(_ request: Request) {
        self.request = request
        _choices = State(initialValue: request.rules.map { Choice(rule: $0, isChosen: !request.listed.contains($0.id) && !request.unchecked.contains($0.id)) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(request.title).font(.headline)
            BackportTable($choices, selection: $selection) {
                BackportTableColumn("") { $choice in
                    HStack(spacing: 2) {
                        Toggle("Chosen", isOn: $choice.isChosen).labelsHidden()
                        if request.listed.contains(choice.id) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
                                .help("Already in your list; importing it adds it again")
                        }
                    }
                }
                .width(40)
                BackportTableColumn("Text") { $choice in
                    Text(verbatim: choice.rule.search).lineLimit(1)
                }
                .width(min: 80, ideal: 170, max: 220)
                BackportTableColumn("Speak As") { $choice in
                    if choice.rule.replace.isEmpty, !choice.rule.isPhonetic {
                        Text("(skipped)").foregroundColor(.secondary)
                    } else {
                        Text(verbatim: choice.rule.replace).lineLimit(1)
                    }
                }
                .width(min: 70, ideal: 90, max: 140)
                if request.notes.isEmpty {
                    BackportTableColumn("App") { $choice in
                        Text(choice.rule.appDomain.map(AppMenu.name(of:)) ?? "All Apps").lineLimit(1)
                    }
                    .width(min: 80, ideal: 120)
                } else {
                    BackportTableColumn("Description") { $choice in
                        Text(request.notes[choice.id] ?? "").lineLimit(1).help(request.notes[choice.id] ?? "")
                    }
                    .width(min: 120, ideal: 280)
                }
            }
            .frame(minHeight: 200)

            HStack {
                Button(allChosen ? "Uncheck All" : "Check All") {
                    let isChosen = !allChosen
                    for index in choices.indices { choices[index].isChosen = isChosen }
                }
                Spacer()
                Button("Cancel") { presentationMode.wrappedValue.dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(request.action) {
                    let chosen = choices.filter(\.isChosen).map(\.rule)
                    presentationMode.wrappedValue.dismiss()
                    request.perform(chosen)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!choices.contains(where: \.isChosen))
            }
        }
        .padding()
        .frame(width: 640, height: 400)
    }

    private var allChosen: Bool { choices.allSatisfy(\.isChosen) }
}
