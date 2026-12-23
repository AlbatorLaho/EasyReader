import Foundation
import Testing

@testable import EasyReader

struct WebAreaReadableElementLogicTests {
    // Header/nav 0..<10, body 11..<21, sidebar 22..<27, footer 30..<36 (U+FFFC and a space before it).
    private static let page = "Home About\nBody text.\nLinks\n\u{FFFC} Footer"

    @Test(
        arguments: [
            ([0..<10, 22..<27, 30..<36], 10..<22),  // header, sidebar and footer around the body (blanks and U+FFFC between)
            ([0..<4, 2..<10], 10..<36),  // overlapping header and nav
            ([11..<21], nil),  // only in the middle: nothing trimmed
            ([], nil),
            ([0..<10, 11..<36], nil),  // nothing left: read it all
            ([0..<10, 40..<50], 10..<36),  // a region past the text is ignored
        ] as [([Range<Int>], Range<Int>?)])
    func trimsLeadingAndTrailingRegions(regions: [Range<Int>], expected: Range<Int>?) {
        #expect(WebAreaReadableElement.trimming(regions, from: Self.page) == expected)
    }

    @Test(
        arguments: [
            ("bold", 10, Selection(8..<12)),  // two past: snaps back
            ("bold", 8, Selection(8..<12)),  // exact
            ("bold", 6, Selection(8..<12)),  // two before
            ("nope", 8, Selection(8..<12)),  // not found: kept as measured
            ("", 3, Selection(3..<3)),
            ("text", 30, Selection(13..<17)),  // past the end (text shrank): found near the end
            ("bold", 30, Selection(17..<17)),  // past the end, not found: at the end
            ("", 30, Selection(17..<17)),
        ] as [(String, Int, Selection)])
    func locatesNearestOccurrence(string: String, offset: Int, expected: Selection) {
        #expect(WebAreaReadableElement.locate(string, near: offset, in: "Second  bold text", tolerance: 4) == expected)
    }

    @Test func locatesWithoutTolerance() {
        #expect(WebAreaReadableElement.locate("bold", near: 10, in: "Second  bold text", tolerance: 0) == Selection(10..<14))
    }

    @Test(arguments: [
        ("Show kettle", true), ("Show kettleToggle cups\u{FFFC}Toggle spoons\u{FFFC}\u{FFFC}", true),
        ("Toggle cupsThe tea is", true),  // the start of a longer one
        ("sings. ", true), ("Show kettle, please", false), ("The cup is hot.", false), ("\u{FFFC}", false),
    ])
    func tellsButtonLabels(text: String, expected: Bool) {
        #expect(WebAreaReadableElement.isMade(of: ["The tea is hot. It sings.", "Toggle spoons", "Show kettle", "Toggle cups"], text) == expected)
    }

    @Test(arguments: [
        ("List. ", "", "", ""), ("", "", "", " More."), ("List. ", "", "New one. ", " More."), ("Old list. ", "Old end.", "", ""),
        (String(repeating: "Item. ", count: 200), "", "", ""),
    ])
    func relocatesUnitWhenPageChanges(before: String, after: String, newBefore: String, newAfter: String) {
        let old = before + "First cup. Second cup." + after
        for new in [newBefore + before + "First cup. Second cup." + newAfter, newBefore + "First cup. Second cup." + newAfter] {
            for unit in ["First cup.", "Second cup."] {
                let range = (old as NSString).range(of: unit)
                let expected = (new as NSString).range(of: unit).location
                let moved = WebAreaReadableElement.relocate(Selection(range.location..<range.location + range.length), from: old, to: new)
                #expect(moved == Selection(expected..<expected + range.length))
                let caret = WebAreaReadableElement.relocate(Selection(range.location..<range.location), from: old, to: new)
                #expect(caret == Selection(expected..<expected))
            }
        }
    }

    /// A marker measured from an anchor: the text between them sits right after or before the anchor.
    @Test(
        arguments: [
            ("lo w", 3, 3, 7),  // after
            ("lo w", 7, 7, 3),  // before
            ("", 5, 5, 5),  // same position
            ("l", 3, 9, 4),  // both sides match ("hel|lo"): closer to the hint
            ("l", 3, 0, 2),
            ("xyz", 4, 4, nil),  // other text
        ] as [(String, Int, Int, Int?)])
    func measuresFromAnchor(between: String, anchor: Int, hint: Int, expected: Int?) {
        #expect(WebAreaReadableElement.offset(of: between, beside: anchor, in: "hello world", near: hint) == expected)
    }

    @Test func nearestOccurrence() {
        let text = "ab ab ab"
        #expect(WebAreaReadableElement.nearestOccurrence(of: "ab", to: 4, in: text) == 3)
        #expect(WebAreaReadableElement.nearestOccurrence(of: "ab", to: 0, in: text) == 0)
        #expect(WebAreaReadableElement.nearestOccurrence(of: "ab", to: 8, in: text) == 6)
        #expect(WebAreaReadableElement.nearestOccurrence(of: "cd", to: 4, in: text) == nil)
    }

    /// Marker ranges can miss text outside leaves but never add any; whitespace around either is ignored.
    @Test(
        arguments: [
            ("A sentence. ^", "A sentence.", true), (" Same ", "Same", true), ("Unit text", "Unit text and more", false),
            ("Unit text", "", false), ("", "", true), ("Unit", "Other", false),
        ] as [(String, String, Bool)])
    func covers(expected: String, selected: String, result: Bool) {
        #expect(WebAreaReadableElement.covers(expected, selected) == result)
    }

    typealias Report = WebAreaReadableElement.Report

    private let tracked = Report(selection: Selection(100..<120), string: "The tracked unit is.")

    /// A known report or the tracked unit, by text within 64 chars of where it was; else overlapping the unit.
    @Test(
        arguments: [
            (Report(selection: Selection(10..<14), string: "word"), true),  // the baseline
            (Report(selection: Selection(74..<78), string: "word"), true),  // the baseline, 64 chars on
            (Report(selection: Selection(75..<79), string: "word"), false),  // 65 chars on: the user's
            (Report(selection: Selection(150..<170), string: "The tracked unit is."), true),  // shifted page text
            (Report(selection: Selection(190..<210), string: "The tracked unit is."), false),
            (Report(selection: Selection(119..<130), string: "Next words."), true),  // overlapping
            (Report(selection: Selection(120..<130), string: "Next words."), false),  // adjacent
            (Report(selection: Selection(10..<14), string: "else"), false),
        ] as [(Report, Bool)])
    func reportIsUnchanged(reported: Report, expected: Bool) {
        let baseline = Report(selection: Selection(10..<14), string: "word")
        #expect(WebAreaReadableElement.isUnchanged(reported, known: [baseline], tracked: tracked) == expected)
    }

    /// After a selection notification, only our own sets count as unchanged: a selection inside the unit is the user's.
    @Test(
        arguments: [
            (Report(selection: Selection(104..<111), string: "tracked"), false),  // inside the unit
            (Report(selection: Selection(100..<120), string: "The tracked unit is."), true),  // our set, echoed
            (Report(selection: Selection(10..<14), string: "word"), true),  // reported late (Safari): the one after our set
            (Report(selection: Selection(119..<130), string: "Next words."), false),
        ] as [(Report, Bool)])
    func reportIsOwn(reported: Report, expected: Bool) {
        let afterSet = Report(selection: Selection(10..<14), string: "word")
        #expect(WebAreaReadableElement.isOwn(reported, known: [afterSet], tracked: tracked) == expected)
    }

    /// Without selection notifications, the user selecting inside the unit being read isn't noticed (known issue).
    @Test func userSelectionInsideTrackedUnitIsIgnored() {
        let user = Report(selection: Selection(104..<111), string: "tracked")
        withKnownIssue {
            #expect(!WebAreaReadableElement.isUnchanged(user, known: [], tracked: tracked))
        }
    }
}
