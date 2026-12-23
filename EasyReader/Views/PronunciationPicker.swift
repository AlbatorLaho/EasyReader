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
    @Environment(\.presentationMode) private var presentationMode

    init(_ request: Request) {
        self.request = request
        _choices = State(initialValue: request.rules.map { Choice(rule: $0, isChosen: !request.listed.contains($0.id) && !request.unchecked.contains($0.id)) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(request.title).font(.headline)
            List {
                ForEach($choices) { $choice in
                    HStack {
                        Toggle(isOn: $choice.isChosen) { label(for: choice.rule) }
                        Spacer()
                        if request.listed.contains(choice.id) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
                                .help("Already in your list; importing it adds it again")
                        }
                    }
                    .settingsRow()
                }
            }
            .settingsListStyle()
            .border(Color(.separatorColor))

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

    private func label(for rule: Pronunciation) -> some View {
        let note = request.notes[rule.id]
        let summary = note == nil ? rule.summary : "\(rule.search)  →  \(rule.summary)"
        return VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: note ?? rule.search)
            Text(verbatim: summary).font(.caption).foregroundColor(.secondary)
        }
        .lineLimit(1)
        .help(Text(verbatim: summary))
    }

    private var allChosen: Bool { choices.allSatisfy(\.isChosen) }
}
