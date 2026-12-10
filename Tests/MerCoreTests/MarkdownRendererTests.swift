import XCTest
@testable import MerCore

final class MarkdownRendererTests: XCTestCase {
    func testEscapeQuotesAndSpecialCharacters() {
        let escaped = MarkdownRenderer.escape(#"a & b < c > d "e" 'f'"#)
        XCTAssertEqual(escaped, "a &amp; b &lt; c &gt; d &quot;e&quot; &#39;f&#39;")
    }

    func testImageAltAttributeEscapesDoubleQuotes() {
        let md = #"![label" data-injected="1](placeholder.png)"#
        let html = MarkdownRenderer.html(md, title: "Test")
        let xhtml = MarkdownRenderer.bodyXHTML(md)

        let expected = #"<p><img alt="label&quot; data-injected=&quot;1" src="placeholder.png"/></p>"#
        XCTAssertTrue(html.contains(expected), "Unexpected HTML: \(html)")
        XCTAssertEqual(xhtml, expected)
        XCTAssertFalse(html.contains(#"data-injected="1""#))
    }

    func testLinkHrefAttributeEscapesDoubleQuotes() {
        let md = #"[link](https://example.com" data-injected="1)"#
        let html = MarkdownRenderer.html(md, title: "Test")
        let xhtml = MarkdownRenderer.bodyXHTML(md)

        let expected = #"<p><a href="https://example.com&quot; data-injected=&quot;1">link</a></p>"#
        XCTAssertTrue(html.contains(expected), "Unexpected HTML: \(html)")
        XCTAssertEqual(xhtml, expected)
        XCTAssertFalse(html.contains(#"data-injected="1""#))
    }

    func testDisallowedLinkSchemesRenderPlainText() {
        let cases = [
            "[click](javascript:void(0))",
            "[click](  JaVaScRiPt:void(0))",
            "[click](java\tscript:void(0))",
            "[click](\u{0001}javascript:void(0))",
            "[click](vbscript:msgbox(1))",
            "[click](data:text/html,<script>alert(1)</script>)",
            "[click](file:///etc/passwd)",
            "[click](//evil.example/path)",
        ]

        for md in cases {
            let html = MarkdownRenderer.html(md, title: "Test")
            let xhtml = MarkdownRenderer.bodyXHTML(md)
            XCTAssertFalse(html.contains("<a "), "Expected no <a> tag for \(md), got: \(html)")
            XCTAssertEqual(xhtml, "<p>click</p>", "Expected plain text for \(md), got: \(xhtml)")
        }
    }

    func testDisallowedImageSchemesRenderPlainAltText() {
        let cases = [
            "![pic](javascript:void(0))",
            "![pic](data:image/svg+xml,<svg onload=alert(1)>)",
            "![pic](file:///etc/passwd)",
            "![pic](mailto:user@example.com)",
            "![pic](//evil.example/pixel.png)",
        ]

        for md in cases {
            let html = MarkdownRenderer.html(md, title: "Test")
            let xhtml = MarkdownRenderer.bodyXHTML(md)
            XCTAssertFalse(html.contains("<img "), "Expected no <img> tag for \(md), got: \(html)")
            XCTAssertEqual(xhtml, "<p>pic</p>", "Expected plain alt text for \(md), got: \(xhtml)")
        }
    }

    func testAllowedLinksAndQueryStringsAreNotDoubleEscaped() {
        let md = "[ok](https://example.com/path?a=1&b=2) and [anchor](#section-1) and [mail](mailto:hi@example.com)"
        let html = MarkdownRenderer.html(md, title: "Test")
        let xhtml = MarkdownRenderer.bodyXHTML(md)

        let expected = #"<p><a href="https://example.com/path?a=1&amp;b=2">ok</a> and <a href="#section-1">anchor</a> and <a href="mailto:hi@example.com">mail</a></p>"#
        XCTAssertTrue(html.contains(expected), "Unexpected HTML: \(html)")
        XCTAssertEqual(xhtml, expected)
        XCTAssertFalse(html.contains("&amp;amp;"))
    }

    func testAllowImagesFalseStripsImagesForTextutil() {
        let md = "![diagram](https://example.com/diagram.png) and ![local](photo.png)"
        let html = MarkdownRenderer.html(md, title: "Test", allowImages: false)

        XCTAssertFalse(html.contains("<img "))
        XCTAssertTrue(html.contains("<p>diagram and local</p>"))
    }

    func testTitleEscapesQuotes() {
        let html = MarkdownRenderer.html("Hello", title: #"My "Doc" & 'Notes'"#)
        XCTAssertTrue(html.contains("<title>My &quot;Doc&quot; &amp; &#39;Notes&#39;</title>"))
    }

    func testStandardMarkdownFormattingPreserved() {
        let md = """
        # Heading

        A **bold**, *italic*, `code`, and ~~strike~~ line.

        - Item 1
        - Item 2
        """
        let xhtml = MarkdownRenderer.bodyXHTML(md)
        XCTAssertTrue(xhtml.contains("<h1>Heading</h1>"))
        XCTAssertTrue(xhtml.contains("<strong>bold</strong>"))
        XCTAssertTrue(xhtml.contains("<em>italic</em>"))
        XCTAssertTrue(xhtml.contains("<code>code</code>"))
        XCTAssertTrue(xhtml.contains("<del>strike</del>"))
        XCTAssertTrue(xhtml.contains("<ul>\n<li>Item 1</li>\n<li>Item 2</li>\n</ul>"))
    }
}
