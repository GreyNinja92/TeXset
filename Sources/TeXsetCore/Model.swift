import Foundation

/// How the body is wrapped before typesetting. Raw values match LaTeXiT's `latex_mode_t`,
/// which is what LaTeXiT writes into equation metadata.
public enum LaTeXMode: Int, Codable, CaseIterable, Sendable, Identifiable {
    case display = 0
    case inline = 1
    case text = 2
    case eqnarray = 3
    case align = 4
    case auto = 5

    public var id: Int { rawValue }

    /// Modes offered in the editor, in LaTeXiT's order. `eqnarray` is only read from old files.
    public static let editorModes: [LaTeXMode] = [.auto, .align, .display, .inline, .text]

    public var title: String {
        switch self {
        case .display: "Display"
        case .inline: "Inline"
        case .text: "Text"
        case .eqnarray: "Eqnarray"
        case .align: "Align"
        case .auto: "Auto"
        }
    }

    /// Delimiters used when the equation is typeset.
    public var typesetDelimiters: (left: String, right: String) {
        switch self {
        case .align: ("\\begin{align*}", "\\end{align*}")
        case .eqnarray: ("\\begin{eqnarray*}", "\\end{eqnarray*}")
        case .display: ("$\\displaystyle ", "$")
        case .inline: ("$", "$")
        case .text, .auto: ("", "")
        }
    }

    /// Delimiters used when the equation is exported as LaTeX text.
    public var textDelimiters: (left: String, right: String) {
        switch self {
        case .align: ("\\begin{align*}", "\\end{align*}")
        case .eqnarray: ("\\begin{eqnarray*}", "\\end{eqnarray*}")
        case .display: ("\\[", "\\]")
        case .inline: ("$", "$")
        case .text, .auto: ("", "")
        }
    }

    /// Display and inline equations are measured as a single box, which gives an exact baseline.
    var isHorizontalBox: Bool { self == .display || self == .inline }

    /// LaTeXiT's automatic mode: text if the body has its own math delimiters, align if it has
    /// `&` or `\\`, display otherwise.
    public static func detect(in body: String) -> LaTeXMode {
        let textPatterns = [#"\$\$(.+)\$\$"#, #"\$(.+)\$"#, #"\\\[(.*)\\\]"#, #"\\begin\{(.+)\}(.*)\\end\{\1\}"#]
        let range = NSRange(body.startIndex..., in: body)
        for pattern in textPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators, .anchorsMatchLines]),
               regex.firstMatch(in: body, range: range) != nil {
                return .text
            }
        }
        if body.contains("&") || body.contains("\\\\") { return .align }
        return .display
    }
}

/// A colour stored as generic RGB components, the form LaTeXiT uses in metadata ("r g b a").
public struct RGBAColor: Codable, Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red; self.green = green; self.blue = blue; self.alpha = alpha
    }

    public static let black = RGBAColor(red: 0, green: 0, blue: 0)
    public static let white = RGBAColor(red: 1, green: 1, blue: 1)

    public var isBlack: Bool { red == 0 && green == 0 && blue == 0 }
    public var isWhite: Bool { red >= 0.999 && green >= 0.999 && blue >= 0.999 }

    /// LaTeXiT's `rgbaString`: four `%f` values separated by spaces.
    public var rgbaString: String {
        String(format: "%f %f %f %f", red, green, blue, alpha)
    }

    public init?(rgbaString: String) {
        let parts = rgbaString.split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { Double($0) }
        guard parts.count >= 3 else { return nil }
        self.init(red: parts[0], green: parts[1], blue: parts[2], alpha: parts.count > 3 ? parts[3] : 1)
    }

    /// The `\color` command LaTeXiT inserts (three decimals).
    public var latexColorCommand: String {
        isBlack ? "" : String(format: "\\color[rgb]{%1.3f,%1.3f,%1.3f}", red, green, blue)
    }

    public var hexString: String {
        String(format: "#%02X%02X%02X", Int((red * 255).rounded()), Int((green * 255).rounded()), Int((blue * 255).rounded()))
    }

    /// Relative luminance, used to pick a contrasting preview background.
    public var luminance: Double { 0.2126 * red + 0.7152 * green + 0.0722 * blue }
}

/// One typeset equation: its LaTeX, its settings and the resulting PDF.
public struct Equation: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var preamble: String
    public var source: String
    public var mode: LaTeXMode
    public var pointSize: Double
    public var color: RGBAColor
    public var backgroundColor: RGBAColor?
    public var title: String
    public var baseline: Double
    public var date: Date
    public var pdfData: Data

    public init(id: UUID = UUID(), preamble: String, source: String, mode: LaTeXMode, pointSize: Double,
                color: RGBAColor = .black, backgroundColor: RGBAColor? = nil, title: String = "",
                baseline: Double = 0, date: Date = Date(), pdfData: Data = Data()) {
        self.id = id
        self.preamble = preamble
        self.source = source
        self.mode = mode
        self.pointSize = pointSize
        self.color = color
        self.backgroundColor = backgroundColor
        self.title = title
        self.baseline = baseline
        self.date = date
        self.pdfData = pdfData
    }

    /// Same LaTeX and settings (used by "smart" history to avoid duplicates).
    public func hasSameContent(as other: Equation) -> Bool {
        preamble == other.preamble && source == other.source && mode == other.mode
            && pointSize == other.pointSize && color == other.color && backgroundColor == other.backgroundColor
    }

    /// The equation as LaTeX text, as LaTeXiT's text export writes it.
    public func latexText(preamble includePreamble: Bool = true, environment: Bool = true, body: Bool = true) -> String {
        var string = ""
        let delimiters = (mode == .auto ? LaTeXMode.detect(in: source) : mode).textDelimiters
        let wrapDocument = includePreamble && (environment || body)
        if includePreamble { string += preamble }
        if wrapDocument { string += (string.hasSuffix("\n") || string.isEmpty ? "" : "\n") + "\\begin{document}\n" }
        if environment { string += delimiters.left }
        if body { string += source }
        if environment { string += delimiters.right }
        if wrapDocument { string += "\n\\end{document}" }
        return string
    }

    /// A file name (without extension) from the given name or the title: "equation" if there is
    /// none, and without characters that file names cannot hold.
    public func exportFileName(preferring name: String? = nil) -> String {
        let chosen = [name ?? "", title].first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? "equation"
        let cleaned = chosen.components(separatedBy: CharacterSet(charactersIn: "/:").union(.newlines).union(.controlCharacters))
            .joined(separator: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        // A leading dot would hide the file.
        let visible = String(cleaned.drop { $0 == "." }.prefix(120))
        return visible.isEmpty ? "equation" : visible
    }

    /// Makes repeated names distinct by numbering them, ignoring case as the Finder's disks do.
    public static func distinctFileNames(_ names: [String]) -> [String] {
        var used = Set<String>()
        return names.map { name in
            var candidate = name, number = 2
            while !used.insert(candidate.lowercased()).inserted { candidate = "\(name) \(number)"; number += 1 }
            return candidate
        }
    }

    /// A one-line summary for lists.
    public var summary: String {
        let text = title.isEmpty ? source : title
        return text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
    }
}

/// Export formats. Raw values match LaTeXiT's `export_format_t`.
public enum ExportFormat: Int, Codable, CaseIterable, Sendable, Identifiable {
    case pdf = 0
    case pdfOutlinedFonts = 1
    case eps = 2
    case tiff = 3
    case png = 4
    case jpeg = 5
    case mathML = 6
    case svg = 7
    case text = 8
    case rtfd = 9

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .pdf: "PDF"
        case .pdfOutlinedFonts: "PDF with Outlined Fonts"
        case .eps: "EPS"
        case .tiff: "TIFF"
        case .png: "PNG"
        case .jpeg: "JPEG"
        case .mathML: "MathML"
        case .svg: "SVG"
        case .text: "LaTeX Text"
        case .rtfd: "RTFD"
        }
    }

    public var fileExtension: String {
        switch self {
        case .pdf, .pdfOutlinedFonts: "pdf"
        case .eps: "eps"
        case .tiff: "tiff"
        case .png: "png"
        case .jpeg: "jpg"
        case .mathML: "html"
        case .svg: "svg"
        case .text: "tex"
        case .rtfd: "rtfd"
        }
    }

    public var utType: String {
        switch self {
        case .pdf, .pdfOutlinedFonts: "com.adobe.pdf"
        case .eps: "com.adobe.encapsulated-postscript"
        case .tiff: "public.tiff"
        case .png: "public.png"
        case .jpeg: "public.jpeg"
        case .mathML: "public.html"
        case .svg: "public.svg-image"
        case .text: "public.plain-text"
        case .rtfd: "com.apple.rtfd"
        }
    }

    /// Formats that need Ghostscript or another external program.
    public var needsExternalTool: Bool {
        switch self {
        case .pdfOutlinedFonts, .eps, .svg, .mathML: true
        default: false
        }
    }
}

/// Options that shape exported files. Defaults match LaTeXiT's.
public struct ExportOptions: Codable, Hashable, Sendable {
    public var jpegQuality: Double = 100
    public var jpegBackground: RGBAColor = .white
    public var scalePercent: Double = 100
    /// Resolution of bitmap exports. LaTeXiT renders at 72 dpi; 144 keeps equations sharp on Retina screens.
    public var bitmapDPI: Double = 144
    public var includeBackgroundColor = false
    public var textPreamble = true
    public var textEnvironment = true
    public var textBody = true
    public var outlinedFontsWriteEngine = "pdfwrite"
    public var outlinedFontsCompatibilityLevel = "1.5"
    public var pdfInvisibleGraphicsMetadata = true
    public var outlinedFontsInvisibleGraphicsMetadata = true
    public var pdfToSVGPath = ""
    public var pdfToCairoPath = ""

    public init() {}
}

/// Margins added around the cropped equation, in output points.
public struct Margins: Codable, Hashable, Sendable {
    public var top: Double = 0
    public var left: Double = 0
    public var right: Double = 0
    public var bottom: Double = 0
    public init(top: Double = 0, left: Double = 0, right: Double = 0, bottom: Double = 0) {
        self.top = top; self.left = left; self.right = right; self.bottom = bottom
    }
    public static let zero = Margins()
}
