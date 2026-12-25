import Foundation
import CoreGraphics

/// The outcome of one typesetting run.
public struct TypesetResult: Sendable {
    public var pdfData: Data?
    public var baseline: Double
    public var errors: [LaTeXError]
    public var log: String
    public var duration: TimeInterval
    /// The mode used (resolves `auto`).
    public var mode: LaTeXMode

    public var succeeded: Bool { pdfData != nil }

    public func equation(for request: TypesetRequest) -> Equation? {
        guard let pdfData else { return nil }
        return Equation(preamble: request.preamble, source: request.body, mode: request.mode, pointSize: request.pointSize,
                        color: request.color, backgroundColor: request.backgroundColor, title: request.title,
                        baseline: baseline, pdfData: pdfData)
    }
}

public enum TypesetError: Error, LocalizedError {
    case missingProgram(String)

    public var errorDescription: String? {
        switch self {
        case .missingProgram(let name):
            "\(name) could not be found. Install a TeX distribution such as MacTeX, or set the path in Settings ▸ Typesetting."
        }
    }
}

/// Turns LaTeX into a tightly cropped, scaled PDF with an exact baseline.
///
/// LaTeXiT compiles at least twice (a plain page, then a measuring template or a page that
/// includes the first PDF) and crops with Ghostscript and `pdfcrop.pl`. Here the equation is set in a
/// box that TeX measures and ships out on a page of known size, so one compile gives the PDF and the
/// baseline; the ink bounds are found with Core Graphics. The plain page is compiled only if the
/// boxed version fails, to report errors as the user wrote them or to handle content that cannot
/// go in a box.
public actor Typesetter {
    public static let shared = Typesetter()

    let root: URL
    private var counter = 0

    public init(directory: URL? = nil) {
        root = directory ?? FileManager.default.temporaryDirectory.appendingPathComponent("TeXsurd-\(getpid())", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    nonisolated public var creator: String { "TeXsurd" }

    public func typeset(_ request: TypesetRequest) async throws -> TypesetResult {
        counter += 1
        let started = Date()
        let folder = root.appendingPathComponent("job-\(counter)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let configuration = request.configuration
        let environment = configuration.environment()
        guard let compiler = configuration.resolvedPath(configuration.engine.compiler, in: environment) else {
            throw TypesetError.missingProgram(configuration.engine.compiler.rawValue)
        }
        for file in request.additionalFiles {
            try? FileManager.default.createSymbolicLink(at: folder.appendingPathComponent(file.lastPathComponent), withDestinationURL: file)
        }

        let mode = request.effectiveMode
        let preamble = SourceBuilder.filtered(request.preamble)
        let body = SourceBuilder.filtered(request.body)
        let base = SourceBuilder.baseFontSize(of: preamble)
        let scale = request.pointSize / base
        var log = ""

        let job = "equation"
        let texURL = folder.appendingPathComponent("\(job).tex")
        let pdfURL = folder.appendingPathComponent("\(job).pdf")
        let variables: [String: String] = [
            "CURRENTDIRECTORY": folder.path, "INPUTFILE": folder.appendingPathComponent(job).path,
            "INPUTTEXFILE": texURL.path, "OUTPUTPDFFILE": pdfURL.path,
            "OUTPUTPDFFILE2": folder.appendingPathComponent("\(job)-2.pdf").path,
            "OUTPUTDVIFILE": configuration.engine == .latexDvipdf ? folder.appendingPathComponent("\(job).dvi").path : "",
        ]

        // Measured box: one compile gives the PDF and the exact baseline.
        let (measured, dropped) = SourceBuilder.measuredDocument(preamble: preamble, body: body, mode: mode, color: request.color,
                                                                 engine: configuration.engine)
        try measured.source.write(to: texURL, atomically: true, encoding: .utf8)
        try await runScript(.preprocessing, configuration, folder, variables, environment, &log)
        var format: String?
        if let head = measured.formatHead {
            format = await FormatCache.shared.format(head: head, engine: configuration.engine, compiler: compiler,
                                                     environment: environment, additionalFiles: request.additionalFiles)
        }
        let logStart = log.endIndex
        var compiled = try await compile(job: job, in: folder, configuration: configuration, compiler: compiler,
                                         environment: environment, format: format, log: &log)
        if !compiled, let format, Self.isFormatProblem(String(log[logStart...])) {
            // A stale format (after a TeX update, say): drop it and compile normally.
            await FormatCache.shared.invalidate(format)
            compiled = try await compile(job: job, in: folder, configuration: configuration, compiler: compiler,
                                         environment: environment, format: nil, log: &log)
        }
        var cropped: (Data, Double)?
        if compiled, let sizes = readSizes(folder.appendingPathComponent("\(job).sizes")) {
            try await runScript(.middleprocessing, configuration, folder, variables, environment, &log)
            cropped = cropMeasured(pdfURL: pdfURL, sizes: sizes, mode: mode, scale: scale, request: request)
        }

        var errors: [LaTeXError] = []
        if cropped == nil {
            // Plain page, as LaTeXiT's first step: reports errors against the user's text and
            // handles content that cannot be boxed (floats, page breaks).
            let (plain, plainDropped) = SourceBuilder.plainDocument(preamble: preamble, body: body, mode: mode, color: request.color,
                                                                   engine: configuration.engine)
            try plain.source.write(to: texURL, atomically: true, encoding: .utf8)
            log += "\n--------------- plain page ---------------\n"
            let start = log.endIndex
            compiled = try await compile(job: job, in: folder, configuration: configuration, compiler: compiler,
                                         environment: environment, log: &log)
            errors = ErrorParser.errors(in: String(log[start...]), built: plain, droppedLines: plainDropped)
            if compiled {
                try await runScript(.middleprocessing, configuration, folder, variables, environment, &log)
                cropped = cropPlain(pdfURL: pdfURL, scale: scale, request: request)
            }
            if cropped == nil && errors.isEmpty {
                errors = ErrorParser.errors(in: log, built: measured, droppedLines: dropped)
            }
        }

        guard let (pdf, baseline) = cropped else {
            if errors.isEmpty { errors = [LaTeXError(location: .unknown, message: "LaTeX did not produce a PDF. See the log for details.")] }
            return TypesetResult(pdfData: nil, baseline: 0, errors: errors, log: log, duration: Date().timeIntervalSince(started), mode: mode)
        }

        var final = pdf
        if request.embedMetadata {
            let metadata = EquationMetadata(preamble: request.preamble, source: request.body, mode: request.mode,
                                            pointSize: request.pointSize, color: request.color,
                                            backgroundColor: request.backgroundColor, title: request.title, baseline: baseline)
            final = MetadataCodec.annotate(pdf, with: metadata, creator: creator)
        }
        try final.write(to: pdfURL)
        try await runScript(.postprocessing, configuration, folder, variables, environment, &log)
        // A post-processing script may rewrite the PDF.
        if configuration.script(.postprocessing) != nil, let rewritten = try? Data(contentsOf: pdfURL), !rewritten.isEmpty {
            final = rewritten
        }
        return TypesetResult(pdfData: final, baseline: baseline, errors: [], log: log,
                             duration: Date().timeIntervalSince(started), mode: mode)
    }

    // MARK: Steps

    /// Runs the compiler (and dvipdf for LaTeX + dvipdf); true if a PDF was made.
    func compile(job: String, in folder: URL, configuration: CompositionConfiguration, compiler: String,
                 environment: ToolEnvironment, format: String? = nil, log: inout String) async throws -> Bool {
        let pdfURL = folder.appendingPathComponent("\(job).pdf")
        try? FileManager.default.removeItem(at: pdfURL)
        let program = configuration.engine.compiler
        var arguments = configuration.arguments(for: program)
        if let format { arguments.append("-fmt=\(format)") }
        if !compiler.lowercased().hasSuffix("tectonic") {
            arguments += ["-file-line-error", "-interaction", "nonstopmode", "-halt-on-error"]
        }
        arguments.append("\(job).tex")
        log += "\n--------------- processing \((compiler as NSString).lastPathComponent) ---------------\n"
        log += ProcessRunner.commandLine(compiler, arguments) + "\n"
        let result = try await ProcessRunner.run(compiler, arguments, directory: folder, environment: environment.variables, timeout: 120)
        log += result.output + result.errorOutput
        if result.timedOut { log += "\n[timed out]\n" }

        if configuration.engine == .latexDvipdf {
            let dvi = folder.appendingPathComponent("\(job).dvi")
            guard FileManager.default.fileExists(atPath: dvi.path) else { return false }
            guard let dvipdf = configuration.resolvedPath(.dvipdf, in: environment) else {
                log += "\ndvipdf could not be found.\n"
                return false
            }
            let dviArguments = configuration.arguments(for: .dvipdf) + [dvi.lastPathComponent]
            log += "\n--------------- processing dvipdf ---------------\n" + ProcessRunner.commandLine(dvipdf, dviArguments) + "\n"
            let converted = try await ProcessRunner.run(dvipdf, dviArguments, directory: folder, environment: environment.variables)
            log += converted.output + converted.errorOutput
        }
        return FileManager.default.fileExists(atPath: pdfURL.path) && (result.status == 0 || configuration.engine == .latexDvipdf)
    }

    /// A failure that comes from the format file rather than the user's LaTeX.
    static func isFormatProblem(_ log: String) -> Bool {
        let lower = log.lowercased()
        return lower.contains("format file") || lower.contains("fmt") && lower.contains("can't")
            || !log.contains("\n! ") && !log.contains(".tex:")
    }

    /// Width, height and depth of the measured box, in TeX points.
    func readSizes(_ url: URL) -> (width: Double, height: Double, depth: Double)? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let values = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ",").compactMap { part in
            Double(part.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "pt", with: ""))
        }
        guard values.count == 3 else { return nil }
        return (values[0], values[1], values[2])
    }

    static let bpPerPt = 72.0 / 72.27

    func cropMeasured(pdfURL: URL, sizes: (width: Double, height: Double, depth: Double), mode: LaTeXMode,
                      scale: Double, request: TypesetRequest) -> (Data, Double)? {
        guard let data = try? Data(contentsOf: pdfURL), let page = PDFTools.firstPage(of: data) else { return nil }
        let box = page.getBoxRect(.mediaBox)
        let inch = 72.0
        let expectedWidth = sizes.width * Self.bpPerPt + 2 * inch
        let expectedHeight = (sizes.height + sizes.depth) * Self.bpPerPt + 2 * inch
        // The page is the box plus an inch all round; if the engine ignored the page size (some
        // dvipdf setups) fall back to LaTeXiT's behaviour of a zero baseline.
        let pageMatches = abs(box.width - expectedWidth) < 1.5 && abs(box.height - expectedHeight) < 1.5
        let baselineY = box.minY + inch + sizes.depth * Self.bpPerPt
        guard let ink = PDFTools.inkBounds(of: page) else {
            // Nothing drawn (an empty body): keep the box itself.
            let rect = CGRect(x: box.minX + inch, y: box.minY + inch, width: max(sizes.width * Self.bpPerPt, 1),
                              height: max((sizes.height + sizes.depth) * Self.bpPerPt, 1))
            return finish(page, rect: rect, baselineY: pageMatches ? baselineY : rect.minY, mode: mode, scale: scale, request: request)
        }
        return finish(page, rect: ink, baselineY: pageMatches ? baselineY : ink.minY, mode: mode, scale: scale, request: request)
    }

    func cropPlain(pdfURL: URL, scale: Double, request: TypesetRequest) -> (Data, Double)? {
        guard let data = try? Data(contentsOf: pdfURL), let page = PDFTools.firstPage(of: data),
              let ink = PDFTools.inkBounds(of: page) else { return nil }
        return finish(page, rect: ink, baselineY: ink.minY, mode: .align, scale: scale, request: request)
    }

    /// Adds margins, scales and draws the final PDF. The baseline is measured from the bottom of
    /// the result, in output points, as LaTeXiT reports it.
    func finish(_ page: CGPDFPage, rect ink: CGRect, baselineY: CGFloat, mode: LaTeXMode, scale: Double,
                request: TypesetRequest) -> (Data, Double)? {
        let s = CGFloat(scale)
        let margins = request.margins
        let rect = CGRect(x: ink.minX - margins.left / s, y: ink.minY - margins.bottom / s,
                          width: ink.width + (margins.left + margins.right) / s,
                          height: ink.height + (margins.top + margins.bottom) / s)
        // LaTeXiT gives align and eqnarray equations a zero baseline (plus the bottom margin).
        let baseline: Double = (mode == .align || mode == .eqnarray)
            ? margins.bottom
            : Double((baselineY - rect.minY) * s)
        var invisible = ""
        if request.embedMetadata && request.invisibleGraphicsMetadata {
            let metadata = EquationMetadata(preamble: request.preamble, source: request.body, mode: request.mode,
                                            pointSize: request.pointSize, color: request.color,
                                            backgroundColor: request.backgroundColor, title: request.title, baseline: baseline)
            invisible = MetadataCodec.invisiblePayload(metadata, version: "2.16.6")
        }
        guard let data = PDFTools.crop(page, to: rect, scale: s, creator: creator, drawExtra: { context, box in
            MetadataCodec.drawInvisibleText(invisible, in: context, box: box)
        }) else { return nil }
        return (data, baseline)
    }

    func runScript(_ place: ScriptPlace, _ configuration: CompositionConfiguration, _ folder: URL,
                   _ variables: [String: String], _ environment: ToolEnvironment, _ log: inout String) async throws {
        guard let script = configuration.script(place) else { return }
        var env = environment.variables
        for (key, value) in variables { env[key] = value }
        log += "\n\n>>>>>>>> \(place.title) script <<<<<<<<\n\(script.summary)\n"
        let result: ProcessResult
        switch script.source {
        case .text:
            result = try await ProcessRunner.run(script.shell.isEmpty ? "/bin/sh" : script.shell, [], directory: folder,
                                                 environment: env, input: Data(script.content.utf8), timeout: 120)
        case .file:
            let path = (script.path as NSString).expandingTildeInPath
            if FileManager.default.isExecutableFile(atPath: path) {
                result = try await ProcessRunner.run(path, [], directory: folder, environment: env, timeout: 120)
            } else {
                result = try await ProcessRunner.run(script.shell.isEmpty ? "/bin/sh" : script.shell, [path], directory: folder,
                                                     environment: env, timeout: 120)
            }
        }
        log += result.output + result.errorOutput
    }
}
