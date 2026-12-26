import Foundation
import Testing
@testable import LumenCore

@Suite struct MathTextTests {
    @Test func formulasAreFoundAndPricesAreNot() {
        let found = InlineMath.extract(#"With $r = 0.005$ and \(n^2\), it costs $5 and $10, or US$20 a month."#)
        #expect(found.formulas.map(\.latex) == ["r = 0.005", "n^2"])
        #expect(found.text == "With \u{FFFC} and \u{FFFC}, it costs $5 and $10, or US$20 a month.")
        #expect(InlineMath.extract("**Area: $\\pi r^2$**").text == "**Area: \u{FFFC}**")
        #expect(InlineMath.extract("Run `echo $HOME $PATH` now").formulas.isEmpty)
        #expect(InlineMath.extract("``a ` $x$ b`` $y$").formulas.map(\.latex) == ["y"])
        #expect(InlineMath.extract(#"\$5 and \$6"#).formulas.isEmpty)
        #expect(InlineMath.extract("Pay $5 for the US$").formulas.isEmpty)
        #expect(InlineMath.extract("$x").formulas.isEmpty)
        #expect(InlineMath.extract("$ x $").formulas.isEmpty)
        #expect(InlineMath.extract("\\").text == "\\")
        #expect(InlineMath.extract("$2x + 3$").formulas.map(\.latex) == ["2x + 3"])
    }

    @Test func formulasOnTheirOwnLineBecomeBlocks() {
        #expect(MarkdownBlocks.parse("So:\n$$\nM = P\n\\frac{r}{n}\n$$\nDone") == [
            .paragraph("So:"), .math("M = P\n\\frac{r}{n}", closed: true), .paragraph("Done")])
        #expect(MarkdownBlocks.parse("\\[ x^2 \\].") == [.math("x^2", closed: true)])
        #expect(MarkdownBlocks.parse("\\begin{align}\na &= b\n\\end{align}") == [.math("\\begin{align}a &= b\\end{align}", closed: true)])
        #expect(MarkdownBlocks.parse("```math\n$$x$$\n```") == [.math("x", closed: true)])
        #expect(MarkdownBlocks.parse("$$x$$ is the answer") == [.paragraph("$$x$$ is the answer")])
        #expect(MarkdownBlocks.parse("\\begin{verbatim}\nx") == [.paragraph("\\begin{verbatim}\nx")])
    }

    @Test func anUnfinishedFormulaNeverSwallowsTheReply() {
        #expect(MarkdownBlocks.parse("$$\nx = 1\n\nNext words") == [.math("x = 1", closed: false), .paragraph("Next words")])
        #expect(MarkdownBlocks.parse("$$") == [.math("", closed: false)])
    }

    @Test func formulasStayWithTheirListItem() {
        #expect(MarkdownBlocks.parse("1. First\n   $$x^2$$\n2. Second") == [.list(ordered: true, items: [
            MarkdownListItem(marker: "1.", text: "First\n$$x^2$$", depth: 0), MarkdownListItem(marker: "2.", text: "Second", depth: 0)])])
        #expect(InlineMath.pieces("First\n$$x^2$$ then $y$") == [.text("First"), .display("x^2"), .text("then $y$")])
    }

    @Test func tableCellsKeepTheirBars() {
        #expect(MarkdownBlocks.parse("| A | B |\n|---|---|\n| $P(A|B)$ | `a|b` |\n| x \\| y | $5 |\n| $5 | $10 |") == [
            .table(header: ["A", "B"], rows: [["$P(A|B)$", "`a|b`"], ["x | y", "$5"], ["$5", "$10"]])])
    }

    @Test func mathsReadsInPlainCharacters() {
        #expect(MathPlain.text("M = P\\,\\frac{r(1+r)^{n}}{(1+r)^n - 1}") == "M = P r(1+r)ⁿ/((1+r)ⁿ - 1)" || MathPlain.text("M = P\\,\\frac{r(1+r)^{n}}{(1+r)^n - 1}") == "M = P (r(1+r)ⁿ)/((1+r)ⁿ - 1)")
        #expect(MathPlain.text("x^2 + y_1 \\leq \\sqrt{2}") == "x² + y₁ ≤ √2")
        #expect(InlineMath.plain("The area is $\\pi r^2$.") == "The area is π r².")
        #expect(MathPlain.text("\\sum_{i=1}^{n} i \\in \\mathbb{N} \\tag{1}") == "∑ᵢ₌₁ⁿ i ∈ ℕ")
        #expect(MathPlain.text("\\begin{cases} a & b \\\\ c \\end{cases}") == "a b\nc")
        #expect(MathPlain.text("\\") == "")
        #expect(MathPlain.text("\\frac{") == "/")
        #expect(MathPlain.text(String(repeating: "{", count: 5_000)) == "")
        #expect(MathPlain.text(String(repeating: "^", count: 5_000)).count < 6_000)
    }

    @Test func mathsIsSpokenAndWrittenToDocuments() throws {
        #expect(SpeechText.plain("The area is $\\pi r^2$.\n\n$$x \\neq 0$$") == "The area is π r².\n\nx ≠ 0")
        let word = String(decoding: try OfficeWriter.docx("Area $\\pi r^2$\n\n$$x \\neq 0$$"), as: UTF8.self)
        #expect(word.contains("π r²") && word.contains("x ≠ 0"))
    }
}

@Suite struct CodeHighlighterTests {
    private func tokens(_ code: String, _ language: String) -> [String] {
        let pieces = CodeHighlighter.pieces(code, language: language)
        #expect(pieces.map(\.text).joined() == code)
        return pieces.compactMap { piece in piece.token.map { "\($0.rawValue):\(piece.text)" } }
    }

    @Test func swift() {
        #expect(tokens("let a: Int = max(1, 2.5) // hi", "swift") == ["keyword:let", "type:Int", "function:max", "number:1", "number:2.5", "comment:// hi"])
        #expect(tokens("let s = \"a \\\" b\"; \"\"\"\nx \"y\"\n\"\"\"", "swift") == ["keyword:let", "string:\"a \\\" b\"", "string:\"\"\"\nx \"y\"\n\"\"\""])
    }
    @Test func otherLanguages() {
        #expect(tokens("def f(x):\n    return 'a' # c", "py") == ["keyword:def", "function:f", "keyword:return", "string:'a'", "comment:# c"])
        #expect(tokens("SELECT id FROM t WHERE n = 'x' -- c", "sql") == ["keyword:SELECT", "keyword:FROM", "keyword:WHERE", "string:'x'", "comment:-- c"])
        #expect(tokens("{\"a\": [1, true, \"b\"]}", "json") == ["type:\"a\"", "number:1", "keyword:true", "string:\"b\""])
        #expect(tokens("<a href=\"x\">let</a><script>let b = 1</script>", "html") == [
            "keyword:a", "type:href", "string:\"x\"", "keyword:a", "keyword:script", "keyword:let", "number:1", "keyword:script"])
        #expect(tokens(".a { color: #fff; } /* c */", "css") == ["keyword:a", "type:color", "number:#fff", "comment:/* c */"])
        #expect(tokens("name: Lumen # c\nport: 80", "yaml") == ["type:name", "comment:# c", "type:port", "number:80"])
        #expect(tokens("+a\n-b\n c", "diff") == ["string:+a", "keyword:-b"])
        #expect(tokens("fn f<'a>(x: &'a str) -> char { 'z' }", "rust").contains("string:'z'"))
        #expect(tokens("echo $# # c", "bash") == ["keyword:echo", "comment:# c"])
    }
    @Test func halfWrittenOrUnknownCodeIsKeptWhole() {
        for language in ["swift", "js", "python", "html", "css", "json", "yaml", "diff", "sql", "bash", "rust", "nothing"] {
            for code in ["", "\"", "/*", "<", "<a", "<!--", "'''", "`", "\\", "é 你好 \"ü", "#", "@", "<script>", "a:", "1.", "\"\\", "[", "\n\n"] {
                #expect(CodeHighlighter.pieces(code, language: language).map(\.text).joined() == code, "\(language): \(code)")
            }
        }
    }
    @Test func longCodeIsReadQuickly() {
        let code = String(repeating: "func add(_ a: Int, _ b: Int) -> Int { return a + b } // sum \"x\"\n", count: 550)
        let start = ContinuousClock.now
        #expect(CodeHighlighter.pieces(code, language: "swift").count > 1_000)
        #expect(ContinuousClock.now - start < .seconds(3))
        #expect(CodeHighlighter.pieces(code + code, language: "swift").count == 1)
    }
    @Test func namesLanguages() {
        #expect(CodeHighlighter.displayName("js") == "JavaScript")
        #expect(CodeHighlighter.displayName("tsx") == "TSX")
        #expect(CodeHighlighter.displayName("Zig") == "Zig")
        #expect(CodeHighlighter.displayName(nil) == "Code")
    }
}

@Suite struct WebDraftTests {
    @Test func wholePagesAndDrawingsAreShownAndBitsStayCode() {
        let page = WebDraft(language: "html", code: "<!DOCTYPE html><html><head><title>Tip &amp; bill</title></head><body>x</body></html>")
        #expect(page?.kind == .page && page?.title == "Tip & bill" && page?.fileName == "Tip & bill.html")
        #expect(page?.document.contains("<head><meta name=\"viewport\"") == true)
        #expect(WebDraft(language: "html", code: "<div class=\"a\">x</div>") == nil)
        #expect(WebDraft(language: "swift", code: "let page = \"<html>\"") == nil)
        #expect(WebDraft(language: "svg", code: "<svg viewBox=\"0 0 1 1\"></svg>")?.kind == .drawing)
        #expect(WebDraft(language: "xml", code: "<note>x</note>") == nil)
        #expect(WebDraft(language: "file:game.html", code: "<h1>Hi</h1>")?.title == "game")
        #expect(WebDraft(language: "file:notes.txt", code: "<html>") == nil)
        #expect(WebDraft(language: nil, code: "plain words") == nil)
    }
    @Test func pagesThatLoadThingsWaitForATap() {
        func draft(_ body: String) -> WebDraft { WebDraft(language: "html", code: "<html><body>\(body)</body></html>")! }
        #expect(draft("<script src=\"https://cdn.example.com/x.js\"></script>").needsNetwork)
        #expect(draft("<img alt='a' src='//example.com/a.png'>").needsNetwork)
        #expect(draft("<style>@import url('https://example.com/a.css');</style>").needsNetwork)
        #expect(!draft("<a href=\"https://example.com\">link</a><script>let a = 1 // note</script>").needsNetwork)
    }
    @Test func diagramsAreFoundCleanedAndRepaired() {
        #expect(DiagramSource.isDiagram(language: "mermaid", code: "x"))
        #expect(DiagramSource.isDiagram(language: nil, code: "graph TD\nA-->B"))
        #expect(!DiagramSource.isDiagram(language: nil, code: "graph = build()"))
        #expect(!DiagramSource.isDiagram(language: "python", code: "graph TD\n"))
        let code = "%%{init: {'theme':'dark'}}%%\nflowchart TD\nA[Pay (card)]:::red --> B{Ok? yes/no}\nB -->|No (retry)| C[(Store)]\nstyle A fill:#f00\nclassDef red fill:#f00"
        #expect(DiagramSource.clean(code) == "flowchart TD\nA[Pay (card)] --> B{Ok? yes/no}\nB -->|No (retry)| C[(Store)]")
        #expect(DiagramSource.repaired(code) == "flowchart TD\nA[\"Pay (card)\"] --> B{\"Ok? yes/no\"}\nB -->|\"No (retry)\"| C[(Store)]")
        #expect(DiagramSource.repaired("classDiagram\nclass Foo {\n+a()\n}").contains("class Foo {"))
        #expect(DiagramSource.words("flowchart TD\nA[Pay] --> B{Ok?}") == "Pay, Ok?")
    }
}
