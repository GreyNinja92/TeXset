import Foundation
import AppKit

/// A named preamble.
public struct Preamble: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var value: String
    public init(id: UUID = UUID(), name: String, value: String) { self.id = id; self.name = name; self.value = value }

    public static let defaults = [
        Preamble(name: "default", value: SourceBuilder.defaultPreamble),
        Preamble(name: "XeLaTeX / LuaLaTeX (Unicode)", value: SourceBuilder.unicodePreamble),
    ]
}

/// Text placed around the body, such as `\begin{eqnarray*}` … `\end{eqnarray*}`.
public struct BodyTemplate: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var head: String
    public var tail: String
    public init(id: UUID = UUID(), name: String, head: String, tail: String) {
        self.id = id; self.name = name; self.head = head; self.tail = tail
    }

    public static func environment(_ name: String) -> BodyTemplate {
        BodyTemplate(name: name, head: "\\begin{\(name)}", tail: "\\end{\(name)}")
    }

    public static let defaults = [environment("eqnarray*"), environment("align*"), environment("gather*"), environment("cases")]

    /// The text inside this template, if `body` is wrapped in it.
    public func unwrap(_ body: String) -> String? {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !head.isEmpty || !tail.isEmpty, trimmed.hasPrefix(head), trimmed.hasSuffix(tail),
              trimmed.count >= head.count + tail.count else { return nil }
        return String(trimmed.dropFirst(head.count).dropLast(tail.count)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Wraps the body, first removing the previous template if it was applied (LaTeXiT's behaviour).
    public static func apply(_ template: BodyTemplate?, to body: String, replacing previous: BodyTemplate?) -> String {
        let inner = previous?.unwrap(body) ?? body
        guard let template else { return inner }
        return template.head + "\n" + inner + "\n" + template.tail
    }
}

/// A regular expression applied to text sent through a service, such as
/// `<latex-inline>(.*)</latex-inline>` → `$$1$`.
public struct ServiceFilter: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var enabled: Bool
    public var input: String
    public var output: String
    public init(id: UUID = UUID(), enabled: Bool = false, input: String, output: String) {
        self.id = id; self.enabled = enabled; self.input = input; self.output = output
    }

    public static let defaults = [
        ServiceFilter(input: "<latex-align>(.*)</latex-align>", output: "\\\\begin\\{align\\*\\}$1\\\\end\\{align\\*\\}"),
        ServiceFilter(input: "<latex-display>(.*)</latex-display>", output: "\\\\[$1\\\\]"),
        ServiceFilter(input: "<latex-inline>(.*)</latex-inline>", output: "$$1$"),
    ]

    public static func apply(_ filters: [ServiceFilter], to text: String) -> String {
        var result = text
        for filter in filters where filter.enabled {
            guard let regex = try? NSRegularExpression(pattern: filter.input, options: [.dotMatchesLineSeparators]) else { continue }
            result = regex.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result), withTemplate: filter.output)
        }
        return result
    }

    /// Filters a rich text selection, keeping the attributes of each replaced range's start.
    public static func apply(_ filters: [ServiceFilter], to attributed: NSAttributedString) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: attributed)
        for filter in filters where filter.enabled {
            guard let regex = try? NSRegularExpression(pattern: filter.input, options: [.dotMatchesLineSeparators]) else { continue }
            let string = result.string
            for match in regex.matches(in: string, range: NSRange(location: 0, length: (string as NSString).length)).reversed() {
                let replacement = regex.replacementString(for: match, in: string, offset: 0, template: filter.output)
                result.replaceCharacters(in: match.range, with: replacement)
            }
        }
        return result
    }
}

/// Typed text replaced by text around the selection (LaTeXiT's text shortcuts).
public struct TextShortcut: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var enabled: Bool
    public var input: String
    public var left: String
    public var right: String
    public init(id: UUID = UUID(), enabled: Bool = true, input: String, left: String, right: String) {
        self.id = id; self.enabled = enabled; self.input = input; self.left = left; self.right = right
    }

    public static let defaults = [
        TextShortcut(enabled: false, input: "ö", left: "\\", right: ""),
        TextShortcut(enabled: false, input: "ü", left: "{", right: "}"),
        TextShortcut(enabled: false, input: "ß", left: "\\begin{eqnarray}", right: "\\end{eqnarray}"),
    ]
}

/// A template for equations dragged or copied as text: `@` is the title, `#` the LaTeX source.
public struct Encapsulation: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var template: String
    public init(id: UUID = UUID(), template: String) { self.id = id; self.template = template }

    public static let defaults = ["@", "#", "\\label{@}", "\\ref{@}", "$#$", "\\[#\\]", "\\begin{equation}#\\label{@}\\end{equation}"]
        .map { Encapsulation(template: $0) }

    public func apply(title: String, source: String) -> String {
        // Replace both at once so a `#` in the title is not replaced again.
        var result = ""
        for character in template {
            switch character {
            case "@": result += title
            case "#": result += source
            default: result.append(character)
            }
        }
        return result
    }
}

/// Editing helpers for LaTeX text.
public enum LaTeXText {
    /// Adds `% ` to every line of the given lines.
    public static func comment(_ text: String) -> String {
        text.components(separatedBy: "\n").map { $0.isEmpty ? $0 : "%" + $0 }.joined(separator: "\n")
    }

    /// Removes one leading `%` from each line.
    public static func uncomment(_ text: String) -> String {
        text.components(separatedBy: "\n").map { line in
            guard let index = line.firstIndex(where: { !$0.isWhitespace }), line[index] == "%" else { return line }
            var copy = line
            copy.remove(at: index)
            return copy
        }.joined(separator: "\n")
    }

    /// LaTeXiT's Format ▸ Alignment: wraps text in `flushleft`, `center` or `flushright` (replacing
    /// an existing one), or removes the wrapper for "none".
    public enum Alignment: String, CaseIterable, Sendable { case none, left, center, right
        var environment: String? {
            switch self { case .none: nil; case .left: "flushleft"; case .center: "center"; case .right: "flushright" }
        }
    }

    public static func align(_ text: String, _ alignment: Alignment) -> String {
        var inner = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for environment in ["flushleft", "center", "flushright"] {
            let head = "\\begin{\(environment)}", tail = "\\end{\(environment)}"
            if inner.hasPrefix(head) && inner.hasSuffix(tail) {
                inner = String(inner.dropFirst(head.count).dropLast(tail.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        guard let environment = alignment.environment else { return inner }
        return "\\begin{\(environment)}\n\(inner)\n\\end{\(environment)}"
    }

    /// A piece of text with LaTeX delimiters, found for the multi-equation service.
    public struct Span: Hashable, Sendable {
        public var range: NSRange
        public var body: String
        public var mode: LaTeXMode
    }

    /// LaTeXiT's delimiter order for "Typeset LaTeX equations in text": `$$…$$`, `\[…\]`, `$…$`,
    /// then eqnarray and align environments.
    static let delimiters: [(String, String, LaTeXMode)] = [
        ("$$", "$$", .display), ("\\[", "\\]", .display), ("$", "$", .inline),
        ("\\begin{eqnarray}", "\\end{eqnarray}", .eqnarray), ("\\begin{eqnarray*}", "\\end{eqnarray*}", .eqnarray),
        ("\\begin{align}", "\\end{align}", .align), ("\\begin{align*}", "\\end{align*}", .align),
    ]

    /// Finds every delimited equation in a text, without overlaps, in order. An escaped `\$` is skipped.
    public static func spans(in text: String) -> [Span] {
        let string = text as NSString
        var taken: [NSRange] = []
        var spans: [Span] = []
        func overlaps(_ range: NSRange) -> Bool { taken.contains { NSIntersectionRange($0, range).length > 0 } }
        for (left, right, mode) in delimiters {
            var location = 0
            while location < string.length {
                let begin = string.range(of: left, options: [], range: NSRange(location: location, length: string.length - location))
                guard begin.location != NSNotFound else { break }
                if begin.location > 0 && string.character(at: begin.location - 1) == 0x5C /* \ */ && left == "$" {
                    location = begin.location + 1; continue
                }
                if overlaps(begin) { location = begin.location + begin.length; continue }
                var searchFrom = begin.location + begin.length
                var end = NSRange(location: NSNotFound, length: 0)
                while searchFrom < string.length {
                    let candidate = string.range(of: right, options: [], range: NSRange(location: searchFrom, length: string.length - searchFrom))
                    guard candidate.location != NSNotFound else { break }
                    if left == "$" && candidate.location > 0 && string.character(at: candidate.location - 1) == 0x5C {
                        searchFrom = candidate.location + 1; continue
                    }
                    end = candidate
                    break
                }
                guard end.location != NSNotFound else { break }
                let whole = NSRange(location: begin.location, length: end.location + end.length - begin.location)
                if overlaps(whole) { location = begin.location + begin.length; continue }
                let inner = NSRange(location: begin.location + begin.length, length: end.location - begin.location - begin.length)
                let body = string.substring(with: inner)
                if !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    spans.append(Span(range: whole, body: body, mode: mode))
                    taken.append(whole)
                }
                location = whole.location + whole.length
            }
        }
        return spans.sorted { $0.range.location < $1.range.location }
    }
}
