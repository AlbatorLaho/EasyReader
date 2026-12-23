import AppKit
import Foundation
import WebKit

/// A `WKWebView` test page in its own process (in-process AX on a web view blocks on our main run loop), built by `launch()` with `swiftc`.
enum WebTestPage {
    static let title = "EasyReader Web Test Page"

    static let html = """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <title>EasyReader Test Page</title>
        <style>
          body { font: 20px/1.5 -apple-system, sans-serif; max-width: 40em; margin: 2em auto; padding: 0 1em; }
          textarea { width: 100%; height: 6em; font: inherit; }
          .page-number::after { content: attr(data-page); float: right; }
          .note::before { content: attr(data-value); }
        </style>
        </head>
        <body>
        <header><nav><a href="https://example.com">Home</a> <a href="https://example.com">About</a></nav></header>
        <main>
        <h1>EasyReader test page</h1>
        <p>This page tests reading web content. Select a sentence, then press the start shortcut.
        Reading should continue sentence by sentence, with <a href="https://example.com">links</a>,
        <b>bold</b> and <i>italic</i> text read inline.</p>
        <p>Emoji take two UTF-16 code units 😀, so offsets must not drift 🚀. This sentence comes after them.</p>
        <p style="width: 0">Narrow <a href="https://example.com">link</a> wraps here.</p>
        <ul style="display: flex; gap: 1em; list-style: none; padding: 0"><li>First item</li><li>Second item</li></ul>
        <ul><li>Bulleted one</li><li>Bulleted <b>two</b></li></ul>
        <table><tr><td>Row one</td><td>cell B</td></tr><tr><td>Row two</td><td>cell D</td></tr></table>
        <h2>A text area inside the page</h2>
        <textarea>Text area sentence one. Text area sentence two.</textarea>
        <h2>Scrolling</h2>
        \((1...40).map { "<p>Paragraph \($0) of filler text to make the page scroll. It has two sentences.</p>" }.joined(separator: "\n"))
        <nav aria-label="Pages"><a href="https://example.com">Previous page</a> <a href="https://example.com">Next page</a></nav>
        <div id="guarded"><p>Guarded first paragraph.</p><p>Guarded second paragraph.</p></div>
        <p>Before the page number.</p><span class="page-number" data-page="42"></span><p>After the page number.</p>
        <ul><li><p>Item paragraph one.</p></li><li><p>Item paragraph two.</p></li></ul>
        <p>This sentence runs on <span class="page-number" data-page="43"></span>past a page number. It ends here.</p>
        <p id="noted">Noted first sentence.<a href="https://example.com"><sup class="note" data-value="3"></sup></a> Noted second sentence. Noted third sentence.<a href="https://example.com"><sup class="note" data-value="4"></sup></a></p>
        <p id="snapping">Snapping first sentence. Snapping second sentence.</p>
        <script>
          document.addEventListener("selectionchange", () => {
            for (const note of document.querySelectorAll("#noted sup")) note.replaceWith(note.cloneNode());
            const selection = getSelection();
            if (selection.rangeCount == 0 || selection.isCollapsed) return;
            const paragraph = node => (node.nodeType == 1 ? node : node.parentElement).closest("#guarded p");
            const anchor = paragraph(selection.anchorNode), focus = paragraph(selection.focusNode);
            if ((anchor || focus) && anchor != focus) selection.removeAllRanges();
            const node = selection.focusNode;
            if (node.nodeType != 3 || !node.parentElement.closest("#snapping")) return;
            let end = selection.focusOffset;
            while (end < node.data.length && !/\\s/.test(node.data[end])) end++;
            if (end != selection.focusOffset) selection.extend(node, end);
          });
        </script>
        <p>The end of the test page.</p>
        </main>
        <footer>Page footer.</footer>
        </body>
        </html>
        """

    /// Argument: the page at full height in a scroll view around it.
    static let inOuterScrollView = "in-outer-scroll-view"
    /// Argument: the HTML after it instead of `html`.
    static let otherHTML = "html"

    @MainActor
    static func run() -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let window = NSWindow(
            contentRect: NSRect(x: 200, y: 200, width: 600, height: 500),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = title
        let webView = WKWebView(frame: window.contentView?.bounds ?? .zero)
        if CommandLine.arguments.contains(inOuterScrollView) {
            webView.frame.size.height = 5000
            let scrollView = NSScrollView(frame: webView.frame)
            scrollView.hasVerticalScroller = true
            scrollView.documentView = webView
            window.contentView = scrollView
        } else {
            window.contentView = webView
        }
        let other = CommandLine.arguments.firstIndex(of: otherHTML).map { CommandLine.arguments[$0 + 1] }
        webView.loadHTMLString(other ?? html, baseURL: nil)
        window.makeKeyAndOrderFront(nil)
        app.run()
        exit(0)
    }

    private struct BuildFailed: Error, CustomStringConvertible {
        let output: String
        var description: String { "building the web test page failed:\n\(output)" }
    }

    /// Builds the fixture executable (once per source version) and starts it.
    static func launch(arguments: [String] = []) throws -> Process {
        let process = Process()
        process.executableURL = try executable()
        process.arguments = arguments
        try process.run()
        return process
    }

    private static func executable(source: String = #filePath) throws -> URL {
        let sourceURL = URL(fileURLWithPath: source)
        let modified = (try? sourceURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("EasyReaderWebTestPage-\(Int(modified.timeIntervalSince1970))")
        let executable = directory.appendingPathComponent("WebTestPage")
        if FileManager.default.isExecutableFile(atPath: executable.path) { return executable }

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let main = directory.appendingPathComponent("main.swift")
        try "WebTestPage.run()\n".write(to: main, atomically: true, encoding: .utf8)
        let build = Process()
        build.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        build.arguments = ["swiftc", "-swift-version", "6", sourceURL.path, main.path, "-o", executable.path]
        let pipe = Pipe()
        build.standardOutput = pipe
        build.standardError = pipe
        try build.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        build.waitUntilExit()
        guard build.terminationStatus == 0 else { throw BuildFailed(output: output) }
        return executable
    }
}
