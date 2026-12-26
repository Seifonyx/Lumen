import Foundation

/// A file a reply made: a fenced block whose info string is "file:" plus the name, as on the web.
public struct GeneratedFile: Sendable, Equatable {
    public let name: String
    public let content: String
    public init(name: String, content: String) {
        self.name = name
        self.content = content
    }

    /// "file:Sales report.docx" → the file, or nil for any other block.
    public init?(info: String?, content: String) {
        guard let info, let match = info.range(of: #"^file[:\s]\s*"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        let name = info[match.upperBound...].trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: #"[/\\:*?"<>|]"#, with: "-", options: .regularExpression)
        guard !name.isEmpty, name.count <= 120 else { return nil }
        self.name = name
        self.content = content
    }

    public var ext: String { (name as NSString).pathExtension.lowercased() }

    public enum Kind: Sendable { case word, excel, powerpoint, pdf, text }
    public var kind: Kind {
        switch ext {
        case "docx": .word
        case "xlsx": .excel
        case "pptx": .powerpoint
        case "pdf": .pdf
        default: .text
        }
    }

    /// The file's bytes. A PDF is drawn by the app (it needs the system's text layout), so it's nil here.
    public func data() throws -> Data? {
        switch kind {
        case .word: return try OfficeWriter.docx(content)
        case .excel: return try OfficeWriter.xlsx(content)
        case .powerpoint: return try OfficeWriter.pptx(content)
        case .pdf: return nil
        case .text: return Data(content.utf8)
        }
    }
}

public enum OfficeError: Error, LocalizedError, Equatable {
    case unreadable(String)
    public var errorDescription: String? {
        switch self { case .unreadable(let kind): "This \(kind) couldn't be made from what the model wrote. Ask it to try again." }
    }
}

/// Word, Excel and PowerPoint files written here, from the same Markdown and JSON specs the web app reads.
public enum OfficeWriter {
    // MARK: Word

    public static func docx(_ content: String) throws -> Data {
        let (config, body) = documentConfig(content)
        let theme = hex(config["theme"] as? String, "1F4E79")
        var xml = ""
        if let title = config["title"] as? String, !title.isEmpty {
            xml += paragraph(runs: [Run(text: title)], style: "Title")
            if let subtitle = config["subtitle"] as? String { xml += paragraph(runs: [Run(text: subtitle)], style: "Subtitle") }
            if let author = config["author"] as? String { xml += paragraph(runs: [Run(text: author)], style: "Subtitle") }
            if config["cover"] as? Bool == true { xml += pageBreak }
        }
        for block in MarkdownBlocks.parse(body) {
            switch block {
            case .heading(let level, let text):
                xml += paragraph(runs: runs(text), style: "Heading\(min(level, 3))")
            case .paragraph(let text):
                if text.range(of: #"^<!--\s*pagebreak\s*-->$"#, options: .regularExpression) != nil { xml += pageBreak; continue }
                xml += paragraph(runs: runs(text), rtl: isRTL(text))
            case .list(_, let items):
                for item in items {
                    let indent = 360 * (item.depth + 1)
                    xml += paragraph(runs: [Run(text: item.marker + "\t")] + runs(item.text), rtl: isRTL(item.text),
                                     extra: "<w:ind w:left=\"\(indent)\" w:hanging=\"360\"/><w:spacing w:after=\"60\"/>")
                }
            case .quote(let text):
                var source = text, label: String?
                if let match = text.range(of: #"^\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\]\s*"#, options: .regularExpression) {
                    label = String(text[match]).replacingOccurrences(of: #"[\[\]!\s]"#, with: "", options: .regularExpression).capitalized
                    source = String(text[match.upperBound...])
                }
                var parts = label.map { [Run(text: $0 + ": ", bold: true)] } ?? []
                parts += runs(source)
                xml += paragraph(runs: parts, style: "Quote")
            case .code(_, let code, _):
                xml += code.split(separator: "\n", omittingEmptySubsequences: false).map {
                    paragraph(runs: [Run(text: String($0), code: true)], extra: "<w:spacing w:after=\"0\"/>")
                }.joined()
            case .table(let header, let rows):
                xml += table(header: header, rows: rows, theme: theme)
            case .math(let latex, _):
                for line in MathPlain.text(latex).split(separator: "\n") {
                    xml += paragraph(runs: [Run(text: String(line), italic: true)], extra: "<w:jc w:val=\"center\"/>")
                }
            case .rule:
                xml += "<w:p><w:pPr><w:pBdr><w:bottom w:val=\"single\" w:sz=\"6\" w:space=\"1\" w:color=\"BFBFBF\"/></w:pBdr></w:pPr></w:p>"
            }
        }
        let footer = config["footer"] as? Bool == true
        let document = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><w:body>\(xml)<w:sectPr>\(footer ? "<w:footerReference w:type=\"default\" r:id=\"rIdFooter\"/>" : "")<w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:top="1440" w:right="1300" w:bottom="1440" w:left="1300" w:header="708" w:footer="708" w:gutter="0"/></w:sectPr></w:body></w:document>
        """
        var files: [(String, Data)] = [
            ("[Content_Types].xml", Data("""
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/><Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>\(footer ? "<Override PartName=\"/word/footer1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.footer+xml\"/>" : "")</Types>
            """.utf8)),
            ("_rels/.rels", Data(rels([("rId1", "http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument", "word/document.xml")]).utf8)),
            ("word/_rels/document.xml.rels", Data(rels([("rIdStyles", "http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles", "styles.xml")]
                + (footer ? [("rIdFooter", "http://schemas.openxmlformats.org/officeDocument/2006/relationships/footer", "footer1.xml")] : [])).utf8)),
            ("word/document.xml", Data(document.utf8)),
            ("word/styles.xml", Data(wordStyles(theme: theme, font: (config["font"] as? String) ?? "Calibri").utf8)),
        ]
        if footer {
            files.append(("word/footer1.xml", Data("""
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <w:ftr xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:p><w:pPr><w:jc w:val="center"/></w:pPr><w:r><w:fldChar w:fldCharType="begin"/></w:r><w:r><w:instrText xml:space="preserve"> PAGE </w:instrText></w:r><w:r><w:fldChar w:fldCharType="separate"/></w:r><w:r><w:t>1</w:t></w:r><w:r><w:fldChar w:fldCharType="end"/></w:r></w:p></w:ftr>
            """.utf8)))
        }
        return Zip.archive(files)
    }

    struct Run { var text: String; var bold = false; var italic = false; var code = false }

    /// **bold**, *italic*, `code` and [links](…) as runs; other Markdown and HTML tags are dropped.
    static func runs(_ text: String) -> [Run] {
        var source = InlineMath.plain(text).replacingOccurrences(of: #"\[([^\]]+)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        source = source.replacingOccurrences(of: #"</?(span|mark|u|sup|sub|br)[^>]*>"#, with: "", options: .regularExpression)
        var result: [Run] = []
        var current = Run(text: "")
        var index = source.startIndex
        func flush() { if !current.text.isEmpty { result.append(current) }; current.text = "" }
        while index < source.endIndex {
            let rest = source[index...]
            if rest.hasPrefix("**") || rest.hasPrefix("__") {
                flush(); current.bold.toggle(); index = source.index(index, offsetBy: 2); continue
            }
            if rest.hasPrefix("`") {
                flush(); current.code.toggle(); index = source.index(after: index); continue
            }
            if (rest.hasPrefix("*") || rest.hasPrefix("_")) && !current.code {
                let before = index > source.startIndex ? source[source.index(before: index)] : " "
                let after = source.index(after: index) < source.endIndex ? source[source.index(after: index)] : " "
                // An emphasis mark, not an asterisk in "2 * 3" or an underscore inside snake_case.
                if (current.italic && !before.isWhitespace) || (!current.italic && !after.isWhitespace && !(before.isLetter && rest.hasPrefix("_"))) {
                    flush(); current.italic.toggle(); index = source.index(after: index); continue
                }
            }
            current.text.append(source[index])
            index = source.index(after: index)
        }
        flush()
        return result.isEmpty ? [Run(text: "")] : result
    }

    private static func paragraph(runs: [Run], style: String? = nil, rtl: Bool = false, extra: String = "") -> String {
        var properties = style.map { "<w:pStyle w:val=\"\($0)\"/>" } ?? ""
        properties += extra
        if rtl { properties += "<w:bidi/>" }
        let body = runs.map { run -> String in
            var format = ""
            if run.bold { format += "<w:b/>" }
            if run.italic { format += "<w:i/>" }
            if run.code { format += "<w:rFonts w:ascii=\"Menlo\" w:hAnsi=\"Menlo\" w:cs=\"Menlo\"/><w:sz w:val=\"19\"/>" }
            if rtl { format += "<w:rtl/>" }
            let pieces = run.text.split(separator: "\t", omittingEmptySubsequences: false).map { "<w:t xml:space=\"preserve\">\(escape(String($0)))</w:t>" }
            return "<w:r>\(format.isEmpty ? "" : "<w:rPr>\(format)</w:rPr>")\(pieces.joined(separator: "<w:tab/>"))</w:r>"
        }.joined()
        return "<w:p>\(properties.isEmpty ? "" : "<w:pPr>\(properties)</w:pPr>")\(body)</w:p>"
    }

    private static let pageBreak = "<w:p><w:r><w:br w:type=\"page\"/></w:r></w:p>"

    private static func table(header: [String], rows: [[String]], theme: String) -> String {
        let columns = max(header.count, rows.map(\.count).max() ?? 0)
        guard columns > 0 else { return "" }
        let width = 9300 / columns
        func cell(_ text: String, head: Bool) -> String {
            let shade = head ? "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"\(theme)\"/>" : ""
            var parts = runs(text)
            if head { parts = parts.map { var run = $0; run.bold = true; return run } }
            let colour = head ? "<w:color w:val=\"FFFFFF\"/>" : ""
            let body = parts.map { "<w:r><w:rPr>\($0.bold ? "<w:b/>" : "")\($0.italic ? "<w:i/>" : "")\(colour)</w:rPr><w:t xml:space=\"preserve\">\(escape($0.text))</w:t></w:r>" }.joined()
            return "<w:tc><w:tcPr><w:tcW w:w=\"\(width)\" w:type=\"dxa\"/>\(shade)</w:tcPr><w:p><w:pPr><w:spacing w:after=\"0\"/></w:pPr>\(body)</w:p></w:tc>"
        }
        func row(_ values: [String], head: Bool) -> String {
            let padded = values + Array(repeating: "", count: max(0, columns - values.count))
            return "<w:tr>\(head ? "<w:trPr><w:tblHeader/></w:trPr>" : "")\(padded.prefix(columns).map { cell($0, head: head) }.joined())</w:tr>"
        }
        let border = "w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"BFBFBF\""
        return "<w:tbl><w:tblPr><w:tblW w:w=\"0\" w:type=\"auto\"/><w:tblBorders><w:top \(border)/><w:left \(border)/><w:bottom \(border)/><w:right \(border)/><w:insideH \(border)/><w:insideV \(border)/></w:tblBorders><w:tblCellMar><w:left w:w=\"100\" w:type=\"dxa\"/><w:right w:w=\"100\" w:type=\"dxa\"/></w:tblCellMar></w:tblPr><w:tblGrid>\(String(repeating: "<w:gridCol w:w=\"\(width)\"/>", count: columns))</w:tblGrid>\(row(header, head: true))\(rows.map { row($0, head: false) }.joined())</w:tbl><w:p/>"
    }

    private static func wordStyles(theme: String, font: String) -> String {
        let face = escape(font)
        func heading(_ level: Int, size: Int) -> String {
            "<w:style w:type=\"paragraph\" w:styleId=\"Heading\(level)\"><w:name w:val=\"heading \(level)\"/><w:basedOn w:val=\"Normal\"/><w:next w:val=\"Normal\"/><w:qFormat/><w:pPr><w:keepNext/><w:spacing w:before=\"\(level == 1 ? 360 : 240)\" w:after=\"120\"/><w:outlineLvl w:val=\"\(level - 1)\"/></w:pPr><w:rPr><w:b/><w:color w:val=\"\(theme)\"/><w:sz w:val=\"\(size)\"/></w:rPr></w:style>"
        }
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii="\(face)" w:hAnsi="\(face)" w:cs="\(face)" w:eastAsia="\(face)"/><w:sz w:val="22"/><w:szCs w:val="22"/></w:rPr></w:rPrDefault><w:pPrDefault><w:pPr><w:spacing w:after="160" w:line="276" w:lineRule="auto"/></w:pPr></w:pPrDefault></w:docDefaults><w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/><w:qFormat/></w:style><w:style w:type="paragraph" w:styleId="Title"><w:name w:val="Title"/><w:basedOn w:val="Normal"/><w:qFormat/><w:pPr><w:spacing w:after="80"/></w:pPr><w:rPr><w:b/><w:color w:val="\(theme)"/><w:sz w:val="52"/></w:rPr></w:style><w:style w:type="paragraph" w:styleId="Subtitle"><w:name w:val="Subtitle"/><w:basedOn w:val="Normal"/><w:qFormat/><w:rPr><w:color w:val="595959"/><w:sz w:val="28"/></w:rPr></w:style>\(heading(1, size: 34))\(heading(2, size: 28))\(heading(3, size: 24))<w:style w:type="paragraph" w:styleId="Quote"><w:name w:val="Quote"/><w:basedOn w:val="Normal"/><w:qFormat/><w:pPr><w:pBdr><w:left w:val="single" w:sz="18" w:space="8" w:color="\(theme)"/></w:pBdr><w:ind w:left="360"/></w:pPr><w:rPr><w:color w:val="404040"/></w:rPr></w:style></w:styles>
        """
    }

    /// An optional leading <!-- {settings} --> comment, then the Markdown.
    static func documentConfig(_ content: String) -> ([String: Any], String) {
        guard let match = content.range(of: #"^\s*<!--\s*(\{[\s\S]*?\})\s*-->\s*"#, options: .regularExpression) else { return ([:], content) }
        let comment = String(content[match])
        let json = comment.range(of: #"\{[\s\S]*\}"#, options: .regularExpression).map { String(comment[$0]) } ?? "{}"
        return ((looseJSON(json) as? [String: Any]) ?? [:], String(content[match.upperBound...]))
    }

    // MARK: Excel

    public static func xlsx(_ content: String) throws -> Data {
        guard let json = looseJSON(content) else { throw OfficeError.unreadable("spreadsheet") }
        let root = json as? [String: Any] ?? [:]
        var rawSheets: [[String: Any]] = root["sheets"] as? [[String: Any]] ?? []
        if rawSheets.isEmpty, root["columns"] != nil || root["rows"] != nil { rawSheets = [root] }
        if rawSheets.isEmpty, let rows = json as? [[Any]] { rawSheets = [["rows": Array(rows.dropFirst()), "columns": (rows.first ?? []).map { ["header": "\($0)"] }]] }
        guard !rawSheets.isEmpty else { throw OfficeError.unreadable("spreadsheet") }
        let theme = hex(root["theme"] as? String, "1F4E79")
        var used = Set<String>()
        let sheets = rawSheets.prefix(20).enumerated().map { index, raw -> (name: String, xml: String) in
            var name = String(((raw["name"] as? String) ?? "Sheet \(index + 1)").replacingOccurrences(of: #"[\\/?*\[\]:]"#, with: " ", options: .regularExpression).prefix(31))
            if name.trimmingCharacters(in: .whitespaces).isEmpty { name = "Sheet \(index + 1)" }
            while !used.insert(name.lowercased()).inserted { name = String(name.prefix(28)) + " \(index + 1)" }
            return (name, sheetXML(raw, theme: theme))
        }
        let fill = hex((rawSheets.first?["headerFill"] as? String), theme)
        let headerColour = hex((rawSheets.first?["headerColor"] as? String), "FFFFFF")
        var files: [(String, Data)] = [
            ("[Content_Types].xml", Data(("""
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>
            """ + sheets.indices.map { "<Override PartName=\"/xl/worksheets/sheet\($0 + 1).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>" }.joined() + "</Types>").utf8)),
            ("_rels/.rels", Data(rels([("rId1", "http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument", "xl/workbook.xml")]).utf8)),
            ("xl/workbook.xml", Data(("""
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets>
            """ + sheets.enumerated().map { "<sheet name=\"\(escape($0.element.name))\" sheetId=\"\($0.offset + 1)\" r:id=\"rId\($0.offset + 1)\"/>" }.joined() + "</sheets></workbook>").utf8)),
            ("xl/_rels/workbook.xml.rels", Data(rels(sheets.indices.map { ("rId\($0 + 1)", "http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet", "worksheets/sheet\($0 + 1).xml") }
                + [("rIdStyles", "http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles", "styles.xml")]).utf8)),
            ("xl/styles.xml", Data(sheetStyles(fill: fill, headerColour: headerColour).utf8)),
        ]
        for (index, sheet) in sheets.enumerated() { files.append(("xl/worksheets/sheet\(index + 1).xml", Data(sheet.xml.utf8))) }
        return Zip.archive(files)
    }

    /// Style indexes in styles.xml's cellXfs.
    private enum CellStyle: Int { case plain = 0, header, integer, number, percent, currency, date, title, bold, subtitle, wrap }

    private static func sheetXML(_ raw: [String: Any], theme: String) -> String {
        let columns: [(header: String, type: String, width: Double?, total: String?)] = (raw["columns"] as? [Any] ?? []).map { item in
            if let item = item as? [String: Any] {
                return ((item["header"] as? String) ?? (item["name"] as? String) ?? "", (item["type"] as? String)?.lowercased() ?? "text",
                        (item["width"] as? NSNumber)?.doubleValue, (item["total"] as? String)?.lowercased())
            }
            return ("\(item)", "text", nil, nil)
        }
        let rows: [[Any]] = (raw["rows"] as? [Any] ?? []).compactMap { row in
            if let row = row as? [Any] { return row }
            if let row = row as? [String: Any] { return columns.map { row[$0.header] ?? "" } }
            return nil
        }.prefix(20_000).map { $0 }
        let width = max(columns.count, rows.map(\.count).max() ?? 0)
        var xmlRows: [String] = []
        var rowNumber = 0
        func next() -> Int { rowNumber += 1; return rowNumber }
        if let title = raw["title"] as? String, !title.isEmpty {
            let r = next(); xmlRows.append("<row r=\"\(r)\" ht=\"24\" customHeight=\"1\"><c r=\"A\(r)\" s=\"\(CellStyle.title.rawValue)\" t=\"inlineStr\"><is><t>\(escape(title))</t></is></c></row>")
        }
        if let subtitle = raw["subtitle"] as? String, !subtitle.isEmpty {
            let r = next(); xmlRows.append("<row r=\"\(r)\"><c r=\"A\(r)\" s=\"\(CellStyle.subtitle.rawValue)\" t=\"inlineStr\"><is><t>\(escape(subtitle))</t></is></c></row>")
        }
        if rowNumber > 0 { rowNumber += 1 }
        let headerRow = columns.isEmpty ? nil : next()
        if let headerRow {
            xmlRows.append("<row r=\"\(headerRow)\">" + columns.enumerated().map { index, column in
                "<c r=\"\(columnName(index))\(headerRow)\" s=\"\(CellStyle.header.rawValue)\" t=\"inlineStr\"><is><t>\(escape(column.header))</t></is></c>"
            }.joined() + "</row>")
        }
        let first = rowNumber + 1, last = rowNumber + rows.count
        for row in rows {
            let r = next()
            var cells = ""
            for (index, rawValue) in row.prefix(width).enumerated() {
                let value = (rawValue as? [String: Any])?["value"] ?? rawValue
                let bold = (rawValue as? [String: Any])?["bold"] as? Bool == true
                let type = index < columns.count ? columns[index].type : "text"
                cells += cell(value, ref: "\(columnName(index))\(r)", type: type, bold: bold, row: r, first: first, last: last)
            }
            xmlRows.append("<row r=\"\(r)\">\(cells)</row>")
        }
        let totals = raw["totals"] as? Bool == true || columns.contains { ($0.total ?? "none") != "none" && $0.total != nil }
        if totals, !rows.isEmpty {
            let r = next()
            var cells = "<c r=\"A\(r)\" s=\"\(CellStyle.bold.rawValue)\" t=\"inlineStr\"><is><t>Total</t></is></c>"
            for (index, column) in columns.enumerated() where index > 0 {
                let kind = column.total ?? (["number", "integer", "currency"].contains(column.type) ? "sum" : "none")
                let function = ["sum": "SUM", "average": "AVERAGE", "min": "MIN", "max": "MAX", "count": "COUNT"][kind]
                guard let function else { continue }
                let letter = columnName(index)
                let style = styleFor(column.type)
                cells += "<c r=\"\(letter)\(r)\" s=\"\(style == .plain ? CellStyle.bold.rawValue : style.rawValue)\"><f>\(function)(\(letter)\(first):\(letter)\(last))</f></c>"
            }
            xmlRows.append("<row r=\"\(r)\">\(cells)</row>")
        }
        // Width from the column's spec, else its longest value.
        var cols = ""
        if width > 0 {
            cols = "<cols>" + (0..<width).map { index -> String in
                let header = index < columns.count ? columns[index].header.count : 0
                let longest = rows.map { index < $0.count ? "\(($0[index] as? [String: Any])?["value"] ?? $0[index])".count : 0 }.max() ?? 0
                let chosen = index < columns.count ? columns[index].width : nil
                let w = min(60, max(8, chosen ?? Double(max(header, longest) + 2)))
                return "<col min=\"\(index + 1)\" max=\"\(index + 1)\" width=\"\(w)\" customWidth=\"1\"/>"
            }.joined() + "</cols>"
        }
        let freeze = (raw["freeze"] as? Bool ?? true) && headerRow != nil
        let rtl = raw["rtl"] as? Bool == true
        let view = "<sheetViews><sheetView workbookViewId=\"0\"\(rtl ? " rightToLeft=\"1\"" : "")>\(freeze ? "<pane ySplit=\"\(headerRow!)\" topLeftCell=\"A\(headerRow! + 1)\" activePane=\"bottomLeft\" state=\"frozen\"/>" : "")</sheetView></sheetViews>"
        let filter = raw["filter"] as? Bool == true && headerRow != nil && !rows.isEmpty && width > 0
            ? "<autoFilter ref=\"A\(headerRow!):\(columnName(width - 1))\(last)\"/>" : ""
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">\(view)<sheetFormatPr defaultRowHeight="15"/>\(cols)<sheetData>\(xmlRows.joined())</sheetData>\(filter)</worksheet>
        """
    }

    private static func styleFor(_ type: String) -> CellStyle {
        switch type {
        case "integer": .integer
        case "number": .number
        case "percent": .percent
        case "currency": .currency
        case "date": .date
        default: .plain
        }
    }

    private static func cell(_ value: Any, ref: String, type: String, bold: Bool, row: Int, first: Int, last: Int) -> String {
        let style = bold ? CellStyle.bold : styleFor(type)
        if isBool(value), let flag = value as? Bool { return "<c r=\"\(ref)\" t=\"b\"><v>\(flag ? 1 : 0)</v></c>" }
        if let number = value as? NSNumber {
            return "<c r=\"\(ref)\" s=\"\(style.rawValue)\"><v>\(number.stringValue)</v></c>"
        }
        let text = value is NSNull ? "" : "\(value)"
        if text.hasPrefix("="), text.count > 1 {
            let formula = String(text.dropFirst()).replacingOccurrences(of: "{row}", with: "\(row)")
                .replacingOccurrences(of: "{first}", with: "\(first)").replacingOccurrences(of: "{last}", with: "\(last)")
            return "<c r=\"\(ref)\" s=\"\(style.rawValue)\"><f>\(escape(formula))</f></c>"
        }
        if type == "date", let serial = excelDate(text) { return "<c r=\"\(ref)\" s=\"\(CellStyle.date.rawValue)\"><v>\(serial)</v></c>" }
        if type != "text", let number = Double(text.replacingOccurrences(of: ",", with: "").replacingOccurrences(of: "%", with: "")) {
            let value = text.hasSuffix("%") ? number / 100 : number
            return "<c r=\"\(ref)\" s=\"\(style.rawValue)\"><v>\(value)</v></c>"
        }
        if text.isEmpty { return "" }
        return "<c r=\"\(ref)\" s=\"\(text.count > 60 ? CellStyle.wrap.rawValue : (bold ? CellStyle.bold.rawValue : 0))\" t=\"inlineStr\"><is><t xml:space=\"preserve\">\(escape(text))</t></is></c>"
    }

    /// JSON's true and false, which Foundation hands over as numbers.
    private static func isBool(_ value: Any) -> Bool {
        #if canImport(Darwin)
        if let number = value as? NSNumber { return CFGetTypeID(number) == CFBooleanGetTypeID() }
        #endif
        return value is Bool
    }

    /// "2026-03-01" → Excel's day number.
    static func excelDate(_ text: String) -> Int? {
        let parts = text.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1900...9999).contains(parts[0]), (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        guard let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
              let base = calendar.date(from: DateComponents(year: 1899, month: 12, day: 30)) else { return nil }
        return calendar.dateComponents([.day], from: base, to: date).day
    }

    static func columnName(_ index: Int) -> String {
        var n = index + 1, name = ""
        while n > 0 {
            let r = (n - 1) % 26
            name = String(UnicodeScalar(65 + r)!) + name
            n = (n - 1) / 26
        }
        return name
    }

    private static func sheetStyles(fill: String, headerColour: String) -> String {
        // cellXfs order matches CellStyle.
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><numFmts count="1"><numFmt numFmtId="164" formatCode="#,##0.00"/></numFmts><fonts count="5"><font><sz val="11"/><name val="Calibri"/></font><font><b/><sz val="11"/><color rgb="FF\(headerColour)"/><name val="Calibri"/></font><font><b/><sz val="15"/><color rgb="FF\(fill)"/><name val="Calibri"/></font><font><b/><sz val="11"/><name val="Calibri"/></font><font><sz val="11"/><color rgb="FF595959"/><name val="Calibri"/></font></fonts><fills count="3"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill><fill><patternFill patternType="solid"><fgColor rgb="FF\(fill)"/><bgColor indexed="64"/></patternFill></fill></fills><borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs><cellXfs count="11"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/><xf numFmtId="0" fontId="1" fillId="2" borderId="0" xfId="0" applyFont="1" applyFill="1"/><xf numFmtId="3" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/><xf numFmtId="4" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/><xf numFmtId="9" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/><xf numFmtId="164" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/><xf numFmtId="14" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/><xf numFmtId="0" fontId="2" fillId="0" borderId="0" xfId="0" applyFont="1"/><xf numFmtId="0" fontId="3" fillId="0" borderId="0" xfId="0" applyFont="1"/><xf numFmtId="0" fontId="4" fillId="0" borderId="0" xfId="0" applyFont="1"/><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0" applyAlignment="1"><alignment wrapText="1" vertical="top"/></xf></cellXfs><cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>
        """
    }

    // MARK: PowerPoint

    struct Theme { let primary, accent, background, surface, text, muted: String; let dark: Bool }

    static func deckTheme(_ raw: Any?) -> Theme {
        let presets: [String: Theme] = [
            "ocean": Theme(primary: "1F4E79", accent: "2E9CCA", background: "FFFFFF", surface: "EAF2F8", text: "1B263B", muted: "5B6B7F", dark: false),
            "forest": Theme(primary: "2D5A3D", accent: "8DB580", background: "FFFFFF", surface: "EEF5EC", text: "1E2B22", muted: "5D6B60", dark: false),
            "sunset": Theme(primary: "B83B2E", accent: "F39C12", background: "FFFDF9", surface: "FDF0E6", text: "2B1D16", muted: "7A6156", dark: false),
            "berry": Theme(primary: "6C3483", accent: "E84393", background: "FFFFFF", surface: "F5EEF8", text: "2A1A33", muted: "6E5A78", dark: false),
            "midnight": Theme(primary: "38BDF8", accent: "F472B6", background: "0F172A", surface: "1E293B", text: "E2E8F0", muted: "94A3B8", dark: true),
            "slate": Theme(primary: "334155", accent: "0EA5E9", background: "FFFFFF", surface: "F1F5F9", text: "0F172A", muted: "64748B", dark: false),
            "teal": Theme(primary: "0E7C86", accent: "E63946", background: "FFFFFF", surface: "E8F6F7", text: "12343B", muted: "587A80", dark: false),
        ]
        let input = raw as? [String: Any] ?? [:]
        let base = presets[((input["preset"] as? String) ?? (raw as? String) ?? "").lowercased()] ?? presets["ocean"]!
        return Theme(primary: hex(input["primary"] as? String, base.primary), accent: hex(input["accent"] as? String, base.accent),
                     background: hex(input["background"] as? String, base.background), surface: base.surface,
                     text: hex(input["text"] as? String, base.text), muted: base.muted, dark: base.dark)
    }

    public static func pptx(_ content: String) throws -> Data {
        guard let json = looseJSON(content) else { throw OfficeError.unreadable("presentation") }
        let root = json as? [String: Any] ?? [:]
        let raw = (json as? [[String: Any]]) ?? (root["slides"] as? [[String: Any]]) ?? []
        guard !raw.isEmpty else { throw OfficeError.unreadable("presentation") }
        let theme = deckTheme(root["theme"])
        let slides = raw.prefix(60).enumerated().map { slideXML($0.element, number: $0.offset + 1, total: min(raw.count, 60), theme: theme) }
        let w = 12_192_000, h = 6_858_000
        var files: [(String, Data)] = [
            ("[Content_Types].xml", Data(("""
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/ppt/presentation.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml"/><Override PartName="/ppt/slideMasters/slideMaster1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideMaster+xml"/><Override PartName="/ppt/slideLayouts/slideLayout1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideLayout+xml"/><Override PartName="/ppt/theme/theme1.xml" ContentType="application/vnd.openxmlformats-officedocument.theme+xml"/>
            """ + slides.indices.map { "<Override PartName=\"/ppt/slides/slide\($0 + 1).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.slide+xml\"/>" }.joined() + "</Types>").utf8)),
            ("_rels/.rels", Data(rels([("rId1", "http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument", "ppt/presentation.xml")]).utf8)),
            ("ppt/presentation.xml", Data(("""
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <p:presentation xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" saveSubsetFonts="1"><p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="rIdMaster"/></p:sldMasterIdLst><p:sldIdLst>
            """ + slides.indices.map { "<p:sldId id=\"\(256 + $0)\" r:id=\"rIdSlide\($0 + 1)\"/>" }.joined() + "</p:sldIdLst><p:sldSz cx=\"\(w)\" cy=\"\(h)\"/><p:notesSz cx=\"6858000\" cy=\"9144000\"/></p:presentation>").utf8)),
            ("ppt/_rels/presentation.xml.rels", Data(rels([("rIdMaster", "http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster", "slideMasters/slideMaster1.xml"),
                                                          ("rIdTheme", "http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme", "theme/theme1.xml")]
                + slides.indices.map { ("rIdSlide\($0 + 1)", "http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide", "slides/slide\($0 + 1).xml") }).utf8)),
            ("ppt/slideMasters/slideMaster1.xml", Data("""
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <p:sldMaster xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"><p:cSld><p:bg><p:bgRef idx="1001"><a:schemeClr val="bg1"/></p:bgRef></p:bg><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/></p:spTree></p:cSld><p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1" accent2="accent2" accent3="accent3" accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" folHlink="folHlink"/><p:sldLayoutIdLst><p:sldLayoutId id="2147483649" r:id="rId1"/></p:sldLayoutIdLst><p:txStyles><p:titleStyle><a:lvl1pPr><a:defRPr sz="3600"/></a:lvl1pPr></p:titleStyle><p:bodyStyle><a:lvl1pPr><a:defRPr sz="2000"/></a:lvl1pPr></p:bodyStyle><p:otherStyle><a:lvl1pPr><a:defRPr sz="1800"/></a:lvl1pPr></p:otherStyle></p:txStyles></p:sldMaster>
            """.utf8)),
            ("ppt/slideMasters/_rels/slideMaster1.xml.rels", Data(rels([("rId1", "http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout", "../slideLayouts/slideLayout1.xml"),
                                                                        ("rId2", "http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme", "../theme/theme1.xml")]).utf8)),
            ("ppt/slideLayouts/slideLayout1.xml", Data("""
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <p:sldLayout xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" type="blank" preserve="1"><p:cSld name="Blank"><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/></p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sldLayout>
            """.utf8)),
            ("ppt/slideLayouts/_rels/slideLayout1.xml.rels", Data(rels([("rId1", "http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster", "../slideMasters/slideMaster1.xml")]).utf8)),
            ("ppt/theme/theme1.xml", Data(deckThemeXML(theme).utf8)),
        ]
        for (index, slide) in slides.enumerated() {
            files.append(("ppt/slides/slide\(index + 1).xml", Data(slide.utf8)))
            files.append(("ppt/slides/_rels/slide\(index + 1).xml.rels", Data(rels([("rId1", "http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout", "../slideLayouts/slideLayout1.xml")]).utf8)))
        }
        return Zip.archive(files)
    }

    /// Lines of text for one text box: (text, size in points, bold, colour, bullet level or nil).
    private struct Line { var text: String; var size: Int; var bold = false; var colour: String; var bullet: Int? = nil; var italic = false }

    private final class Shapes {
        var xml = ""
        private var id = 2
        func next() -> Int { id += 1; return id }
    }

    private static func slideXML(_ raw: [String: Any], number: Int, total: Int, theme: Theme) -> String {
        let shapes = Shapes()
        let W = 12_192_000, H = 6_858_000, margin = 600_000
        let layout = ((raw["layout"] as? String) ?? "bullets").lowercased()
        let title = string(raw["title"])
        let subtitle = string(raw["subtitle"])
        var background = theme.background
        func rect(_ x: Int, _ y: Int, _ w: Int, _ h: Int, fill: String, round: Bool = false) {
            let id = shapes.next()
            shapes.xml += "<p:sp><p:nvSpPr><p:cNvPr id=\"\(id)\" name=\"Shape \(id)\"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr><p:spPr><a:xfrm><a:off x=\"\(x)\" y=\"\(y)\"/><a:ext cx=\"\(max(w, 1))\" cy=\"\(max(h, 1))\"/></a:xfrm><a:prstGeom prst=\"\(round ? "roundRect" : "rect")\"><a:avLst/></a:prstGeom><a:solidFill><a:srgbClr val=\"\(fill)\"/></a:solidFill><a:ln><a:noFill/></a:ln></p:spPr></p:sp>"
        }
        func ellipse(_ x: Int, _ y: Int, _ size: Int, fill: String) {
            let id = shapes.next()
            shapes.xml += "<p:sp><p:nvSpPr><p:cNvPr id=\"\(id)\" name=\"Dot \(id)\"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr><p:spPr><a:xfrm><a:off x=\"\(x)\" y=\"\(y)\"/><a:ext cx=\"\(size)\" cy=\"\(size)\"/></a:xfrm><a:prstGeom prst=\"ellipse\"><a:avLst/></a:prstGeom><a:solidFill><a:srgbClr val=\"\(fill)\"/></a:solidFill><a:ln><a:noFill/></a:ln></p:spPr></p:sp>"
        }
        func text(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ lines: [Line], align: String = "l", anchor: String = "t") {
            let id = shapes.next()
            let paragraphs = lines.map { line -> String in
                let rtl = isRTL(line.text)
                let bullet = line.bullet.map { level in "<a:pPr marL=\"\(285_750 * (level + 1))\" indent=\"-285750\" lvl=\"\(level)\"\(rtl ? " rtl=\"1\"" : "") algn=\"\(rtl ? "r" : align)\"><a:spcBef><a:spcPts val=\"600\"/></a:spcBef><a:buFont typeface=\"Arial\"/><a:buChar char=\"\(level == 0 ? "•" : "–")\"/></a:pPr>" }
                    ?? "<a:pPr algn=\"\(rtl && align == "l" ? "r" : align)\"\(rtl ? " rtl=\"1\"" : "")><a:buNone/></a:pPr>"
                return "<a:p>\(bullet)<a:r><a:rPr lang=\"en-US\" sz=\"\(line.size * 100)\" b=\"\(line.bold ? 1 : 0)\" i=\"\(line.italic ? 1 : 0)\" dirty=\"0\"><a:solidFill><a:srgbClr val=\"\(line.colour)\"/></a:solidFill></a:rPr><a:t>\(escape(line.text))</a:t></a:r></a:p>"
            }.joined()
            shapes.xml += "<p:sp><p:nvSpPr><p:cNvPr id=\"\(id)\" name=\"Text \(id)\"/><p:cNvSpPr txBox=\"1\"/><p:nvPr/></p:nvSpPr><p:spPr><a:xfrm><a:off x=\"\(x)\" y=\"\(y)\"/><a:ext cx=\"\(w)\" cy=\"\(h)\"/></a:xfrm><a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom><a:noFill/></p:spPr><p:txBody><a:bodyPr wrap=\"square\" lIns=\"0\" rIns=\"0\" anchor=\"\(anchor)\"><a:normAutofit/></a:bodyPr><a:lstStyle/>\(paragraphs.isEmpty ? "<a:p/>" : paragraphs)</p:txBody></p:sp>"
        }
        func heading() {
            text(margin, 420_000, W - margin * 2, 900_000, [Line(text: title, size: 30, bold: true, colour: theme.text)], anchor: "b")
            rect(margin, 1_390_000, 900_000, 60_000, fill: theme.accent)
        }
        func bulletLines(_ value: Any?, size: Int = 20) -> [Line] {
            let items = (value as? [Any]) ?? (value.map { [$0] } ?? [])
            return items.prefix(12).flatMap { item -> [Line] in
                if let item = item as? [String: Any] {
                    let main = Line(text: string(item["text"] ?? item["title"]), size: size, colour: theme.text, bullet: 0)
                    let subs = ((item["sub"] ?? item["bullets"]) as? [Any] ?? []).prefix(6).map { Line(text: string($0), size: size - 4, colour: theme.muted, bullet: 1) }
                    return [main] + subs
                }
                return [Line(text: string(item), size: size, colour: theme.text, bullet: 0)]
            }
        }
        switch layout {
        case "title", "closing":
            background = theme.primary
            let ink = "FFFFFF"
            text(margin * 2, 2_000_000, W - margin * 4, 1_600_000, [Line(text: title, size: 44, bold: true, colour: ink)], align: "ctr", anchor: "b")
            if !subtitle.isEmpty { text(margin * 2, 3_750_000, W - margin * 4, 900_000, [Line(text: subtitle, size: 22, colour: ink)], align: "ctr") }
            rect(W / 2 - 450_000, 3_640_000, 900_000, 50_000, fill: theme.accent)
        case "section":
            background = theme.surface
            rect(0, 0, 260_000, H, fill: theme.primary)
            text(margin * 2, 2_300_000, W - margin * 4, 1_300_000, [Line(text: title, size: 40, bold: true, colour: theme.primary)], anchor: "b")
            if !subtitle.isEmpty { text(margin * 2, 3_700_000, W - margin * 4, 800_000, [Line(text: subtitle, size: 20, colour: theme.muted)]) }
        case "two-column", "twocolumn", "comparison":
            heading()
            let column = (W - margin * 2 - 400_000) / 2
            for (offset, side) in [("left", "leftTitle"), ("right", "rightTitle")].enumerated() {
                let x = margin + offset * (column + 400_000)
                rect(x, 1_700_000, column, 4_500_000, fill: theme.surface, round: true)
                var lines: [Line] = []
                if let head = raw[side.1] as? String { lines.append(Line(text: head, size: 22, bold: true, colour: theme.primary)) }
                lines += bulletLines(raw[side.0], size: 18)
                text(x + 250_000, 1_900_000, column - 500_000, 4_100_000, lines)
            }
        case "table":
            heading()
            let source = (raw["table"] as? [String: Any]) ?? raw
            let header = (source["header"] as? [Any] ?? []).map { string($0) }
            let rows = (source["rows"] as? [[Any]] ?? []).prefix(12).map { $0.map { string($0) } }
            let columns = max(header.count, rows.map(\.count).max() ?? 0)
            if columns > 0 {
                let width = (W - margin * 2) / columns
                let rowHeight = min(480_000, 4_400_000 / max(rows.count + 1, 1))
                for (r, values) in ([header] + rows).enumerated() {
                    let y = 1_750_000 + r * rowHeight
                    if r == 0 { rect(margin, y, width * columns, rowHeight, fill: theme.primary) }
                    else if r % 2 == 0 { rect(margin, y, width * columns, rowHeight, fill: theme.surface) }
                    for c in 0..<columns {
                        let value = c < values.count ? values[c] : ""
                        text(margin + c * width + 90_000, y, width - 180_000, rowHeight,
                             [Line(text: value, size: rows.count > 8 ? 12 : 14, bold: r == 0, colour: r == 0 ? "FFFFFF" : theme.text)], anchor: "ctr")
                    }
                }
            }
        case "chart":
            heading()
            let chart = (raw["chart"] as? [String: Any]) ?? raw
            let labels = (chart["labels"] as? [Any] ?? []).map { string($0) }
            var series = (chart["series"] as? [[String: Any]] ?? []).map { (string($0["name"]), ($0["values"] as? [Any] ?? []).map { Self.number($0) }) }
            if series.isEmpty, let values = chart["values"] as? [Any] { series = [("", values.map { Self.number($0) })] }
            let palette = [theme.primary, theme.accent, "70AD47", "FFC000", "7F6084", "4BACC6"]
            let count = max(labels.count, series.map(\.1.count).max() ?? 0)
            let top = series.flatMap(\.1).map { abs($0) }.max() ?? 0
            if count > 0, top > 0 {
                // Columns drawn as shapes: they read in every app that opens the deck, without chart parts.
                let left = margin + 200_000, bottom = 5_700_000, height = 3_600_000
                let group = (W - margin * 2 - 400_000) / count
                let bar = max(60_000, (group - 160_000) / max(series.count, 1))
                rect(left - 20_000, bottom, W - margin * 2 - 360_000, 12_000, fill: theme.muted)
                for i in 0..<count {
                    for (s, item) in series.enumerated() where i < item.1.count {
                        let value = abs(item.1[i])
                        let h = Int(Double(height) * value / top)
                        let x = left + i * group + 80_000 + s * bar
                        rect(x, bottom - h, bar - 30_000, h, fill: palette[s % palette.count])
                        if count * series.count <= 16 {
                            text(x - 60_000, bottom - h - 320_000, bar + 60_000, 300_000, [Line(text: shortNumber(item.1[i]), size: 11, colour: theme.muted)], align: "ctr")
                        }
                    }
                    if i < labels.count { text(left + i * group, bottom + 80_000, group, 360_000, [Line(text: labels[i], size: 12, colour: theme.text)], align: "ctr") }
                }
                if series.count > 1 {
                    for (s, item) in series.enumerated() {
                        rect(W - margin - 2_400_000, 1_650_000 + s * 300_000 + 70_000, 160_000, 160_000, fill: palette[s % palette.count])
                        text(W - margin - 2_180_000, 1_650_000 + s * 300_000, 2_180_000, 300_000, [Line(text: item.0, size: 12, colour: theme.text)])
                    }
                }
            }
            if let caption = raw["caption"] as? String { text(margin, 6_250_000, W - margin * 2, 400_000, [Line(text: caption, size: 13, colour: theme.muted, italic: true)]) }
        case "stats":
            heading()
            let stats = (raw["stats"] as? [[String: Any]] ?? []).prefix(4)
            if !stats.isEmpty {
                let gap = 300_000
                let width = (W - margin * 2 - gap * (stats.count - 1)) / stats.count
                for (i, stat) in stats.enumerated() {
                    let x = margin + i * (width + gap)
                    rect(x, 2_100_000, width, 2_800_000, fill: theme.surface, round: true)
                    text(x + 150_000, 2_400_000, width - 300_000, 1_300_000, [Line(text: string(stat["value"]), size: 44, bold: true, colour: theme.primary)], align: "ctr", anchor: "b")
                    text(x + 150_000, 3_800_000, width - 300_000, 900_000, [Line(text: string(stat["label"]), size: 16, colour: theme.text)], align: "ctr")
                }
            }
        case "timeline":
            heading()
            let steps = (raw["steps"] as? [[String: Any]] ?? []).prefix(6)
            if !steps.isEmpty {
                let lineY = 3_000_000
                rect(margin, lineY, W - margin * 2, 30_000, fill: theme.muted)
                let width = (W - margin * 2) / steps.count
                for (i, step) in steps.enumerated() {
                    let x = margin + i * width
                    ellipse(x + width / 2 - 140_000, lineY - 125_000, 280_000, fill: theme.accent)
                    text(x + 60_000, lineY + 350_000, width - 120_000, 500_000, [Line(text: string(step["title"]), size: 16, bold: true, colour: theme.primary)], align: "ctr")
                    text(x + 60_000, lineY + 850_000, width - 120_000, 1_800_000, [Line(text: string(step["text"]), size: 13, colour: theme.text)], align: "ctr")
                }
            }
        case "quote":
            background = theme.surface
            text(margin * 2, 1_600_000, W - margin * 4, 2_800_000, [Line(text: "“" + string(raw["quote"]) + "”", size: 32, colour: theme.text, italic: true)], align: "ctr", anchor: "ctr")
            if let author = raw["author"] as? String { text(margin * 2, 4_600_000, W - margin * 4, 600_000, [Line(text: "— " + author, size: 18, bold: true, colour: theme.primary)], align: "ctr") }
        default:
            heading()
            text(margin, 1_700_000, W - margin * 2, 4_600_000, bulletLines(raw["bullets"] ?? raw["points"] ?? raw["content"]))
        }
        if !["title", "closing"].contains(layout) {
            text(W - margin - 1_000_000, H - 450_000, 1_000_000, 300_000, [Line(text: "\(number) / \(total)", size: 10, colour: theme.muted)], align: "r")
        }
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <p:sld xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"><p:cSld><p:bg><p:bgPr><a:solidFill><a:srgbClr val="\(background)"/></a:solidFill><a:effectLst/></p:bgPr></p:bg><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>\(shapes.xml)</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sld>
        """
    }

    private static func deckThemeXML(_ theme: Theme) -> String {
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <a:theme xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" name="Lumen"><a:themeElements><a:clrScheme name="Lumen"><a:dk1><a:srgbClr val="\(theme.text)"/></a:dk1><a:lt1><a:srgbClr val="\(theme.background)"/></a:lt1><a:dk2><a:srgbClr val="\(theme.primary)"/></a:dk2><a:lt2><a:srgbClr val="\(theme.surface)"/></a:lt2><a:accent1><a:srgbClr val="\(theme.primary)"/></a:accent1><a:accent2><a:srgbClr val="\(theme.accent)"/></a:accent2><a:accent3><a:srgbClr val="70AD47"/></a:accent3><a:accent4><a:srgbClr val="FFC000"/></a:accent4><a:accent5><a:srgbClr val="7F6084"/></a:accent5><a:accent6><a:srgbClr val="4BACC6"/></a:accent6><a:hlink><a:srgbClr val="\(theme.accent)"/></a:hlink><a:folHlink><a:srgbClr val="\(theme.muted)"/></a:folHlink></a:clrScheme><a:fontScheme name="Lumen"><a:majorFont><a:latin typeface="Calibri"/><a:ea typeface=""/><a:cs typeface=""/></a:majorFont><a:minorFont><a:latin typeface="Calibri"/><a:ea typeface=""/><a:cs typeface=""/></a:minorFont></a:fontScheme><a:fmtScheme name="Lumen"><a:fillStyleLst><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:fillStyleLst><a:lnStyleLst><a:ln w="6350"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln><a:ln w="12700"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln><a:ln w="19050"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln></a:lnStyleLst><a:effectStyleLst><a:effectStyle><a:effectLst/></a:effectStyle><a:effectStyle><a:effectLst/></a:effectStyle><a:effectStyle><a:effectLst/></a:effectStyle></a:effectStyleLst><a:bgFillStyleLst><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:bgFillStyleLst></a:fmtScheme></a:themeElements></a:theme>
        """
    }

    // MARK: Shared

    static func rels(_ items: [(id: String, type: String, target: String)]) -> String {
        "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
            + items.map { "<Relationship Id=\"\($0.id)\" Type=\"\($0.type)\" Target=\"\($0.target)\"/>" }.joined() + "</Relationships>"
    }

    static func escape(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            // Control characters XML can't hold.
            case _ where scalar.value < 0x20 && scalar != "\n" && scalar != "\t" && scalar != "\r": continue
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    static func hex(_ value: String?, _ fallback: String) -> String {
        let clean = (value ?? "").trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "#", with: "")
        if clean.range(of: #"^[0-9a-fA-F]{6}$"#, options: .regularExpression) != nil { return clean.uppercased() }
        if clean.range(of: #"^[0-9a-fA-F]{3}$"#, options: .regularExpression) != nil { return clean.map { "\($0)\($0)" }.joined().uppercased() }
        return fallback
    }

    static func isRTL(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x0590...0x08FF).contains($0.value) }
    }

    private static func string(_ value: Any?) -> String {
        switch value {
        case nil, is NSNull: ""
        case let text as String: text
        case let number as NSNumber: number.stringValue
        default: "\(value!)"
        }
    }

    private static func number(_ value: Any) -> Double {
        if let number = value as? NSNumber { return number.doubleValue }
        if let text = value as? String { return Double(text.replacingOccurrences(of: ",", with: "")) ?? 0 }
        return 0
    }

    private static func shortNumber(_ value: Double) -> String {
        if abs(value) >= 1_000_000 { return String(format: "%.1fM", value / 1_000_000) }
        if abs(value) >= 10_000 { return String(format: "%.0fK", value / 1000) }
        return value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
    }

    /// JSON as models write it: maybe in a ```json fence, with // or /* */ comments and trailing commas.
    public static func looseJSON(_ text: String) -> Any? {
        var source = text.trimmingCharacters(in: .whitespacesAndNewlines)
        source = source.replacingOccurrences(of: #"^```(json)?\s*"#, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"```\s*$"#, with: "", options: .regularExpression)
        var out = ""
        var inString = false
        var index = source.startIndex
        while index < source.endIndex {
            let ch = source[index]
            let next = source.index(after: index)
            if inString {
                out.append(ch)
                if ch == "\\", next < source.endIndex { out.append(source[next]); index = source.index(after: next); continue }
                if ch == "\"" { inString = false }
            } else if ch == "\"" {
                inString = true; out.append(ch)
            } else if ch == "/", next < source.endIndex, source[next] == "/" {
                while index < source.endIndex, source[index] != "\n" { index = source.index(after: index) }
                out.append("\n"); continue
            } else if ch == "/", next < source.endIndex, source[next] == "*" {
                guard let end = source.range(of: "*/", range: next..<source.endIndex) else { break }
                index = end.upperBound; continue
            } else { out.append(ch) }
            index = next
        }
        out = out.replacingOccurrences(of: #",\s*([}\]])"#, with: "$1", options: .regularExpression)
        guard let data = out.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }
}

/// A plain (stored, uncompressed) ZIP archive: what Office files are, and all they need.
public enum Zip {
    private static let table: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    public static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data { crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        return crc ^ 0xFFFF_FFFF
    }

    public static func archive(_ files: [(name: String, data: Data)]) -> Data {
        var out = Data()
        var central = Data()
        func u16(_ v: Int, _ d: inout Data) { var x = UInt16(truncatingIfNeeded: v).littleEndian; d.append(Data(bytes: &x, count: 2)) }
        func u32(_ v: UInt32, _ d: inout Data) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
        let time = 0, date = (2026 - 1980) << 9 | 1 << 5 | 1
        for file in files {
            let name = Data(file.name.utf8)
            let crc = crc32(file.data)
            let offset = UInt32(out.count)
            u32(0x0403_4B50, &out); u16(20, &out); u16(0x0800, &out); u16(0, &out); u16(time, &out); u16(date, &out)
            u32(crc, &out); u32(UInt32(file.data.count), &out); u32(UInt32(file.data.count), &out)
            u16(name.count, &out); u16(0, &out); out.append(name); out.append(file.data)
            u32(0x0201_4B50, &central); u16(20, &central); u16(20, &central); u16(0x0800, &central); u16(0, &central)
            u16(time, &central); u16(date, &central); u32(crc, &central); u32(UInt32(file.data.count), &central); u32(UInt32(file.data.count), &central)
            u16(name.count, &central); u16(0, &central); u16(0, &central); u16(0, &central); u16(0, &central); u32(0, &central)
            u32(offset, &central); central.append(name)
        }
        let start = UInt32(out.count)
        out.append(central)
        u32(0x0605_4B50, &out); u16(0, &out); u16(0, &out); u16(files.count, &out); u16(files.count, &out)
        u32(UInt32(central.count), &out); u32(start, &out); u16(0, &out)
        return out
    }
}
