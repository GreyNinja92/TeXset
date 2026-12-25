import Testing
import Foundation
import AppKit
import UniformTypeIdentifiers
@testable import TeXsurdCore

/// The resources TeXsurd ships (palettes, keywords, the MathML script).
let appResources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("App/Resources")

@Suite("Exports", .enabled(if: texAvailable))
struct ExportTests {
    func equation() async throws -> Equation {
        let req = request("\\sqrt{x^2+y^2}", mode: .inline, size: 30, color: RGBAColor(red: 0.2, green: 0.4, blue: 0.6))
        let result = try await Typesetter().typeset(req)
        return try #require(result.equation(for: req))
    }

    @Test func bitmapsCarryMetadata() async throws {
        let eq = try await equation()
        let exporter = Exporter()
        for format in [ExportFormat.png, .tiff, .jpeg] {
            let data = try await exporter.data(for: eq, format: format)
            let image = try #require(NSImage(data: data))
            #expect(image.size.width > 10)
            let metadata = try #require(MetadataCodec.read(data), "no metadata in \(format)")
            #expect(metadata.source == eq.source)
            #expect(metadata.mode == .inline)
        }
    }

    @Test func pdfScaledAndText() async throws {
        let eq = try await equation()
        var options = ExportOptions()
        options.scalePercent = 200
        let scaled = try await Exporter(options: options).data(for: eq, format: .pdf)
        let a = try #require(PDFTools.mediaBox(of: eq.pdfData)), b = try #require(PDFTools.mediaBox(of: scaled))
        #expect(abs(b.width - 2 * a.width) < 1.5)
        #expect(MetadataCodec.readPDF(scaled)?.source == eq.source)
        let text = String(decoding: try await Exporter().data(for: eq, format: .text), as: UTF8.self)
        #expect(text.contains("\\begin{document}") && text.contains("$\\sqrt{x^2+y^2}$"))
    }

    @Test func ghostscriptFormats() async throws {
        let eq = try await equation()
        let eps = try await Exporter().data(for: eq, format: .eps)
        #expect(String(decoding: eps.prefix(20), as: UTF8.self).hasPrefix("%!PS-Adobe"))
        let outlined = try await Exporter().data(for: eq, format: .pdfOutlinedFonts)
        let metadata = try #require(MetadataCodec.readPDF(outlined))
        #expect(metadata.source == eq.source)
        // No fonts left in the outlined PDF.
        #expect(!String(decoding: outlined, as: UTF8.self).contains("/FontFile"))
    }

    @Test func svgAndMathML() async throws {
        let eq = try await equation()
        let svg = String(decoding: try await Exporter().data(for: eq, format: .svg), as: UTF8.self)
        #expect(svg.contains("<svg") && svg.contains("<!--latexit:"))
        #expect(MetadataCodec.readMarkup(svg)?.source == eq.source)
        let script = appResources.appendingPathComponent("LaTeXMathML.pl")
        if FileManager.default.fileExists(atPath: script.path) {
            let html = String(decoding: try await Exporter(mathMLScript: script).data(for: eq, format: .mathML), as: UTF8.self)
            #expect(html.contains("<math") && html.contains("msqrt"))
            #expect(MetadataCodec.readMarkup(html)?.source == eq.source)
        }
    }

    @Test func rtfdHasAttachment() async throws {
        let eq = try await equation()
        let data = try await Exporter().data(for: eq, format: .rtfd)
        let wrapper = try #require(FileWrapper(serializedRepresentation: data))
        let attributed = try #require(NSAttributedString(rtfdFileWrapper: wrapper, documentAttributes: nil))
        #expect(attributed.containsAttachments(in: NSRange(location: 0, length: attributed.length)))
    }
}

@Suite("Metadata")
struct MetadataTests {
    @Test func legacyObjectIsValidIncrementalUpdate() throws {
        // A minimal PDF made by Core Graphics.
        var box = CGRect(x: 0, y: 0, width: 20, height: 10)
        let data = NSMutableData()
        let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        context.beginPDFPage(nil); context.fill(CGRect(x: 2, y: 2, width: 5, height: 5)); context.endPDFPage(); context.closePDF()
        let metadata = EquationMetadata(preamble: "\\documentclass{article} % (unbalanced", source: "a_{(1}", mode: .inline, pointSize: 12,
                                        title: "My $title$")
        let annotated = MetadataCodec.annotate(data as Data, with: metadata, creator: "Test")
        #expect(PDFTools.firstPage(of: annotated) != nil)
        let legacy = try #require(MetadataCodec.readLegacyStrings(annotated))
        #expect(legacy == metadata)
        #expect(MetadataCodec.readPDF(annotated) == metadata)
    }

    @Test func eqnarrayOpensAsText() {
        let old = EquationMetadata(preamble: "", source: "a&=&b", mode: .eqnarray, pointSize: 10).normalized()
        #expect(old.mode == .text && old.source.hasPrefix("\\begin{eqnarray*}"))
    }

    @Test func zipFormatMatchesLaTeXiT() throws {
        let data = Data("hello hello hello".utf8)
        let compressed = try #require(MetadataCodec.zipCompress(data))
        #expect(compressed.prefix(4) == Data([0, 0, 0, 17]))
        #expect(MetadataCodec.zipUncompress(compressed) == data)
    }

    @Test func texFileSplitsPreamble() {
        let metadata = MetadataCodec.readTeX("\\documentclass{article}\n\\begin{document}\n$x$\n\\end{document}", defaultPreamble: "P")
        #expect(metadata.preamble == "\\documentclass{article}\n")
        #expect(metadata.source == "$x$")
        #expect(MetadataCodec.readTeX("x^2", defaultPreamble: "P").preamble == "P")
    }
}

@Suite("Sources")
struct SourceTests {
    @Test func autoModeDetection() {
        #expect(LaTeXMode.detect(in: "x^2") == .display)
        #expect(LaTeXMode.detect(in: "a &= b") == .align)
        #expect(LaTeXMode.detect(in: "a \\\\ b") == .align)
        #expect(LaTeXMode.detect(in: "Text $x$ here") == .text)
        #expect(LaTeXMode.detect(in: "\\begin{cases}a\\\\b\\end{cases}") == .text)
    }

    @Test func colorInsertion() {
        let red = RGBAColor(red: 1, green: 0, blue: 0)
        let prepared = SourceBuilder.preparePreamble("\\documentclass{article}\n\\usepackage{amsmath}\n", color: red)
        #expect(prepared.contains("\\usepackage{color}\\usepackage{amsmath}"))
        #expect(SourceBuilder.preparePreamble("\\usepackage{xcolor}", color: red) == "\\usepackage{xcolor}")
        #expect(SourceBuilder.preparePreamble("x %__TEXTCOLOR__", color: red).contains("\\color[rgb]{1.000,0.000,0.000}"))
        #expect(red.rgbaString == "1.000000 0.000000 0.000000 1.000000")
    }

    @Test func baseFontSize() {
        #expect(SourceBuilder.baseFontSize(of: "\\documentclass[12pt,a4paper]{article}") == 12)
        #expect(SourceBuilder.baseFontSize(of: "%\\documentclass[12pt]{article}\n\\documentclass{article}") == 10)
    }

    @Test func yenBecomesBackslash() {
        #expect(SourceBuilder.replacingYen("¥frac{1}{2}") == "\\frac{1}{2}")
        #expect(SourceBuilder.replacingYen("¥¥") == "\\yen{}")
    }

    @Test func multiEquationSpans() {
        let text = "Let $a$ and $$b^2$$ and \\[c\\] cost \\$5, then \\begin{align*}x&=1\\end{align*}."
        let spans = LaTeXText.spans(in: text)
        #expect(spans.map(\.body) == ["a", "b^2", "c", "x&=1"])
        #expect(spans.map(\.mode) == [.inline, .display, .display, .align])
    }

    @Test func textHelpers() {
        #expect(LaTeXText.comment("a\nb") == "%a\n%b")
        #expect(LaTeXText.uncomment("%a\n  %b\nc") == "a\n  b\nc")
        let centered = LaTeXText.align("x", .center)
        #expect(centered == "\\begin{center}\nx\n\\end{center}")
        #expect(LaTeXText.align(centered, .right) == "\\begin{flushright}\nx\n\\end{flushright}")
        #expect(LaTeXText.align(centered, .none) == "x")
        #expect(Encapsulation(template: "\\begin{equation}#\\label{@}\\end{equation}").apply(title: "eq#1", source: "x")
                == "\\begin{equation}x\\label{eq#1}\\end{equation}")
        let filter = ServiceFilter(enabled: true, input: "<latex-inline>(.*)</latex-inline>", output: "$$1$")
        #expect(ServiceFilter.apply([filter], to: "<latex-inline>x</latex-inline>") == "$x$")
        let template = BodyTemplate.environment("cases")
        let wrapped = BodyTemplate.apply(template, to: "a", replacing: nil)
        #expect(wrapped == "\\begin{cases}\na\n\\end{cases}")
        #expect(BodyTemplate.apply(.environment("gather*"), to: wrapped, replacing: template) == "\\begin{gather*}\na\n\\end{gather*}")
    }
}

@Suite("Library and history")
struct LibraryTests {
    func eq(_ source: String) -> Equation { Equation(preamble: "", source: source, mode: .display, pointSize: 36) }

    @Test func treeEditing() throws {
        var library = LibraryDocument()
        let folder = LibraryEntry.folder("Physics")
        let a = LibraryEntry.equation(eq("E=mc^2"), name: "Einstein")
        let b = LibraryEntry.equation(eq("F=ma"))
        library.insert([folder, a, b], into: nil)
        library.move([a.id, b.id], into: folder.id)
        #expect(library.items.count == 1)
        #expect(library.item(folder.id)?.children?.map(\.id) == [a.id, b.id])
        #expect(library.parent(of: b.id) == folder.id)
        library.move([folder.id], into: folder.id)  // refused
        #expect(library.items.count == 1)
        #expect(library.filtered("ma").first?.children?.map(\.id) == [b.id])
        library.remove([a.id])
        #expect(library.equationCount == 1)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lib-\(UUID()).eqlib")
        try library.write(to: url)
        #expect(try LibraryDocument.load(from: url) == library)
    }

    @Test func smartHistory() {
        var history = HistoryDocument()
        history.add(eq("x"), smart: true)
        history.add(eq("y"), smart: true)
        history.add(eq("x"), smart: true)
        #expect(history.entries.map(\.equation.source) == ["x", "y"])
        history.add(eq("x"), smart: false)
        #expect(history.entries.count == 3)
        var old = eq("old"); old.date = Date(timeIntervalSinceNow: -40 * 86_400)
        history.add(old, smart: false)
        history.entries[0].locked = true
        history.add(old, smart: false)
        history.removeEntries(olderThan: 30)
        #expect(history.entries.filter { $0.equation.source == "old" }.count == 1)
    }

    /// Reads this Mac's own LaTeXiT history, so it only runs where LaTeXiT has been used.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: LaTeXiTImporter.defaultHistoryURL.path)))
    func importsLaTeXiTHistory() throws {
        let url = LaTeXiTImporter.defaultHistoryURL
        let store = try LaTeXiTImporter.read(url)
        #expect(!store.history.isEmpty)
        let first = try #require(store.history.first)
        #expect(!first.source.isEmpty && !first.pdfData.isEmpty)
        #expect(first.preamble.contains("\\documentclass"))
    }
}

@Suite("Palettes")
struct PaletteTests {
    @Test func loadsLaTeXiTPalettes() throws {
        let folder = appResources.appendingPathComponent("Palettes")
        let palettes = Palette.loadAll(from: [folder])
        #expect(palettes.count == 12)
        let greek = try #require(palettes.first { $0.name == "greek" })
        #expect(greek.localizedName == "Greek")
        #expect(greek.items.first?.latexCode == "\\alpha")
        #expect(greek.items.allSatisfy { $0.imageURL != nil })
        let matrices = try #require(palettes.first { $0.name == "matrices" })
        #expect(matrices.items.first?.requires == "amsmath")
    }

    @Test func insertion() {
        let frac = PaletteItem(palette: "p", name: "frac", numberOfArguments: 2)
        #expect(frac.latexCode == "\\frac{…}{…}")
        let wrapped = frac.insertion(wrapping: "a")
        #expect(wrapped.text == "\\frac{a}{…}")
        #expect(wrapped.selection == NSRange(location: 9, length: 1))
        let cancelto = PaletteItem(palette: "p", name: "cancelto", latexCode: "\\cancelto{a}", numberOfArguments: 2)
        #expect(cancelto.latexCode == "\\cancelto{a}{…}")
        let matrix = PaletteItem(palette: "p", name: "pmatrix", latexCode: "\\begin{pmatrix}1 & 2\\\\ 3 & 4 \\end{pmatrix}", isEnvironment: true)
        #expect(matrix.insertion(wrapping: "a&b").text == "\\begin{pmatrix}a&b\\end{pmatrix}")
        #expect(PaletteItem(palette: "p", name: "alpha").insertion(wrapping: "").text == "\\alpha")
    }

    @Test func keywords() throws {
        let url = appResources.appendingPathComponent("latex-keywords.plist")
        let keywords = LaTeXKeywords.load(from: url)
        #expect(keywords.count > 1000)
        let frac = LaTeXKeywords.completions(for: "\\fra", in: keywords)
        #expect(frac.contains { $0.word == "\\frac" && $0.completion == "\\frac{}{}" })
        #expect(LaTeXKeywords.completions(for: "pmat", in: keywords).first?.kind == .environment)
    }
}

@Suite("LaTeXiT exchange formats")
struct InterchangeTests {
    func eq(_ source: String, _ mode: LaTeXMode = .display) -> Equation {
        Equation(preamble: "\\documentclass{article}", source: source, mode: mode, pointSize: 24,
                 color: RGBAColor(red: 0.5, green: 0, blue: 0), title: "T", pdfData: Data("%PDF-fake".utf8))
    }

    @Test func libraryPlistRoundTrip() throws {
        let items = [LibraryEntry.folder("Physics", children: [.equation(eq("E=mc^2"), name: "Einstein", comment: "famous")]),
                     LibraryEntry.equation(eq("a&=b", .align), name: "Aligned")]
        let data = try Interchange.libraryPlist(items)
        let root = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect((root["library"] as? [String: Any])?["content"] is [[String: Any]])
        let read = try #require(Interchange.libraryEntries(fromPlist: data))
        #expect(read.count == 2)
        #expect(read[0].name == "Physics" && read[0].children?.first?.name == "Einstein")
        #expect(read[0].children?.first?.comment == "famous")
        #expect(read[0].children?.first?.equation?.source == "E=mc^2")
        #expect(read[1].equation?.mode == .align)
        #expect(abs((read[1].equation?.color.red ?? 0) - 0.5) < 0.01)
    }

    @Test func historyPlistRoundTrip() throws {
        let data = try Interchange.historyPlist([eq("x"), eq("y", .inline)])
        let read = try #require(Interchange.historyEquations(fromPlist: data))
        #expect(read.map(\.source) == ["x", "y"])
        #expect(read[1].mode == .inline && read[1].pointSize == 24)
    }

    @Test func librarySourceMatchesLaTeXiT() {
        let items = [LibraryEntry.folder("Physics", children: [.equation(eq("E=mc^2"), name: "Einstein", comment: "famous")])]
        let tex = Interchange.librarySource(items, options: .init(commentedPreambles: true, userComments: true))
        #expect(tex.contains("\\subsection*{Physics/Einstein}"))
        #expect(tex.contains("\\label{Physics/Einstein}"))
        #expect(tex.contains("%preamble\n%\\documentclass{article}"))
        #expect(tex.contains("famous"))
        let flat = Interchange.librarySource(items, options: .init(ignoreTitleHierarchy: true))
        #expect(flat.contains("\\subsection*{Einstein}") && !flat.contains("%preamble"))
        #expect(flat.contains("\\begin{equation*}\nE=mc^2\n\\end{equation*}"))
    }

    @Test func equationsInADocument() {
        let document = """
        \\documentclass{article}
        \\usepackage{amsmath}
        \\begin{document}
        Inline $a+b$ and display \\[ \\int f \\] and $$x^2$$.
        % $commented$ out
        \\begin{align*} a &= b \\end{align*}
        \\begin{eqnarray} c &=& d \\end{eqnarray}
        Costs \\$5.
        \\end{document}
        """
        let found = Interchange.equations(inDocument: document)
        #expect(found.preamble?.contains("amsmath") == true)
        #expect(found.equations.map(\.source) == ["a+b", "\\int f", "x^2", "a &= b", "\\begin{eqnarray*}\nc &=& d\n\\end{eqnarray*}"])
        #expect(found.equations.map(\.mode) == [.inline, .display, .display, .align, .text])
    }
}

@Suite("File names")
struct FileNameTests {
    @Test func exportNames() {
        var equation = Equation(preamble: "", source: "x", mode: .inline, pointSize: 12)
        #expect(equation.exportFileName() == "equation")
        equation.title = "a/b: ratio\nnew"
        #expect(equation.exportFileName() == "a-b- ratio-new")
        #expect(equation.exportFileName(preferring: "Eq. 2.1") == "Eq. 2.1")
        #expect(equation.exportFileName(preferring: "  ") == "a-b- ratio-new")
        #expect(equation.exportFileName(preferring: ".hidden") == "hidden")
    }

    @Test func repeatedNamesAreNumbered() {
        #expect(Equation.distinctFileNames(["equation", "Euler", "equation", "Equation", "equation 2"])
                == ["equation", "Euler", "equation 2", "Equation 3", "equation 2 2"])
    }

    @Test func dragCoverSkipsItemsInsideChosenFolders() {
        let a = LibraryEntry.equation(Equation(preamble: "", source: "a", mode: .inline, pointSize: 12), name: "a")
        let b = LibraryEntry.equation(Equation(preamble: "", source: "b", mode: .inline, pointSize: 12), name: "b")
        let folder = LibraryEntry.folder("F", children: [a])
        #expect(LibraryDocument.cover([b.id, a.id, folder.id], in: [folder, b]).map(\.id) == [folder.id, b.id])
        #expect(LibraryDocument.cover([a.id], in: [folder, b]).map(\.id) == [a.id])
    }
}

@Suite("Updates")
struct UpdateTests {
    func release(_ tag: String, page: String = "https://github.com/GreyNinja92/TeXsurd/releases/tag/x") -> ReleaseInfo? {
        ReleaseInfo(json: Data(#"{"tag_name": "\#(tag)", "html_url": "\#(page)", "draft": false}"#.utf8), repository: "GreyNinja92/TeXsurd")
    }

    @Test func versionsCompareByNumber() throws {
        let release = try #require(release("v0.10.0"))
        #expect(release.version == "0.10.0")
        #expect(release.isNewer(than: "0.9.3"))
        #expect(release.isNewer(than: "0.9"))
        #expect(!release.isNewer(than: "0.10"))
        #expect(!release.isNewer(than: "0.10.0"))
        #expect(!release.isNewer(than: "1.0"))
    }

    @Test func otherAnswersAreRefused() {
        #expect(release("nightly") == nil)
        #expect(release("v1.0", page: "https://example.com/releases/tag/v1.0") == nil)
        #expect(release("v1.0", page: "https://github.com/GreyNinja92/TeXsurd-other/releases/tag/v1.0") == nil)
        #expect(ReleaseInfo(json: Data(#"{"message": "Not Found"}"#.utf8), repository: "GreyNinja92/TeXsurd") == nil)
    }
}
