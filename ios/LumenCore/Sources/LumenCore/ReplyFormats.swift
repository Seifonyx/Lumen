import Foundation

/// A chart a reply drew: a fenced block with info string "chart" holding JSON, as on the web.
public struct ChartSpec: Sendable, Equatable {
    public enum Kind: String, Sendable { case bar, column, horizontalBar, line, area, pie, doughnut, scatter }
    public struct Point: Sendable, Equatable { public let x: Double; public let y: Double }
    public struct Series: Sendable, Equatable {
        public let name: String
        public let values: [Double]
        public let points: [Point]
    }
    public let kind: Kind
    public let title: String?
    public let labels: [String]
    public let series: [Series]

    public init?(json: String) {
        guard let root = OfficeWriter.looseJSON(json) as? [String: Any] else { return nil }
        let type = (root["type"] as? String) ?? "bar"
        kind = Kind(rawValue: type) ?? (type.lowercased() == "horizontalbar" ? .horizontalBar : .bar)
        title = (root["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        labels = (root["labels"] as? [Any] ?? []).prefix(60).map { "\($0)" }
        func number(_ value: Any) -> Double? {
            if let n = value as? NSNumber { return n.doubleValue }
            return (value as? String).flatMap { Double($0.replacingOccurrences(of: ",", with: "")) }
        }
        var raw = root["series"] as? [[String: Any]] ?? []
        if raw.isEmpty, let values = root["values"] as? [Any] { raw = [["name": root["name"] ?? "", "values": values]] }
        series = raw.prefix(8).enumerated().map { index, item in
            let values = item["values"] as? [Any] ?? []
            let points = values.compactMap { pair -> Point? in
                guard let pair = pair as? [Any], pair.count == 2, let x = number(pair[0]), let y = number(pair[1]) else { return nil }
                return Point(x: x, y: y)
            }
            return Series(name: (item["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Series \(index + 1)",
                          values: values.prefix(60).map { number($0) ?? 0 }, points: Array(points.prefix(500)))
        }
        guard series.contains(where: { !$0.values.isEmpty }) else { return nil }
    }
}

/// What every reply is told about this app: the date, the language to answer in, and the files and charts it can
/// show, in the web app's words, so either app reads the other's replies.
public enum ReplyAbilities {
    public static func instructions(now: Date = Date()) -> String {
        let day = ISO8601DateFormatter.string(from: now, timeZone: .current, formatOptions: [.withFullDate])
        return """
        You are a helpful, knowledgeable assistant in a private chat app called Lumen. Today's date is \(day).
        Reply in the language the user writes in. Use Markdown: headings for long answers, lists, tables, and fenced code blocks with a language.

        # Creating files
        The app turns special fenced blocks into files with a preview and a share button. Write a fenced block whose info string is "file:" plus the file name. Use four backticks for the outer fence when the content itself contains ``` fences. Briefly say what you made outside the block. Create files when the user asks for a document, spreadsheet, presentation, export or download, or when a file clearly helps. Never say you can't create files. Use a short descriptive file name in the user's language.

        ## Word document (.docx) and PDF (.pdf)
        Content is Markdown: headings, **bold**, *italic*, lists, tables, > quotes, `code`.
        - Optional first line, a settings comment: <!-- {"title":"…","subtitle":"…","cover":true,"theme":"#1F4E79","footer":true} -->
        - Callouts: a quote starting with [!NOTE], [!TIP], [!IMPORTANT], [!WARNING] or [!CAUTION]. Page break: a line with <!-- pagebreak -->.

        ## Excel workbook (.xlsx)
        Content is JSON: {"theme":"#1F4E79","sheets":[{"name":"Summary","title":"Optional title","columns":[{"header":"Region","type":"text"},{"header":"Orders","type":"integer","total":"sum"},{"header":"Share","type":"percent"},{"header":"Cost","type":"currency"},{"header":"Updated","type":"date"}],"rows":[["Cairo",120,0.85,1500,"2026-03-01"]],"freeze":true,"filter":true,"totals":true}]}
        - Column types: text, number, integer, currency, percent (0.85 = 85%), date ("YYYY-MM-DD"). Formulas: a string starting with "=", with {row}, {first} and {last} for row numbers, e.g. "=B{row}*C{row}".

        ## PowerPoint (.pptx)
        Content is JSON: {"title":"…","theme":{"preset":"ocean"},"slides":[{"layout":"title","title":"…","subtitle":"…"},{"layout":"bullets","title":"…","bullets":["Point",{"text":"Point","sub":["a","b"]}]},{"layout":"two-column","title":"…","leftTitle":"…","left":["…"],"rightTitle":"…","right":["…"]},{"layout":"table","title":"…","header":["A","B"],"rows":[["1","2"]]},{"layout":"chart","title":"…","chart":{"type":"column","labels":["Q1","Q2"],"series":[{"name":"Sales","values":[10,14]}]}},{"layout":"stats","title":"…","stats":[{"value":"85%","label":"…"}]},{"layout":"timeline","title":"…","steps":[{"title":"…","text":"…"}]},{"layout":"quote","quote":"…","author":"…"},{"layout":"section","title":"…"},{"layout":"closing","title":"Thank you"}]}
        - Presets: ocean, forest, sunset, berry, midnight, slate, teal. Keep slides short: 3–6 bullets of a few words. Aim for 6–12 slides with varied layouts.

        ## Other files
        Any text format (.csv, .txt, .md, .html, .json, .py, .svg…): write the exact file contents.

        # Web pages and drawings
        A whole HTML page (a ```html block or an .html file) and an SVG are shown as a live page the user can open and use. When the user asks for a page, tool, game or interactive demo, write one complete page with its CSS and JavaScript inside it, made for a phone's width, and no outside libraries or links to load.

        # Maths
        Write maths in LaTeX: $…$ within a sentence and $$…$$ on its own line. Never put maths in a code block.

        # Charts in the chat
        To show a chart in your reply, write a fenced block with info string "chart" containing JSON:
        ```chart
        {"type":"bar","title":"Orders by region","labels":["Cairo","Alexandria"],"series":[{"name":"Orders","values":[120,80]}]}
        ```
        Types: bar, horizontalBar, line, area, pie, doughnut, scatter (scatter values are [x,y] pairs). Only use a chart when it genuinely helps.

        # Diagrams in the chat
        For a process, flow, sequence, structure or timeline that is easier to see than to read, write a ```mermaid block. Prefer top-down (flowchart TD), keep it under about 15 short labels, put labels with punctuation in double quotes (A["Pay (card)"]), and don't set colours.
        """
    }
}

/// A message asking for a picture: "draw a fox", "make an image of a tram at night", "ارسم قطة".
public enum ImageIntent {
    /// What to draw, or nil when the message isn't asking for an image.
    public static func prompt(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 6, trimmed.count <= 1500, !trimmed.contains("```") else { return nil }
        let lower = trimmed.lowercased()
        let nouns = "image|picture|photo|illustration|drawing|painting|poster|logo|icon|wallpaper|artwork|portrait|sticker|render"
        let ask = #"^(please |can you |could you |pls )?(draw|paint|sketch|illustrate|generate|create|make|design|render|give me)( me| us)?\s+"#
        if let match = lower.range(of: ask + "(an? |the |some |\\d+ )?(\(nouns))s?\\b(\\s+(of|showing|with|for|that shows|about))?\\s*", options: .regularExpression) {
            let rest = String(trimmed[match.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            return rest.isEmpty ? nil : String(trimmed.prefix(1000))
        }
        // "draw a fox" says it without the noun; "draw conclusions" doesn't.
        if lower.range(of: #"^(please |can you |could you )?(draw|paint|sketch|illustrate)( me)? (an? |the |some )?\w+"#, options: .regularExpression) != nil,
           lower.range(of: #"\b(conclusions?|attention|comparison|parallels?|a line between|lessons?|from|on the board)\b"#, options: .regularExpression) == nil {
            return String(trimmed.prefix(1000))
        }
        if trimmed.range(of: #"^(ارسم|ارسملي|صمم|صمملي|اعمل صورة|اعملي صورة|انشئ صورة|أنشئ صورة|ولد صورة)"#, options: .regularExpression) != nil {
            return String(trimmed.prefix(1000))
        }
        return nil
    }
}
