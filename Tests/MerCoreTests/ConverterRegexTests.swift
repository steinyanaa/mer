import AppKit
import Foundation
import XCTest
@testable import MerCore

final class ConverterRegexTests: XCTestCase {

    // MARK: - String precompiled regex helpers

    func testStringRegexHelpersWithUnicodeAndEmptyMatches() {
        let heading = NSRegularExpression.compiled(#"^(#{1,6})\s+(.*)$"#)
        let match = "### 标题 🚀".firstMatch(heading)
        XCTAssertEqual(match, ["### 标题 🚀", "###", "标题 🚀"])
        XCTAssertNil("".firstMatch(heading))
        XCTAssertNil("plain text".firstMatch(heading))

        let optionalGroup = NSRegularExpression.compiled(#"^([a-z]+)?(\d+)$"#)
        XCTAssertEqual("42".firstMatch(optionalGroup), ["42", "", "42"])

        let cueSettings = NSRegularExpression.compiled(#"(?<=\d{3})\s+[a-z].*$"#)
        var line = "00:01:02,500 --> 00:01:04,750 align:start position:0%"
        if let range = line.firstMatchRange(cueSettings) {
            line.removeSubrange(range)
        }
        XCTAssertEqual(line, "00:01:02,500 --> 00:01:04,750")
        XCTAssertNil("00:01:02,500 --> 00:01:04,750".firstMatchRange(cueSettings))

        let emptyMatchRegex = NSRegularExpression.compiled(#"^"#)
        let emptyRange = "abc".firstMatchRange(emptyMatchRegex)
        XCTAssertNotNil(emptyRange)
        XCTAssertEqual(emptyRange?.isEmpty, true)
        XCTAssertTrue("abc".matches(emptyMatchRegex))

        let tagRegex = NSRegularExpression.compiled("<[^>]+>")
        XCTAssertEqual("<i>你好</i> <b>🌍</b>".replacingMatches(of: tagRegex, with: ""), "你好 🌍")
        XCTAssertEqual("".replacingMatches(of: tagRegex, with: ""), "")
    }

    // MARK: - MarkdownRenderer

    func testMarkdownRendererHTMLAndInlineEquivalence() {
        let md = """
        # Title & <Check>
        ## Subtitle 🚀
        ---
        > Quoted **bold** and _italic_ with `code`
        - First [Mer](https://example.com)
        * Second ![Logo](logo.png)
        + Third ~~old~~ and __strong__ and *em*
        1. Step one with snake_case_id
        2) Step two

        ```
        let x = 1 < 2
        ```

        Final paragraph
        continued line.
        """

        let expected = """
        <!DOCTYPE html><html><head><meta charset="utf-8"><title>Doc &amp; 1</title></head><body>
        <h1>Title &amp; &lt;Check&gt;</h1>
        <h2>Subtitle 🚀</h2>
        <hr/>
        <blockquote>Quoted <strong>bold</strong> and <em>italic</em> with <code>code</code></blockquote>
        <ul>
        <li>First <a href="https://example.com">Mer</a></li>
        <li>Second <img alt="Logo" src="logo.png"/></li>
        <li>Third <del>old</del> and <strong>strong</strong> and <em>em</em></li>
        </ul>
        <ol>
        <li>Step one with snake_case_id</li>
        <li>Step two</li>
        </ol>
        <pre><code>let x = 1 &lt; 2</code></pre>
        <p>Final paragraph continued line.</p>
        </body></html>
        """

        XCTAssertEqual(MarkdownRenderer.html(md, title: "Doc & 1"), expected)
        XCTAssertEqual(
            MarkdownRenderer.inline("![alt](a.png) [link](b) `c` **b1** __b2__ *i1* _i2_ a_b_c ~~del~~"),
            "<img alt=\"alt\" src=\"a.png\"/> <a href=\"b\">link</a> <code>c</code> <strong>b1</strong> <strong>b2</strong> <em>i1</em> <em>i2</em> a_b_c <del>del</del>"
        )
    }

    // MARK: - RichText

    func testRichTextParagraphsListMarkersAndHeadings() {
        let attributed = NSMutableAttributedString()
        let titleAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 22)]
        let bodyAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12)]

        attributed.append(NSAttributedString(string: "Overview\n", attributes: titleAttrs))
        attributed.append(NSAttributedString(string: "Body paragraph with 2026 details.\n", attributes: bodyAttrs))
        attributed.append(NSAttributedString(string: "•\tFirst bullet 🚀\n", attributes: bodyAttrs))
        attributed.append(NSAttributedString(string: "\t\t- Nested bullet\n", attributes: bodyAttrs))
        attributed.append(NSAttributedString(string: "1\tFirst numbered\n", attributes: bodyAttrs))
        attributed.append(NSAttributedString(string: "2. Second numbered\n", attributes: bodyAttrs))
        attributed.append(NSAttributedString(string: "3) Third numbered\n", attributes: bodyAttrs))
        attributed.append(NSAttributedString(string: "2026 is not a list item\n", attributes: bodyAttrs))

        let paras = RichText.paragraphs(from: attributed)
        XCTAssertEqual(paras.count, 8)
        XCTAssertEqual(paras[0].kind, .heading(1))
        XCTAssertEqual(paras[0].plain.trimmingCharacters(in: .whitespaces), "Overview")
        XCTAssertEqual(paras[1].kind, .body)
        XCTAssertEqual(paras[2].kind, .bullet)
        XCTAssertEqual(paras[2].plain.trimmingCharacters(in: .whitespaces), "First bullet 🚀")
        XCTAssertEqual(paras[3].kind, .bullet)
        XCTAssertEqual(paras[3].indent, 1)
        XCTAssertEqual(paras[3].plain.trimmingCharacters(in: .whitespaces), "Nested bullet")
        XCTAssertEqual(paras[4].kind, .numbered(1))
        XCTAssertEqual(paras[4].plain.trimmingCharacters(in: .whitespaces), "First numbered")
        XCTAssertEqual(paras[5].kind, .numbered(2))
        XCTAssertEqual(paras[5].plain.trimmingCharacters(in: .whitespaces), "Second numbered")
        XCTAssertEqual(paras[6].kind, .numbered(3))
        XCTAssertEqual(paras[6].plain.trimmingCharacters(in: .whitespaces), "Third numbered")
        XCTAssertEqual(paras[7].kind, .body)
    }

    // MARK: - DOCXReader

    func testDOCXReaderHeadingLevelAndParagraphs() async throws {
        let styles: [String: DOCXReader.StyleInfo] = [
            "Heading1": DOCXReader.StyleInfo(name: "heading 1", basedOn: "Normal", outline: 0),
            "Heading3Compact": DOCXReader.StyleInfo(name: "Heading3", basedOn: "Normal", outline: nil),
            "DocTitle": DOCXReader.StyleInfo(name: "Title", basedOn: "Normal", outline: nil),
            "DocSubtitle": DOCXReader.StyleInfo(name: "Subtitle", basedOn: "Normal", outline: nil),
            "OutlineOnly": DOCXReader.StyleInfo(name: "CustomSection", basedOn: "Normal", outline: 3),
            "ChildHeading": DOCXReader.StyleInfo(name: "CustomChild", basedOn: "Heading1", outline: nil),
            "Normal": DOCXReader.StyleInfo(name: "Normal", basedOn: "", outline: nil),
        ]

        XCTAssertEqual(DOCXReader.headingLevel("Heading1", in: styles), 1)
        XCTAssertEqual(DOCXReader.headingLevel("Heading3Compact", in: styles), 3)
        XCTAssertEqual(DOCXReader.headingLevel("DocTitle", in: styles), 1)
        XCTAssertEqual(DOCXReader.headingLevel("DocSubtitle", in: styles), 2)
        XCTAssertEqual(DOCXReader.headingLevel("OutlineOnly", in: styles), 4)
        XCTAssertEqual(DOCXReader.headingLevel("ChildHeading", in: styles), 1)
        XCTAssertNil(DOCXReader.headingLevel("Normal", in: styles))
        XCTAssertNil(DOCXReader.headingLevel("Missing", in: styles))

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("mer-docx-test-\(UUID().uuidString).docx")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let attributed = NSMutableAttributedString()
        attributed.append(NSAttributedString(string: "Quarterly Report\n", attributes: [.font: NSFont.systemFont(ofSize: 22)]))
        attributed.append(NSAttributedString(string: "Summary paragraph.\n", attributes: [.font: NSFont.systemFont(ofSize: 12)]))
        attributed.append(NSAttributedString(string: "•\tBullet item\n", attributes: [.font: NSFont.systemFont(ofSize: 12)]))
        try await DOCXWriter.write(attributed, to: tmp)

        let paras = await DOCXReader.paragraphs(from: tmp)
        XCTAssertEqual(paras.count, 3)
        XCTAssertEqual(paras[0].kind, .heading(1))
        XCTAssertEqual(paras[0].plain.trimmingCharacters(in: .whitespaces), "Quarterly Report")
        XCTAssertEqual(paras[1].kind, .body)
        XCTAssertEqual(paras[1].plain.trimmingCharacters(in: .whitespaces), "Summary paragraph.")
        XCTAssertEqual(paras[2].kind, .bullet)
        XCTAssertEqual(paras[2].plain.trimmingCharacters(in: .whitespaces), "Bullet item")
    }

    // MARK: - SubtitleEngine

    func testSubtitleEngineConversions() {
        let srt = """
        1
        00:00:01,250 --> 00:00:03,500
        Hello, world!

        2
        00:00:04,000 --> 00:00:06,750
        <i>Second</i> cue 🌍
        """

        let expectedVTT = """
        WEBVTT

        1
        00:00:01.250 --> 00:00:03.500
        Hello, world!

        2
        00:00:04.000 --> 00:00:06.750
        <i>Second</i> cue 🌍
        """
        XCTAssertEqual(SubtitleEngine.srtToVTT(srt), expectedVTT)

        let vtt = """
        WEBVTT

        01:02.500 --> 01:05.750 align:start position:10%
        First cue

        00:01:06.000 --> 00:01:08.250 line:80%
        <b>Second</b> cue
        """

        let expectedSRT = """
        1
        00:01:02,500 --> 00:01:05,750
        First cue

        2
        00:01:06,000 --> 00:01:08,250
        <b>Second</b> cue
        """
        XCTAssertEqual(SubtitleEngine.vttToSRT(vtt), expectedSRT + "\n")
        XCTAssertEqual(SubtitleEngine.toPlain(vtt), "First cue\nSecond cue\n")
        XCTAssertEqual(SubtitleEngine.toPlain(srt), "Hello, world!\nSecond cue 🌍\n")
    }

    // MARK: - Concurrency regression

    func testConcurrentConversionsAreDeterministic() async {
        let md = "# Heading\n- **Bold** [Link](https://example.com)\n1. _Item_ `code`\n> Quote ~~old~~\n"
        let srt = "1\n00:00:01,000 --> 00:00:02,500\n<i>Line</i>\n"
        let vtt = "WEBVTT\n\n01:02.500 --> 01:04.000 align:start\n<b>Hello</b>\n"
        let styles: [String: DOCXReader.StyleInfo] = [
            "Child": DOCXReader.StyleInfo(name: "Sub", basedOn: "H2", outline: nil),
            "H2": DOCXReader.StyleInfo(name: "heading 2", basedOn: "Normal", outline: nil),
        ]

        let expectedHTML = MarkdownRenderer.html(md, title: "Concurrent")
        let expectedVTT = SubtitleEngine.srtToVTT(srt)
        let expectedSRT = SubtitleEngine.vttToSRT(vtt)
        let expectedPlain = SubtitleEngine.toPlain(vtt)
        let expectedHeading = DOCXReader.headingLevel("Child", in: styles)

        await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<4 {
                group.addTask {
                    for _ in 0..<50 {
                        if MarkdownRenderer.html(md, title: "Concurrent") != expectedHTML { return false }
                        if SubtitleEngine.srtToVTT(srt) != expectedVTT { return false }
                        if SubtitleEngine.vttToSRT(vtt) != expectedSRT { return false }
                        if SubtitleEngine.toPlain(vtt) != expectedPlain { return false }
                        if DOCXReader.headingLevel("Child", in: styles) != expectedHeading { return false }
                    }
                    return true
                }
            }
            for await ok in group {
                XCTAssertTrue(ok)
            }
        }
    }

    // MARK: - Benchmark

    func testPrecompiledRegexBenchmarkShowsSpeedup() {
        let markdownLines = (0..<10_000).map { i -> String in
            switch i % 5 {
            case 0: return "## Heading \(i) with **bold** and `code`"
            case 1: return "- Bullet \(i) with [link](https://example.com/\(i))"
            case 2: return "\(i). Ordered _item_ ~~old~~"
            case 3: return "> Quote \(i) *emphasis*"
            default: return "Plain paragraph \(i) with __strong__ and ![img](pic.png)"
            }
        }
        let markdownInput = markdownLines.joined(separator: "\n")

        let richTextInput = NSMutableAttributedString()
        let bodyFont = NSFont.systemFont(ofSize: 12)
        for i in 0..<5_000 {
            let line: String
            switch i % 3 {
            case 0: line = "•\tBullet paragraph \(i)\n"
            case 1: line = "\(i + 1). Numbered paragraph \(i)\n"
            default: line = "Regular body paragraph \(i)\n"
            }
            richTextInput.append(NSAttributedString(string: line, attributes: [.font: bodyFont]))
        }

        let docxStyles: [String: DOCXReader.StyleInfo] = [
            "L3": DOCXReader.StyleInfo(name: "Custom3", basedOn: "L2", outline: nil),
            "L2": DOCXReader.StyleInfo(name: "Custom2", basedOn: "L1", outline: nil),
            "L1": DOCXReader.StyleInfo(name: "heading 2", basedOn: "Normal", outline: nil),
            "Normal": DOCXReader.StyleInfo(name: "Normal", basedOn: "", outline: nil),
        ]

        let subtitleInput = (0..<10_000).map { i in
            let sec = i % 60
            let min = (i / 60) % 60
            let t = String(format: "%02d:%02d.125 --> %02d:%02d.875 align:start", min, sec, min, sec)
            return "\(t)\n<i>Subtitle cue \(i)</i>"
        }.joined(separator: "\n\n")
        let vttInput = "WEBVTT\n\n" + subtitleInput

        // Measure precompiled implementation
        let precompiledStart = Date().timeIntervalSinceReferenceDate
        let precompiledHTML = MarkdownRenderer.html(markdownInput, title: "Bench")
        let precompiledParas = RichText.paragraphs(from: richTextInput)
        var precompiledHeadings = 0
        for i in 0..<5_000 {
            if let level = DOCXReader.headingLevel(i % 2 == 0 ? "L3" : "Normal", in: docxStyles) {
                precompiledHeadings += level
            }
        }
        let precompiledSRT = SubtitleEngine.vttToSRT(vttInput)
        let precompiledPlain = SubtitleEngine.toPlain(vttInput)
        let precompiledElapsed = Date().timeIntervalSinceReferenceDate - precompiledStart

        // Measure baseline (per-call regex compilation) on the exact same inputs
        let baselineStart = Date().timeIntervalSinceReferenceDate
        let baselineHTML = Self.baselineMarkdownHTML(markdownInput, title: "Bench")
        let baselineRichMarkerCount = Self.baselineRichTextMarkerCount(richTextInput.string)
        var baselineHeadings = 0
        for i in 0..<5_000 {
            if let level = Self.baselineDOCXHeadingLevel(i % 2 == 0 ? "L3" : "Normal", in: docxStyles) {
                baselineHeadings += level
            }
        }
        let baselineSRT = Self.baselineVTTToSRT(vttInput)
        let baselinePlain = Self.baselineToPlain(vttInput)
        let baselineElapsed = Date().timeIntervalSinceReferenceDate - baselineStart

        // Byte-for-byte output identity
        XCTAssertEqual(precompiledHTML, baselineHTML)
        XCTAssertEqual(precompiledParas.count, 5_000)
        let precompiledRichMarkerCount = precompiledParas.filter {
            switch $0.kind {
            case .bullet, .numbered: return true
            default: return false
            }
        }.count
        XCTAssertEqual(precompiledRichMarkerCount, baselineRichMarkerCount)
        XCTAssertEqual(precompiledHeadings, baselineHeadings)
        XCTAssertEqual(precompiledSRT, baselineSRT)
        XCTAssertEqual(precompiledPlain, baselinePlain)

        print(String(
            format: "Regex benchmark — baseline: %.3fs, precompiled: %.3fs (%.2fx faster)",
            baselineElapsed, precompiledElapsed, baselineElapsed / max(precompiledElapsed, 0.0001)
        ))
        XCTAssertLessThan(precompiledElapsed, baselineElapsed)
    }

    // MARK: - Baseline (uncompiled) reference implementations for benchmark comparison

    private static func baselineMarkdownHTML(_ source: String, title: String) -> String {
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var out: [String] = []
        var paragraph: [String] = []
        var listKind: String?
        var inCode = false
        var code: [String] = []

        func flushParagraph() {
            if !paragraph.isEmpty { out.append("<p>\(baselineInline(paragraph.joined(separator: " ")))</p>"); paragraph = [] }
        }
        func closeList() {
            if let k = listKind { out.append("</\(k)>"); listKind = nil }
        }

        for raw in lines {
            if raw.hasPrefix("```") {
                if inCode {
                    out.append("<pre><code>\(MarkdownRenderer.escape(code.joined(separator: "\n")))</code></pre>")
                    code = []; inCode = false
                } else { flushParagraph(); closeList(); inCode = true }
                continue
            }
            if inCode { code.append(raw); continue }

            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { flushParagraph(); closeList(); continue }

            if let m = line.firstMatch(#"^(#{1,6})\s+(.*)$"#) {
                flushParagraph(); closeList()
                out.append("<h\(m[1].count)>\(baselineInline(m[2]))</h\(m[1].count)>")
            } else if line.firstMatch(#"^(\*{3,}|-{3,}|_{3,})$"#) != nil {
                flushParagraph(); closeList(); out.append("<hr/>")
            } else if let m = line.firstMatch(#"^>\s?(.*)$"#) {
                flushParagraph(); closeList(); out.append("<blockquote>\(baselineInline(m[1]))</blockquote>")
            } else if let m = line.firstMatch(#"^[-*+]\s+(.*)$"#) {
                flushParagraph()
                if listKind != "ul" { closeList(); out.append("<ul>"); listKind = "ul" }
                out.append("<li>\(baselineInline(m[1]))</li>")
            } else if let m = line.firstMatch(#"^\d+[.)]\s+(.*)$"#) {
                flushParagraph()
                if listKind != "ol" { closeList(); out.append("<ol>"); listKind = "ol" }
                out.append("<li>\(baselineInline(m[1]))</li>")
            } else {
                closeList(); paragraph.append(line)
            }
        }
        if inCode { out.append("<pre><code>\(MarkdownRenderer.escape(code.joined(separator: "\n")))</code></pre>") }
        flushParagraph(); closeList()
        return """
        <!DOCTYPE html><html><head><meta charset="utf-8"><title>\(MarkdownRenderer.escape(title))</title></head><body>
        \(out.joined(separator: "\n"))
        </body></html>
        """
    }

    private static func baselineInline(_ text: String) -> String {
        var s = MarkdownRenderer.escape(text)
        let rules: [(String, String)] = [
            (#"!\[([^\]]*)\]\(([^)]+)\)"#, "<img alt=\"$1\" src=\"$2\"/>"),
            (#"\[([^\]]+)\]\(([^)]+)\)"#, "<a href=\"$2\">$1</a>"),
            (#"`([^`]+)`"#, "<code>$1</code>"),
            (#"\*\*([^*]+)\*\*"#, "<strong>$1</strong>"),
            (#"__([^_]+)__"#, "<strong>$1</strong>"),
            (#"\*([^*]+)\*"#, "<em>$1</em>"),
            (#"(?<![A-Za-z0-9])_([^_]+)_(?![A-Za-z0-9])"#, "<em>$1</em>"),
            (#"~~([^~]+)~~"#, "<del>$1</del>"),
        ]
        for (pattern, template) in rules {
            s = s.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        return s
    }

    private static func baselineRichTextMarkerCount(_ text: String) -> Int {
        var count = 0
        for line in text.components(separatedBy: "\n") where !line.isEmpty {
            let marker = line.firstMatch(#"^\s*([•◦▪●‣\-\*–·])[\t ]+"#) ?? line.firstMatch(#"^\s*(\d+[.)]?)(?:\t|[.)] +)"#)
            if marker != nil { count += 1 }
        }
        return count
    }

    private static func baselineDOCXHeadingLevel(_ id: String, in styles: [String: DOCXReader.StyleInfo]) -> Int? {
        var current = id
        for _ in 0..<6 {
            guard let s = styles[current] else { return nil }
            let n = s.name.lowercased()
            if let m = n.firstMatch(#"^heading\s*([1-9])$"#) { return Int(m[1]) }
            if n == "title" { return 1 }
            if n == "subtitle" { return 2 }
            if let o = s.outline { return min(o + 1, 6) }
            if s.basedOn.isEmpty { return nil }
            current = s.basedOn
        }
        return nil
    }

    private static func baselineVTTToSRT(_ vtt: String) -> String {
        let timeLine = #"(\d{1,2}:)?\d{2}:\d{2}[,.]\d{3}\s+-->\s+(\d{1,2}:)?\d{2}:\d{2}[,.]\d{3}"#
        var cues: [(String, [String])] = []
        for block in vtt.components(separatedBy: "\n\n") {
            let lines = block.components(separatedBy: "\n").filter { !$0.isEmpty }
            guard let ti = lines.firstIndex(where: { $0.range(of: timeLine, options: .regularExpression) != nil }) else { continue }
            var time = lines[ti].replacingOccurrences(of: ".", with: ",")
            if let r = time.range(of: #"(?<=\d{3})\s+[a-z].*$"#, options: .regularExpression) { time.removeSubrange(r) }
            time = time.replacingOccurrences(of: #"(?<![\d:])(\d{2}:\d{2},\d{3})"#, with: "00:$1", options: .regularExpression)
            cues.append((time, Array(lines[(ti + 1)...])))
        }
        return cues.enumerated().map { "\($0.offset + 1)\n\($0.element.0)\n\($0.element.1.joined(separator: "\n"))\n" }
            .joined(separator: "\n")
    }

    private static func baselineToPlain(_ text: String) -> String {
        let timeLine = #"(\d{1,2}:)?\d{2}:\d{2}[,.]\d{3}\s+-->\s+(\d{1,2}:)?\d{2}:\d{2}[,.]\d{3}"#
        var lines: [String] = []
        for line in text.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty || t == "WEBVTT" || Int(t) != nil || t.range(of: timeLine, options: .regularExpression) != nil { continue }
            lines.append(t.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
