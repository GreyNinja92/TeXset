import Foundation

/// Builds the `.tex` files that are compiled.
public enum SourceBuilder {
    /// LaTeXiT's default preamble.
    public static let defaultPreamble = """
    \\documentclass[10pt]{article}
    \\usepackage[usenames]{color} %used for font color
    \\usepackage{amssymb} %maths
    \\usepackage{amsmath} %maths
    \\usepackage[utf8]{inputenc} %useful to type directly diacritic characters

    """

    /// A preamble for XeLaTeX and LuaLaTeX, which handle Unicode and system fonts natively.
    public static let unicodePreamble = """
    \\documentclass[10pt]{article}
    \\usepackage{xcolor}
    \\usepackage{amsmath}
    \\usepackage{amssymb}
    \\usepackage{unicode-math}

    """

    /// Text that confuses TeX when pasted from rich text: line separators and no-break spaces.
    public static func filtered(_ string: String) -> String {
        string.replacingOccurrences(of: "\u{2028}", with: "\n").replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    /// On Japanese keyboards ¥ is typed for backslash. LaTeXiT turns it into `\`, except a
    /// doubled ¥ (a real yen sign) or a ¥ followed by space.
    public static func replacingYen(_ string: String) -> String {
        guard string.contains("¥") else { return string }
        var result = string.replacingOccurrences(of: #"¥(\s+)"#, with: "\\\\yen{}$1", options: .regularExpression)
        result = result.replacingOccurrences(of: "¥¥", with: "\\yen{}")
        return result.replacingOccurrences(of: "¥", with: "\\")
    }

    /// The base font size from `\documentclass[..pt]`, 10 if none.
    public static func baseFontSize(of preamble: String) -> Double {
        let pattern = #"(?m)^[^%\n]*\\documentclass\[([^\]]*)\]"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: preamble, range: NSRange(preamble.startIndex..., in: preamble)),
              let range = Range(match.range(at: 1), in: preamble) else { return 10 }
        for option in preamble[range].split(separator: ",") {
            let trimmed = option.trimmingCharacters(in: .whitespaces)
            if trimmed.hasSuffix("pt"), let value = Double(trimmed.dropLast(2)), value > 0 { return value }
        }
        return 10
    }

    /// LaTeXiT's colour handling: replace the `%__TEXTCOLOR__` token, and make sure a colour
    /// package is loaded (inserted before the first `\usepackage` if missing).
    public static func preparePreamble(_ preamble: String, color: RGBAColor) -> String {
        var result = preamble.replacingOccurrences(of: "%__TEXTCOLOR__", with: color.latexColorCommand)
        guard !color.isBlack else { return result }
        let loadsColor = result.range(of: #"\\usepackage(\[[^\]]*\])?\{[^}]*\b(x?color)\b[^}]*\}"#, options: .regularExpression) != nil
        if !loadsColor {
            if let first = result.range(of: "\\usepackage") {
                result.insert(contentsOf: "\\usepackage{color}", at: first.lowerBound)
            } else if let begin = result.range(of: "\\begin{document}") {
                result.insert(contentsOf: "\\usepackage{color}\n", at: begin.lowerBound)
            } else {
                result += "\n\\usepackage{color}"
            }
        }
        return result
    }

    /// A built `.tex` file, and where the user's preamble and body sit in it.
    public struct Built: Sendable {
        public var source: String
        public var preambleLines: Int
        /// The line (1-based) on which the body's first line appears.
        public var bodyFirstLine: Int
        public var bodyLineCount: Int
        /// Everything before `\begin{document}`, which can be dumped into a format.
        public var formatHead: String?

        /// Maps a line of this file to the user's preamble or body.
        public func location(ofLine line: Int) -> ErrorLocation {
            if line >= 1 && line <= preambleLines { return .preamble(line) }
            if line >= bodyFirstLine && line < bodyFirstLine + bodyLineCount { return .body(line - bodyFirstLine + 1) }
            if line >= bodyFirstLine + bodyLineCount { return .body(max(bodyLineCount, 1)) }
            // Lines between the preamble and the body are ours; TeX notices preamble problems there.
            if line > preambleLines && line < bodyFirstLine && preambleLines > 0 { return .preamble(preambleLines) }
            return .unknown
        }
    }

    /// Body text with surrounding blank lines removed and a final newline (so a `%` on the
    /// last line cannot comment out the closing delimiter), plus how many leading lines were dropped.
    static func trimmedBody(_ body: String) -> (text: String, droppedLines: Int) {
        var lines = body.components(separatedBy: "\n")
        var dropped = 0
        while let first = lines.first, first.trimmingCharacters(in: .whitespaces).isEmpty, lines.count > 1 {
            lines.removeFirst(); dropped += 1
        }
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty, lines.count > 1 { lines.removeLast() }
        return (lines.joined(separator: "\n"), dropped)
    }

    static func lineCount(_ string: String) -> Int {
        string.isEmpty ? 0 : string.components(separatedBy: "\n").count
    }

    /// The equation in an ordinary page, as LaTeXiT's first step builds it. Used when the
    /// measured version cannot be compiled (for example a float in text mode).
    public static func plainDocument(preamble: String, body: String, mode: LaTeXMode, color: RGBAColor, engine: Engine) -> (Built, Int) {
        let prepared = replacingYen(preparePreamble(preamble, color: color))
        let (trimmed, dropped) = trimmedBody(body)
        let delimiters = mode.typesetDelimiters
        var head = prepared
        if !head.hasSuffix("\n") { head += "\n" }
        let preambleLines = lineCount(head) - 1
        head += "\\pagestyle{empty}\n\\begin{document}\(color.latexColorCommand)\(delimiters.left)"
        let bodyFirstLine = lineCount(head)
        let source = head + replacingYen(trimmed) + "\n" + delimiters.right + "\n\\end{document}\n"
        return (Built(source: source, preambleLines: preambleLines, bodyFirstLine: bodyFirstLine,
                      bodyLineCount: max(lineCount(trimmed), 1)), dropped)
    }

    /// The equation set in a box that is measured and shipped out on a page of known size: the box
    /// sits one inch from the top-left corner of a page one inch bigger than it on every side.
    /// The `.sizes` file receives the box's width, height and depth, so the baseline is exact.
    public static func measuredDocument(preamble: String, body: String, mode: LaTeXMode, color: RGBAColor, engine: Engine) -> (Built, Int) {
        let prepared = replacingYen(preparePreamble(preamble, color: color))
        let (trimmed, dropped) = trimmedBody(body)
        let delimiters = mode.typesetDelimiters
        var head = prepared
        if !head.hasSuffix("\n") { head += "\n" }
        let preambleLines = lineCount(head) - 1
        head += """
        \\newsavebox{\\eqstudiobox}\\newwrite\\eqstudiosizes\\newdimen\\eqstudiowidth\\newdimen\\eqstudioheight
        \\pagestyle{empty}

        """
        let formatHead = head
        head += "\\begin{document}%\n"
        if mode.isHorizontalBox {
            head += "\\begin{lrbox}{\\eqstudiobox}\(color.latexColorCommand)\(delimiters.left)"
        } else {
            head += "\\setbox\\eqstudiobox=\\vbox{\\hsize=\\linewidth\\noindent\(color.latexColorCommand)\(delimiters.left)"
        }
        let bodyFirstLine = lineCount(head)
        var source = head + replacingYen(trimmed) + "\n"
        source += mode.isHorizontalBox ? "\(delimiters.right)\\end{lrbox}%\n" : "\(delimiters.right)\\par}%\n"
        let special = engine == .latexDvipdf ? "\\special{papersize=\\the\\eqstudiowidth,\\the\\eqstudioheight}" : ""
        source += """
        \\immediate\\openout\\eqstudiosizes=\\jobname.sizes
        \\immediate\\write\\eqstudiosizes{\\the\\wd\\eqstudiobox,\\the\\ht\\eqstudiobox,\\the\\dp\\eqstudiobox}%
        \\immediate\\closeout\\eqstudiosizes
        \\eqstudiowidth=\\wd\\eqstudiobox\\advance\\eqstudiowidth by 2in
        \\eqstudioheight=\\ht\\eqstudiobox\\advance\\eqstudioheight by \\dp\\eqstudiobox\\advance\\eqstudioheight by 2in
        \\ifdefined\\pdfpagewidth\\pdfpagewidth=\\eqstudiowidth\\pdfpageheight=\\eqstudioheight\\fi
        \\ifdefined\\pagewidth\\pagewidth=\\eqstudiowidth\\pageheight=\\eqstudioheight\\fi
        \\begingroup\\hoffset=0pt\\voffset=0pt
        \\shipout\\hbox{\(special)\\usebox{\\eqstudiobox}}%
        \\endgroup
        \\end{document}

        """
        return (Built(source: source, preambleLines: preambleLines, bodyFirstLine: bodyFirstLine,
                      bodyLineCount: max(lineCount(trimmed), 1), formatHead: formatHead), dropped)
    }
}

/// Where an error points in the user's text.
public enum ErrorLocation: Hashable, Sendable {
    case preamble(Int)
    case body(Int)
    case unknown

    public var label: String {
        switch self {
        case .preamble(let line): "Preamble, line \(line)"
        case .body(let line): "Line \(line)"
        case .unknown: ""
        }
    }
}

/// A LaTeX error, located in the preamble or body.
public struct LaTeXError: Hashable, Sendable, Identifiable {
    public var id: String { "\(location.label):\(message)" }
    public var location: ErrorLocation
    public var message: String

    public init(location: ErrorLocation, message: String) {
        self.location = location
        self.message = message
    }
}

/// Extracts errors from TeX output run with `-file-line-error`, following LaTeXiT's
/// `filterLatexErrors`: rejoin lines TeX wrapped at 79 columns, then keep `file:line: message`
/// entries and `! LaTeX Error` lines.
public enum ErrorParser {
    public static func errors(in log: String, built: SourceBuilder.Built, droppedLines: Int = 0) -> [LaTeXError] {
        var rawLines: [String] = []
        for line in log.components(separatedBy: "\n") {
            if let last = rawLines.last, last.hasSuffix(":") { rawLines[rawLines.count - 1] = last + line } else { rawLines.append(line) }
        }
        // TeX breaks log lines at 79 characters.
        var lines: [String] = []
        var index = 0
        while index < rawLines.count {
            var line = rawLines[index]
            if line.count >= 79 {
                while index + 1 < rawLines.count {
                    let next = rawLines[index + 1]
                    line += next
                    index += 1
                    if next.count < 79 { break }
                }
            }
            lines.append(line)
            index += 1
        }

        var results: [LaTeXError] = []
        var seen = Set<String>()
        func add(_ location: ErrorLocation, _ message: String) {
            var cleaned = message.trimmingCharacters(in: .whitespaces)
            if cleaned.hasPrefix("LaTeX Error: ") { cleaned.removeFirst("LaTeX Error: ".count) }
            guard !cleaned.isEmpty, !cleaned.hasPrefix("Emergency stop"), !cleaned.hasPrefix("==> Fatal error"),
                  !cleaned.hasPrefix("Interruption"), seen.insert(location.label + cleaned).inserted else { return }
            var location = location
            // A missing package is reported a line late; point at the \usepackage that asked for it.
            if let file = cleaned.firstMatch(of: /File `([^']+)\.(sty|cls)' not found/)?.1, built.preambleLines > 0 {
                let lines = built.source.components(separatedBy: "\n").prefix(built.preambleLines)
                if let index = lines.firstIndex(where: { $0.contains(String(file)) && !$0.trimmingCharacters(in: .whitespaces).hasPrefix("%") }) {
                    location = .preamble(index + 1)
                }
            }
            if let index = results.firstIndex(where: { $0.message == cleaned }) {
                if case .unknown = results[index].location { results[index].location = location }
                return
            }
            results.append(LaTeXError(location: location, message: cleaned))
        }
        func shifted(_ location: ErrorLocation) -> ErrorLocation {
            if case .body(let line) = location { return .body(line + droppedLines) }
            return location
        }
        // `file:line: message` (from -file-line-error)
        let fileLine = try? NSRegularExpression(pattern: #"^(.*?\.tex):(\d+): (.*)$"#)
        var i = 0
        while i < lines.count {
            let line = lines[i]
            let range = NSRange(line.startIndex..., in: line)
            if let match = fileLine?.firstMatch(in: line, range: range),
               let numberRange = Range(match.range(at: 2), in: line), let messageRange = Range(match.range(at: 3), in: line),
               let number = Int(line[numberRange]) {
                var message = String(line[messageRange])
                // Messages continue until a line ending with a period.
                var j = i
                while !message.hasSuffix(".") && j + 1 < lines.count && !lines[j + 1].isEmpty && !lines[j + 1].hasPrefix("l.") {
                    j += 1
                    message += " " + lines[j]
                }
                add(shifted(built.location(ofLine: number)), message)
                i = j + 1
                continue
            }
            if line.contains("! LaTeX Error:") || line.hasPrefix("! ") {
                var message = line.replacingOccurrences(of: "! ", with: "")
                var j = i
                while !message.hasSuffix(".") && j + 1 < lines.count && !lines[j + 1].isEmpty && !lines[j + 1].hasPrefix("l.") {
                    j += 1
                    message += " " + lines[j]
                }
                // Look for the `l.<number>` context line TeX prints after an error.
                var location = ErrorLocation.unknown
                for k in (j + 1)..<min(j + 8, lines.count) {
                    if lines[k].hasPrefix("l."), let number = Int(lines[k].dropFirst(2).prefix(while: \.isNumber)) {
                        location = shifted(built.location(ofLine: number))
                        break
                    }
                }
                add(location, message)
                i = j + 1
                continue
            }
            if line.contains("! File ended") || line.contains("Emergency stop") && results.isEmpty {
                add(.unknown, line.replacingOccurrences(of: "! ", with: ""))
            }
            i += 1
        }
        return results
    }
}
