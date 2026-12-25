import AppKit
import TeXsurdCore
import UniformTypeIdentifiers

/// The Services menu, as in LaTeXiT: typeset the selection in a mode (replacing it, or putting the
/// result on the clipboard), typeset every `$…$`, `\[…\]` and align in a rich text selection, and
/// turn equations back into LaTeX.
@MainActor
final class ServiceProvider: NSObject {
    static let shared = ServiceProvider()

    struct Settings: Sendable {
        var preamble: String
        var bodyTemplate: BodyTemplate?
        var pointSize: Double
        var color: RGBAColor
        var respectColor: Bool
        var respectSize: Bool
        var respectBaseline: Bool
        var sizeFactor: Double
        var filters: [ServiceFilter]
        var margins: Margins
        var configuration: CompositionConfiguration
        var additionalFiles: [URL]
        var invisible: Bool
    }

    var settings: Settings {
        let p = Preferences.shared
        return Settings(preamble: p.servicePreamble.value, bodyTemplate: p.serviceBodyTemplate, pointSize: p.defaultPointSize,
                        color: p.defaultColor, respectColor: p.serviceRespectsColor, respectSize: p.serviceRespectsPointSize,
                        respectBaseline: p.serviceRespectsBaseline, sizeFactor: p.servicePointSizeFactor, filters: p.serviceFilters,
                        margins: p.margins, configuration: p.configuration, additionalFiles: p.additionalFileURLs,
                        invisible: p.exportOptions.pdfInvisibleGraphicsMetadata)
    }

    // MARK: Entry points (named in Info.plist)

    @objc func typesetDisplay(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        typeset(pasteboard, mode: .display, toClipboard: false, error: error)
    }
    @objc func typesetDisplayToClipboard(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        typeset(pasteboard, mode: .display, toClipboard: true, error: error)
    }
    @objc func typesetInline(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        typeset(pasteboard, mode: .inline, toClipboard: false, error: error)
    }
    @objc func typesetInlineToClipboard(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        typeset(pasteboard, mode: .inline, toClipboard: true, error: error)
    }
    @objc func typesetText(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        typeset(pasteboard, mode: .text, toClipboard: false, error: error)
    }
    @objc func typesetTextToClipboard(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        typeset(pasteboard, mode: .text, toClipboard: true, error: error)
    }
    @objc func typesetAlign(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        typeset(pasteboard, mode: .align, toClipboard: false, error: error)
    }
    @objc func typesetAlignToClipboard(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        typeset(pasteboard, mode: .align, toClipboard: true, error: error)
    }
    @objc func typesetEquationsInText(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        typesetAll(pasteboard, toClipboard: false, error: error)
    }
    @objc func typesetEquationsInTextToClipboard(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        typesetAll(pasteboard, toClipboard: true, error: error)
    }
    @objc func untypesetEquations(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        untypeset(pasteboard, error: error)
    }

    // MARK: Work

    static func attributedString(from pasteboard: NSPasteboard) -> NSAttributedString? {
        for type: NSPasteboard.PasteboardType in [.rtfd, NSPasteboard.PasteboardType("com.apple.flat-rtfd")] {
            if let data = pasteboard.data(forType: type), let string = NSAttributedString(rtfd: data, documentAttributes: nil) { return string }
        }
        if let data = pasteboard.data(forType: .rtf), let string = NSAttributedString(rtf: data, documentAttributes: nil) { return string }
        if let string = pasteboard.string(forType: .string) { return NSAttributedString(string: string) }
        return nil
    }

    /// Waits for async work from a synchronous service call. Typesetting never needs the main thread.
    nonisolated static func wait<T: Sendable>(_ work: @escaping @Sendable () async -> T) -> T {
        let box = ResultBox<T>()
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached {
            box.value = await work()
            semaphore.signal()
        }
        semaphore.wait()
        return box.value!
    }

    final class ResultBox<T>: @unchecked Sendable { var value: T? }

    /// Font size, colour and baseline offset of the selection's first character.
    static func context(of attributed: NSAttributedString, at location: Int, settings: Settings) -> (size: Double, color: RGBAColor, baseline: Double) {
        guard attributed.length > 0 else { return (settings.pointSize, settings.color, 0) }
        let attributes = attributed.attributes(at: min(location, attributed.length - 1), effectiveRange: nil)
        var size = settings.pointSize, color = settings.color
        if settings.respectSize, let font = attributes[.font] as? NSFont { size = font.pointSize * settings.sizeFactor }
        if settings.respectColor, let foreground = attributes[.foregroundColor] as? NSColor { color = RGBAColor(foreground) }
        return (size, color, (attributes[.baselineOffset] as? NSNumber)?.doubleValue ?? 0)
    }

    nonisolated static func render(_ body: String, mode: LaTeXMode, size: Double, color: RGBAColor, settings: Settings) async -> TypesetResult? {
        try? await Typesetter.shared.typeset(request(body, mode: mode, size: size, color: color, settings: settings))
    }

    nonisolated static func request(_ body: String, mode: LaTeXMode, size: Double, color: RGBAColor, settings: Settings) -> TypesetRequest {
        TypesetRequest(preamble: settings.preamble, body: BodyTemplate.apply(settings.bodyTemplate, to: body, replacing: nil),
                                     mode: mode, pointSize: size, color: color, margins: settings.margins,
                                     configuration: settings.configuration, additionalFiles: settings.additionalFiles,
                                     invisibleGraphicsMetadata: settings.invisible)
    }

    func attachment(for result: TypesetResult, baselineOffset: Double, settings: Settings) -> NSAttributedString {
        guard let pdf = result.pdfData else { return NSAttributedString() }
        // As in LaTeXiT, the attachment is in the drag and copy format when that is an image format.
        let format = Preferences.shared.dragFormat
        var file: Data?, name = "equation.pdf"
        if [.png, .tiff, .jpeg].contains(format), let metadata = MetadataCodec.readPDF(pdf) {
            let equation = metadata.equation(pdfData: pdf)
            let exporter = Pasteboard.exporter()
            file = Self.wait { try? await exporter.data(for: equation, format: format) }
            if file != nil { name = "equation.\(format.fileExtension)" }
        }
        return Exporter.attributedString(pdf: pdf, baseline: settings.respectBaseline ? result.baseline : 0,
                                         fileName: name, extraOffset: baselineOffset, file: file)
    }

    func deliver(_ attributed: NSAttributedString, pdf: Data?, to pasteboard: NSPasteboard, toClipboard: Bool) {
        let target = toClipboard ? NSPasteboard.general : pasteboard
        target.clearContents()
        let range = NSRange(location: 0, length: attributed.length)
        if let rtfd = attributed.rtfd(from: range, documentAttributes: [:]) {
            target.setData(rtfd, forType: .rtfd)
            target.setData(rtfd, forType: NSPasteboard.PasteboardType("com.apple.flat-rtfd"))
        }
        if let pdf { target.setData(pdf, forType: .pdf) }
    }

    func typeset(_ pasteboard: NSPasteboard, mode: LaTeXMode, toClipboard: Bool, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let input = Self.attributedString(from: pasteboard) else { error.pointee = "No text was selected."; return }
        let settings = settings
        let text = ServiceFilter.apply(settings.filters, to: input.string).trimmingCharacters(in: .whitespacesAndNewlines)
        let context = Self.context(of: input, at: 0, settings: settings)
        let result = Self.wait { await Self.render(text, mode: mode, size: context.size, color: context.color, settings: settings) }
        guard let result, let pdf = result.pdfData else {
            error.pointee = (result?.errors.first?.message ?? "The LaTeX could not be typeset.") as NSString
            openFailure(text, mode: mode, result: result)
            return
        }
        if Preferences.shared.serviceUsesHistory, let equation = result.equation(for: TypesetRequest(
            preamble: settings.preamble, body: text, mode: mode, pointSize: context.size, color: context.color)) {
            AppModel.shared.addToHistory(equation)
        }
        deliver(attachment(for: result, baselineOffset: context.baseline, settings: settings), pdf: pdf, to: pasteboard, toClipboard: toClipboard)
    }

    func typesetAll(_ pasteboard: NSPasteboard, toClipboard: Bool, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let input = Self.attributedString(from: pasteboard) else { error.pointee = "No text was selected."; return }
        let settings = settings
        let filtered = ServiceFilter.apply(settings.filters, to: input)
        let output = NSMutableAttributedString(attributedString: filtered)
        let spans = LaTeXText.spans(in: filtered.string)
        guard !spans.isEmpty else { error.pointee = "No equations ($…$, \\[…\\], align) were found in the selection."; return }
        let jobs = spans.map { span in (span, Self.context(of: filtered, at: span.range.location, settings: settings)) }
        let requests = jobs.map { span, context in Self.request(span.body, mode: span.mode, size: context.size, color: context.color, settings: settings) }
        let results = Self.wait { await Typesetter.shared.typesetAll(requests) }
        var failures = 0
        for ((span, context), result) in zip(jobs, results).reversed() {
            guard let result, result.succeeded else { failures += 1; openFailure(span.body, mode: span.mode, result: result); continue }
            let replacement = NSMutableAttributedString(attributedString: attachment(for: result, baselineOffset: context.baseline, settings: settings))
            let attributes = filtered.attributes(at: span.range.location, effectiveRange: nil).filter { $0.key == .paragraphStyle }
            replacement.addAttributes(attributes, range: NSRange(location: 0, length: replacement.length))
            output.replaceCharacters(in: span.range, with: replacement)
            if Preferences.shared.serviceUsesHistory, let pdf = result.pdfData {
                AppModel.shared.addToHistory(Equation(preamble: settings.preamble, source: span.body, mode: span.mode,
                                                      pointSize: context.size, color: context.color, baseline: result.baseline, pdfData: pdf))
            }
        }
        if failures > 0 { error.pointee = "\(failures) equation\(failures == 1 ? "" : "s") could not be typeset and \(failures == 1 ? "was" : "were") left as text." as NSString }
        deliver(output, pdf: nil, to: pasteboard, toClipboard: toClipboard)
    }

    /// Replaces equation images in rich text by their LaTeX (LaTeXiT's "Un-LaTeXize").
    func untypeset(_ pasteboard: NSPasteboard, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        var input = Self.attributedString(from: pasteboard)
        if input == nil || input?.length == 0, let pdf = pasteboard.data(forType: .pdf) {
            input = NSAttributedString(attachment: NSTextAttachment(data: pdf, ofType: UTType.pdf.identifier))
        }
        guard let input else { error.pointee = "Nothing was selected."; return }
        let output = NSMutableAttributedString(attributedString: input)
        var replaced = 0
        input.enumerateAttribute(.attachment, in: NSRange(location: 0, length: input.length), options: .reverse) { value, range, _ in
            guard let attachment = value as? NSTextAttachment else { return }
            let data = attachment.fileWrapper?.regularFileContents ?? attachment.contents
            guard let data, let metadata = MetadataCodec.read(data) else { return }
            let mode = metadata.mode == .auto ? LaTeXMode.detect(in: metadata.source) : metadata.mode
            let delimiters = mode.textDelimiters
            output.replaceCharacters(in: range, with: delimiters.left + metadata.source + delimiters.right)
            replaced += 1
        }
        guard replaced > 0 else { error.pointee = "The selection has no equations made by LaTeXiT or TeXsurd."; return }
        pasteboard.clearContents()
        let range = NSRange(location: 0, length: output.length)
        if let rtf = output.rtf(from: range, documentAttributes: [:]) { pasteboard.setData(rtf, forType: .rtf) }
        pasteboard.setString(output.string, forType: .string)
    }

    /// Opens a window showing the LaTeX and its errors, as LaTeXiT does when a service fails.
    func openFailure(_ text: String, mode: LaTeXMode, result: TypesetResult?) {
        let equation = Equation(preamble: settings.preamble, source: text, mode: mode, pointSize: settings.pointSize, color: settings.color)
        AppDelegate.open(.equation(equation))
        NSApp.activate()
    }
}
