import Testing
import Foundation
import CoreGraphics
@testable import TeXsurdCore

let texAvailable = ToolEnvironment.current.find("pdflatex") != nil

func request(_ body: String, mode: LaTeXMode = .display, engine: Engine = .pdflatex, size: Double = 36,
             color: RGBAColor = .black, margins: Margins = .zero) -> TypesetRequest {
    var configuration = CompositionConfiguration.standard
    configuration.engine = engine
    let preamble = engine == .pdflatex || engine == .latexDvipdf ? SourceBuilder.defaultPreamble : SourceBuilder.unicodePreamble
    return TypesetRequest(preamble: preamble, body: body, mode: mode, pointSize: size, color: color, margins: margins,
                          configuration: configuration)
}

@Suite("Typesetting", .enabled(if: texAvailable))
struct TypesetterTests {
    let typesetter = Typesetter()

    @Test func displayEquationIsCroppedAndScaled() async throws {
        let result = try await typesetter.typeset(request("e^{i\\pi}+1=0"))
        let pdf = try #require(result.pdfData, "errors: \(result.errors)")
        let box = try #require(PDFTools.mediaBox(of: pdf))
        // 36 pt from a 10 pt document: 3.6 times bigger than in the document, and tight.
        #expect(box.width > 100 && box.width < 250)
        #expect(box.height > 20 && box.height < 60)
        // `+` reaches a little below the baseline: 0.083 em at 36 pt is about 3 pt.
        #expect(result.baseline > 2 && result.baseline < 5)
    }

    @Test func descenderGivesPositiveBaseline() async throws {
        let result = try await typesetter.typeset(request("y_{j}", mode: .inline))
        #expect(result.succeeded)
        #expect(result.baseline > 5)
        let box = try #require(result.pdfData.flatMap(PDFTools.mediaBox(of:)))
        #expect(result.baseline < box.height)
    }

    @Test func fractionSitsBelowBaseline() async throws {
        let result = try await typesetter.typeset(request("\\frac{a}{b}", mode: .display))
        let box = try #require(result.pdfData.flatMap(PDFTools.mediaBox(of:)))
        // The fraction bar is on the maths axis, so about half the height hangs below the baseline.
        #expect(result.baseline > box.height * 0.3 && result.baseline < box.height * 0.7)
    }

    @Test func marginsAreAdded() async throws {
        let plain = try await typesetter.typeset(request("x"))
        let padded = try await typesetter.typeset(request("x", margins: Margins(top: 5, left: 10, right: 10, bottom: 5)))
        let a = try #require(plain.pdfData.flatMap(PDFTools.mediaBox(of:)))
        let b = try #require(padded.pdfData.flatMap(PDFTools.mediaBox(of:)))
        #expect(abs(b.width - a.width - 20) < 1)
        #expect(abs(b.height - a.height - 10) < 1)
        #expect(abs(padded.baseline - plain.baseline - 5) < 0.5)
    }

    @Test func alignAndTextModes() async throws {
        let align = try await typesetter.typeset(request("a &= b\\\\ c &= d", mode: .align))
        #expect(align.succeeded)
        #expect(align.baseline == 0)
        let text = try await typesetter.typeset(request("Hello \\textbf{world}", mode: .text))
        #expect(text.succeeded)
        let auto = try await typesetter.typeset(request("x &= 1\\\\ y &= 2", mode: .auto))
        #expect(auto.mode == .align)
    }

    @Test func floatsFallBackToPlainPage() async throws {
        let result = try await typesetter.typeset(request("Before \\begin{figure}[h]Float\\end{figure} after", mode: .text))
        #expect(result.succeeded, "errors: \(result.errors)")
    }

    @Test func errorsPointAtTheBodyLine() async throws {
        let result = try await typesetter.typeset(request("x+1\n\n\\undefinedcommand y", mode: .text))
        #expect(!result.succeeded)
        let error = try #require(result.errors.first)
        #expect(error.location == .body(3))
        #expect(error.message.contains("Undefined control sequence"))
    }

    @Test func leadingBlankLinesKeepLineNumbers() async throws {
        let result = try await typesetter.typeset(request("\n\nx+1\n\\nosuchmacro", mode: .display))
        #expect(!result.succeeded)
        #expect(result.errors.first?.location == .body(4))
        let runaway = try await typesetter.typeset(request("\\frac{1}{", mode: .display))
        #expect(runaway.errors.contains { $0.message.contains("File ended") })
    }

    @Test func preambleErrorsPointAtThePreamble() async throws {
        var req = request("x")
        req.preamble += "\\usepackage{thispackagedoesnotexist}\n"
        let result = try await typesetter.typeset(req)
        #expect(!result.succeeded)
        #expect(result.errors.contains { $0.location == .preamble(6) && $0.message.contains("thispackagedoesnotexist") })
        #expect(!result.errors.contains { $0.message.contains("Emergency stop") })
    }

    @Test(arguments: [Engine.xelatex, .lualatex, .latexDvipdf])
    func otherEngines(_ engine: Engine) async throws {
        let result = try await typesetter.typeset(request("\\int_0^1 x\\,dx", mode: .display, engine: engine))
        #expect(result.succeeded, "errors: \(result.errors)\n\(result.log.suffix(1500))")
        if engine != .latexDvipdf { #expect(result.baseline > 3) }
    }

    @Test func colorIsApplied() async throws {
        let result = try await typesetter.typeset(request("\\blacksquare", color: RGBAColor(red: 1, green: 0, blue: 0)))
        let pdf = try #require(result.pdfData)
        let image = try #require(PDFTools.image(from: pdf, scale: 2, background: nil))
        let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let pixels = context.data!.bindMemory(to: UInt8.self, capacity: image.width * image.height * 4)
        let center = ((image.height / 2) * context.bytesPerRow) + (image.width / 2) * 4
        #expect(pixels[center] > 200 && pixels[center + 1] < 60 && pixels[center + 2] < 60)
    }

    @Test func metadataRoundTrip() async throws {
        var req = request("\\sum_{n=1}^\\infty \\frac{1}{n^2} = \\frac{\\pi^2}{6}", size: 24, color: RGBAColor(red: 0, green: 0, blue: 1))
        req.title = "Basel (problem)"
        let result = try await typesetter.typeset(req)
        let pdf = try #require(result.pdfData)
        let metadata = try #require(MetadataCodec.readPDF(pdf))
        #expect(metadata.source == req.body)
        #expect(metadata.preamble == req.preamble)
        #expect(metadata.pointSize == 24)
        #expect(metadata.title == "Basel (problem)")
        #expect(abs(metadata.color.blue - 1) < 0.01)
        #expect(abs(metadata.baseline - result.baseline) < 0.001)
        // Each copy can be read on its own.
        let legacy = try #require(MetadataCodec.readLegacyStrings(pdf))
        #expect(legacy.source == req.body && legacy.preamble == req.preamble && legacy.title == req.title)
        let invisible = try #require(MetadataCodec.readInvisibleText(pdf), "invisible text not found")
        #expect(invisible.source == req.body)
        // The appended object keeps the file valid.
        #expect(PDFTools.firstPage(of: pdf) != nil)
    }
}

@Suite("Speed", .enabled(if: texAvailable))
struct SpeedTests {
    @Test func preambleFormatIsBuiltAndUsed() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("formats-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = FormatCache(folder: folder)
        let environment = ToolEnvironment.current
        let compiler = try #require(environment.find("pdflatex"))
        let (built, _) = SourceBuilder.measuredDocument(preamble: SourceBuilder.defaultPreamble, body: "x", mode: .display,
                                                        color: .black, engine: .pdflatex)
        let head = try #require(built.formatHead)
        #expect(await cache.format(head: head, engine: .pdflatex, compiler: compiler, environment: environment, additionalFiles: []) == nil)
        var format: String?
        for _ in 0..<60 where format == nil {
            try await Task.sleep(for: .milliseconds(100))
            format = await cache.format(head: head, engine: .pdflatex, compiler: compiler, environment: environment, additionalFiles: [])
        }
        let path = try #require(format, "format was not built")
        #expect(FileManager.default.fileExists(atPath: path + ".fmt"))
        // XeLaTeX and LuaLaTeX are never precompiled.
        #expect(await cache.format(head: head, engine: .xelatex, compiler: compiler, environment: environment, additionalFiles: []) == nil)
    }

    @Test func formatGivesTheSameResult() async throws {
        let typesetter = Typesetter()
        var req = request("\\frac{a}{b_j}", mode: .display)
        req.preamble += "% speed test \(UUID())\n"
        let first = try await typesetter.typeset(req)
        try await Task.sleep(for: .seconds(2))
        let second = try await typesetter.typeset(req)
        #expect(second.log.contains("-fmt="))
        #expect(abs(first.baseline - second.baseline) < 0.01)
        let a = try #require(first.pdfData.flatMap(PDFTools.mediaBox(of:)))
        let b = try #require(second.pdfData.flatMap(PDFTools.mediaBox(of:)))
        #expect(abs(a.width - b.width) < 0.01 && abs(a.height - b.height) < 0.01)
    }

    @Test func manyEquationsInParallelKeepTheirOrder() async throws {
        let requests = (1...8).map { request("x^{\($0)}", mode: .inline) }
        let results = await Typesetter().typesetAll(requests, maxConcurrent: 4)
        #expect(results.count == 8)
        #expect(results.allSatisfy { $0?.succeeded == true })
        for (index, result) in results.enumerated() {
            let metadata = try #require(result?.pdfData.flatMap(MetadataCodec.readPDF))
            #expect(metadata.source == "x^{\(index + 1)}")
        }
    }
}
