import SwiftUI
import Defaults

struct SettingsReadingView: View {
    @Default(.selectionUnit) private var selectionUnit
    @Default(.speechStopBoundary) private var speechStopBoundary
    @Default(.resumeUnit) private var resumeUnit
    @Default(.pauseBetweenUnits) private var pauseBetweenUnits
    @Default(.repeatingSkipInterval) private var repeatingSkipInterval
    @Default(.scrollSelectionIntoView) private var scrollSelectionIntoView
    @Default(.scrollPadding) private var scrollPadding
    @Default(.scrollDuration) private var scrollDuration
    @Default(.cleanUpPDFText) private var cleanUpPDFText
    @Default(.keepDisplayAwake) private var keepDisplayAwake

    private var unit: String { selectionUnit == .paragraph ? "paragraph" : "sentence" }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            GroupBox {
                Form {
                    Picker("Read by:", selection: $selectionUnit) {
                        Text("Sentence").tag(Selection.Unit.sentence)
                        Text("Paragraph").tag(Selection.Unit.paragraph)
                    }
                    .fixedSize()
                    .info(
                        "How much EasyReader selects and reads at once.",
                        "EasyReader selects a sentence (or paragraph), reads it, then moves on to the next one.",
                        "Skipping forward or back also moves by this much."
                    )

                    Picker("Pause/stop:", selection: $speechStopBoundary) {
                        Text("Immediately").tag(EasyReader.StopBoundary.immediate)
                        Text("After the word").tag(EasyReader.StopBoundary.word)
                        Text("After the \(unit)").tag(EasyReader.StopBoundary.selection)
                    }
                    .fixedSize()
                    .info(
                        "When speech stops after you pause or stop.",
                        "Immediately: mid-word, the moment you press it.",
                        "After the word: finishes the word it's on.",
                        "After the \(unit): finishes the \(unit), then selects the next one, so playing again starts there. Press pause again to stop sooner."
                    )

                    Picker("Resume from:", selection: $resumeUnit) {
                        Text("Where it stopped").tag(EasyReader.ResumeUnit.word)
                        Text("Start of the \(unit)").tag(EasyReader.ResumeUnit.selection)
                    }
                    .fixedSize()
                    .info(
                        "Where reading picks up when you play after a pause.",
                        "Where it stopped: carries on from the word it stopped on.",
                        "Start of the \(unit): reads the whole \(unit) again.",
                        "If you selected something else while paused, reading starts from that instead."
                    )

                    SliderControls(value: $pauseBetweenUnits, in: 0...1, step: 0.1, max: 10) {
                        Text("Delay between \(unit)s:")
                    } minimumValueLabel: {
                        Text("0s")
                    } maximumValueLabel: {
                        Text("1s")
                    }
                    .info(
                        "Extra silence before each next \(unit).",
                        "Once a \(unit) is read, the next one is selected, then EasyReader waits this long before reading it.",
                        "Starting, resuming and skipping aren't delayed."
                    )

                    SliderControls(
                        value: $repeatingSkipInterval, in: EasyReader.repeatingSkipIntervals, step: 0.05, min: 0.05, max: 1,
                        fractionDigits: 2...2
                    ) {
                        Text("Skip repeat interval:")
                    } minimumValueLabel: {
                        Text("0.05s")
                    } maximumValueLabel: {
                        Text("1s")
                    }
                    .info(
                        "How often a held skip key skips again.",
                        "Holding a skip key (the media keys or your skip forward/backward shortcuts) skips once, then, after a moment, again every this many seconds until you let go.",
                        "Chromium browsers can take up to half a second per skip, so short intervals skip as fast as they can there."
                    )

                    Toggle("Try cleaning up PDF text", isOn: $cleanUpPDFText)
                        .info(
                            "In PDFs, skip page numbers, running headers and footnotes.",
                            "On: in PDFs (like in Preview), EasyReader tries to skip running headers and footers (page numbers, titles repeated on each page), footnotes at the bottom of a page, and the small footnote marks in the text.",
                            "These are guesses and can now and then skip real text. If something seems missing, turn this off. Selecting text inside a footnote reads it either way.",
                            "Some cleanup always happens: lines are joined into sentences across line, column and page breaks, words split by a hyphen at a line end are read whole, and headings are read on their own.",
                            "A change applies the next time you start reading."
                        )

                    Toggle("Keep the display awake while reading", isOn: $keepDisplayAwake)
                        .info(
                            "Keeps the display from sleeping while EasyReader reads.",
                            "Reading stops if the screen locks, since apps can't be read while it's locked. When reading is paused or stopped, the display sleeps as usual.",
                            "The Mac itself always stays awake while reading."
                        )
                }
            } label: {
                Label("Playback", systemImage: "text.alignleft")
            }

            GroupBox {
                Form {
                    SliderControls(value: $scrollPadding, in: 0...64, step: 8, max: 1024) {
                        Text("Space above:")
                    } minimumValueLabel: {
                        Text("0pt")
                    } maximumValueLabel: {
                        Text("64pt")
                    }
                    .info(
                        "How far below the top the \(unit) being read is scrolled to.",
                        "When the \(unit) being read gets this close to the top or bottom edge, or goes past it, the text scrolls to put it this far below the top."
                    )

                    SliderControls(value: $scrollDuration, in: 0...1, step: 0.1, max: 10) {
                        Text("Scroll duration:")
                    } minimumValueLabel: {
                        Text("Instant")
                    } maximumValueLabel: {
                        Text("1s")
                    }
                }
                .disabled(!scrollSelectionIntoView)
            } label: {
                Toggle("Scroll to follow along", isOn: $scrollSelectionIntoView)
                    .info(
                        "Keep the \(unit) being read in view.",
                        "Scrolls the text as reading moves on, so the \(unit) being read stays in view.",
                        "Chromium and Firefox browsers always scroll instantly, just far enough to show the \(unit), without the space above."
                    )
            }

            SettingsFooter {
                ResetDefaultsButton(for: "reading", keys: Defaults.Keys.readingTab)
            }
        }
    }
}
