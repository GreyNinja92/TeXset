import AppIntents
import TeXsurdCore
import UniformTypeIdentifiers

/// Shortcuts actions, replacing LaTeXiT's Automator action.
enum IntentMode: String, AppEnum {
    case auto, align, display, inline, text
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "LaTeX Mode"
    static let caseDisplayRepresentations: [IntentMode: DisplayRepresentation] = [
        .auto: "Automatic", .align: "Align", .display: "Display", .inline: "Inline", .text: "Text",
    ]
    var mode: LaTeXMode {
        switch self {
        case .auto: .auto
        case .align: .align
        case .display: .display
        case .inline: .inline
        case .text: .text
        }
    }
}

enum IntentFormat: String, AppEnum {
    case pdf, png, svg, tiff, jpeg, eps, mathml, text
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Equation Format"
    static let caseDisplayRepresentations: [IntentFormat: DisplayRepresentation] = [
        .pdf: "PDF", .png: "PNG", .svg: "SVG", .tiff: "TIFF", .jpeg: "JPEG", .eps: "EPS", .mathml: "MathML", .text: "LaTeX Text",
    ]
    var format: ExportFormat {
        switch self {
        case .pdf: .pdf
        case .png: .png
        case .svg: .svg
        case .tiff: .tiff
        case .jpeg: .jpeg
        case .eps: .eps
        case .mathml: .mathML
        case .text: .text
        }
    }
}

struct TypesetLaTeXIntent: AppIntent {
    static let title: LocalizedStringResource = "Typeset LaTeX"
    static let description = IntentDescription("Typesets LaTeX into an equation file that can be edited again in TeXsurd or LaTeXiT.")

    @Parameter(title: "LaTeX") var latex: String
    @Parameter(title: "Mode", default: .auto) var mode: IntentMode
    @Parameter(title: "Size", default: 36) var size: Double
    @Parameter(title: "Format", default: .pdf) var format: IntentFormat
    @Parameter(title: "Title", default: "") var title: String

    static var parameterSummary: some ParameterSummary {
        Summary("Typeset \(\.$latex) as \(\.$format)") {
            \.$mode
            \.$size
            \.$title
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let preferences = Preferences.shared
        let request = TypesetRequest(preamble: preferences.servicePreamble.value, body: latex, mode: mode.mode, pointSize: size,
                                     color: preferences.defaultColor, title: title, margins: preferences.margins,
                                     configuration: preferences.configuration, additionalFiles: preferences.additionalFileURLs)
        let result = try await Typesetter.shared.typeset(request)
        guard let equation = result.equation(for: request) else {
            throw IntentError.failed(result.errors.first?.message ?? "The LaTeX could not be typeset.")
        }
        let data = try await Pasteboard.exporter().data(for: equation, format: format.format)
        let name = (title.isEmpty ? "equation" : title) + "." + format.format.fileExtension
        return .result(value: IntentFile(data: data, filename: name, type: UTType(format.format.utType)))
    }
}

/// Typesets `.tex` or text files, as LaTeXiT's Automator action did: a file with
/// `\begin{document}` keeps its preamble, otherwise the default preamble is used.
struct TypesetFilesIntent: AppIntent {
    static let title: LocalizedStringResource = "Typeset LaTeX Files"
    static let description = IntentDescription("Typesets each LaTeX or text file into an equation file.")

    @Parameter(title: "Files", supportedContentTypes: [.plainText, .text]) var files: [IntentFile]
    @Parameter(title: "Mode", default: .auto) var mode: IntentMode
    @Parameter(title: "Size", default: 36) var size: Double
    @Parameter(title: "Format", default: .pdf) var format: IntentFormat

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        let preferences = Preferences.shared
        var requests: [TypesetRequest] = []
        var names: [String] = []
        for file in files {
            let text = String(decoding: file.data, as: UTF8.self)
            let metadata = MetadataCodec.readTeX(text, defaultPreamble: preferences.servicePreamble.value)
            let usesDocument = text.contains("\\begin{document}")
            requests.append(TypesetRequest(preamble: metadata.preamble, body: metadata.source,
                                           mode: usesDocument ? .text : mode.mode, pointSize: size, color: preferences.defaultColor,
                                           margins: preferences.margins, configuration: preferences.configuration,
                                           additionalFiles: preferences.additionalFileURLs))
            names.append((file.filename as NSString).deletingPathExtension)
        }
        let results = await Typesetter.shared.typesetAll(requests)
        var output: [IntentFile] = []
        for ((request, name), result) in zip(zip(requests, names), results) {
            guard let equation = result?.equation(for: request) else {
                throw IntentError.failed("“\(name)” could not be typeset: \(result?.errors.first?.message ?? "unknown error")")
            }
            let data = try await Pasteboard.exporter().data(for: equation, format: format.format)
            output.append(IntentFile(data: data, filename: "\(name).\(format.format.fileExtension)", type: UTType(format.format.utType)))
        }
        return .result(value: output)
    }
}

struct ReadLaTeXIntent: AppIntent {
    static let title: LocalizedStringResource = "Get LaTeX from Equation"
    static let description = IntentDescription("Reads the LaTeX kept inside an equation PDF, image or SVG made by TeXsurd or LaTeXiT.")

    @Parameter(title: "Equation File", supportedContentTypes: [.pdf, .png, .tiff, .jpeg, .svg, .html]) var file: IntentFile

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard let metadata = MetadataCodec.read(file.data, type: file.type) else {
            throw IntentError.failed("The file has no LaTeX made by TeXsurd or LaTeXiT.")
        }
        return .result(value: metadata.source)
    }
}

enum IntentError: Error, CustomLocalizedStringResourceConvertible {
    case failed(String)
    var localizedStringResource: LocalizedStringResource {
        switch self { case .failed(let message): "\(message)" }
    }
}

struct EquationShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: TypesetLaTeXIntent(), phrases: ["Typeset LaTeX with \(.applicationName)"],
                    shortTitle: "Typeset LaTeX", systemImageName: "function")
        AppShortcut(intent: ReadLaTeXIntent(), phrases: ["Get LaTeX from an equation with \(.applicationName)"],
                    shortTitle: "Get LaTeX", systemImageName: "doc.text.magnifyingglass")
    }
}
