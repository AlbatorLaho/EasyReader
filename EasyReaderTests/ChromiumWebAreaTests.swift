import AVFoundation
import AppKit
import Defaults
import Testing

@testable import EasyReader

/// Chromium from Playwright's cache (`npx playwright install chromium`), newest, with a throwaway profile.
enum TestBrowser {
    static let app: URL? = {
        let cache = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/ms-playwright")
        let versions = (try? FileManager.default.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil)) ?? []
        return versions.filter { $0.lastPathComponent.hasPrefix("chromium-") }
            .sorted { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedDescending }
            .lazy.compactMap { version -> URL? in
                let builds = (try? FileManager.default.contentsOfDirectory(at: version, includingPropertiesForKeys: nil)) ?? []
                return builds.lazy.flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
                    .first { $0.pathExtension == "app" }
            }
            .first
    }()

    static var isAvailable: Bool { app != nil }

    /// Opens `url` in a new instance with a temporary profile and `--enable-features=<features>`.
    static func launch(_ url: URL, features: [String] = []) throws -> (Process, profile: URL) {
        let app = try #require(app, "no test browser")
        let profile = FileManager.default.temporaryDirectory.appendingPathComponent("EasyReaderChromium-\(UUID().uuidString)")
        let process = Process()
        process.executableURL = Bundle(url: app)?.executableURL
        var arguments = [
            "--user-data-dir=\(profile.path)", "--no-first-run", "--no-default-browser-check", "--disable-sync",
            // Otherwise the browser asks for the login keychain password (for "Chromium Safe Storage").
            "--use-mock-keychain", "--password-store=basic",
            // Covered windows are throttled otherwise.
            "--disable-backgrounding-occluded-windows", "--disable-renderer-backgrounding", "--disable-background-timer-throttling",
            "--window-position=100,100", "--window-size=900,700",
        ]
        if !features.isEmpty { arguments += ["--enable-features=\(features.joined(separator: ","))"] }
        process.arguments = arguments + [url.absoluteString]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        return (process, profile)
    }

    /// Opens `html` (`WebTestPage` by default) in a new instance, killed at teardown.
    @MainActor
    static func launchTestPage(html: String = WebTestPage.html, features: [String] = []) throws -> Process {
        let page = FileManager.default.temporaryDirectory.appendingPathComponent("EasyReaderChromiumTestPage.html")
        try html.write(to: page, atomically: true, encoding: .utf8)
        let (browser, profile) = try launch(page, features: features)
        Teardown.add {
            // SIGTERM only closes the browser's windows.
            kill(browser.processIdentifier, SIGKILL)
            try? await waitUntil(timeout: 5) { !browser.isRunning }
            try? FileManager.default.removeItem(at: profile)
        }
        return browser
    }

    @MainActor
    static func window(of browser: Process) -> AXElement? {
        (try? AXElement.application(pid: browser.processIdentifier).attribute(.windows))?.first
    }

    /// The test page's web area, once loaded (turns on Chromium's AX mode like `EasyReader`).
    @MainActor
    static func readable(in browser: Process) async throws -> WebAreaReadableElement {
        var readable: WebAreaReadableElement?
        var lastEnabled = Date.distantPast
        var state = "no window"
        do {
            try await waitUntil(timeout: 20, interval: 0.1, "Chromium test page") {
                if Date().timeIntervalSince(lastEnabled) >= 1 {
                    _ = AppAccessibility.enable(pid: browser.processIdentifier)
                    lastEnabled = Date()
                }
                guard let window = window(of: browser) else { return false }
                guard let element = findElement(role: .webArea, in: window) else {
                    state = "no web area in window \((try? window.attribute(.title)) ?? "?")"
                    return false
                }
                readable = try element.readableElement() as? WebAreaReadableElement
                state = "page text \(readable?.fullText?.utf16.count ?? -1) long"
                return readable?.fullText?.contains("The end of the test page.") == true
            }
        } catch is WaitTimeout {
            throw WaitTimeout(what: "Chromium test page (\(state))", timeout: 20)
        }
        return try #require(readable)
    }
}

extension IntegrationTests {
    /// `WebAreaReadableElement` against Chromium: overlay instead of selection, no block separators, leaf-based layout.
    @MainActor
    @Suite(
        .axTrusted,
        .enabled(if: TestBrowser.isAvailable, "needs Playwright's Chromium: npx playwright install chromium")
    )
    struct ChromiumWebAreaTests {
        private let browser: Process
        private let recorder = StateRecorder()

        init() async throws {
            browser = try TestBrowser.launchTestPage()
        }

        private func makeReader() -> EasyReader { makeSilentReader(recorder: recorder) }

        private func readable() async throws -> WebAreaReadableElement { try await TestBrowser.readable(in: browser) }

        private func string(_ selection: Selection, in text: String) -> String {
            (text as NSString).substring(with: NSRange(selection)).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        /// Why blocks are needed: Chromium runs them together.
        @Test func pageTextHasNoBlockSeparators() async throws {
            let text = try #require(try await readable().fullText)
            #expect(text.contains("EasyReader test pageThis page tests reading web content."))
        }

        @Test func textBlocksAreParagraphs() async throws {
            let readable = try await readable()
            let text = try #require(readable.fullText)
            let heading = try Selection(of: "EasyReader test page", in: text)
            #expect(readable.textBlock(containing: heading.lowerBound + 3) == heading)
            let paragraph = "Emoji take two UTF-16 code units 😀, so offsets must not drift 🚀. This sentence comes after them."
            let block = try #require(readable.textBlock(containing: try Selection(of: "offsets must", in: text).lowerBound))
            #expect(string(block, in: text) == paragraph)
            // A paragraph with a link and bold text in it is still one block.
            let mixed = try #require(readable.textBlock(containing: try Selection(of: "italic", in: text).lowerBound))
            #expect(string(mixed, in: text).hasPrefix("This page tests reading web content."))
            #expect(string(mixed, in: text).hasSuffix("text read inline."))
        }

        @Test func pageNumberInParagraphDoesNotSplitIt() async throws {
            let readable = try await readable()
            let text = try #require(readable.fullText)
            for part in ["runs on", "past a page"] {
                let block = try #require(readable.textBlock(containing: try Selection(of: part, in: text).lowerBound))
                #expect(string(block, in: text) == "This sentence runs on 43past a page number. It ends here.")
            }
            let before = try #require(readable.textBlock(containing: try Selection(of: "Before the page", in: text).lowerBound))
            #expect(string(before, in: text) == "Before the page number.")
        }

        @Test(arguments: ["• Item", "paragraph one"])
        func bulletJoinsParagraphInItem(part: String) async throws {
            let readable = try await readable()
            let text = try #require(readable.fullText)
            let block = try #require(readable.textBlock(containing: try Selection(of: part, in: text).lowerBound))
            #expect(string(block, in: text) == "• Item paragraph one.")
        }

        /// List items (with their bullet) and table rows are blocks of their own, also inline ones (Chromium makes each cell a paragraph).
        @Test(arguments: [("First item", "Second item"), ("Bulleted one", "Bulleted two"), ("Row one", "Row two")] as [(String, String)])
        func itemsAreBlocks(item: String, next: String) async throws {
            let readable = try await readable()
            let text = try #require(readable.fullText)
            func block(of string: String) throws -> String {
                let block = try #require(readable.textBlock(containing: try Selection(of: string, in: text).lowerBound + 1))
                return self.string(block, in: text).replacingOccurrences(of: "• ", with: "")
            }
            #expect(try block(of: item) == item)
            #expect(try block(of: next).hasPrefix(next.prefix(9)))
        }

        /// Sentences stop at block ends: the heading is read on its own.
        @Test func sentencesStayInBlocks() async throws {
            let readable = try await readable()
            let text = try #require(readable.fullText)
            let selector = NLTextSelector(unit: .sentence)
            let blocks: (Int) -> Selection? = { readable.textBlock(containing: $0) }
            let start = try Selection(of: "EasyReader test page", in: text).lowerBound
            var current = Selection(start..<start)
            var read: [String] = []
            for _ in 0..<4 {
                current = selector.select(.forward, from: current, in: text, blocks: blocks)
                read.append(string(current, in: text))
            }
            #expect(
                read == [
                    "EasyReader test page", "This page tests reading web content.",
                    "Select a sentence, then press the start shortcut.",
                    "Reading should continue sentence by sentence, with links, bold and italic text read inline.",
                ])
            let back = selector.select(.backward, from: try Selection(of: "Emoji take", in: text), in: text, blocks: blocks)
            #expect(string(back, in: text) == "Reading should continue sentence by sentence, with links, bold and italic text read inline.")
        }

        @Test func selectedTextLeavesOutGeneratedText() async throws {
            let page = try await readable()
            let text = try #require(page.fullText)
            page.selection = try Selection(of: "3 Noted second sentence.", in: text)
            #expect(page.selectedText == "  Noted second sentence.")
        }

        @Test func selectionIsHighlightedByOverlay() async throws {
            let readable = try await readable()
            let text = try #require(readable.fullText)
            let sentence = try Selection(of: "Emoji take two UTF-16 code units 😀, so offsets must not drift 🚀.", in: text)
            #expect(!readable.canSelectByTextOperation)
            readable.selection = sentence
            #expect(readable.selection == sentence)
            let rects = try #require(readable.highlightRects(for: sentence))
            try #require(!rects.isEmpty)
            let frame = try #require(try readable.handle.attribute(.frame) as CGRect?)
            for rect in rects { #expect(frame.contains(rect)) }
            // The highlight is narrower than the page: just the sentence, not the whole web area.
            #expect(rects.allSatisfy { $0.width < frame.width - 40 && $0.height < 100 })
            #expect(readable.highlighted == sentence)
            readable.endReading()
            #expect(readable.highlighted == nil)
        }

        /// Page text drops the space a line wraps at, also when it starts the next leaf (" wraps here." after a link).
        @Test func highlightsLeafAfterCollapsedSpace() async throws {
            let readable = try await readable()
            let text = try #require(readable.fullText)
            let start = try Selection(of: "Narrow", in: text).lowerBound
            let end = try Selection(of: "here.", in: text).upperBound
            let rects = try #require(readable.highlightRects(for: Selection(start..<end)))
            // One word per line: "Narrow", "link", "wraps", "here.".
            #expect(Set(rects.map(\.minY)).count == 4, "\(rects)")
        }

        @Test func scrollBringsSelectionIntoView() async throws {
            let readable = try await readable()
            let text = try #require(readable.fullText)
            let last = try Selection(of: "The end of the test page.", in: text)
            #expect(readable.highlightRects(for: last)?.isEmpty != false, "end of page visible before scrolling")
            readable.scroll(to: last, options: ScrollOptions(padding: 16, duration: 0))
            try await waitUntil(timeout: 2, "end of page visible after scrolling") { readable.highlightRects(for: last)?.isEmpty == false }
        }

        @Test func startsAtVisibleTop() async throws {
            try await WebPageChecks.startsAtVisibleTop(try await readable())
        }

        @Test func startsAtMainContent() async throws {
            try WebPageChecks.startsAtMainContent(try await readable())
        }

        @Test func skipsNavigation() async throws {
            try WebPageChecks.skipsNavigation(try await readable())
        }

        @Test func startsAtArticleWithoutMain() async throws {
            // Without the article, reading would start at this paragraph.
            let html = WebTestPage.html.replacingOccurrences(of: "<main>", with: "<p>Outside the article.</p>\n<article>")
                .replacingOccurrences(of: "</main>", with: "</article>")
            let browser = try TestBrowser.launchTestPage(html: html)
            try WebPageChecks.startsAtMainContent(try await TestBrowser.readable(in: browser))
        }

        @Test func readerAdvancesWithHighlight() async throws {
            let page = try await readable()
            let text = try #require(page.fullText)
            let first = try Selection(of: "This page tests reading web content.", in: text)
            page.selection = first
            let reader = makeReader()
            let reading = recorder.expect(.reading)
            #expect(reader.start(reading: page))
            try await reading.wait(timeout: 10)
            try await waitUntil(timeout: 5, "reading to advance") { (page.selection?.lowerBound ?? 0) > first.lowerBound }
            let current = try #require(page.selection)
            #expect(page.highlighted == current)
            let stopped = recorder.expect(.stopped)
            reader.stop()
            try await stopped.wait(timeout: 5)
            #expect(page.highlighted == nil)
        }

        /// A fresh Chromium vends no page content until the reader turns its AX mode on (and off again on stop).
        @Test func readerEnablesPageContentInFreshBrowser() async throws {
            try await waitUntil(timeout: 10, "browser window") { TestBrowser.window(of: browser) != nil }
            let browserWindow = try #require(TestBrowser.window(of: browser))
            // Else the check below would pass with nothing loaded.
            try await waitUntil(timeout: 5, "page loaded") {
                (try? browserWindow.attribute(.title) as String?)?.contains("EasyReader Test Page") == true
            }
            #expect(findElement(role: .webArea, in: browserWindow) == nil, "page content already vended")
            let app = AXElement.application(pid: browser.processIdentifier)
            let reader = makeReader()
            let reading = recorder.expect(.reading)
            #expect(reader.start(reading: .element(browserWindow)))
            try await reading.wait(timeout: 15)
            #expect(reader.readable is WebAreaReadableElement)
            #expect((try? app.attribute(.enhancedUserInterface)) == true)
            let stopped = recorder.expect(.stopped)
            reader.stop()
            try await stopped.wait(timeout: 5)
            #expect((try? app.attribute(.enhancedUserInterface)) == false)
        }
    }

    /// Chromium with chrome://flags/#enable-accessibility-text-operation: a real selection via `AXTextOperation`.
    @MainActor
    @Suite(
        .axTrusted,
        .enabled(if: TestBrowser.isAvailable, "needs Playwright's Chromium: npx playwright install chromium")
    )
    struct ChromiumTextOperationTests {
        private let browser: Process
        private let recorder = StateRecorder()

        init() async throws {
            browser = try TestBrowser.launchTestPage(features: ["MacAccessibilityTextOperation"])
        }

        private func readable() async throws -> WebAreaReadableElement {
            let readable = try await TestBrowser.readable(in: browser)
            try #require(readable.canSelectByTextOperation)
            return readable
        }

        private func makeReader() -> EasyReader { makeSilentReader(recorder: recorder) }

        private func browserSelectedText(_ readable: WebAreaReadableElement) -> String? {
            try? readable.handle.attribute(.selectedText)
        }

        @Test(arguments: [
            // Across a link, bold and italic text (several leaves).
            "Reading should continue sentence by sentence, with links, bold and italic text read inline.",
            // Emoji: marker steps are characters, offsets UTF-16 units.
            "Emoji take two UTF-16 code units 😀, so offsets must not drift 🚀.",
            "This sentence comes after them.",
            "The end of the test page.",
        ])
        func selectsInBrowser(sentence: String) async throws {
            let readable = try await readable()
            let text = try #require(readable.fullText)
            let target = try Selection(of: sentence, in: text)
            readable.selection = target
            // Applied asynchronously.
            try? await waitUntil(timeout: 2) { browserSelectedText(readable) == sentence }
            #expect(browserSelectedText(readable) == sentence)
            #expect(readable.highlighted == nil)
            #expect(readable.selection == target)
        }

        @Test func selectsUnitEndingInSpace() async throws {
            let readable = try await readable()
            let text = try #require(readable.fullText)
            let sentence = "Snapping first sentence."
            readable.selection = try Selection(of: sentence + " ", in: text)
            try? await waitUntil(timeout: 2) { browserSelectedText(readable) == sentence }
            #expect(browserSelectedText(readable) == sentence)
        }

        @Test func readerSkipsPageNumber() async throws {
            let page = try await readable()
            let text = try #require(page.fullText)
            page.selection = try Selection(of: "Before the page number.", in: text)
            let reader = makeReader()
            let reading = recorder.expect(.reading)
            #expect(reader.start(reading: page))
            try await reading.wait(timeout: 10)
            try await waitUntil(timeout: 10, "reading past the page number") {
                page.selectedText?.trimmingCharacters(in: .whitespacesAndNewlines) == "After the page number."
            }
            #expect(reader.state == .reading)
            let stopped = recorder.expect(.stopped)
            reader.stop()
            try await stopped.wait(timeout: 5)
        }

        @Test func readerPassesFootnoteMarker() async throws {
            let page = try await readable()
            let text = try #require(page.fullText)
            page.selection = try Selection(of: "Noted first sentence.", in: text)
            let reader = makeReader()
            let reading = recorder.expect(.reading)
            #expect(reader.start(reading: page))
            try await reading.wait(timeout: 10)
            try await waitUntil(timeout: 10, "reading past the footnote markers") {
                page.selectedText?.trimmingCharacters(in: .whitespacesAndNewlines) == "Snapping first sentence."
            }
            #expect(reader.state == .reading)
            let stopped = recorder.expect(.stopped)
            reader.stop()
            try await stopped.wait(timeout: 5)
        }

        @Test func readerAdvancesWithBrowserSelection() async throws {
            let page = try await readable()
            let text = try #require(page.fullText)
            let first = try Selection(of: "This page tests reading web content.", in: text)
            page.selection = first
            let reader = makeReader()
            let reading = recorder.expect(.reading)
            #expect(reader.start(reading: page))
            try await reading.wait(timeout: 10)
            try await waitUntil(timeout: 5, "reading to advance") { (page.selection?.lowerBound ?? 0) > first.lowerBound }
            let current = try #require(page.selection)
            #expect(browserSelectedText(page) == page.selectedText?.trimmingCharacters(in: .whitespacesAndNewlines))
            #expect(page.highlighted == nil)
            let stopped = recorder.expect(.stopped)
            reader.stop()
            try await stopped.wait(timeout: 5)
        }
    }

    @MainActor
    @Suite(
        .axTrusted,
        .enabled(if: TestBrowser.isAvailable, "needs Playwright's Chromium: npx playwright install chromium")
    )
    struct ChromiumLayoutTests {
        /// A message in a frame: the frame's web area has the whole page's text.
        @Test func readsFrame() async throws {
            let browser = try TestBrowser.launchTestPage(
                html: """
                    <!doctype html><title>Frame</title><nav><a href="#1">Inbox</a></nav><h2>Kettle news</h2>
                    <iframe sandbox srcdoc="<h1>All about tea</h1><p>First cup</p><p>Second cup. It is hot</p>"></iframe>
                    <p>The end of the test page.</p>
                    """)
            let page = try await TestBrowser.readable(in: browser)
            var found: AXElement?
            try await waitUntil(timeout: 10, "frame") {
                found = findElement(role: .webArea, in: page.handle) { $0 != page.handle }
                return found != nil && page.fullText?.contains("It is hot") == true
            }
            let frame = try #require(try found?.readableElement() as? WebAreaReadableElement)
            let text = try #require(frame.fullText)
            #expect(frame.contentStart == (try Selection(of: "All about tea", in: text)).lowerBound)
            #expect(frame.contentEnd == (try Selection(of: "It is hot", in: text)).upperBound)
            for block in ["All about tea", "First cup", "Second cup. It is hot"] {
                let range = try Selection(of: block, in: text)
                #expect(frame.textBlock(containing: range.lowerBound) == range, "\(block)")
            }
        }

        @Test func readerSelectsInFrame() async throws {
            let browser = try TestBrowser.launchTestPage(
                html: """
                    <!doctype html><title>Frame</title><button onclick="list.textContent='A new kettle is here. '.repeat(40)">Load</button>
                    <div id="list">Old kettle.</div>
                    <iframe sandbox srcdoc="<p>All about tea.</p><p>First cup.</p><p>Second cup.</p><p>Third cup.</p>"></iframe>
                    <p>The end of the test page.</p>
                    """, features: ["MacAccessibilityTextOperation"])
            let page = try await TestBrowser.readable(in: browser)
            var found: AXElement?
            try await waitUntil(timeout: 10, "frame") {
                found = findElement(role: .webArea, in: page.handle) { $0 != page.handle }
                return found != nil && page.fullText?.contains("Third cup.") == true
            }
            let frame = try #require(found)
            func selected() -> String? {
                (try? frame.attribute(.selectedTextMarkerRange)).flatMap { try? frame.attribute(.stringForTextMarkerRange, for: $0) }
            }
            page.beginReading()
            Teardown.add { page.endReading() }
            page.selection = try Selection(of: "First cup.", in: try #require(page.fullText))
            try await waitUntil(timeout: 5, "selection in the frame") { selected() == "First cup." }
            #expect(page.highlighted == nil)
            let button = try #require(findElement(role: AXRole(kAXButtonRole), in: page.handle))
            try button.perform(AXAction(name: kAXPressAction))
            try await waitUntil(timeout: 5, "page to grow") { page.fullText?.contains("new kettle") == true }
            #expect(page.selectedText == "First cup.")
            Defaults[.pauseBetweenUnits] = 1
            let reader = makeSilentReader(recorder: StateRecorder())
            #expect(reader.start(reading: page))
            try await waitUntil(timeout: 10, "reading on in the frame") { selected() == "Third cup." }
            reader.stop()
        }

        /// A rich text editor: its value has line breaks the ranges don't count, and selections are reported late.
        @Test func readsRichTextEditor() async throws {
            let browser = try TestBrowser.launchTestPage(
                html: """
                    <!doctype html><title>Editor</title><p>The end of the test page.</p>
                    <div role="textbox" aria-multiline="true" contenteditable="true"><div>First cup. Second cup.</div><div>Third cup.</div>
                    <ul><li>Milk first.</li></ul><div>Fourth cup.</div></div>
                    """)
            let page = try await TestBrowser.readable(in: browser)
            let box = try #require(findElement(role: .textArea, in: page.handle))
            let editor = try #require(try box.readableElement() as? TextAreaReadableElement)
            let text = try #require(editor.fullText)
            // The browser can add the next line's bullet.
            func selected() -> String? { (try? box.attribute(.selectedText))?.trimmingCharacters(in: .whitespacesAndNewlines.union(["•"])) }
            for sentence in ["First cup.", "Second cup.", "Third cup.", "Milk first.", "Fourth cup."] {
                let selection = try Selection(of: sentence, in: text)
                editor.selection = selection
                #expect(editor.selection == selection)
                try await waitUntil(timeout: 3, "\(sentence) selected") { selected() == sentence }
                #expect(editor.selection == selection)
            }
            editor.selection = Selection(0..<0)
            try await waitUntil(timeout: 3, "caret at the start") { selected()?.isEmpty != false }
            let recorder = StateRecorder()
            let reader = makeSilentReader(recorder: recorder)
            let stopped = recorder.expect(.stopped)
            #expect(reader.start(reading: editor))
            try await stopped.wait(timeout: 15)
        }

        @Test func skipsHiddenText() async throws {
            let browser = try TestBrowser.launchTestPage(
                html: """
                    <!doctype html><title>Hidden</title><p>First cup.</p>
                    <div style="position:absolute;width:1px;height:1px;overflow:hidden;clip-path:inset(50%)">Click to pour</div>
                    <p style="margin-top:4000px">Far below.</p><p>The end of the test page.</p>
                    """)
            let page = try await TestBrowser.readable(in: browser)
            let text = try #require(page.fullText)
            for (unit, isSkipped) in [("First cup.", false), ("Click to pour", true), ("Far below.", false)] {
                #expect(page.isSkipped(try Selection(of: unit, in: text)) == isSkipped, "\(unit)")
            }
        }

        @Test func skipsButtons() async throws {
            let browser = try TestBrowser.launchTestPage(
                html: """
                    <!doctype html><title>Buttons</title><p>First cup.</p><div><button>Pour tea</button></div><textarea>Dear kettle</textarea><h2><button>Is it hot?</button></h2><p>The end of the test page.</p>
                    """)
            let page = try await TestBrowser.readable(in: browser)
            let text = try #require(page.fullText)
            for (unit, isSkipped) in [
                ("First cup.", false), ("Pour tea", true), ("Dear kettle", true), ("Is it hot?", false), ("The end of the test page.", false),
            ] {
                #expect(page.isSkipped(try Selection(of: unit, in: text)) == isSkipped, "\(unit)")
            }
        }

        @Test func readsAroundEmptyMessageBox() async throws {
            let browser = try TestBrowser.launchTestPage(
                html: """
                    <!doctype html><title>Chat</title><main><p>The tea is ready.</p><p>Bring a cup.</p><p>The end of the test page.</p>
                    <div id="box" role="textbox" aria-multiline="true" contenteditable="true"></div></main><script>box.focus()</script>
                    """)
            let page = try await TestBrowser.readable(in: browser)
            let box = try #require(findElement(role: .textArea, in: page.handle))
            let recorder = StateRecorder()
            let reader = makeSilentReader(recorder: recorder)
            #expect(reader.start(reading: .element(box, fromFocused: false)))
            #expect(reader.readable is WebAreaReadableElement)
            #expect(reader.spokenText?.text == "The tea is ready.")
            reader.stop()
        }
    }
}
