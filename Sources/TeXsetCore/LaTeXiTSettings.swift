import Foundation
import AppKit

/// Settings read from LaTeXiT's preferences (`fr.chachatelier.pierre.LaTeXiT`).
public struct LaTeXiTSettings: Sendable {
    public var preambles: [Preamble] = []
    public var bodyTemplates: [BodyTemplate] = []
    public var configurations: [CompositionConfiguration] = []
    public var encapsulations: [Encapsulation] = []
    public var textShortcuts: [TextShortcut] = []
    public var serviceFilters: [ServiceFilter] = []
    public var pointSize: Double?
    public var mode: LaTeXMode?
    public var color: RGBAColor?
    public var margins: Margins?
    public var additionalFiles: [String] = []

    public static let domain = "fr.chachatelier.pierre.LaTeXiT"

    public var isEmpty: Bool {
        preambles.isEmpty && bodyTemplates.isEmpty && configurations.isEmpty && encapsulations.isEmpty
            && textShortcuts.isEmpty && serviceFilters.isEmpty
    }

    /// LaTeXiT's settings on this Mac, if it has been used.
    public static func installed() -> LaTeXiTSettings? {
        guard let dictionary = UserDefaults(suiteName: domain)?.persistentDomain(forName: domain), !dictionary.isEmpty else { return nil }
        let settings = LaTeXiTSettings(dictionary)
        return settings.isEmpty ? nil : settings
    }

    public init(_ d: [String: Any]) {
        func attributedString(_ value: Any?) -> String? {
            if let string = value as? String { return string }
            if let attributed = value as? NSAttributedString { return attributed.string }
            guard let data = value as? Data else { return nil }
            if let attributed = try? NSKeyedUnarchiver.unarchivedObject(ofClasses: MetadataCodec.archiveClasses, from: data) as? NSAttributedString {
                return attributed.string
            }
            return (try? NSAttributedString(data: data, options: [:], documentAttributes: nil))?.string
        }
        func archivedColor(_ value: Any?) -> RGBAColor? {
            (value as? Data).flatMap(MetadataCodec.color(fromArchive:))
        }

        for raw in d["Preambles"] as? [[String: Any]] ?? [] {
            if let value = attributedString(raw["value"]) {
                preambles.append(Preamble(name: raw["name"] as? String ?? "Preamble", value: value))
            }
        }
        for raw in d["BodyTemplates"] as? [[String: Any]] ?? [] {
            let head = attributedString(raw["head"]) ?? ""
            var tail = attributedString(raw["tail"]) ?? ""
            // LaTeXiT's factory template wrote \begin twice.
            if head.hasPrefix("\\begin{") && tail == head { tail = head.replacingOccurrences(of: "\\begin{", with: "\\end{") }
            bodyTemplates.append(BodyTemplate(name: raw["name"] as? String ?? "Template", head: head, tail: tail))
        }
        for raw in d["CompositionConfigurations"] as? [[String: Any]] ?? [] {
            var configuration = CompositionConfiguration(name: raw["name"] as? String ?? "LaTeXiT")
            configuration.engine = Engine(rawValue: raw["compositionMode"] as? Int ?? 0) ?? .pdflatex
            configuration.useLoginShell = raw["useLoginShell"] as? Bool ?? false
            let keys: [(String, Program)] = [("pdfLatexPath", .pdflatex), ("xeLatexPath", .xelatex), ("luaLatexPath", .lualatex),
                                             ("latexPath", .latex), ("dviPdfPath", .dvipdf), ("gsPath", .gs), ("psToPdfPath", .ps2pdf)]
            for (key, program) in keys {
                if let path = raw[key] as? String, !path.isEmpty { configuration.paths[program] = path }
            }
            let argumentKeys: [(String, Program)] = [("pdfLatex", .pdflatex), ("xeLatex", .xelatex), ("luaLatex", .lualatex),
                                                     ("latex", .latex), ("dviPdf", .dvipdf), ("gs", .gs), ("psToPdf", .ps2pdf)]
            let arguments = raw["programArguments"] as? [String: Any] ?? [:]
            for (key, program) in argumentKeys {
                if let list = arguments[key] as? [String], !list.isEmpty { configuration.arguments[program] = list }
                if let list = arguments[key + "Path"] as? [String], !list.isEmpty { configuration.arguments[program] = list }
            }
            for (key, value) in raw["additionalProcessingScripts"] as? [String: Any] ?? [:] {
                guard let place = Int(key).flatMap(ScriptPlace.init(rawValue:)), let script = value as? [String: Any] else { continue }
                configuration.scripts[place] = ProcessingScript(
                    enabled: script["enabled"] as? Bool ?? false,
                    source: ProcessingScript.Source(rawValue: script["sourceType"] as? Int ?? 0) ?? .text,
                    shell: script["shell"] as? String ?? "/bin/sh",
                    content: script["body"] as? String ?? "",
                    path: script["file"] as? String ?? "")
            }
            configurations.append(configuration)
        }
        encapsulations = (d["Encapsulations"] as? [String] ?? []).map { Encapsulation(template: $0) }
        for raw in d["TextShortcuts"] as? [[String: Any]] ?? [] {
            guard let input = raw["input"] as? String else { continue }
            textShortcuts.append(TextShortcut(enabled: raw["enabled"] as? Bool ?? false, input: input,
                                              left: raw["left"] as? String ?? "", right: raw["right"] as? String ?? ""))
        }
        for raw in d["ServiceRegularExpressionFilters"] as? [[String: Any]] ?? [] {
            guard let input = raw["ServiceRegularExpressionFilterInputPattern"] as? String ?? raw["inputPattern"] as? String else { continue }
            serviceFilters.append(ServiceFilter(enabled: raw["ServiceRegularExpressionFilterEnabled"] as? Bool ?? raw["enabled"] as? Bool ?? false,
                                                input: input,
                                                output: raw["ServiceRegularExpressionFilterOutputPattern"] as? String ?? raw["outputPattern"] as? String ?? ""))
        }
        pointSize = d["DefaultPointSize"] as? Double
        mode = (d["DefaultMode"] as? Int).flatMap(LaTeXMode.init(rawValue:))
        color = archivedColor(d["DefaultColor"])
        if d["AdditionalTopMargin"] != nil || d["AdditionalLeftMargin"] != nil {
            margins = Margins(top: d["AdditionalTopMargin"] as? Double ?? 0, left: d["AdditionalLeftMargin"] as? Double ?? 0,
                              right: d["AdditionalRightMargin"] as? Double ?? 0, bottom: d["AdditionalBottomMargin"] as? Double ?? 0)
        }
        additionalFiles = d["AdditionalFilesPaths"] as? [String] ?? []
    }
}
