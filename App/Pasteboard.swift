import AppKit
import TeXsurdCore
import UniformTypeIdentifiers

extension UTType {
    /// Equations moved between this app's windows (history, library, editors).
    static let equations = UTType(exportedAs: "dev.texsurd.equations")
    static let latexPalette = UTType(exportedAs: "fr.chachatelier.pierre.latexpalette", conformingTo: .package)
    static let eps = UTType("com.adobe.encapsulated-postscript") ?? .data
    static let tex = UTType(filenameExtension: "tex", conformingTo: .plainText) ?? .plainText
}

extension NSPasteboard.PasteboardType {
    static let equations = NSPasteboard.PasteboardType(UTType.equations.identifier)
}

/// Writing equations to the clipboard and to drags, in the chosen export format.
@MainActor
enum Pasteboard {
    static func exporter() -> Exporter {
        let preferences = Preferences.shared
        return Exporter(options: preferences.exportOptions, configuration: preferences.configuration,
                        mathMLScript: Bundle.main.url(forResource: "LaTeXMathML", withExtension: "pl"))
    }

    static func encodedEquations(_ equations: [Equation]) -> Data? {
        try? PropertyListEncoder().encode(equations)
    }

    static func equations(from pasteboard: NSPasteboard) -> [Equation] {
        // One pasteboard item per equation, or several equations in one item.
        let own = (pasteboard.pasteboardItems ?? []).compactMap { $0.data(forType: .equations) }
            .flatMap { (try? PropertyListDecoder().decode([Equation].self, from: $0)) ?? [] }
        if !own.isEmpty { return own }
        var result: [Equation] = []
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        for url in urls {
            guard let data = try? Data(contentsOf: url), let metadata = MetadataCodec.read(data, type: UTType(filenameExtension: url.pathExtension)) else { continue }
            result.append(metadata.equation(pdfData: url.pathExtension.lowercased() == "pdf" ? data : Data()))
        }
        if result.isEmpty, let pdf = pasteboard.data(forType: .pdf), let metadata = MetadataCodec.readPDF(pdf) {
            result.append(metadata.equation(pdfData: pdf))
        }
        // Rich text holding equations (as pasted from Pages, Keynote or TextEdit).
        if result.isEmpty {
            for type: NSPasteboard.PasteboardType in [.rtfd, NSPasteboard.PasteboardType("com.apple.flat-rtfd")] {
                guard let data = pasteboard.data(forType: type), let text = NSAttributedString(rtfd: data, documentAttributes: nil) else { continue }
                text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, _ in
                    guard let file = (value as? NSTextAttachment)?.fileWrapper?.regularFileContents,
                          let metadata = MetadataCodec.read(file) else { return }
                    result.append(metadata.equation(pdfData: file.starts(with: Data("%PDF".utf8)) ? file : Data()))
                }
                if !result.isEmpty { break }
            }
        }
        // Images, SVG and MathML exported with their LaTeX.
        if result.isEmpty {
            for type: NSPasteboard.PasteboardType in [.png, .tiff, NSPasteboard.PasteboardType("public.jpeg")] {
                if let data = pasteboard.data(forType: type), let metadata = MetadataCodec.readImage(data) { result.append(metadata.equation()); break }
            }
        }
        if result.isEmpty, let markup = pasteboard.string(forType: .html) ?? pasteboard.string(forType: .string),
           markup.contains("latexit:"), let metadata = MetadataCodec.readMarkup(markup) {
            result.append(metadata.equation())
        }
        return result
    }

    /// Text for equations dragged as text: the current encapsulation (`@` title, `#` source).
    static func text(for equations: [Equation]) -> String {
        let encapsulation = Preferences.shared.encapsulation ?? Encapsulation(template: "#")
        return equations.map { encapsulation.apply(title: $0.title, source: $0.source) }.joined(separator: "\n")
    }

    /// Puts equations on a pasteboard in one format, plus PDF and the internal type.
    static func write(_ equations: [Equation], format: ExportFormat, to pasteboard: NSPasteboard, includeText: Bool = false) async throws {
        let exporter = exporter()
        var items: [NSPasteboardItem] = []
        if format == .text || format == .rtfd {
            let item = NSPasteboardItem()
            if format == .text {
                var texts: [String] = []
                for equation in equations { texts.append(String(decoding: try await exporter.data(for: equation, format: .text), as: UTF8.self)) }
                item.setString(texts.joined(separator: "\n\n"), forType: .string)
            } else {
                let attributed = NSMutableAttributedString()
                for (index, equation) in equations.enumerated() {
                    if index > 0 { attributed.append(NSAttributedString(string: " ")) }
                    attributed.append(Exporter.attributedString(pdf: equation.pdfData, baseline: equation.baseline, fileName: "equation-\(index + 1).pdf"))
                }
                if let data = attributed.rtfd(from: NSRange(location: 0, length: attributed.length), documentAttributes: [:]) {
                    item.setData(data, forType: .rtfd)
                }
                if let pdf = equations.first?.pdfData { item.setData(pdf, forType: .pdf) }
            }
            items.append(item)
        } else {
            for equation in equations {
                let item = NSPasteboardItem()
                let data = try await exporter.data(for: equation, format: format)
                switch format {
                case .mathML:
                    item.setString(String(decoding: data, as: UTF8.self), forType: .html)
                    item.setString(String(decoding: data, as: UTF8.self), forType: .string)
                case .svg:
                    item.setData(data, forType: NSPasteboard.PasteboardType(UTType.svg.identifier))
                    item.setString(String(decoding: data, as: UTF8.self), forType: .string)
                default:
                    item.setData(data, forType: NSPasteboard.PasteboardType(format.utType))
                }
                if format != .pdf, format != .pdfOutlinedFonts { item.setData(equation.pdfData, forType: .pdf) }
                if includeText { item.setString(text(for: [equation]), forType: .string) }
                items.append(item)
            }
        }
        if let data = encodedEquations(equations), let first = items.first { first.setData(data, forType: .equations) }
        pasteboard.clearContents()
        pasteboard.writeObjects(items)
    }

    /// A drag item that turns into a file named after the equation when dropped in the Finder.
    ///
    /// The order matters: the Finder makes the file from the first type registered, taking both its
    /// contents and its extension from it. So the export format comes first and the internal type
    /// last, and the suggested name has no extension (macOS adds the format's own).
    static func itemProvider(for equations: [Equation], format: ExportFormat, includeText: Bool, name givenName: String? = nil) -> NSItemProvider {
        let provider = NSItemProvider()
        guard let first = equations.first else { return provider }
        let name = first.exportFileName(preferring: givenName)
        provider.suggestedName = name
        let exporter = exporter()
        let type = format == .text ? UTType.tex : UTType(format.utType) ?? .pdf
        provider.registerFileRepresentation(forTypeIdentifier: type.identifier, fileOptions: [], visibility: .all) { completion in
            Task {
                do {
                    let data = try await exporter.data(for: first, format: format)
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                    let file = url.appendingPathComponent("\(name).\(format.fileExtension)")
                    if format == .rtfd, let wrapper = FileWrapper(serializedRepresentation: data) {
                        try wrapper.write(to: file, options: .atomic, originalContentsURL: nil)
                    } else {
                        try data.write(to: file)
                    }
                    completion(file, false, nil)
                } catch {
                    completion(nil, false, error)
                }
            }
            return nil
        }
        if format != .pdf {
            provider.registerDataRepresentation(forTypeIdentifier: UTType.pdf.identifier, visibility: .all) { completion in
                completion(first.pdfData, nil); return nil
            }
        }
        if includeText {
            let string = text(for: equations)
            provider.registerDataRepresentation(forTypeIdentifier: UTType.utf8PlainText.identifier, visibility: .all) { completion in
                completion(Data(string.utf8), nil); return nil
            }
        }
        if let data = encodedEquations(equations) {
            provider.registerDataRepresentation(forTypeIdentifier: UTType.equations.identifier, visibility: .ownProcess) { completion in
                completion(data, nil); return nil
            }
        }
        return provider
    }
}
