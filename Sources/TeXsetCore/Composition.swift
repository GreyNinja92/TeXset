import Foundation

/// The TeX engine chain. Raw values match LaTeXiT's `composition_mode_t`.
public enum Engine: Int, Codable, CaseIterable, Sendable, Identifiable {
    case pdflatex = 0
    case latexDvipdf = 1
    case xelatex = 2
    case lualatex = 3

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .pdflatex: "PDFLaTeX"
        case .latexDvipdf: "LaTeX + dvipdf"
        case .xelatex: "XeLaTeX"
        case .lualatex: "LuaLaTeX"
        }
    }

    public var compiler: Program {
        switch self {
        case .pdflatex: .pdflatex
        case .latexDvipdf: .latex
        case .xelatex: .xelatex
        case .lualatex: .lualatex
        }
    }
}

/// External programs a configuration can point at.
public enum Program: String, Codable, CaseIterable, Sendable, Identifiable {
    case pdflatex, xelatex, lualatex, latex, dvipdf, gs, ps2pdf

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .pdflatex: "pdflatex"
        case .xelatex: "xelatex"
        case .lualatex: "lualatex"
        case .latex: "latex"
        case .dvipdf: "dvipdf"
        case .gs: "Ghostscript (gs)"
        case .ps2pdf: "ps2pdf"
        }
    }
}

/// When an additional script runs. Raw values match LaTeXiT's `script_place_t`.
public enum ScriptPlace: Int, Codable, CaseIterable, Sendable, Identifiable {
    case preprocessing = 0
    case middleprocessing = 1
    case postprocessing = 2

    public var id: Int { rawValue }
    public var title: String {
        switch self {
        case .preprocessing: "Pre-processing"
        case .middleprocessing: "Middle-processing"
        case .postprocessing: "Post-processing"
        }
    }
    public var explanation: String {
        switch self {
        case .preprocessing: "Before LaTeX runs."
        case .middleprocessing: "After LaTeX succeeds, before cropping."
        case .postprocessing: "After the final PDF is made."
        }
    }
}

/// A user script run around typesetting, with LaTeXiT's environment variables
/// (`CURRENTDIRECTORY`, `INPUTFILE`, `INPUTTEXFILE`, `OUTPUTPDFFILE`, `OUTPUTPDFFILE2`, `OUTPUTDVIFILE`).
public struct ProcessingScript: Codable, Hashable, Sendable {
    public enum Source: Int, Codable, Sendable { case text = 0, file = 1 }
    public var enabled = false
    public var source: Source = .text
    public var shell = "/bin/sh"
    public var content = ""
    public var path = ""

    public init(enabled: Bool = false, source: Source = .text, shell: String = "/bin/sh", content: String = "", path: String = "") {
        self.enabled = enabled; self.source = source; self.shell = shell; self.content = content; self.path = path
    }

    public var summary: String {
        switch source {
        case .text: "\(shell) script"
        case .file: path.isEmpty ? "No file chosen" : path
        }
    }
}

/// A named set of programs, arguments and scripts used for typesetting.
public struct CompositionConfiguration: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var engine: Engine
    public var useLoginShell: Bool
    /// Empty paths are looked up in the search PATH when needed.
    public var paths: [Program: String]
    public var arguments: [Program: [String]]
    public var scripts: [ScriptPlace: ProcessingScript]

    public init(id: UUID = UUID(), name: String = "Default", engine: Engine = .pdflatex, useLoginShell: Bool = false,
                paths: [Program: String] = [:], arguments: [Program: [String]] = [:], scripts: [ScriptPlace: ProcessingScript] = [:]) {
        self.id = id
        self.name = name
        self.engine = engine
        self.useLoginShell = useLoginShell
        self.paths = paths
        self.arguments = arguments
        self.scripts = scripts
    }

    public static var standard: CompositionConfiguration {
        CompositionConfiguration(name: "Default")
    }

    public func environment(base: ToolEnvironment = .current) -> ToolEnvironment {
        useLoginShell ? base.withLoginShellPaths() : base
    }

    /// The program to run: the configured path if it exists, else the one on the PATH.
    public func resolvedPath(_ program: Program, in environment: ToolEnvironment = .current) -> String? {
        let configured = (paths[program] ?? "").trimmingCharacters(in: .whitespaces)
        if !configured.isEmpty, FileManager.default.isExecutableFile(atPath: configured) { return configured }
        if !configured.isEmpty, !configured.contains("/"), let found = environment.find(configured) { return found }
        return environment.find(program.rawValue)
    }

    public func arguments(for program: Program) -> [String] { arguments[program] ?? [] }

    public func script(_ place: ScriptPlace) -> ProcessingScript? {
        guard let script = scripts[place], script.enabled else { return nil }
        return script
    }

    // Dictionaries keyed by enums encode as arrays in JSON; keep them readable as objects.
    enum CodingKeys: String, CodingKey { case id, name, engine, useLoginShell, paths, arguments, scripts }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Configuration"
        engine = try c.decodeIfPresent(Engine.self, forKey: .engine) ?? .pdflatex
        useLoginShell = try c.decodeIfPresent(Bool.self, forKey: .useLoginShell) ?? false
        let rawPaths = try c.decodeIfPresent([String: String].self, forKey: .paths) ?? [:]
        paths = Dictionary(uniqueKeysWithValues: rawPaths.compactMap { key, value in Program(rawValue: key).map { ($0, value) } })
        let rawArguments = try c.decodeIfPresent([String: [String]].self, forKey: .arguments) ?? [:]
        arguments = Dictionary(uniqueKeysWithValues: rawArguments.compactMap { key, value in Program(rawValue: key).map { ($0, value) } })
        let rawScripts = try c.decodeIfPresent([String: ProcessingScript].self, forKey: .scripts) ?? [:]
        scripts = Dictionary(uniqueKeysWithValues: rawScripts.compactMap { key, value in
            Int(key).flatMap(ScriptPlace.init(rawValue:)).map { ($0, value) }
        })
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(engine, forKey: .engine)
        try c.encode(useLoginShell, forKey: .useLoginShell)
        try c.encode(Dictionary(uniqueKeysWithValues: paths.map { ($0.key.rawValue, $0.value) }), forKey: .paths)
        try c.encode(Dictionary(uniqueKeysWithValues: arguments.map { ($0.key.rawValue, $0.value) }), forKey: .arguments)
        try c.encode(Dictionary(uniqueKeysWithValues: scripts.map { (String($0.key.rawValue), $0.value) }), forKey: .scripts)
    }
}

/// Everything that shapes one typesetting run.
public struct TypesetRequest: Sendable {
    public var preamble: String
    public var body: String
    public var mode: LaTeXMode
    public var pointSize: Double
    public var color: RGBAColor
    public var backgroundColor: RGBAColor?
    public var title: String
    public var margins: Margins
    public var configuration: CompositionConfiguration
    public var additionalFiles: [URL]
    /// Write LaTeXiT-compatible metadata into the PDF.
    public var embedMetadata: Bool
    public var invisibleGraphicsMetadata: Bool

    public init(preamble: String, body: String, mode: LaTeXMode, pointSize: Double, color: RGBAColor = .black,
                backgroundColor: RGBAColor? = nil, title: String = "", margins: Margins = .zero,
                configuration: CompositionConfiguration = .standard, additionalFiles: [URL] = [],
                embedMetadata: Bool = true, invisibleGraphicsMetadata: Bool = true) {
        self.preamble = preamble
        self.body = body
        self.mode = mode
        self.pointSize = pointSize
        self.color = color
        self.backgroundColor = backgroundColor
        self.title = title
        self.margins = margins
        self.configuration = configuration
        self.additionalFiles = additionalFiles
        self.embedMetadata = embedMetadata
        self.invisibleGraphicsMetadata = invisibleGraphicsMetadata
    }

    /// The mode actually used: `auto` is resolved from the body.
    public var effectiveMode: LaTeXMode { mode == .auto ? LaTeXMode.detect(in: body) : mode }
}
