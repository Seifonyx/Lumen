import Foundation

/// The colours of code: which words are keywords, strings, numbers, types, function names and comments. A small
/// reader per family of languages rather than a full grammar: it never fails on half-written code, so a reply can be
/// coloured while it is still arriving.
public enum CodeHighlighter {
    public enum Token: String, Sendable { case keyword, string, number, type, function, comment }
    public struct Piece: Equatable, Sendable {
        public let text: String
        public let token: Token?
    }

    /// Longer code stays plain: colouring it would hold up scrolling.
    public static let maximumLength = 40_000

    /// The code in order as coloured and plain pieces; joined, they are the code unchanged.
    public static func pieces(_ code: String, language: String?) -> [Piece] {
        guard let name = canonical(language), code.utf8.count <= maximumLength else { return code.isEmpty ? [] : [Piece(text: code, token: nil)] }
        var scanner = Scanner(Array(code.utf8))
        switch name {
        case "diff": scanner.diff()
        case "html", "xml": scanner.markup(html: name == "html")
        case "css": scanner.css()
        case "json": scanner.json()
        case "yaml": scanner.yaml()
        default:
            guard let grammar = grammars[name] else { return code.isEmpty ? [] : [Piece(text: code, token: nil)] }
            scanner.code(grammar)
        }
        return scanner.finish()
    }

    /// The language's own name for a code block's header: "js" → "JavaScript".
    public static func displayName(_ language: String?) -> String {
        guard let raw = language?.split(whereSeparator: { $0.isWhitespace || $0 == "{" }).first.map(String.init), !raw.isEmpty else { return "Code" }
        let names = ["javascript": "JavaScript", "typescript": "TypeScript", "python": "Python", "swift": "Swift", "java": "Java", "kotlin": "Kotlin",
                     "c": "C", "cpp": "C++", "csharp": "C#", "go": "Go", "rust": "Rust", "php": "PHP", "ruby": "Ruby", "sql": "SQL", "bash": "Shell",
                     "r": "R", "dart": "Dart", "html": "HTML", "xml": "XML", "css": "CSS", "json": "JSON", "yaml": "YAML", "diff": "Diff"]
        let special = ["jsx": "JSX", "tsx": "TSX", "svg": "SVG", "scss": "SCSS", "toml": "TOML", "powershell": "PowerShell", "ps1": "PowerShell", "latex": "LaTeX", "tex": "LaTeX",
                       "md": "Markdown", "markdown": "Markdown", "text": "Text", "txt": "Text", "plaintext": "Text", "mermaid": "Diagram", "csv": "CSV", "dockerfile": "Dockerfile"]
        let key = raw.lowercased()
        return special[key] ?? canonical(key).flatMap { names[$0] } ?? raw
    }

    static func canonical(_ language: String?) -> String? {
        guard let raw = language?.lowercased().split(whereSeparator: { $0.isWhitespace || $0 == "{" }).first.map(String.init) else { return nil }
        switch raw {
        case "js", "jsx", "mjs", "cjs", "javascript", "node": return "javascript"
        case "ts", "tsx", "typescript": return "typescript"
        case "py", "python", "python3", "ipython": return "python"
        case "kt", "kts", "kotlin": return "kotlin"
        case "h", "c", "objc", "objective-c", "arduino": return "c"
        case "c++", "cpp", "cc", "hpp", "cxx": return "cpp"
        case "cs", "c#", "csharp": return "csharp"
        case "golang", "go": return "go"
        case "rs", "rust": return "rust"
        case "rb", "ruby": return "ruby"
        case "sh", "bash", "zsh", "shell", "console", "powershell", "ps1", "dockerfile": return "bash"
        case "sql", "mysql", "postgres", "postgresql", "sqlite", "plsql", "tsql": return "sql"
        case "html", "htm", "vue", "svelte": return "html"
        case "xml", "svg", "plist", "xaml": return "xml"
        case "css", "scss", "less", "sass": return "css"
        case "json", "json5", "jsonc", "jsonl": return "json"
        case "yaml", "yml", "toml", "ini": return "yaml"
        case "diff", "patch": return "diff"
        case "swift", "java", "php", "r", "dart": return raw
        default: return nil
        }
    }

    struct Grammar: Sendable {
        var keywords: Set<String>
        var line: [String] = ["//"]
        var block: (String, String)? = ("/*", "*/")
        var quotes = "\"'"
        /// Three quotes in a row open a string that runs over lines.
        var triple = false
        var ignoresCase = false
        /// Words that start with a capital are types.
        var capitalTypes = true
        var types: Set<String> = []
    }

    private static func words(_ list: String) -> Set<String> { Set(list.split(separator: " ").map(String.init)) }
    private static let cWords = "auto break case const continue default do else enum extern false for goto if inline return sizeof static struct switch true typedef union volatile while NULL"
    private static let cTypes = "bool char double float int long short signed unsigned void size_t int8_t int16_t int32_t int64_t uint8_t uint16_t uint32_t uint64_t"
    private static let jsWords = "as async await break case catch class const continue debugger default delete do else export extends false finally for from function get if import in instanceof let new null of return set static super switch this throw true try typeof undefined var void while with yield"

    static let grammars: [String: Grammar] = [
        "swift": Grammar(keywords: words("actor any as associatedtype async await break case catch class continue convenience default defer deinit do else enum extension fallthrough false fileprivate final for func get guard if import in indirect init inout internal is lazy let mutating nil nonisolated nonmutating open operator override private protocol public repeat required rethrows return self Self set some static struct subscript super switch throw throws true try typealias unowned var weak where while"), quotes: "\"", triple: true),
        "javascript": Grammar(keywords: words(jsWords), quotes: "\"'`"),
        "typescript": Grammar(keywords: words(jsWords + " abstract declare enum implements infer interface is keyof namespace private protected public readonly satisfies type"), quotes: "\"'`", types: words("any bigint boolean never number object string symbol unknown")),
        "python": Grammar(keywords: words("and as assert async await break class continue def del elif else except False finally for from global if import in is lambda match case None nonlocal not or pass raise return self True try while with yield"), line: ["#"], block: nil, triple: true, types: words("bool bytes dict float int list object set str tuple")),
        "java": Grammar(keywords: words("abstract assert break case catch class const continue default do else enum extends false final finally for if implements import instanceof interface native new null package private protected public record return sealed static super switch synchronized this throw throws transient true try var volatile while yield"), triple: true, types: words("boolean byte char double float int long short void")),
        "kotlin": Grammar(keywords: words("abstract as break by catch class companion const continue data do else enum false final finally for fun get if import in init inline interface internal is it lateinit null object open operator out override package private protected public return sealed set super suspend this throw true try typealias val var when where while"), triple: true),
        "dart": Grammar(keywords: words("abstract as assert async await break case catch class const continue default do else enum export extends extension external factory false final finally for get if implements import in is late library mixin new null on operator part required rethrow return set show static super switch sync this throw true try typedef var while with yield"), triple: true, types: words("bool double dynamic int num void")),
        "c": Grammar(keywords: words(cWords), capitalTypes: false, types: words(cTypes)),
        "cpp": Grammar(keywords: words(cWords + " catch class constexpr consteval co_await co_return co_yield concept delete explicit export final friend mutable namespace new noexcept nullptr operator override private protected public requires static_cast dynamic_cast reinterpret_cast template this throw try typename using virtual"), types: words(cTypes + " string vector map set pair wchar_t")),
        "csharp": Grammar(keywords: words("abstract as async await base break case catch checked class const continue default delegate do else enum event explicit extern false finally fixed for foreach get if implicit in init interface internal is lock namespace new null operator out override params partial private protected public readonly record ref required return sealed set sizeof stackalloc static struct switch this throw true try typeof unchecked unsafe using var virtual volatile when where while yield"), types: words("bool byte char decimal double dynamic float int long nint object sbyte short string uint ulong ushort void")),
        "go": Grammar(keywords: words("break case chan const continue default defer else fallthrough false for func go goto if import interface iota map nil package range return select struct switch true type var"), quotes: "\"'`", capitalTypes: false, types: words("any bool byte complex64 complex128 error float32 float64 int int8 int16 int32 int64 rune string uint uint8 uint16 uint32 uint64 uintptr")),
        "rust": Grammar(keywords: words("as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait true type union unsafe use where while"), types: words("bool char f32 f64 i8 i16 i32 i64 i128 isize str u8 u16 u32 u64 u128 usize")),
        "php": Grammar(keywords: words("abstract and array as break callable case catch class clone const continue declare default do echo else elseif enum extends false final finally fn for foreach function global goto if implements include include_once instanceof interface isset list match namespace new null or print private protected public readonly require require_once return static switch throw trait true try unset use var while yield"), line: ["//", "#"], types: words("bool float int iterable mixed object string void")),
        "ruby": Grammar(keywords: words("alias and attr_accessor attr_reader begin break case class def do else elsif end ensure extend false for if in include module next nil not or private protected raise redo require require_relative rescue retry return self super then true undef unless until when while yield"), line: ["#"], block: nil),
        "r": Grammar(keywords: words("break else FALSE for function if in library Inf NA NaN next NULL repeat return TRUE while"), line: ["#"], block: nil, capitalTypes: false),
        "bash": Grammar(keywords: words("case do done elif else esac exit export fi for function if in local read return select set shift source sudo then unset until while cd echo FROM RUN CMD COPY ENV WORKDIR ENTRYPOINT EXPOSE"), line: ["#"], block: nil, capitalTypes: false),
        "sql": Grammar(keywords: words("add all alter and as asc begin between by case cascade check column commit constraint create cross database default delete desc distinct drop else end except exists false foreign from full group having if in index inner insert intersect into is join key left like limit not null offset on or order outer over partition primary references replace returning right rollback select set table then transaction true truncate union unique update using values view when where with"), line: ["--"], ignoresCase: true, capitalTypes: false, types: words("bigint blob bool boolean char date datetime decimal double float int integer json jsonb numeric real serial smallint text time timestamp uuid varchar"))
    ]
}

private struct Scanner {
    typealias Token = CodeHighlighter.Token
    let b: [UInt8]
    var i = 0
    var end: Int
    private var start = 0
    private var out: [CodeHighlighter.Piece] = []

    init(_ bytes: [UInt8]) { b = bytes; end = bytes.count }

    private mutating func plain(to index: Int) {
        if start < index { out.append(.init(text: String(decoding: b[start..<index], as: UTF8.self), token: nil)) }
        start = index
    }
    /// Colours from `from` to where the reader is now.
    private mutating func mark(_ token: Token, from: Int) {
        guard from < i else { return }
        plain(to: from)
        out.append(.init(text: String(decoding: b[from..<i], as: UTF8.self), token: token))
        start = i
    }
    mutating func finish() -> [CodeHighlighter.Piece] { plain(to: b.count); return out }

    private func at(_ index: Int) -> UInt8 { index >= 0 && index < end ? b[index] : 0 }
    private func has(_ text: String, at index: Int) -> Bool {
        var k = index
        for byte in text.utf8 { if at(k) != byte { return false }; k += 1 }
        return true
    }
    private static func letter(_ c: UInt8) -> Bool { (c >= 97 && c <= 122) || (c >= 65 && c <= 90) || c == 95 || c >= 128 }
    private static func digit(_ c: UInt8) -> Bool { c >= 48 && c <= 57 }
    private static func space(_ c: UInt8) -> Bool { c == 32 || c == 9 || c == 10 || c == 13 }

    private mutating func toLineEnd() { while i < end, b[i] != 10 { i += 1 } }
    private mutating func through(_ close: String) {
        while i < end { if has(close, at: i) { i += close.utf8.count; return }; i += 1 }
    }
    /// A string from its opening quote; one that isn't closed ends with its line.
    private mutating func string(multiline: Bool) {
        let quote = b[i]
        i += 1
        while i < end {
            if b[i] == 92 { i = min(i + 2, end); continue }
            if b[i] == quote { i += 1; return }
            if b[i] == 10, !multiline { return }
            i += 1
        }
    }
    private mutating func number() {
        while i < end, Self.letter(b[i]) || Self.digit(b[i]) || (b[i] == 46 && Self.digit(at(i + 1))) { i += 1 }
    }
    private func word(from: Int) -> String { String(decoding: b[from..<i], as: UTF8.self) }

    mutating func code(_ g: CodeHighlighter.Grammar) {
        let quotes = Array(g.quotes.utf8)
        while i < end {
            let c = b[i], from = i
            if g.line.contains(where: { has($0, at: i) }), c != 35 || i == 0 || Self.space(at(i - 1)) {
                toLineEnd(); mark(.comment, from: from); continue
            }
            if let block = g.block, has(block.0, at: i) {
                i += block.0.utf8.count; through(block.1); mark(.comment, from: from); continue
            }
            if quotes.contains(c) {
                if g.triple, at(i + 1) == c, at(i + 2) == c {
                    i += 3
                    through(String(repeating: Character(UnicodeScalar(c)), count: 3))
                } else if c == 39, !g.triple, at(i + 1) != 92, at(i + 2) != 39, g.types.contains("usize") {
                    i += 1; continue // Rust's 'a is a lifetime, not a string.
                } else { string(multiline: c == 96) }
                mark(.string, from: from)
                continue
            }
            if Self.digit(c) { number(); mark(.number, from: from); continue }
            if c == 35 || c == 64, Self.letter(at(i + 1)) {
                // #include, #if, @State, @Override.
                i += 1
                while i < end, Self.letter(b[i]) || Self.digit(b[i]) { i += 1 }
                mark(.keyword, from: from)
                continue
            }
            if Self.letter(c) {
                while i < end, Self.letter(b[i]) || Self.digit(b[i]) { i += 1 }
                let name = word(from: from), key = g.ignoresCase ? name.lowercased() : name
                let member = at(from - 1) == 46
                if g.keywords.contains(key), !member { mark(.keyword, from: from) }
                else if g.types.contains(key), !member { mark(.type, from: from) }
                else if g.capitalTypes, c >= 65, c <= 90, name.count == 1 || name.contains(where: \.isLowercase) { mark(.type, from: from) }
                else if at(i) == 40 { mark(.function, from: from) }
                continue
            }
            i += 1
        }
    }

    mutating func json() {
        while i < end {
            let from = i, c = b[i]
            if c == 34 {
                string(multiline: false)
                var next = i
                while Self.space(at(next)) { next += 1 }
                mark(at(next) == 58 ? .type : .string, from: from)
            } else if Self.digit(c) || (c == 45 && Self.digit(at(i + 1))) {
                i += 1; number(); mark(.number, from: from)
            } else if has("//", at: i) { toLineEnd(); mark(.comment, from: from)
            } else if Self.letter(c) {
                while i < end, Self.letter(b[i]) { i += 1 }
                mark(.keyword, from: from)
            } else { i += 1 }
        }
    }

    mutating func yaml() {
        while i < end {
            // One line at a time: "key:" or "key =", then its value.
            while at(i) == 32 || at(i) == 9 || (at(i) == 45 && at(i + 1) == 32) { i += 1 }
            var stop = i
            while stop < end, b[stop] != 10 { stop += 1 }
            var k = i
            while k < stop, Self.letter(b[k]) || Self.digit(b[k]) || b[k] == 45 || b[k] == 46 { k += 1 }
            var mark1 = k
            while at(mark1) == 32 { mark1 += 1 }
            if k > i, at(k) == 58 || at(mark1) == 61 { let from = i; i = k; mark(.type, from: from) }
            else if at(i) == 91 { let from = i; toLineEnd(); mark(.type, from: from) }
            while i < stop {
                let from = i, c = b[i]
                if c == 35, i == 0 || Self.space(at(i - 1)) { toLineEnd(); mark(.comment, from: from) }
                else if c == 34 || c == 39 { string(multiline: false); mark(.string, from: from) }
                else if Self.digit(c), !Self.letter(at(i - 1)) { number(); mark(.number, from: from) }
                else if Self.letter(c) {
                    while i < stop, Self.letter(b[i]) || Self.digit(b[i]) { i += 1 }
                    if ["true", "false", "null", "yes", "no"].contains(word(from: from)) { mark(.keyword, from: from) }
                } else { i += 1 }
            }
            i = max(i, stop) + 1
        }
        i = min(i, end)
    }

    mutating func css() {
        var depth = 0
        while i < end {
            let from = i, c = b[i]
            if has("/*", at: i) { i += 2; through("*/"); mark(.comment, from: from); continue }
            if has("//", at: i), at(i - 1) != 58 { toLineEnd(); mark(.comment, from: from); continue }
            if c == 34 || c == 39 { string(multiline: false); mark(.string, from: from); continue }
            if c == 123 { depth += 1; i += 1; continue }
            if c == 125 { depth -= 1; i += 1; continue }
            if c == 64 { i += 1; while Self.letter(at(i)) || at(i) == 45 { i += 1 }; mark(.keyword, from: from); continue }
            if c == 35, depth > 0 { i += 1; number(); mark(.number, from: from); continue }
            if Self.digit(c) { number(); if at(i) == 37 { i += 1 }; mark(.number, from: from); continue }
            if Self.letter(c) || c == 45 {
                while Self.letter(at(i)) || Self.digit(at(i)) || at(i) == 45 { i += 1 }
                if depth > 0 {
                    if at(i) == 58, at(i + 1) != 58 { mark(.type, from: from) } else if at(i) == 40 { mark(.function, from: from) }
                } else { mark(.keyword, from: from) }
                continue
            }
            i += 1
        }
    }

    mutating func markup(html: Bool) {
        while i < end {
            guard b[i] == 60 else { i += 1; continue }
            let from = i
            if has("<!--", at: i) { through("-->"); mark(.comment, from: from); continue }
            var k = i + 1
            if at(k) == 47 || at(k) == 33 || at(k) == 63 { k += 1 }
            guard Self.letter(at(k)) else { i += 1; continue }
            let name = k
            while Self.letter(at(k)) || Self.digit(at(k)) || at(k) == 45 || at(k) == 58 { k += 1 }
            i = k
            let tag = word(from: name).lowercased(), opens = name == from + 1
            i = name; plain(to: name); i = k
            mark(.keyword, from: name)
            while i < end, b[i] != 62 {
                let at0 = i
                if b[i] == 34 || b[i] == 39 { string(multiline: true); mark(.string, from: at0) }
                else if Self.letter(b[i]) {
                    while Self.letter(at(i)) || Self.digit(at(i)) || at(i) == 45 || at(i) == 58 { i += 1 }
                    mark(.type, from: at0)
                } else { i += 1 }
            }
            // A page's own script and styles, in their own colours.
            if html, opens, tag == "script" || tag == "style", i < end {
                i += 1
                var close = i
                while close < end, !has("</" + tag, at: close) { close += 1 }
                let whole = end
                end = close
                if tag == "script", let grammar = CodeHighlighter.grammars["javascript"] { code(grammar) } else { css() }
                end = whole
                i = close
            }
        }
    }

    mutating func diff() {
        while i < end {
            let from = i, c = b[i]
            toLineEnd()
            if c == 43 { mark(.string, from: from) } else if c == 45 { mark(.keyword, from: from) } else if c == 64 { mark(.type, from: from) }
            i += 1
        }
        i = min(i, end)
    }
}
