import Foundation
import AppKit
import PDFKit
import CryptoKit
import ImageIO
import UniformTypeIdentifiers
import zlib

/// The LaTeX and settings carried inside an exported equation.
public struct EquationMetadata: Hashable, Sendable {
    public var preamble: String
    public var source: String
    public var mode: LaTeXMode
    public var pointSize: Double
    public var color: RGBAColor
    public var backgroundColor: RGBAColor?
    public var title: String
    public var baseline: Double

    public init(preamble: String, source: String, mode: LaTeXMode, pointSize: Double, color: RGBAColor = .black,
                backgroundColor: RGBAColor? = nil, title: String = "", baseline: Double = 0) {
        self.preamble = preamble; self.source = source; self.mode = mode; self.pointSize = pointSize
        self.color = color; self.backgroundColor = backgroundColor; self.title = title; self.baseline = baseline
    }

    public init(_ equation: Equation) {
        self.init(preamble: equation.preamble, source: equation.source, mode: equation.mode, pointSize: equation.pointSize,
                  color: equation.color, backgroundColor: equation.backgroundColor, title: equation.title, baseline: equation.baseline)
    }

    public func equation(pdfData: Data = Data()) -> Equation {
        Equation(preamble: preamble, source: source, mode: mode, pointSize: pointSize, color: color,
                 backgroundColor: backgroundColor, title: title, baseline: baseline, pdfData: pdfData)
    }

    /// Old LaTeXiT files store eqnarray mode; it is opened as text with the environment written out.
    func normalized() -> EquationMetadata {
        guard mode == .eqnarray else { return self }
        var copy = self
        copy.mode = .text
        copy.source = "\\begin{eqnarray*}\n" + source + "\n\\end{eqnarray*}"
        return copy
    }
}

/// Reads and writes equation metadata in LaTeXiT's formats, so equations made here can be
/// edited in LaTeXiT and the other way round.
///
/// A PDF carries three copies: a hidden text annotation holding a keyed archive (LaTeXiT 2),
/// an extra PDF object with `/Preamble (ESannop…)` strings (LaTeXiT 1 and Latex Equation Editor),
/// and optionally invisible text `<latexit sha1_base64="…">…</latexit>`, which survives when another
/// app copies the drawing but drops annotations. Images, SVG and HTML carry a compressed keyed
/// archive in an EXIF comment or an XML comment.
public enum MetadataCodec {
    public static let annotationUserName = "fr.chachatelier.pierre.LaTeXiT"

    // MARK: Writing PDFs

    /// The invisible-text payload: a compressed binary property list.
    public static func invisiblePayload(_ metadata: EquationMetadata, version: String) -> String {
        let dictionary: [String: Any] = [
            "version": version,
            "preamble": metadata.preamble,
            "source": metadata.source,
            "type": String(metadata.mode.rawValue),
            "color": metadata.color.rgbaString,
            "bkColor": (metadata.backgroundColor ?? .white).rgbaString,
            "title": metadata.title,
            "magnification": metadata.pointSize,
            "baseline": metadata.baseline,
        ]
        guard let plist = try? PropertyListSerialization.data(fromPropertyList: dictionary, format: .binary, options: 0),
              let compressed = zipCompress(plist) else { return "" }
        let base64 = compressed.base64EncodedString()
        return "<latexit sha1_base64=\"\(sha1Base64(Data(base64.utf8)))\">\(base64)</latexit>"
    }

    /// Draws the invisible-text payload into a PDF page being made.
    public static func drawInvisibleText(_ text: String, in context: CGContext, box: CGRect) {
        guard !text.isEmpty else { return }
        let font = CTFontCreateWithName("Courier" as CFString, 1, nil)
        let attributed = NSAttributedString(string: text, attributes: [.font: font])
        let line = CTLineCreateWithAttributedString(attributed)
        context.saveGState()
        context.setTextDrawingMode(.invisible)
        context.textMatrix = CGAffineTransform(scaleX: 1e-3, y: 1e-3)
        context.textPosition = CGPoint(x: box.minX, y: box.minY)
        CTLineDraw(line, context)
        context.restoreGState()
    }

    /// Draws the payload as the control points of an invisible, microscopic path: two bytes per
    /// point, which survives when text is turned into outlines (LaTeXiT's "fully graphic" metadata).
    public static func drawInvisibleCurves(_ text: String, in context: CGContext, box: CGRect) {
        let bytes = Array(text.utf8)
        guard !bytes.isEmpty else { return }
        let path = CGMutablePath()
        path.move(to: .zero)
        var index = 0
        while index < bytes.count {
            var values = [CGFloat](repeating: 0, count: 6)
            for k in 0..<6 where index < bytes.count { values[k] = CGFloat(bytes[index]); index += 1 }
            path.addCurve(to: CGPoint(x: values[4], y: values[5]), control1: CGPoint(x: values[0], y: values[1]),
                          control2: CGPoint(x: values[2], y: values[3]))
        }
        path.closeSubpath()
        context.saveGState()
        context.translateBy(x: box.midX, y: box.midY)
        context.scaleBy(x: 1e-6, y: 1e-6)
        context.addPath(path)
        context.setStrokeColor(CGColor(gray: 0, alpha: 0))
        context.strokePath()
        context.restoreGState()
    }

    /// Adds the annotation, the document creator and the LaTeXiT 1 object to a PDF.
    public static func annotate(_ pdf: Data, with metadata: EquationMetadata, creator: String) -> Data {
        var result = pdf
        if let document = PDFDocument(data: pdf), let page = document.page(at: 0) {
            let annotation = PDFAnnotation(bounds: .zero, forType: .text, withProperties: nil)
            annotation.shouldDisplay = false
            annotation.shouldPrint = false
            annotation.userName = annotationUserName
            let dictionary: NSDictionary = [
                "preamble": metadata.preamble,
                "source": metadata.source,
                "color": colorData(metadata.color),
                "mode": NSNumber(value: metadata.mode.rawValue),
                "magnification": NSNumber(value: metadata.pointSize),
                "baseline": NSNumber(value: metadata.baseline),
                "backgroundColor": colorData(metadata.backgroundColor ?? .white),
                "title": metadata.title,
            ]
            if let archived = try? NSKeyedArchiver.archivedData(withRootObject: dictionary, requiringSecureCoding: true) {
                annotation.contents = archived.base64EncodedString()
                page.addAnnotation(annotation)
            }
            document.documentAttributes = [PDFDocumentAttribute.creatorAttribute: creator]
            if let data = document.dataRepresentation() { result = data }
        }
        return appendingLegacyObject(to: result, metadata: metadata)
    }

    /// Appends LaTeXiT's `/Preamble (ESannop…)` object as a proper incremental update.
    static func appendingLegacyObject(to pdf: Data, metadata: EquationMetadata) -> Data {
        let tail = String(decoding: pdf.suffix(4096), as: UTF8.self)
        guard let startxrefRange = tail.range(of: "startxref", options: .backwards),
              let previous = Int(tail[startxrefRange.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                                    .prefix(while: \.isNumber)),
              let size = lastMatch(#"/Size\s+(\d+)"#, in: tail).flatMap(Int.init),
              let root = lastMatch(#"/Root\s+(\d+\s+\d+\s+R)"#, in: tail) else { return pdf }
        let info = lastMatch(#"/Info\s+(\d+\s+\d+\s+R)"#, in: tail)

        func raw(_ string: String) -> String {
            string.replacingOccurrences(of: "\\", with: "ESslash").replacingOccurrences(of: "{", with: "ESleftbrack")
                .replacingOccurrences(of: "}", with: "ESrightbrack").replacingOccurrences(of: "$", with: "ESdollar")
                .replacingOccurrences(of: "(", with: "\\(").replacingOccurrences(of: ")", with: "\\)")
        }
        func escaped(_ string: String) -> String {
            string.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        }
        let body = """
        << /Encoding /MacRomanEncoding
        /Preamble (ESannop\(raw(metadata.preamble))ESannopend)
        /EscapedPreamble (ESannoep\(escaped(metadata.preamble))ESannoepend)
        /Subject (ESannot\(raw(metadata.source))ESannotend)
        /EscapedSubject (ESannoes\(escaped(metadata.source))ESannoesend)
        /Type (EEtype\(metadata.mode.rawValue)EEtypeend)
        /Color (EEcol\(metadata.color.rgbaString)EEcolend)
        /BKColor (EEbkc\((metadata.backgroundColor ?? .white).rgbaString)EEbkcend)
        /Title (EEtitle\(raw(metadata.title))EEtitleend)
        /Magnification (EEmag\(String(format: "%f", metadata.pointSize))EEmagend)
        /Baseline (EEbas\(String(format: "%f", metadata.baseline))EEbasend)
        >>
        """
        var output = pdf
        if output.last != 0x0A { output.append(0x0A) }
        let objectOffset = output.count
        let objectData = "\(size) 0 obj\n\(body)\nendobj\n".data(using: .macOSRoman, allowLossyConversion: true) ?? Data()
        output.append(objectData)
        let xrefOffset = output.count
        var trailer = "/Size \(size + 1) /Root \(root) /Prev \(previous)"
        if let info { trailer += " /Info \(info)" }
        output.append(Data("xref\n\(size) 1\n\(String(format: "%010d", objectOffset)) 00000 n \ntrailer\n<< \(trailer) >>\nstartxref\n\(xrefOffset)\n%%EOF\n".utf8))
        return output
    }

    static func lastMatch(_ pattern: String, in string: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let matches = regex.matches(in: string, range: NSRange(string.startIndex..., in: string))
        guard let match = matches.last, let range = Range(match.range(at: 1), in: string) else { return nil }
        return String(string[range])
    }

    // MARK: Writing other formats

    /// The compressed keyed archive LaTeXiT puts in image EXIF comments and SVG/HTML comments.
    public static func archivePayload(_ metadata: EquationMetadata) -> String? {
        let dictionary: NSDictionary = [
            "preamble": NSAttributedString(string: metadata.preamble),
            "sourceText": NSAttributedString(string: metadata.source),
            "color": nsColor(metadata.color),
            "mode": NSNumber(value: metadata.mode.rawValue),
            "magnification": NSNumber(value: metadata.pointSize),
            "baseline": NSNumber(value: metadata.baseline),
            "backgroundColor": nsColor(metadata.backgroundColor ?? .white),
            "title": metadata.title,
            "date": Date() as NSDate,
        ]
        guard let archived = try? NSKeyedArchiver.archivedData(withRootObject: dictionary, requiringSecureCoding: true),
              let compressed = zipCompress(archived, level: Z_BEST_COMPRESSION) else { return nil }
        return compressed.base64EncodedString()
    }

    /// Re-encodes an image with the payload as its EXIF user comment.
    public static func annotateImage(_ data: Data, metadata: EquationMetadata) -> Data {
        guard let payload = archivePayload(metadata),
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source) else { return data }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type, 1, nil) else { return data }
        var properties = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        var exif = (properties[kCGImagePropertyExifDictionary] as? [CFString: Any]) ?? [:]
        exif[kCGImagePropertyExifUserComment] = payload
        properties[kCGImagePropertyExifDictionary] = exif
        CGImageDestinationAddImageFromSource(destination, source, 0, properties as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : data
    }

    /// Inserts `<!--latexit:…-->` after the opening `<svg>` (or `<math>`) tag.
    public static func annotateMarkup(_ text: String, tag: String, metadata: EquationMetadata) -> String {
        guard let payload = archivePayload(metadata),
              let regex = try? NSRegularExpression(pattern: "<\(tag)(\\b[^>]*)>", options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range, in: text) else { return text }
        var result = text
        result.insert(contentsOf: "<!--latexit:\(payload)-->", at: range.upperBound)
        return result
    }

    // MARK: Reading

    /// Metadata from any file LaTeXiT or this app exports.
    public static func read(_ data: Data, type: UTType? = nil) -> EquationMetadata? {
        let type = type ?? sniff(data)
        if type?.conforms(to: .pdf) == true { return readPDF(data) }
        if let type, type.conforms(to: .svg) || type.conforms(to: .html) || type.conforms(to: .xml) || type.conforms(to: .plainText) {
            return readMarkup(String(decoding: data, as: UTF8.self))
        }
        if let type, type.conforms(to: .image) { return readImage(data) }
        return readPDF(data) ?? readImage(data) ?? readMarkup(String(decoding: data, as: UTF8.self))
    }

    static func sniff(_ data: Data) -> UTType? {
        if data.starts(with: Data("%PDF".utf8)) { return .pdf }
        if let source = CGImageSourceCreateWithData(data as CFData, nil), let type = CGImageSourceGetType(source) {
            return UTType(type as String)
        }
        return nil
    }

    public static func readPDF(_ data: Data) -> EquationMetadata? {
        if let document = PDFDocument(data: data), let page = document.page(at: 0) {
            for annotation in page.annotations where annotation.userName == annotationUserName {
                if let contents = annotation.contents, let archived = Data(base64Encoded: contents, options: .ignoreUnknownCharacters),
                   let dictionary = unarchive(archived), let metadata = fromAnnotation(dictionary) {
                    return metadata.normalized()
                }
            }
        }
        if let metadata = readLegacyStrings(data) { return metadata.normalized() }
        if let metadata = readInvisibleText(data) { return metadata.normalized() }
        return nil
    }

    static func fromAnnotation(_ dictionary: [String: Any]) -> EquationMetadata? {
        guard dictionary["source"] != nil || dictionary["preamble"] != nil else { return nil }
        let mode = (dictionary["mode"] as? NSNumber)?.intValue ?? (dictionary["mode"] as? String).flatMap(Int.init) ?? LaTeXMode.display.rawValue
        return EquationMetadata(
            preamble: dictionary["preamble"] as? String ?? "",
            source: dictionary["source"] as? String ?? "",
            mode: LaTeXMode(rawValue: mode) ?? .display,
            pointSize: (dictionary["magnification"] as? NSNumber)?.doubleValue ?? 36,
            color: (dictionary["color"] as? Data).flatMap(color(fromArchive:)) ?? .black,
            backgroundColor: (dictionary["backgroundColor"] as? Data).flatMap(color(fromArchive:)).flatMap { $0.isWhite ? nil : $0 },
            title: dictionary["title"] as? String ?? "",
            baseline: (dictionary["baseline"] as? NSNumber)?.doubleValue ?? 0)
    }

    static func readLegacyStrings(_ data: Data) -> EquationMetadata? {
        let text = String(data: data, encoding: .macOSRoman) ?? String(decoding: data, as: UTF8.self)
        func between(_ start: String, _ end: String) -> String? {
            guard let a = text.range(of: start, options: .backwards),
                  let b = text.range(of: end, range: a.upperBound..<text.endIndex) else { return nil }
            return String(text[a.upperBound..<b.lowerBound])
        }
        func unraw(_ string: String) -> String {
            string.replacingOccurrences(of: "\\(", with: "(").replacingOccurrences(of: "\\)", with: ")")
                .replacingOccurrences(of: "ESslash", with: "\\").replacingOccurrences(of: "ESleftbrack", with: "{")
                .replacingOccurrences(of: "ESrightbrack", with: "}").replacingOccurrences(of: "ESdollar", with: "$")
        }
        let escapedPreamble = between("/EscapedPreamble (ESannoep", "ESannoepend").flatMap { $0.removingPercentEncoding }
        let escapedSource = between("/EscapedSubject (ESannoes", "ESannoesend").flatMap { $0.removingPercentEncoding }
        let preamble = escapedPreamble ?? between("/Preamble (ESannop", "ESannopend").map(unraw)
        let source = escapedSource ?? between("/Subject (ESannot", "ESannotend").map(unraw)
        guard preamble != nil || source != nil else { return nil }
        let mode = between("/Type (EEtype", "EEtypeend").flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        let background = between("/BKColor (EEbkc", "EEbkcend").flatMap(RGBAColor.init(rgbaString:))
        return EquationMetadata(
            preamble: preamble ?? "",
            source: source ?? "",
            mode: mode.flatMap(LaTeXMode.init(rawValue:)) ?? .display,
            pointSize: between("/Magnification (EEmag", "EEmagend").flatMap { Double($0.trimmingCharacters(in: .whitespaces)) } ?? 36,
            color: between("/Color (EEcol", "EEcolend").flatMap(RGBAColor.init(rgbaString:)) ?? .black,
            backgroundColor: background.flatMap { $0.isWhite ? nil : $0 },
            title: between("/Title (EEtitle", "EEtitleend").map(unraw) ?? "",
            baseline: between("/Baseline (EEbas", "EEbasend").flatMap { Double($0.trimmingCharacters(in: .whitespaces)) } ?? 0)
    }

    /// Finds `<latexit sha1_base64="…">…</latexit>` drawn as invisible text.
    static func readInvisibleText(_ data: Data) -> EquationMetadata? {
        var candidates: [String] = []
        if let document = PDFDocument(data: data), let string = document.page(at: 0)?.string { candidates.append(string) }
        let (streamText, curveText) = contentStreamText(data)
        candidates.append(streamText)
        candidates.append(curveText)
        for text in candidates {
            let compact = text.filter { !$0.isWhitespace || $0 == " " }
            guard let start = compact.range(of: "<latexit sha1_base64=\""),
                  let end = compact.range(of: "</latexit>", range: start.upperBound..<compact.endIndex) else { continue }
            let inner = compact[start.upperBound..<end.lowerBound]
            guard let quote = inner.firstIndex(of: "\""), let close = inner[quote...].firstIndex(of: ">") else { continue }
            let sha = String(inner[..<quote])
            let base64 = String(inner[inner.index(after: close)...])
            guard sha1Base64(Data(base64.utf8)) == sha, let compressed = Data(base64Encoded: base64),
                  let plist = zipUncompress(compressed),
                  let dictionary = try? PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any] else { continue }
            let mode = (dictionary["type"] as? String).flatMap(Int.init) ?? (dictionary["type"] as? NSNumber)?.intValue ?? 0
            let background = (dictionary["bkColor"] as? String).flatMap(RGBAColor.init(rgbaString:))
            return EquationMetadata(
                preamble: dictionary["preamble"] as? String ?? "",
                source: dictionary["source"] as? String ?? "",
                mode: LaTeXMode(rawValue: mode) ?? .display,
                pointSize: (dictionary["magnification"] as? NSNumber)?.doubleValue ?? 36,
                color: (dictionary["color"] as? String).flatMap(RGBAColor.init(rgbaString:)) ?? .black,
                backgroundColor: background.flatMap { $0.isWhite ? nil : $0 },
                title: dictionary["title"] as? String ?? "",
                baseline: (dictionary["baseline"] as? NSNumber)?.doubleValue ?? 0)
        }
        return nil
    }

    /// The strings shown by `Tj`/`TJ` operators on the first page, and the bytes held in path
    /// points (see `drawInvisibleCurves`), as LaTeXiT scans them.
    static func contentStreamText(_ data: Data) -> (String, String) {
        guard let page = PDFTools.firstPage(of: data) else { return ("", "") }
        final class Collector {
            var text = ""
            var curves = ""
            var points: [CGPoint] = []
            func add(_ point: CGPoint) { points.append(point) }
            func flush() {
                var bytes: [UInt8] = []
                for point in points {
                    let x = point.x.rounded(), y = point.y.rounded()
                    guard abs(point.x - x) < 1e-6, abs(point.y - y) < 1e-6, (0...255).contains(x), (0...255).contains(y) else { continue }
                    bytes.append(UInt8(x)); bytes.append(UInt8(y))
                }
                let string = String(decoding: bytes.filter { $0 != 0 }, as: UTF8.self)
                if string.contains("<latexit") { curves += string }
                points.removeAll()
            }
        }
        let collector = Collector()
        let table = CGPDFOperatorTableCreate()!
        CGPDFOperatorTableSetCallback(table, "Tj") { scanner, info in
            var string: CGPDFStringRef?
            guard let info, CGPDFScannerPopString(scanner, &string), let string,
                  let bytes = CGPDFStringGetBytePtr(string) else { return }
            let collector = Unmanaged<Collector>.fromOpaque(info).takeUnretainedValue()
            collector.text += String(decoding: UnsafeBufferPointer(start: bytes, count: CGPDFStringGetLength(string)), as: UTF8.self)
        }
        CGPDFOperatorTableSetCallback(table, "TJ") { scanner, info in
            var array: CGPDFArrayRef?
            guard let info, CGPDFScannerPopArray(scanner, &array), let array else { return }
            let collector = Unmanaged<Collector>.fromOpaque(info).takeUnretainedValue()
            for index in 0..<CGPDFArrayGetCount(array) {
                var string: CGPDFStringRef?
                if CGPDFArrayGetString(array, index, &string), let string, let bytes = CGPDFStringGetBytePtr(string) {
                    collector.text += String(decoding: UnsafeBufferPointer(start: bytes, count: CGPDFStringGetLength(string)), as: UTF8.self)
                }
            }
        }
        CGPDFOperatorTableSetCallback(table, "c") { scanner, info in
            guard let info else { return }
            let collector = Unmanaged<Collector>.fromOpaque(info).takeUnretainedValue()
            var numbers: [CGFloat] = []
            for _ in 0..<6 { var v: CGPDFReal = 0; guard CGPDFScannerPopNumber(scanner, &v) else { return }; numbers.insert(v, at: 0) }
            for i in stride(from: 0, to: 6, by: 2) { collector.add(CGPoint(x: numbers[i], y: numbers[i + 1])) }
        }
        for op in ["m", "l"] {
            CGPDFOperatorTableSetCallback(table, op) { scanner, info in
                guard let info else { return }
                let collector = Unmanaged<Collector>.fromOpaque(info).takeUnretainedValue()
                var y: CGPDFReal = 0, x: CGPDFReal = 0
                guard CGPDFScannerPopNumber(scanner, &y), CGPDFScannerPopNumber(scanner, &x) else { return }
                collector.add(CGPoint(x: x, y: y))
            }
        }
        for op in ["v", "y"] {
            CGPDFOperatorTableSetCallback(table, op) { scanner, info in
                guard let info else { return }
                let collector = Unmanaged<Collector>.fromOpaque(info).takeUnretainedValue()
                var numbers: [CGFloat] = []
                for _ in 0..<4 { var v: CGPDFReal = 0; guard CGPDFScannerPopNumber(scanner, &v) else { return }; numbers.insert(v, at: 0) }
                collector.add(CGPoint(x: numbers[0], y: numbers[1])); collector.add(CGPoint(x: numbers[2], y: numbers[3]))
            }
        }
        for op in ["h", "S", "s", "n", "f", "B"] {
            CGPDFOperatorTableSetCallback(table, op) { _, info in
                guard let info else { return }
                Unmanaged<Collector>.fromOpaque(info).takeUnretainedValue().flush()
            }
        }
        let stream = CGPDFContentStreamCreateWithPage(page)
        let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(collector).toOpaque())
        CGPDFScannerScan(scanner)
        CGPDFScannerRelease(scanner)
        CGPDFContentStreamRelease(stream)
        CGPDFOperatorTableRelease(table)
        collector.flush()
        return (collector.text, collector.curves)
    }

    public static func readImage(_ data: Data) -> EquationMetadata? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let comment = exif[kCGImagePropertyExifUserComment] as? String else { return nil }
        return fromPayload(comment)
    }

    public static func readMarkup(_ text: String) -> EquationMetadata? {
        guard let start = text.range(of: "<!--latexit:") ?? text.range(of: "<!-- latexit:"),
              let end = text.range(of: "-->", range: start.upperBound..<text.endIndex) else { return nil }
        return fromPayload(String(text[start.upperBound..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func fromPayload(_ base64: String) -> EquationMetadata? {
        guard let compressed = Data(base64Encoded: base64, options: .ignoreUnknownCharacters),
              let archived = zipUncompress(compressed), let dictionary = unarchive(archived) else { return nil }
        func string(_ key: String) -> String? {
            (dictionary[key] as? NSAttributedString)?.string ?? dictionary[key] as? String
        }
        func color(_ key: String) -> RGBAColor? {
            (dictionary[key] as? NSColor).map(rgba) ?? (dictionary[key] as? Data).flatMap(color(fromArchive:))
        }
        guard let source = string("sourceText") ?? string("source") else { return nil }
        let mode = (dictionary["mode"] as? NSNumber)?.intValue ?? 0
        return EquationMetadata(
            preamble: string("preamble") ?? "", source: source, mode: LaTeXMode(rawValue: mode) ?? .display,
            pointSize: (dictionary["magnification"] as? NSNumber)?.doubleValue ?? 36,
            color: color("color") ?? .black,
            backgroundColor: color("backgroundColor").flatMap { $0.isWhite ? nil : $0 },
            title: string("title") ?? "",
            baseline: (dictionary["baseline"] as? NSNumber)?.doubleValue ?? 0).normalized()
    }

    /// Splits a `.tex` file into preamble and body (the body alone if there is no `\begin{document}`).
    public static func readTeX(_ text: String, defaultPreamble: String) -> EquationMetadata {
        if let begin = text.range(of: "\\begin{document}") {
            let preamble = String(text[..<begin.lowerBound])
            var body = String(text[begin.upperBound...])
            if let end = body.range(of: "\\end{document}") { body = String(body[..<end.lowerBound]) }
            return EquationMetadata(preamble: preamble, source: body.trimmingCharacters(in: .whitespacesAndNewlines), mode: .text, pointSize: 36)
        }
        return EquationMetadata(preamble: defaultPreamble, source: text, mode: .auto, pointSize: 36)
    }

    // MARK: Helpers

    static let archiveClasses: [AnyClass] = [NSDictionary.self, NSMutableDictionary.self, NSString.self, NSMutableString.self,
                                             NSNumber.self, NSData.self, NSDate.self, NSColor.self, NSAttributedString.self,
                                             NSMutableAttributedString.self, NSFont.self, NSParagraphStyle.self, NSArray.self]

    static func unarchive(_ data: Data) -> [String: Any]? {
        (try? NSKeyedUnarchiver.unarchivedObject(ofClasses: archiveClasses, from: data)) as? [String: Any]
    }

    static func nsColor(_ color: RGBAColor) -> NSColor {
        NSColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: color.alpha)
    }

    static func rgba(_ color: NSColor) -> RGBAColor {
        let rgb = color.usingColorSpace(.sRGB) ?? color.usingColorSpace(.genericRGB) ?? .black
        return RGBAColor(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent, alpha: rgb.alphaComponent)
    }

    static func colorData(_ color: RGBAColor) -> Data {
        (try? NSKeyedArchiver.archivedData(withRootObject: nsColor(color), requiringSecureCoding: true)) ?? Data()
    }

    static func color(fromArchive data: Data) -> RGBAColor? {
        (try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: data)).map(rgba)
    }

    static func sha1Base64(_ data: Data) -> String {
        Data(Insecure.SHA1.hash(data: data)).base64EncodedString()
    }

    /// LaTeXiT's `zipcompress`: the original length as a big-endian UInt32, then zlib data.
    static func zipCompress(_ data: Data, level: Int32 = Z_DEFAULT_COMPRESSION) -> Data? {
        var destinationLength = compressBound(uLong(data.count))
        var output = Data(count: Int(destinationLength))
        let status = output.withUnsafeMutableBytes { out in
            data.withUnsafeBytes { input in
                compress2(out.bindMemory(to: Bytef.self).baseAddress, &destinationLength,
                          input.bindMemory(to: Bytef.self).baseAddress, uLong(data.count), level)
            }
        }
        guard status == Z_OK else { return nil }
        output.count = Int(destinationLength)
        var length = UInt32(data.count).bigEndian
        return Data(bytes: &length, count: 4) + output
    }

    static func zipUncompress(_ data: Data) -> Data? {
        guard data.count > 4 else { return nil }
        let length = data.prefix(4).reduce(0) { ($0 << 8) | UInt32($1) }
        guard length > 0, length < 64 * 1024 * 1024 else { return nil }
        var destinationLength = uLong(length)
        var output = Data(count: Int(length))
        let body = data.dropFirst(4)
        let status = output.withUnsafeMutableBytes { out in
            body.withUnsafeBytes { input in
                uncompress(out.bindMemory(to: Bytef.self).baseAddress, &destinationLength,
                           input.bindMemory(to: Bytef.self).baseAddress, uLong(body.count))
            }
        }
        guard status == Z_OK else { return nil }
        output.count = Int(destinationLength)
        return output
    }
}
