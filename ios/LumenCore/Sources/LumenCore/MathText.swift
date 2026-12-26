import Foundation

/// Maths inside a line of a reply: `$x^2$`, `\(x^2\)`, and `$$…$$` or `\[…\]` set on their own line. The same
/// delimiters as the web. Prices ("$5 and $10") and `code` are left alone.
public enum InlineMath {
    public struct Formula: Equatable, Sendable {
        public let latex: String
        /// Set on a line of its own.
        public let display: Bool
        public init(latex: String, display: Bool) { self.latex = latex; self.display = display }
    }
    public enum Piece: Equatable, Sendable { case text(String), display(String) }

    /// Stands in for a formula while the words around it are read as Markdown.
    public static let placeholder: Character = "\u{FFFC}"

    /// The text with each formula replaced by `placeholder`, and the formulas in order.
    public static func extract(_ text: String) -> (text: String, formulas: [Formula]) {
        guard text.contains("$") || text.contains("\\(") || text.contains("\\[") else { return (text, []) }
        var out = "", formulas: [Formula] = []
        scan(text) { plain in out += plain.filter { $0 != placeholder } } formula: { formula in
            out.append(placeholder)
            formulas.append(formula)
        }
        return (out, formulas)
    }

    /// The text split where a formula stands on its own line, or is too `wide` to stay in it.
    public static func pieces(_ text: String, wide: (String) -> Bool = { _ in false }) -> [Piece] {
        guard text.contains("$") || text.contains("\\(") || text.contains("\\[") else { return [.text(text)] }
        var pieces: [Piece] = [], run = ""
        func flush() {
            let words = run.trimmingCharacters(in: .whitespacesAndNewlines)
            if !words.isEmpty { pieces.append(.text(words)) }
            run = ""
        }
        scan(text) { run += $0 } formula: { formula in
            if formula.display || wide(formula.latex) { flush(); pieces.append(.display(formula.latex)) } else { run += "$" + formula.latex + "$" }
        }
        flush()
        return pieces
    }

    /// The text with every formula written in plain characters (x², √2, ½·a), for speech and documents.
    public static func plain(_ text: String) -> String {
        guard text.contains("$") || text.contains("\\(") || text.contains("\\[") else { return text }
        var out = ""
        scan(text) { out += $0 } formula: { out += MathPlain.text($0.latex) }
        return out
    }

    private static func scan(_ text: String, plain: (String) -> Void, formula: (Formula) -> Void) {
        let c = Array(text)
        var i = 0, start = 0
        func matches(_ a: Character, _ b: Character, at index: Int) -> Bool { index + 1 < c.count && c[index] == a && c[index + 1] == b }
        /// Where the two-character closing mark starts, from `from` on.
        func close(_ a: Character, _ b: Character, from: Int) -> Int? {
            var j = from
            while j + 1 < c.count {
                if c[j] == a, c[j + 1] == b { return j }
                j += c[j] == "\\" ? 2 : 1
            }
            return nil
        }
        func take(_ body: Range<Int>, end: Int, display: Bool) -> Bool {
            let latex = String(c[body]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !latex.isEmpty else { return false }
            if start < i { plain(String(c[start..<i])) }
            formula(Formula(latex: latex, display: display))
            i = end
            start = end
            return true
        }
        while i < c.count {
            switch c[i] {
            case "`":
                // `code`, closed by as many backticks as opened it.
                var ticks = i
                while ticks < c.count, c[ticks] == "`" { ticks += 1 }
                let length = ticks - i
                var j = ticks, end: Int?
                while j < c.count {
                    guard c[j] == "`" else { j += 1; continue }
                    var k = j
                    while k < c.count, c[k] == "`" { k += 1 }
                    if k - j == length { end = k; break }
                    j = k
                }
                i = end ?? ticks
            case "\\":
                if matches("\\", "(", at: i), let end = close("\\", ")", from: i + 2), take(i + 2..<end, end: end + 2, display: false) { continue }
                if matches("\\", "[", at: i), let end = close("\\", "]", from: i + 2), take(i + 2..<end, end: end + 2, display: true) { continue }
                i += 2
            case "$":
                if matches("$", "$", at: i) {
                    if let end = close("$", "$", from: i + 2), take(i + 2..<end, end: end + 2, display: true) { continue }
                    i += 2
                    continue
                }
                if let end = inlineEnd(c, from: i + 1), take(i + 1..<end, end: end + 1, display: false) { continue }
                i += 1
            default:
                i += 1
            }
        }
        if start < c.count { plain(String(c[start...])) }
    }

    /// The closing $ of `$…$`: on the same line, no spaces just inside, not before a digit, and not a price.
    private static func inlineEnd(_ c: [Character], from: Int) -> Int? {
        guard from < c.count, !c[from].isWhitespace, c[from] != "$" else { return nil }
        var j = from
        while j < c.count, c[j] != "\n" {
            if c[j] == "\\" { j += 2; continue }
            if c[j] == "$" {
                guard j > from, !c[j - 1].isWhitespace, j + 1 >= c.count || !c[j + 1].isNumber else { return nil }
                let body = c[from..<j]
                // "$5 for the US$": words after a number, with nothing mathematical among them.
                if c[from].isNumber, body.contains(" "), !body.contains(where: { "\\^_=+-*/<>≤≥≈×·".contains($0) }) { return nil }
                return j
            }
            j += 1
        }
        return nil
    }
}

/// LaTeX as the renderer takes it: numbering and labels, which it has no use for, are left out.
public enum MathSource {
    public static func clean(_ latex: String) -> String {
        latex.replacingOccurrences(of: #"\\(?:tag\*?|label)\{[^{}]*\}"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\\(?:nonumber|notag)(?![a-zA-Z])"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// LaTeX in plain characters: what VoiceOver and Read aloud say, what Word and PDF files hold, and what is shown
/// when a formula can't be drawn.
public enum MathPlain {
    public static func text(_ latex: String) -> String {
        var reader = Reader(Array(MathSource.clean(latex)))
        return reader.read(until: nil)
            .replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #" ?\n ?"#, with: "\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private struct Reader {
        let c: [Character]
        var i = 0
        var depth = 0
        init(_ c: [Character]) { self.c = c }

        mutating func read(until end: Character?) -> String {
            var out = ""
            depth += 1
            defer { depth -= 1 }
            while i < c.count {
                let ch = c[i]
                if ch == end { i += 1; return out }
                switch ch {
                case "\\": out += command()
                case "{": i += 1; out += depth < 60 ? read(until: "}") : ""
                case "}", "&": i += 1
                case "~": i += 1; out += " "
                case "^": i += 1; out += script(argument(), MathPlain.superscripts, "^")
                case "_": i += 1; out += script(argument(), MathPlain.subscripts, "_")
                case "\n": i += 1; out += " "
                default: out.append(ch); i += 1
                }
            }
            return out
        }

        /// The next `{…}`, command or single character.
        mutating func argument() -> String {
            while i < c.count, c[i] == " " { i += 1 }
            guard i < c.count, depth < 60 else { return "" }
            if c[i] == "{" { i += 1; return read(until: "}") }
            if c[i] == "\\" { return command() }
            i += 1
            return String(c[i - 1])
        }

        func script(_ body: String, _ map: [Character: Character], _ mark: String) -> String {
            let body = body.trimmingCharacters(in: .whitespaces)
            guard !body.isEmpty else { return "" }
            if body == "′" || body == "°" { return body }
            let mapped = body.compactMap { map[$0] }
            return mapped.count == body.count ? String(mapped) : mark + (body.count == 1 ? body : "(\(body))")
        }

        func grouped(_ body: String) -> String {
            let body = body.trimmingCharacters(in: .whitespaces)
            return body.contains(where: { " +-−·×/=".contains($0) }) ? "(\(body))" : body
        }

        mutating func command() -> String {
            i += 1
            guard i < c.count else { return "" }
            guard c[i].isLetter else {
                defer { i += 1 }
                switch c[i] {
                case "\\": return "\n"
                case ",", ";", ":", " ", "!": return c[i] == "!" ? "" : " "
                case "|": return "‖"
                default: return String(c[i])
                }
            }
            var name = ""
            while i < c.count, c[i].isASCII, c[i].isLetter { name.append(c[i]); i += 1 }
            if name.isEmpty { return "" }
            switch name {
            case "frac", "dfrac", "tfrac", "cfrac":
                let top = argument(), bottom = argument()
                return grouped(top) + "/" + grouped(bottom)
            case "binom", "dbinom", "tbinom":
                let top = argument(), bottom = argument()
                return "C(\(top), \(bottom))"
            case "sqrt":
                var root = ""
                if i < c.count, c[i] == "[" { i += 1; root = script(read(until: "]"), MathPlain.superscripts, "") }
                let body = argument()
                return root + "√" + (body.count == 1 ? body : "(\(body))")
            case "text", "textbf", "textit", "textrm", "mathrm", "mathbf", "mathit", "mathsf", "mathtt", "operatorname", "boldsymbol", "bm",
                 "mathcal", "mathfrak", "mathscr", "boxed", "hat", "widehat", "bar", "overline", "underline", "vec", "tilde", "widetilde",
                 "dot", "ddot", "overbrace", "underbrace", "overrightarrow", "cancel", "mbox":
                return argument()
            case "mathbb":
                let body = argument()
                return String(body.map { MathPlain.blackboard[$0] ?? $0 })
            case "color": _ = argument(); return ""
            case "textcolor": _ = argument(); return argument()
            case "overset", "underset", "stackrel": _ = argument(); return argument()
            case "begin":
                let environment = argument()
                if environment.hasPrefix("array"), i < c.count, c[i] == "{" { _ = argument() }
                return ""
            case "end": _ = argument(); return ""
            case "left", "right", "middle", "big", "Big", "bigg", "Bigg", "bigl", "bigr", "Bigl", "Bigr", "biggl", "biggr":
                if i < c.count, c[i] == "." { i += 1 }
                return ""
            case "displaystyle", "textstyle", "scriptstyle", "limits", "nolimits": return ""
            case "quad", "qquad": return "  "
            case "pmod": return " (mod \(argument()))"
            default: return MathPlain.symbols[name] ?? name
            }
        }
    }

    static let superscripts: [Character: Character] = Dictionary(uniqueKeysWithValues: zip("0123456789+-−=()niabcdefghjklmoprstuvwxyzT", "⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻⁻⁼⁽⁾ⁿⁱᵃᵇᶜᵈᵉᶠᵍʰʲᵏˡᵐᵒᵖʳˢᵗᵘᵛʷˣʸᶻᵀ"))
    static let subscripts: [Character: Character] = Dictionary(uniqueKeysWithValues: zip("0123456789+-−=()aehijklmnoprstuvx", "₀₁₂₃₄₅₆₇₈₉₊₋₋₌₍₎ₐₑₕᵢⱼₖₗₘₙₒₚᵣₛₜᵤᵥₓ"))
    static let blackboard: [Character: Character] = ["R": "ℝ", "N": "ℕ", "Z": "ℤ", "Q": "ℚ", "C": "ℂ", "P": "ℙ", "E": "𝔼", "H": "ℍ"]
    static let symbols: [String: String] = [
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ε", "varepsilon": "ε", "zeta": "ζ", "eta": "η", "theta": "θ",
        "vartheta": "ϑ", "iota": "ι", "kappa": "κ", "lambda": "λ", "mu": "μ", "nu": "ν", "xi": "ξ", "pi": "π", "rho": "ρ", "sigma": "σ",
        "tau": "τ", "upsilon": "υ", "phi": "φ", "varphi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω",
        "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Xi": "Ξ", "Pi": "Π", "Sigma": "Σ", "Upsilon": "Υ", "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω",
        "sum": "∑", "prod": "∏", "int": "∫", "iint": "∬", "oint": "∮", "partial": "∂", "nabla": "∇", "infty": "∞",
        "cdot": "·", "times": "×", "div": "÷", "pm": "±", "mp": "∓", "ast": "*", "circ": "∘", "degree": "°", "prime": "′",
        "leq": "≤", "le": "≤", "geq": "≥", "ge": "≥", "neq": "≠", "ne": "≠", "approx": "≈", "equiv": "≡", "sim": "∼", "simeq": "≃",
        "cong": "≅", "propto": "∝", "ll": "≪", "gg": "≫", "lt": "<", "gt": ">",
        "in": "∈", "notin": "∉", "ni": "∋", "subset": "⊂", "subseteq": "⊆", "supset": "⊃", "supseteq": "⊇", "cup": "∪", "cap": "∩",
        "setminus": "∖", "emptyset": "∅", "varnothing": "∅", "forall": "∀", "exists": "∃", "neg": "¬", "lnot": "¬", "land": "∧", "wedge": "∧", "lor": "∨", "vee": "∨",
        "to": "→", "rightarrow": "→", "longrightarrow": "→", "leftarrow": "←", "gets": "←", "leftrightarrow": "↔", "Rightarrow": "⇒", "implies": "⇒",
        "Leftarrow": "⇐", "Leftrightarrow": "⇔", "iff": "⇔", "mapsto": "↦", "uparrow": "↑", "downarrow": "↓",
        "ldots": "…", "dots": "…", "cdots": "⋯", "vdots": "⋮", "ddots": "⋱", "therefore": "∴", "because": "∵",
        "langle": "⟨", "rangle": "⟩", "lfloor": "⌊", "rfloor": "⌋", "lceil": "⌈", "rceil": "⌉", "lvert": "|", "rvert": "|", "vert": "|", "mid": "|",
        "lVert": "‖", "rVert": "‖", "Vert": "‖", "parallel": "∥", "perp": "⊥", "angle": "∠", "triangle": "△", "oplus": "⊕", "otimes": "⊗",
        "hbar": "ℏ", "ell": "ℓ", "Re": "ℜ", "Im": "ℑ", "aleph": "ℵ", "star": "⋆", "bullet": "•", "checkmark": "✓", "bmod": "mod"
    ]
}
