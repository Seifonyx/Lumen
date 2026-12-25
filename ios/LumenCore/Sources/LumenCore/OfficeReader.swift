import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// The text of a Word, Excel or PowerPoint file, read on the phone, so any model can use it.
public enum OfficeReader {
    public static let extensions: Set<String> = ["docx", "docm", "xlsx", "xlsm", "pptx", "pptm"]
    public enum Failure: Error { case unreadable }

    public static func text(_ data: Data, fileExtension: String) throws -> String {
        let archive = try ZipReader(data)
        switch fileExtension.lowercased() {
        case "docx", "docm": return try word(archive)
        case "xlsx", "xlsm": return try excel(archive)
        case "pptx", "pptm": return try powerPoint(archive)
        default: throw Failure.unreadable
        }
    }

    /// Elements are named by their local part ("w:p" → "p").
    private final class Walker: NSObject, XMLParserDelegate {
        var start: (String, [String: String]) -> Void = { _, _ in }
        var end: (String) -> Void = { _ in }
        var characters: (String) -> Void = { _ in }
        private func local(_ name: String) -> String { name.split(separator: ":").last.map(String.init) ?? name }
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            start(local(name), Dictionary(attributes.map { (local($0.key), $0.value) }, uniquingKeysWith: { first, _ in first }))
        }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) { end(local(name)) }
        func parser(_ parser: XMLParser, foundCharacters string: String) { characters(string) }
    }
    private static func walk(_ data: Data, _ set: (Walker) -> Void) throws {
        let parser = XMLParser(data: data), walker = Walker()
        parser.shouldResolveExternalEntities = false
        set(walker)
        parser.delegate = walker
        guard parser.parse() else { throw Failure.unreadable }
    }

    private static func word(_ archive: ZipReader) throws -> String {
        var out = "", paragraph = "", inText = false, heading = 0, cells: [String] = [], depth = 0
        try walk(try archive.file("word/document.xml")) { walker in
            walker.start = { name, attributes in
                switch name {
                case "t": inText = true
                case "tab": paragraph += "\t"
                case "br", "cr": paragraph += "\n"
                case "p": if depth == 0 { paragraph = "" }; heading = 0
                case "pStyle":
                    let style = attributes["val"]?.lowercased() ?? ""
                    if style.hasPrefix("heading"), let level = Int(style.dropFirst(7)) { heading = min(level, 6) }
                    else if style == "title" { heading = 1 }
                case "tbl": depth += 1
                case "tr": if depth == 1 { cells = [] }
                case "tc": if depth == 1 { paragraph = "" }
                default: break
                }
            }
            walker.characters = { if inText { paragraph += $0 } }
            walker.end = { name in
                switch name {
                case "t": inText = false
                case "p":
                    if depth > 0 { paragraph += " " }
                    else if !paragraph.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        out += (heading > 0 ? String(repeating: "#", count: heading) + " " : "") + paragraph + "\n\n"
                    }
                case "tc": if depth == 1 { cells.append(paragraph.split(whereSeparator: \.isWhitespace).joined(separator: " ")) }
                case "tr": if depth == 1 { out += "| " + cells.joined(separator: " | ") + " |\n" }
                case "tbl": depth -= 1; if depth == 0 { out += "\n"; paragraph = "" }
                default: break
                }
            }
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func powerPoint(_ archive: ZipReader) throws -> String {
        func number(_ name: String) -> Int { Int(name.filter(\.isNumber)) ?? 0 }
        let slides = archive.names.filter { $0.range(of: #"^ppt/slides/slide\d+\.xml$"#, options: .regularExpression) != nil }.sorted { number($0) < number($1) }
        guard !slides.isEmpty else { throw Failure.unreadable }
        return try slides.enumerated().map { index, name in
            var lines: [String] = [], line = "", inText = false
            try walk(try archive.file(name)) { walker in
                walker.start = { name, _ in if name == "t" { inText = true } else if name == "br" { line += " " } }
                walker.characters = { if inText { line += $0 } }
                walker.end = { name in
                    if name == "t" { inText = false }
                    else if name == "p" { if !line.trimmingCharacters(in: .whitespaces).isEmpty { lines.append(line) }; line = "" }
                }
            }
            return "## Slide \(index + 1)\n" + lines.joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    private static func excel(_ archive: ZipReader) throws -> String {
        // Text is kept once and pointed to by number.
        var shared: [String] = []
        if let data = try? archive.file("xl/sharedStrings.xml") {
            var item = "", inText = false, phonetic = false
            try walk(data) { walker in
                walker.start = { name, _ in
                    if name == "si" { item = "" } else if name == "t" { inText = !phonetic } else if name == "rPh" { phonetic = true }
                }
                walker.characters = { if inText { item += $0 } }
                walker.end = { name in
                    if name == "t" { inText = false } else if name == "rPh" { phonetic = false } else if name == "si" { shared.append(item) }
                }
            }
        }
        let dates = dateStyles(archive)
        var sheets: [(name: String, id: String)] = [], targets: [String: String] = [:]
        try walk(try archive.file("xl/workbook.xml")) { $0.start = { name, attributes in
            // "r:id" and "sheetId" both end in an id; the relation's is the plain one.
            if name == "sheet", let title = attributes["name"], let id = attributes["id"] { sheets.append((title, id)) }
        } }
        try walk(try archive.file("xl/_rels/workbook.xml.rels")) { $0.start = { name, attributes in
            if name == "Relationship", let id = attributes["Id"], let target = attributes["Target"] { targets[id] = target }
        } }
        var out: [String] = []
        for sheet in sheets {
            guard let target = targets[sheet.id], let data = try? archive.file(target.hasPrefix("/") ? String(target.dropFirst()) : "xl/" + target) else { continue }
            var rows: [String] = [], row: [String] = [], type = "", style = -1, column = 0, value = "", reading = false
            try walk(data) { walker in
                walker.start = { name, attributes in
                    switch name {
                    case "row": row = []
                    case "c":
                        type = attributes["t"] ?? ""; style = attributes["s"].flatMap(Int.init) ?? -1; value = ""
                        column = attributes["r"].map(Self.column) ?? row.count
                    case "v", "t": reading = true
                    default: break
                    }
                }
                walker.characters = { if reading { value += $0 } }
                walker.end = { name in
                    switch name {
                    case "v", "t": reading = false
                    case "c":
                        var text = value
                        if type == "s" { text = Int(value).flatMap { shared.indices.contains($0) ? shared[$0] : nil } ?? "" }
                        else if type == "b" { text = value == "1" ? "TRUE" : "FALSE" }
                        else if type.isEmpty || type == "n", dates.contains(style), let serial = Double(value) { text = Self.date(serial) }
                        while row.count < min(column, 200) { row.append("") }
                        if row.count < 200 { row.append(text.split(whereSeparator: \.isNewline).joined(separator: " ").replacingOccurrences(of: "\t", with: " ")) }
                    case "row": if row.contains(where: { !$0.isEmpty }) { rows.append(row.joined(separator: "\t")) }
                    default: break
                    }
                }
            }
            out.append("## Sheet: \(sheet.name)\n" + rows.joined(separator: "\n"))
        }
        guard !out.isEmpty else { throw Failure.unreadable }
        return out.joined(separator: "\n\n")
    }

    /// "AB12" → 27.
    private static func column(_ reference: String) -> Int {
        reference.uppercased().unicodeScalars.prefix { ("A"..."Z").contains($0) }.reduce(0) { $0 * 26 + Int($1.value) - 64 } - 1
    }

    /// Cell styles that show a number as a date.
    private static func dateStyles(_ archive: ZipReader) -> Set<Int> {
        guard let data = try? archive.file("xl/styles.xml") else { return [] }
        var custom = Set<Int>(), found = Set<Int>(), index = 0, inCells = false
        try? walk(data) { walker in
            walker.start = { name, attributes in
                switch name {
                case "numFmt":
                    let code = (attributes["formatCode"] ?? "").replacingOccurrences(of: #""[^"]*"|\[[^\]]*\]"#, with: "", options: .regularExpression)
                    if let id = attributes["numFmtId"].flatMap(Int.init), code.range(of: "[ymdhYMDH]", options: .regularExpression) != nil { custom.insert(id) }
                case "cellXfs": inCells = true
                case "xf" where inCells:
                    let id = attributes["numFmtId"].flatMap(Int.init) ?? 0
                    if (14...22).contains(id) || (45...47).contains(id) || custom.contains(id) { found.insert(index) }
                    index += 1
                default: break
                }
            }
            walker.end = { if $0 == "cellXfs" { inCells = false } }
        }
        return found
    }

    /// Excel counts days from 30 December 1899.
    private static func date(_ serial: Double) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = serial < 1 ? "HH:mm" : serial.truncatingRemainder(dividingBy: 1) == 0 ? "yyyy-MM-dd" : "yyyy-MM-dd HH:mm"
        return formatter.string(from: Date(timeIntervalSince1970: ((serial - 25_569) * 86_400).rounded()))
    }
}

/// Reads a ZIP held in memory. Sizes are checked before anything is unpacked, so a small file can't grow without end.
struct ZipReader {
    enum Failure: Error { case invalid, missing, tooLarge }
    private struct Entry { let method: Int, packed: Int, size: Int, offset: Int }
    private let bytes: [UInt8]
    private var entries: [String: Entry] = [:]
    var names: [String] { Array(entries.keys) }
    private static let limit = 40_000_000

    init(_ data: Data) throws {
        bytes = [UInt8](data)
        guard bytes.count > 22 else { throw Failure.invalid }
        func u16(_ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 }
        func u32(_ at: Int) -> Int { u16(at) | u16(at + 2) << 16 }
        // The directory's end marker is the last thing in the file, before an optional comment.
        var end = bytes.count - 22
        let lowest = max(0, end - 65_535)
        while end >= lowest, u32(end) != 0x0605_4b50 { end -= 1 }
        guard end >= lowest else { throw Failure.invalid }
        var at = u32(end + 16)
        for _ in 0..<u16(end + 10) {
            guard at + 46 <= bytes.count, u32(at) == 0x0201_4b50 else { throw Failure.invalid }
            let name = u16(at + 28), next = at + 46 + name + u16(at + 30) + u16(at + 32)
            guard at + 46 + name <= bytes.count else { throw Failure.invalid }
            entries[String(decoding: bytes[(at + 46)..<(at + 46 + name)], as: UTF8.self)] =
                Entry(method: u16(at + 10), packed: u32(at + 20), size: u32(at + 24), offset: u32(at + 42))
            at = next
        }
    }

    func file(_ name: String) throws -> Data {
        guard let entry = entries[name] else { throw Failure.missing }
        guard entry.size <= Self.limit else { throw Failure.tooLarge }
        guard entry.offset + 30 <= bytes.count else { throw Failure.invalid }
        func u16(_ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 }
        let start = entry.offset + 30 + u16(entry.offset + 26) + u16(entry.offset + 28)
        guard start + entry.packed <= bytes.count else { throw Failure.invalid }
        switch entry.method {
        case 0: return Data(bytes[start..<(start + entry.packed)])
        case 8: return Data(try Inflate.unpack(bytes, from: start, to: start + entry.packed, size: entry.size))
        default: throw Failure.invalid
        }
    }
}

/// DEFLATE (RFC 1951), the compression inside ZIP files.
enum Inflate {
    enum Failure: Error { case invalid }
    /// Codes by length: how many of each length, and the symbols in code order.
    private struct Codes {
        var counts = [Int](repeating: 0, count: 16), symbols: [Int] = []
        init(_ lengths: ArraySlice<Int>) {
            for length in lengths { counts[length] += 1 }
            counts[0] = 0
            var offsets = [Int](repeating: 0, count: 16)
            for length in 1..<15 { offsets[length + 1] = offsets[length] + counts[length] }
            symbols = [Int](repeating: 0, count: lengths.count)
            for (symbol, length) in lengths.enumerated() where length > 0 { symbols[offsets[length]] = symbol; offsets[length] += 1 }
        }
    }
    private static let lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    private static let lengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    private static let distanceBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]
    private static let distanceExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
    private static let order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]
    private static let fixedLengths = Codes((0..<288).map { (index: Int) -> Int in index < 144 ? 8 : index < 256 ? 9 : index < 280 ? 7 : 8 }[...])
    private static let fixedDistances = Codes([Int](repeating: 5, count: 30)[...])

    static func unpack(_ input: [UInt8], from start: Int, to end: Int, size: Int) throws -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(size)
        var at = start, hold = 0, held = 0
        func bits(_ count: Int) throws -> Int {
            while held < count {
                guard at < end else { throw Failure.invalid }
                hold |= Int(input[at]) << held; at += 1; held += 8
            }
            defer { hold >>= count; held -= count }
            return hold & ((1 << count) - 1)
        }
        func symbol(_ codes: Codes) throws -> Int {
            var code = 0, first = 0, index = 0
            for length in 1...15 {
                code |= try bits(1)
                let count = codes.counts[length]
                if code - count < first { return codes.symbols[index + code - first] }
                index += count; first = (first + count) << 1; code <<= 1
            }
            throw Failure.invalid
        }
        var last = false
        while !last {
            last = try bits(1) == 1
            switch try bits(2) {
            case 0:
                hold = 0; held = 0
                guard at + 4 <= end else { throw Failure.invalid }
                let count = Int(input[at]) | Int(input[at + 1]) << 8
                at += 4
                guard at + count <= end, out.count + count <= size else { throw Failure.invalid }
                out += input[at..<(at + count)]; at += count
            case let kind where kind == 1 || kind == 2:
                var lengths = fixedLengths, distances = fixedDistances
                if kind == 2 {
                    let literals = try bits(5) + 257, spans = try bits(5) + 1, given = try bits(4) + 4
                    var all = [Int](repeating: 0, count: 19)
                    for index in 0..<given { all[order[index]] = try bits(3) }
                    let codes = Codes(all[...])
                    all = []
                    while all.count < literals + spans {
                        let next = try symbol(codes)
                        if next < 16 { all.append(next); continue }
                        guard next != 16 || !all.isEmpty else { throw Failure.invalid }
                        let value = next == 16 ? all[all.count - 1] : 0
                        let count = next == 16 ? try bits(2) + 3 : next == 17 ? try bits(3) + 3 : try bits(7) + 11
                        all += [Int](repeating: value, count: count)
                    }
                    guard all.count == literals + spans else { throw Failure.invalid }
                    lengths = Codes(all[..<literals]); distances = Codes(all[literals...])
                }
                while true {
                    let next = try symbol(lengths)
                    if next < 256 {
                        guard out.count < size else { throw Failure.invalid }
                        out.append(UInt8(next)); continue
                    }
                    if next == 256 { break }
                    guard next - 257 < lengthBase.count else { throw Failure.invalid }
                    let length = lengthBase[next - 257] + (try bits(lengthExtra[next - 257]))
                    let span = try symbol(distances)
                    guard span < distanceBase.count else { throw Failure.invalid }
                    let distance = distanceBase[span] + (try bits(distanceExtra[span]))
                    guard distance <= out.count, out.count + length <= size else { throw Failure.invalid }
                    let from = out.count - distance
                    for offset in 0..<length { out.append(out[from + offset]) }
                }
            default: throw Failure.invalid
            }
        }
        guard out.count == size else { throw Failure.invalid }
        return out
    }
}
