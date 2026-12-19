import Foundation
import Testing
@testable import LumenCore

struct MadeFilesTests {
    private func entries(_ zip: Data) -> [String: Data] {
        // Reads the stored (uncompressed) archive this app writes.
        var out: [String: Data] = [:]
        var offset = 0
        let bytes = [UInt8](zip)
        func u16(_ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 }
        func u32(_ at: Int) -> Int { u16(at) | u16(at + 2) << 16 }
        while offset + 30 <= bytes.count, u32(offset) == 0x0403_4B50 {
            let size = u32(offset + 18), nameLength = u16(offset + 26), extra = u16(offset + 28)
            let name = String(decoding: bytes[(offset + 30)..<(offset + 30 + nameLength)], as: UTF8.self)
            let start = offset + 30 + nameLength + extra
            #expect(UInt32(u32(offset + 14)) == Zip.crc32(Data(bytes[start..<(start + size)])), "CRC of \(name)")
            out[name] = Data(bytes[start..<(start + size)])
            offset = start + size
        }
        return out
    }

    @Test func fileBlocksAreRecognised() {
        #expect(GeneratedFile(info: "file:Sales report.docx", content: "x")?.kind == .word)
        #expect(GeneratedFile(info: "file: plan.xlsx", content: "x")?.kind == .excel)
        #expect(GeneratedFile(info: "file:../../etc.txt", content: "x")?.name == "..-..-etc.txt")
        #expect(GeneratedFile(info: "swift", content: "x") == nil)
    }

    @Test func wordDocumentsHoldTheMarkdown() throws {
        let files = entries(try OfficeWriter.docx("<!-- {\"title\":\"Report\",\"footer\":true} -->\n# Summary\nSales **rose** 5% & more.\n\n| A | B |\n|---|---|\n| 1 | 2 |"))
        let document = String(decoding: try #require(files["word/document.xml"]), as: UTF8.self)
        #expect(document.contains("Report"))
        #expect(document.contains("<w:pStyle w:val=\"Heading1\"/>"))
        #expect(document.contains("<w:b/>"))
        #expect(document.contains("&amp; more."))
        #expect(document.contains("<w:tbl>"))
        #expect(files["word/footer1.xml"] != nil)
        #expect(files["[Content_Types].xml"] != nil)
    }

    @Test func workbooksTypeTheirCells() throws {
        let spec = #"{"sheets":[{"name":"Q1","columns":[{"header":"Region"},{"header":"Orders","type":"integer"},{"header":"Day","type":"date"},{"header":"Twice","type":"number"}],"rows":[["Cairo",120,"2026-03-01","=B{row}*2"]],"totals":true,}]}"#
        let files = entries(try OfficeWriter.xlsx(spec))
        let sheet = String(decoding: try #require(files["xl/worksheets/sheet1.xml"]), as: UTF8.self)
        #expect(sheet.contains("<c r=\"B2\" s=\"2\"><v>120</v></c>"))
        #expect(sheet.contains("<v>46082</v>")) // 1 March 2026 as Excel counts days
        #expect(sheet.contains("<f>B2*2</f>"))
        #expect(sheet.contains("<f>SUM(B2:B2)</f>"))
        #expect(String(decoding: try #require(files["xl/workbook.xml"]), as: UTF8.self).contains("name=\"Q1\""))
        #expect(throws: OfficeError.self) { try OfficeWriter.xlsx("not json") }
    }

    @Test func decksHaveOneSlidePerSpec() throws {
        let deck = #"{"theme":{"preset":"forest"},"slides":[{"layout":"title","title":"Hello"},{"layout":"bullets","title":"Points","bullets":["A",{"text":"B","sub":["b1"]}]},{"layout":"chart","title":"C","chart":{"labels":["Q1","Q2"],"series":[{"name":"S","values":[1,2]}]}}]}"#
        let files = entries(try OfficeWriter.pptx(deck))
        #expect(files["ppt/slides/slide3.xml"] != nil)
        #expect(files["ppt/slides/slide4.xml"] == nil)
        #expect(String(decoding: try #require(files["ppt/slides/slide1.xml"]), as: UTF8.self).contains("2D5A3D"))
        #expect(String(decoding: try #require(files["ppt/presentation.xml"]), as: UTF8.self).contains("<p:sldId id=\"258\""))
    }

    @Test func chartsReadTheWebFormat() throws {
        let spec = try #require(ChartSpec(json: #"{"type":"line","title":"Orders","labels":["Jan","Feb"],"series":[{"name":"Cairo","values":[120,"80"]}],}"#))
        #expect(spec.kind == .line)
        #expect(spec.series.first?.values == [120, 80])
        #expect(ChartSpec(json: #"{"type":"bar","series":[]}"#) == nil)
    }

    @Test func pictureRequestsAreRecognised() {
        for text in ["Draw a fox in the snow", "make an image of a tram at night", "Generate a poster for a jazz night", "ارسم قطة تلعب"] {
            #expect(ImageIntent.prompt(text) != nil, "\(text)")
        }
        for text in ["Draw conclusions from this data", "Write a poem about rain", "make a list of groceries", "Explain this image"] {
            #expect(ImageIntent.prompt(text) == nil, "\(text)")
        }
    }

    @Test func researchPlansComeFromJSONOrLines() {
        #expect(ResearchPlan.parse(#"Sure: ["a b c", "d e f", "a b c"]"#, question: "q") == ["a b c", "d e f"])
        #expect(ResearchPlan.parse("1. first query\n2. second query", question: "q") == ["first query", "second query"])
        #expect(ResearchPlan.parse("", question: "What is new in Swift?") == ["What is new in Swift?"])
        let steps = [ResearchStep(query: "a", status: .done, sources: [WebSource(title: "A", url: "https://a.com"), WebSource(title: "B", url: "https://b.com")], notes: "Notes A"),
                     ResearchStep(query: "b", status: .done, sources: [WebSource(title: "B", url: "https://b.com")], notes: "Notes B"),
                     ResearchStep(query: "c", status: .failed)]
        #expect(ResearchPlan.numbered(steps).map(\.url) == ["https://a.com", "https://b.com"])
        let brief = ResearchPlan.brief("Question?", steps: steps)
        #expect(brief.contains("### Search 2: b\nSources: [2]"))
        #expect(brief.contains("[1] A — https://a.com"))
    }

    @Test func longerFencesHoldShorterOnes() {
        let blocks = MarkdownBlocks.parse("````file:readme.md\n# Title\n```swift\nlet x = 1\n```\n````\nDone")
        #expect(blocks.first == .code(language: "file:readme.md", code: "# Title\n```swift\nlet x = 1\n```", closed: true))
        #expect(blocks.last == .paragraph("Done"))
    }
}
