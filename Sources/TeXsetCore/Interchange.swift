import Foundation

/// Library and history files in LaTeXiT's own exchange formats: the "XML (Property list)" format
/// (written by LaTeXiT's Library ▸ Export and History ▸ Save As), LaTeX source, and equations found
/// in a `.tex` document.
public enum Interchange {
    static let version = "2.16.6"

    static func modeName(_ mode: LaTeXMode) -> String {
        switch mode {
        case .align: "align"
        case .eqnarray: "eqnarray"
        case .display: "display"
        case .inline: "inline"
        case .text: "text"
        case .auto: "auto"
        }
    }

    static func mode(named name: String?) -> LaTeXMode {
        switch name {
        case "align": .align
        case "eqnarray": .eqnarray
        case "inline": .inline
        case "text": .text
        case "auto": .auto
        default: .display
        }
    }

    // MARK: Property lists

    static func plist(_ equation: Equation) -> [String: Any] {
        var plist: [String: Any] = [
            "version": version, "pdfData": equation.pdfData, "preamble": equation.preamble, "sourceText": equation.source,
            "color": equation.color.rgbaString, "pointSize": equation.pointSize, "mode": modeName(equation.mode), "date": equation.date,
        ]
        if let background = equation.backgroundColor { plist["backgroundColor"] = background.rgbaString }
        if !equation.title.isEmpty { plist["title"] = equation.title }
        return plist
    }

    static func equation(from plist: [String: Any]) -> Equation? {
        guard let source = plist["sourceText"] as? String else { return nil }
        var equation = Equation(
            preamble: plist["preamble"] as? String ?? SourceBuilder.defaultPreamble, source: source,
            mode: mode(named: plist["mode"] as? String), pointSize: (plist["pointSize"] as? NSNumber)?.doubleValue ?? 36,
            color: (plist["color"] as? String).flatMap(RGBAColor.init(rgbaString:)) ?? .black,
            backgroundColor: (plist["backgroundColor"] as? String).flatMap(RGBAColor.init(rgbaString:)).flatMap { $0.isWhite ? nil : $0 },
            title: plist["title"] as? String ?? "", date: plist["date"] as? Date ?? Date(),
            pdfData: plist["pdfData"] as? Data ?? Data())
        if equation.mode == .eqnarray {
            equation.mode = .text
            equation.source = "\\begin{eqnarray*}\n\(equation.source)\n\\end{eqnarray*}"
        }
        if equation.pdfData.isEmpty == false, let metadata = MetadataCodec.readPDF(equation.pdfData) {
            equation.baseline = metadata.baseline
        }
        return equation
    }

    static func plist(_ item: LibraryEntry, index: Int) -> [String: Any] {
        var plist: [String: Any] = ["version": version, "title": item.name, "sortIndex": index, "comment": item.comment]
        if let equation = item.equation {
            plist["equation"] = Self.plist(equation)
        } else {
            plist["expanded"] = true
            plist["children"] = (item.children ?? []).enumerated().map { Self.plist($1, index: $0) }
        }
        return plist
    }

    static func entry(from plist: [String: Any]) -> LibraryEntry? {
        let version = plist["version"] as? String ?? "2.0.0"
        let old = version.compare("2.0.0", options: .numeric) == .orderedAscending
        let title = plist["title"] as? String ?? ""
        let comment = plist["comment"] as? String ?? ""
        if let children = (old ? plist["content"] : plist["children"]) as? [[String: Any]] {
            let sorted = children.sorted { ($0["sortIndex"] as? Int ?? 0) < ($1["sortIndex"] as? Int ?? 0) }
            var folder = LibraryEntry.folder(title, children: sorted.compactMap(entry(from:)))
            folder.comment = comment
            return folder
        }
        let description = old ? plist : (plist["equation"] as? [String: Any] ?? [:])
        guard let equation = equation(from: description) else { return nil }
        return .equation(equation, name: title, comment: comment)
    }

    /// LaTeXiT's library property list.
    public static func libraryPlist(_ items: [LibraryEntry]) throws -> Data {
        let root: [String: Any] = ["library": ["content": items.enumerated().map { plist($1, index: $0) }], "version": version]
        return try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
    }

    public static func libraryEntries(fromPlist data: Data) -> [LibraryEntry]? {
        guard let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        let content = (root["library"] as? [String: Any])?["content"] as? [[String: Any]] ?? root["content"] as? [[String: Any]]
        return content?.compactMap(entry(from:))
    }

    /// LaTeXiT's history property list.
    public static func historyPlist(_ equations: [Equation]) throws -> Data {
        let content = equations.map { ["version": version, "equation": plist($0)] as [String: Any] }
        let root: [String: Any] = ["history": ["content": content], "version": version]
        return try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
    }

    public static func historyEquations(fromPlist data: Data) -> [Equation]? {
        guard let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let content = (root["history"] as? [String: Any])?["content"] as? [[String: Any]] else { return nil }
        return content.compactMap { item in
            let version = item["version"] as? String ?? "2.0.0"
            let old = version.compare("2.0.0", options: .numeric) == .orderedAscending
            return equation(from: old ? item : (item["equation"] as? [String: Any] ?? [:]))
        }
    }

    // MARK: LaTeX source

    public struct TeXExportOptions: Sendable {
        public var commentedPreambles = false
        public var userComments = false
        public var ignoreTitleHierarchy = false
        public init(commentedPreambles: Bool = false, userComments: Bool = false, ignoreTitleHierarchy: Bool = false) {
            self.commentedPreambles = commentedPreambles; self.userComments = userComments; self.ignoreTitleHierarchy = ignoreTitleHierarchy
        }
    }

    /// The library as LaTeX: one `\subsection*` with a `\label` per equation, as LaTeXiT writes it.
    public static func librarySource(_ items: [LibraryEntry], options: TeXExportOptions = TeXExportOptions()) -> String {
        var parts: [String] = []
        func walk(_ items: [LibraryEntry], path: [String]) {
            for item in items {
                let name = item.displayName
                if item.isFolder {
                    walk(item.children ?? [], path: path + [name])
                    continue
                }
                guard let equation = item.equation else { continue }
                let titlePath = options.ignoreTitleHierarchy ? name : (path + [name]).joined(separator: "/")
                let mode = equation.mode == .auto ? LaTeXMode.detect(in: equation.source) : equation.mode
                let (begin, end): (String, String) = switch mode {
                case .align: ("\\begin{equation*}\n\\begin{aligned}", "\\end{aligned}\n\\end{equation*}")
                case .eqnarray: ("", "")
                default: ("\\begin{equation*}", "\\end{equation*}")
                }
                var text = "\\subsection*{\(titlePath)}\n\\label{\(titlePath.replacingOccurrences(of: "$", with: "\\$"))}\n\(begin)\n"
                if options.commentedPreambles {
                    let preamble = equation.preamble.trimmingCharacters(in: .whitespacesAndNewlines)
                    text += "%preamble\n%" + preamble.components(separatedBy: "\n").joined(separator: "\n%") + "\n"
                }
                text += equation.source.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\(end)\n"
                let comment = item.comment.trimmingCharacters(in: .whitespacesAndNewlines)
                if options.userComments && !comment.isEmpty { text += comment + "\n" }
                parts.append(text)
            }
        }
        walk(items, path: [])
        return parts.joined(separator: "\n")
    }

    // MARK: Equations in a .tex document

    /// An equation found in a LaTeX document.
    public struct FoundEquation: Hashable, Sendable, Identifiable {
        public var id: Int
        public var source: String
        public var mode: LaTeXMode
    }

    /// The document's preamble and the equations in its body: `$$…$$`, `\[…\]`, `$\displaystyle…$`
    /// (display), `$…$` (inline), align and eqnarray environments, in order (LaTeXiT's import of TeX items).
    public static func equations(inDocument text: String) -> (preamble: String?, equations: [FoundEquation]) {
        var preamble: String?
        var body = text
        if let begin = text.range(of: "\\begin{document}") {
            preamble = String(text[..<begin.lowerBound])
            body = String(text[begin.upperBound...])
            if let end = body.range(of: "\\end{document}") { body = String(body[..<end.lowerBound]) }
        }
        // Drop comments so commented-out equations are not imported.
        body = body.components(separatedBy: "\n").map { line in
            var result = "", previous: Character = " "
            for character in line {
                if character == "%" && previous != "\\" { break }
                result.append(character); previous = character
            }
            return result
        }.joined(separator: "\n")
        let patterns: [(String, LaTeXMode)] = [
            (#"\$\$(.+?)\$\$"#, .display), (#"\\\[(.+?)\\\]"#, .display), (#"\$\\displaystyle(.+?)\$"#, .display),
            (#"\\begin\{align\*?\}(.+?)\\end\{align\*?\}"#, .align),
            (#"\\begin\{eqnarray\*?\}(.+?)\\end\{eqnarray\*?\}"#, .eqnarray),
            (#"(?<![\$\\])\$([^\$]+?)\$(?!\$)"#, .inline),
        ]
        var found: [(NSRange, String, LaTeXMode)] = []
        let whole = NSRange(body.startIndex..., in: body)
        for (pattern, mode) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { continue }
            for match in regex.matches(in: body, range: whole) {
                guard !found.contains(where: { NSIntersectionRange($0.0, match.range).length > 0 }),
                      let range = Range(match.range(at: 1), in: body) else { continue }
                let source = String(body[range]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !source.isEmpty { found.append((match.range, source, mode)) }
            }
        }
        let equations = found.sorted { $0.0.location < $1.0.location }.enumerated().map { index, item in
            var source = item.1, mode = item.2
            if mode == .eqnarray { source = "\\begin{eqnarray*}\n\(source)\n\\end{eqnarray*}"; mode = .text }
            return FoundEquation(id: index, source: source, mode: mode)
        }
        return (preamble, equations)
    }
}
