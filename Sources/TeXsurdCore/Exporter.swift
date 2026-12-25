import Foundation
import AppKit
import UniformTypeIdentifiers

public enum ExportError: Error, LocalizedError {
    case noPDF
    case toolMissing(String)
    case failed(String, String)

    public var errorDescription: String? {
        switch self {
        case .noPDF: "There is no typeset equation to export."
        case .toolMissing(let tool): "\(tool) is needed for this format but could not be found."
        case .failed(let tool, let output): "\(tool) failed:\n\(output)"
        }
    }
}

/// Converts a typeset equation into each export format, carrying its metadata along.
public struct Exporter: Sendable {
    public var options: ExportOptions
    public var configuration: CompositionConfiguration
    /// The bundled `LaTeXMathML.pl`, for MathML export.
    public var mathMLScript: URL?

    public init(options: ExportOptions = ExportOptions(), configuration: CompositionConfiguration = .standard, mathMLScript: URL? = nil) {
        self.options = options
        self.configuration = configuration
        self.mathMLScript = mathMLScript
    }

    public func data(for equation: Equation, format: ExportFormat) async throws -> Data {
        guard !equation.pdfData.isEmpty || format == .text else { throw ExportError.noPDF }
        let metadata = EquationMetadata(equation)
        let pdf = preparedPDF(equation)
        switch format {
        case .pdf:
            return pdf
        case .pdfOutlinedFonts:
            return try await outlinedFonts(pdf, metadata: metadata)
        case .eps:
            return try await ghostscript(pdf, device: "eps2write", extension: "eps")
        case .tiff, .png, .jpeg:
            return try bitmap(pdf, format: format, equation: equation, metadata: metadata)
        case .svg:
            return try await svg(pdf, metadata: metadata, equation: equation)
        case .mathML:
            return try await mathML(equation, metadata: metadata)
        case .text:
            return Data(equation.latexText(preamble: options.textPreamble, environment: options.textEnvironment, body: options.textBody).utf8)
        case .rtfd:
            return try rtfd(equation, pdf: pdf)
        }
    }

    /// The PDF with export scaling and background applied (metadata re-attached when redrawn).
    func preparedPDF(_ equation: Equation) -> Data {
        let background = options.includeBackgroundColor ? equation.backgroundColor : nil
        guard options.scalePercent != 100 || background != nil else { return equation.pdfData }
        let scaled = PDFTools.rescaled(equation.pdfData, scale: options.scalePercent / 100, background: background)
        var metadata = EquationMetadata(equation)
        metadata.baseline = equation.baseline * options.scalePercent / 100
        return MetadataCodec.annotate(scaled, with: metadata, creator: "TeXsurd")
    }

    func environment() -> ToolEnvironment { configuration.environment() }

    func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TeXsurd-export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    func ghostscript(_ pdf: Data, device: String, extension ext: String, extra: [String] = []) async throws -> Data {
        let environment = environment()
        guard let gs = configuration.resolvedPath(.gs, in: environment) else { throw ExportError.toolMissing("Ghostscript (gs)") }
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = folder.appendingPathComponent("in.pdf"), output = folder.appendingPathComponent("out.\(ext)")
        try pdf.write(to: input)
        let arguments = configuration.arguments(for: .gs) + ["-q", "-dNOPAUSE", "-dBATCH", "-dSAFER", "-dNOCACHE",
                                                               "-sDEVICE=\(device)"] + extra + ["-sOutputFile=\(output.path)", input.path]
        let result = try await ProcessRunner.run(gs, arguments, directory: folder, environment: environment.variables)
        guard let data = try? Data(contentsOf: output), !data.isEmpty else {
            throw ExportError.failed("Ghostscript", result.output + result.errorOutput)
        }
        return data
    }

    /// Text turned into outlines with Ghostscript, cropped back to the original size.
    func outlinedFonts(_ pdf: Data, metadata: EquationMetadata) async throws -> Data {
        let engine = options.outlinedFontsWriteEngine.isEmpty ? "pdfwrite" : options.outlinedFontsWriteEngine
        let converted = try await ghostscript(pdf, device: engine, extension: "pdf",
                                              extra: ["-dNoOutputFonts", "-dCompatibilityLevel=\(options.outlinedFontsCompatibilityLevel)"])
        guard let original = PDFTools.mediaBox(of: pdf), let page = PDFTools.firstPage(of: converted) else { return converted }
        var invisible = ""
        if options.outlinedFontsInvisibleGraphicsMetadata { invisible = MetadataCodec.invisiblePayload(metadata, version: "2.16.6") }
        let box = page.getBoxRect(.mediaBox)
        let rect = CGRect(x: box.minX, y: box.minY, width: original.width, height: original.height)
        let cropped = PDFTools.crop(page, to: rect, scale: 1, creator: "TeXsurd") { context, box in
            MetadataCodec.drawInvisibleCurves(invisible, in: context, box: box)
        } ?? converted
        return MetadataCodec.annotate(cropped, with: metadata, creator: "TeXsurd")
    }

    func bitmap(_ pdf: Data, format: ExportFormat, equation: Equation, metadata: EquationMetadata) throws -> Data {
        let scale = options.bitmapDPI / 72
        let background: RGBAColor? = format == .jpeg ? options.jpegBackground
            : (options.includeBackgroundColor ? equation.backgroundColor : nil)
        guard let image = PDFTools.image(from: pdf, scale: scale, background: background) else { throw ExportError.noPDF }
        let type: UTType = format == .png ? .png : format == .tiff ? .tiff : .jpeg
        guard let data = PDFTools.encode(image, type: type, dpi: options.bitmapDPI,
                                         quality: format == .jpeg ? options.jpegQuality / 100 : nil) else { throw ExportError.noPDF }
        return MetadataCodec.annotateImage(data, metadata: metadata)
    }

    /// SVG through pdftocairo or pdf2svg when installed (as LaTeXiT), else by typesetting to DVI and
    /// converting with TeX Live's dvisvgm, which needs no other tools.
    func svg(_ pdf: Data, metadata: EquationMetadata, equation: Equation) async throws -> Data {
        let environment = environment()
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = folder.appendingPathComponent("in.pdf"), output = folder.appendingPathComponent("out.svg")
        try pdf.write(to: input)
        let cairo = options.pdfToCairoPath.isEmpty ? environment.find("pdftocairo") : options.pdfToCairoPath
        let pdf2svg = options.pdfToSVGPath.isEmpty ? environment.find("pdf2svg") : options.pdfToSVGPath
        var log = ""
        if let cairo, FileManager.default.isExecutableFile(atPath: cairo) {
            log = try await ProcessRunner.run(cairo, ["-svg", input.path, output.path], directory: folder, environment: environment.variables).errorOutput
        } else if let pdf2svg, FileManager.default.isExecutableFile(atPath: pdf2svg) {
            log = try await ProcessRunner.run(pdf2svg, [input.path, output.path], directory: folder, environment: environment.variables).errorOutput
        } else if let dvisvgm = environment.find("dvisvgm") {
            log = try await svgThroughDVI(equation, dvisvgm: dvisvgm, folder: folder, output: output, environment: environment)
        } else {
            throw ExportError.toolMissing("pdftocairo, pdf2svg or dvisvgm")
        }
        guard let data = try? Data(contentsOf: output), !data.isEmpty else { throw ExportError.failed("SVG conversion", log) }
        return Data(MetadataCodec.annotateMarkup(String(decoding: data, as: UTF8.self), tag: "svg", metadata: metadata).utf8)
    }

    func svgThroughDVI(_ equation: Equation, dvisvgm: String, folder: URL, output: URL, environment: ToolEnvironment) async throws -> String {
        let mode = equation.mode == .auto ? LaTeXMode.detect(in: equation.source) : equation.mode
        let (built, _) = SourceBuilder.measuredDocument(preamble: SourceBuilder.filtered(equation.preamble),
                                                        body: SourceBuilder.filtered(equation.source), mode: mode,
                                                        color: equation.color, engine: .pdflatex)
        try built.source.write(to: folder.appendingPathComponent("equation.tex"), atomically: true, encoding: .utf8)
        let (program, extra, dvi): (String, [String], String) = switch configuration.engine {
        case .xelatex: ("xelatex", ["-no-pdf"], "equation.xdv")
        case .lualatex: ("dvilualatex", [], "equation.dvi")
        default: ("latex", [], "equation.dvi")
        }
        let configured = configuration.engine == .latexDvipdf ? configuration.resolvedPath(.latex, in: environment) : nil
        guard let compiler = configured ?? environment.find(program) else { throw ExportError.toolMissing(program) }
        let compile = try await ProcessRunner.run(compiler, extra + ["-interaction", "nonstopmode", "-halt-on-error", "equation.tex"],
                                                  directory: folder, environment: environment.variables)
        var log = compile.output
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent(dvi).path) else { return log }
        let scale = equation.pointSize / SourceBuilder.baseFontSize(of: equation.preamble) * options.scalePercent / 100
        let result = try await ProcessRunner.run(dvisvgm, ["--no-fonts", "--exact-bbox", "--scale=\(scale)", "-o", output.path, dvi],
                                                 directory: folder, environment: environment.variables)
        log += result.output + result.errorOutput
        return log
    }

    /// MathML through the LaTeXMathML Perl script LaTeXiT bundles.
    func mathML(_ equation: Equation, metadata: EquationMetadata) async throws -> Data {
        guard let script = mathMLScript else { throw ExportError.toolMissing("LaTeXMathML.pl") }
        let environment = environment()
        guard let perl = environment.find("perl") else { throw ExportError.toolMissing("perl") }
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let mode = equation.mode == .auto ? LaTeXMode.detect(in: equation.source) : equation.mode
        let (left, right): (String, String) = switch mode {
        case .align, .eqnarray: ("$\\begin{eqnarray}\n", "\n\\end{eqnarray}$")
        case .display: ("$\\displaystyle ", "$")
        case .inline: ("$", "$")
        default: ("", "")
        }
        let c = equation.color
        let r = Int((c.red * 255).rounded()), g = Int((c.green * 255).rounded()), b = Int((c.blue * 255).rounded())
        let source = equation.source.replacingOccurrences(of: #"&(?!amp;)"#, with: "&amp;", options: .regularExpression)
            .replacingOccurrences(of: "<", with: "&lt;")
        let input = "<body><blockquote style=\"color:rgba(\(r),\(g),\(b),\(Int(c.alpha * 255)));color:rgb(\(r),\(g),\(b));font-size:\(String(format: "%.2f", equation.pointSize))pt;\">\(left)\(source)\(right)</blockquote></body>"
        let inputURL = folder.appendingPathComponent("input.html"), outputURL = folder.appendingPathComponent("output.html")
        try input.write(to: inputURL, atomically: true, encoding: .utf8)
        let program = "require '\(script.path.replacingOccurrences(of: "'", with: "\\'"))'; LaTeXMathML('inputfile', $ARGV[0], 'outputfile', $ARGV[1]);"
        let result = try await ProcessRunner.run(perl, ["-e", program, inputURL.path, outputURL.path], directory: folder,
                                                 environment: environment.variables)
        guard let data = try? Data(contentsOf: outputURL), !data.isEmpty else {
            throw ExportError.failed("LaTeXMathML", result.output + result.errorOutput)
        }
        let fixed = Self.fixMathMLTables(String(decoding: data, as: UTF8.self))
        return Data(MetadataCodec.annotateMarkup(fixed, tag: "math", metadata: metadata).utf8)
    }

    /// LaTeXiT's `mathMLFix`: `<mtable><mrow>` rows become `<mtr><mtd>`.
    static func fixMathMLTables(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"(<(?:mml:)?mtable[^>]*>)(.*?)(</(?:mml:)?mtable>)"#, options: [.dotMatchesLineSeparators]) else { return text }
        var result = text
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let inner = Range(match.range(at: 2), in: text), let whole = Range(match.range, in: result),
                  let open = Range(match.range(at: 1), in: text), let close = Range(match.range(at: 3), in: text) else { continue }
            let rows = String(text[inner])
                .replacingOccurrences(of: #"<((?:mml:)?)mrow(\b[^>]*)>"#, with: "<$1mtr><$1mtd>", options: .regularExpression)
                .replacingOccurrences(of: #"</((?:mml:)?)mrow>"#, with: "</$1mtd></$1mtr>", options: .regularExpression)
            result.replaceSubrange(whole, with: String(text[open]) + rows + String(text[close]))
        }
        return result
    }

    /// Rich text with the equation as an attachment, raised or lowered to its baseline.
    func rtfd(_ equation: Equation, pdf: Data) throws -> Data {
        let attributed = Self.attributedString(pdf: pdf, baseline: equation.baseline * options.scalePercent / 100,
                                               fileName: "equation.pdf")
        guard let wrapper = try? attributed.fileWrapper(from: NSRange(location: 0, length: attributed.length),
                                                        documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd]),
              let data = wrapper.serializedRepresentation else { throw ExportError.noPDF }
        return data
    }

    /// An attributed string holding the PDF as an image attachment, lowered to sit on the text
    /// baseline. The offset is a baseline-offset attribute (as in LaTeXiT), which RTF keeps.
    public static func attributedString(pdf: Data, baseline: Double, fileName: String, extraOffset: Double = 0,
                                        file: Data? = nil) -> NSAttributedString {
        let fileWrapper = FileWrapper(regularFileWithContents: file ?? pdf)
        fileWrapper.preferredFilename = fileName
        let attachment = NSTextAttachment(fileWrapper: fileWrapper)
        if let box = PDFTools.mediaBox(of: pdf) {
            attachment.bounds = CGRect(x: 0, y: 0, width: box.width, height: box.height)
        }
        let string = NSMutableAttributedString(attachment: attachment)
        let offset = extraOffset - baseline
        if offset != 0 {
            string.addAttribute(.baselineOffset, value: offset, range: NSRange(location: 0, length: string.length))
        }
        return string
    }
}
