import SwiftUI
import TeXsurdCore
import UniformTypeIdentifiers

/// What a new editor window starts from.
enum EditorSeed: Codable, Hashable {
    case blank
    case equation(Equation)
    case file(URL)
    case libraryItem(UUID)
}

/// The state of one equation window.
@MainActor @Observable
final class EditorModel: Identifiable {
    let id = UUID()
    var preamble: String
    var body: String
    var mode: LaTeXMode
    var pointSize: Double
    var color: RGBAColor
    var backgroundColor: RGBAColor
    var title = ""
    var bodyTemplateID: UUID?
    /// Margins for this window (LaTeXiT's Margins panel); they start from the default margins.
    var margins: Margins = Preferences.shared.margins
    /// With "history only when used", the last result waits here until it is copied, dragged or exported.
    @ObservationIgnored private var unusedResult: Equation?

    var equation: Equation? {
        didSet {
            guard equation?.pdfData != oldValue?.pdfData else { return }
            previewImage = equation.flatMap { NSImage(data: $0.pdfData) }
        }
    }
    /// The rendered equation, made once per result rather than on every redraw.
    private(set) var previewImage: NSImage?
    /// The equation shown no longer matches the text (it is being typeset again, or has errors).
    var isStale: Bool { isTypesetting || !errors.isEmpty }
    var errors: [LaTeXError] = []
    var log = ""
    var isTypesetting = false
    var lastDuration: TimeInterval?
    var message: String?

    /// A `.tex` file kept in step with the editor (LaTeXiT's "continuously synchronize file content").
    var syncURL: URL?
    var fileURL: URL?
    /// A library item that is updated each time the equation is typeset.
    var linkedLibraryItem: UUID?

    @ObservationIgnored weak var bodyTextView: NSTextView?
    @ObservationIgnored weak var preambleTextView: NSTextView?
    @ObservationIgnored private var typesetTask: Task<Void, Never>?
    @ObservationIgnored private var syncTimer: Timer?
    @ObservationIgnored private var syncDate: Date?
    @ObservationIgnored private var autoTask: Task<Void, Never>?
    @ObservationIgnored private var commitTask: Task<Void, Never>?

    init(seed: EditorSeed = .blank) {
        let preferences = Preferences.shared
        preamble = preferences.documentPreamble.value
        body = ""
        mode = preferences.defaultMode
        pointSize = preferences.defaultPointSize
        color = preferences.defaultColor
        backgroundColor = preferences.previewBackground
        if let template = preferences.documentBodyTemplate {
            body = BodyTemplate.apply(template, to: "", replacing: nil)
            bodyTemplateID = template.id
        }
        switch seed {
        case .blank:
            if preferences.syncNewDocuments { startNewDocumentSync() }
        case .equation(let equation): load(equation)
        case .file(let url): open(url)
        case .libraryItem(let id):
            if let item = AppModel.shared.library.item(id), let equation = item.equation {
                load(equation)
                linkedLibraryItem = id
            }
        }
    }

    // MARK: Loading

    func load(_ equation: Equation) {
        preamble = equation.preamble
        body = equation.source
        mode = equation.mode
        pointSize = equation.pointSize
        color = equation.color
        if let background = equation.backgroundColor { backgroundColor = background }
        title = equation.title
        self.equation = equation.pdfData.isEmpty ? nil : equation
        errors = []
        if equation.pdfData.isEmpty { typeset() }
    }

    func load(_ metadata: EquationMetadata, pdf: Data?) {
        var equation = metadata.equation(pdfData: pdf ?? Data())
        if pdf == nil { equation.pdfData = Data() }
        load(equation)
    }

    /// Opens a PDF, image, SVG, HTML or `.tex` file. Images keep only the LaTeX, so they are re-typeset.
    func open(_ url: URL) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { message = "“\(url.lastPathComponent)” could not be read."; return }
        let type = UTType(filenameExtension: url.pathExtension)
        if type?.conforms(to: .pdf) == true, let metadata = MetadataCodec.readPDF(data) {
            load(metadata, pdf: data)
            fileURL = url
        } else if let type, type.conforms(to: UTType(filenameExtension: "tex") ?? .plainText) || url.pathExtension.lowercased() == "tex" || url.pathExtension.lowercased() == "txt" {
            let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            load(MetadataCodec.readTeX(text, defaultPreamble: Preferences.shared.documentPreamble.value), pdf: nil)
            fileURL = url
        } else if let metadata = MetadataCodec.read(data, type: type) {
            load(metadata, pdf: nil)
        } else {
            message = "“\(url.lastPathComponent)” has no equation made by LaTeXiT or TeXsurd."
        }
    }

    // MARK: Typesetting

    var request: TypesetRequest {
        let preferences = Preferences.shared
        let options = preferences.exportOptions
        return TypesetRequest(preamble: preamble, body: body, mode: mode, pointSize: pointSize, color: color,
                              backgroundColor: backgroundColor.isWhite ? nil : backgroundColor, title: title,
                              margins: margins, configuration: preferences.configuration,
                              additionalFiles: preferences.additionalFileURLs,
                              invisibleGraphicsMetadata: options.pdfInvisibleGraphicsMetadata)
    }

    var effectiveMode: LaTeXMode { mode == .auto ? LaTeXMode.detect(in: body) : mode }

    func typeset(addToHistory: Bool = true, then completion: ((Equation) -> Void)? = nil) {
        typesetTask?.cancel()
        let request = request
        guard !request.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            equation = nil; errors = []; return
        }
        isTypesetting = true
        message = nil
        if let syncURL { writeSyncFile(syncURL) }
        typesetTask = Task {
            defer { if !Task.isCancelled { isTypesetting = false } }
            do {
                let result = try await Typesetter.shared.typeset(request)
                guard !Task.isCancelled else { return }
                log = result.log
                errors = result.errors
                lastDuration = result.duration
                if let equation = result.equation(for: request) {
                    self.equation = equation
                    defer { completion?(equation) }
                    commitTask?.cancel()
                    if Preferences.shared.historyOnlyWhenUsed {
                        unusedResult = equation
                    } else if addToHistory {
                        AppModel.shared.addToHistory(equation)
                    } else {
                        // A live result joins the history once you pause on it.
                        commitTask = Task {
                            try? await Task.sleep(for: .seconds(4))
                            guard !Task.isCancelled, self.equation == equation else { return }
                            AppModel.shared.addToHistory(equation)
                        }
                    }
                    if let linkedLibraryItem {
                        AppModel.shared.updateLibrary { library in
                            library.update(linkedLibraryItem) { item in
                                var updated = equation
                                updated.id = item.equation?.id ?? equation.id
                                item.equation = updated
                            }
                        }
                    }
                }
            } catch is CancellationError {
            } catch {
                errors = [LaTeXError(location: .unknown, message: error.localizedDescription)]
            }
        }
    }

    /// Typesets shortly after typing stops (optional live preview).
    func scheduleLiveTypeset(force: Bool = false) {
        guard force || Preferences.shared.typesetWhileTyping else { return }
        autoTask?.cancel()
        commitTask?.cancel()
        autoTask = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            typeset(addToHistory: false)
        }
    }

    func cancelTypesetting() {
        typesetTask?.cancel()
        isTypesetting = false
    }

    // MARK: Export

    func exporter(options: ExportOptions? = nil) -> Exporter {
        let preferences = Preferences.shared
        return Exporter(options: options ?? preferences.exportOptions, configuration: preferences.configuration,
                        mathMLScript: Bundle.main.url(forResource: "LaTeXMathML", withExtension: "pl"))
    }

    func exportData(_ format: ExportFormat) async throws -> Data {
        guard let equation else { throw ExportError.noPDF }
        return try await exporter().data(for: equation, format: format)
    }

    var suggestedFileName: String {
        let base = title.isEmpty ? "equation" : title.replacingOccurrences(of: "/", with: "-")
        return base
    }

    /// The equation was copied, dragged, exported or put in the library: with "history only when
    /// used" this is when it joins the history.
    func markUsed() {
        guard let unused = unusedResult, unused == equation else { return }
        unusedResult = nil
        AppModel.shared.addToHistory(unused)
    }

    /// Writes the equation again to the file it was last exported to, in that file's format.
    func exportAgain() {
        guard let url = fileURL else { message = "Export the equation once first (⌘S)."; return }
        let format = ExportFormat.allCases.first { $0.fileExtension == url.pathExtension.lowercased() } ?? .pdf
        Task {
            do {
                let data = try await exportData(format)
                if format == .rtfd, let wrapper = FileWrapper(serializedRepresentation: data) {
                    try wrapper.write(to: url, options: .atomic, originalContentsURL: nil)
                } else {
                    try data.write(to: url, options: .atomic)
                }
                markUsed()
                message = "Saved “\(url.lastPathComponent)”."
            } catch {
                message = error.localizedDescription
            }
        }
    }

    func copy(_ format: ExportFormat) {
        guard let equation else { return }
        markUsed()
        Task {
            do {
                try await Pasteboard.write([equation], format: format, to: .general)
            } catch {
                message = error.localizedDescription
            }
        }
    }

    // MARK: Text editing

    /// Inserts text at the selection of the focused editor (the body if none), selecting part of it.
    func insert(_ text: String, select: NSRange? = nil) {
        let textView = (bodyTextView?.window?.firstResponder as? NSTextView) == preambleTextView ? preambleTextView : bodyTextView
        guard let textView else { body += text; return }
        let range = textView.selectedRange()
        if textView.shouldChangeText(in: range, replacementString: text) {
            textView.replaceCharacters(in: range, with: text)
            textView.didChangeText()
        }
        if let select {
            textView.setSelectedRange(NSRange(location: range.location + select.location, length: select.length))
        }
        textView.window?.makeFirstResponder(textView)
    }

    var selectedBodyText: String {
        guard let textView = bodyTextView else { return "" }
        return (textView.string as NSString).substring(with: textView.selectedRange())
    }

    /// Replaces the selected lines (or the whole body) through a transform.
    func transformSelection(_ transform: (String) -> String) {
        guard let textView = (bodyTextView?.window?.firstResponder as? NSTextView) ?? bodyTextView else { return }
        let string = textView.string as NSString
        var range = textView.selectedRange()
        if range.length == 0 { range = NSRange(location: 0, length: string.length) } else { range = string.lineRange(for: range) }
        var text = string.substring(with: range)
        let trailingNewline = text.hasSuffix("\n")
        if trailingNewline { text.removeLast() }
        var replacement = transform(text)
        if trailingNewline { replacement += "\n" }
        if textView.shouldChangeText(in: range, replacementString: replacement) {
            textView.replaceCharacters(in: range, with: replacement)
            textView.didChangeText()
            textView.setSelectedRange(NSRange(location: range.location, length: (replacement as NSString).length))
        }
    }

    func applyBodyTemplate(_ template: BodyTemplate?) {
        let previous = Preferences.shared.bodyTemplates.first { $0.id == bodyTemplateID }
        body = BodyTemplate.apply(template, to: body, replacing: previous)
        bodyTemplateID = template?.id
    }

    func reset() {
        let preferences = Preferences.shared
        preamble = preferences.documentPreamble.value
        body = ""
        mode = preferences.defaultMode
        pointSize = preferences.defaultPointSize
        color = preferences.defaultColor
        title = ""
        equation = nil
        errors = []
        linkedLibraryItem = nil
        if let template = preferences.documentBodyTemplate { applyBodyTemplate(template) }
    }

    // MARK: Text file synchronisation

    /// Keeps a `.tex` file in step: written at each typesetting, re-read when another app changes it.
    func startSync(_ url: URL, load: Bool) {
        stopSync()
        syncURL = url
        if load, let text = try? String(contentsOf: url, encoding: .utf8) {
            runSyncScript(.loadingBefore, url)
            let metadata = MetadataCodec.readTeX(text, defaultPreamble: preamble)
            preamble = metadata.preamble
            body = metadata.source
            mode = metadata.mode
            runSyncScript(.loadingAfter, url)
            typeset()
        } else {
            writeSyncFile(url)
        }
        syncDate = modificationDate(url)
        syncTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkSyncFile() }
        }
    }

    func stopSync() {
        syncTimer?.invalidate()
        syncTimer = nil
        syncURL = nil
    }

    private func modificationDate(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    private func checkSyncFile() {
        guard let syncURL, let date = modificationDate(syncURL), date != syncDate else { return }
        syncDate = date
        guard let text = try? String(contentsOf: syncURL, encoding: .utf8) else { return }
        runSyncScript(.loadingBefore, syncURL)
        let metadata = MetadataCodec.readTeX(text, defaultPreamble: preamble)
        if text.contains("\\begin{document}") { preamble = metadata.preamble }
        if metadata.source != body {
            body = metadata.source
            runSyncScript(.loadingAfter, syncURL)
            typeset()
        }
    }

    /// New windows get a background `.tex` file in the chosen folder (LaTeXiT's synchronization of new documents).
    func startNewDocumentSync() {
        let folder = URL(fileURLWithPath: (Preferences.shared.syncFolder as NSString).expandingTildeInPath, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = Date().formatted(.iso8601.year().month().day().dateSeparator(.dash).time(includingFractionalSeconds: false).timeSeparator(.omitted))
        var url = folder.appendingPathComponent("equation-\(stamp).tex")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) { url = folder.appendingPathComponent("equation-\(stamp)-\(n).tex"); n += 1 }
        startSync(url, load: false)
    }

    /// The text written to a synchronized file. New-document files follow the chosen parts
    /// (preamble, environment, body); files opened for synchronization always get the whole document.
    func syncText(for url: URL) -> String {
        let preferences = Preferences.shared
        let isNewDocumentFile = preferences.syncNewDocuments
            && url.deletingLastPathComponent().path == URL(fileURLWithPath: (preferences.syncFolder as NSString).expandingTildeInPath).path
        let withPreamble = !isNewDocumentFile || preferences.syncPreamble
        let withEnvironment = isNewDocumentFile && preferences.syncEnvironment
        let withBody = !isNewDocumentFile || preferences.syncBody
        var text = ""
        if withPreamble { text += (preamble.hasSuffix("\n") ? preamble : preamble + "\n") + "\\begin{document}\n" }
        let delimiters = effectiveMode.textDelimiters
        if withEnvironment { text += delimiters.left }
        if withBody { text += body }
        if withEnvironment { text += delimiters.right }
        if withPreamble { text += "\n\\end{document}" }
        return text + "\n"
    }

    private func writeSyncFile(_ url: URL) {
        runSyncScript(.savingBefore, url)
        let text = syncText(for: url)
        try? text.write(to: url, atomically: true, encoding: .utf8)
        syncDate = modificationDate(url)
        runSyncScript(.savingAfter, url)
    }

    enum SyncPlace: String, CaseIterable { case loadingBefore, loadingAfter, savingBefore, savingAfter
        var title: String {
            switch self {
            case .loadingBefore: "Before loading"
            case .loadingAfter: "After loading"
            case .savingBefore: "Before saving"
            case .savingAfter: "After saving"
            }
        }
    }

    private func runSyncScript(_ place: SyncPlace, _ url: URL) {
        guard let script = Preferences.shared.syncScripts[place.rawValue], script.enabled else { return }
        var environment = ToolEnvironment.current.variables
        environment["INPUTFILE"] = url.path
        let shell = script.shell.isEmpty ? "/bin/sh" : script.shell
        _ = try? ProcessRunner.runBlocking(script.source == .file ? (script.path as NSString).expandingTildeInPath : shell,
                                           script.source == .file ? [] : [], directory: url.deletingLastPathComponent(),
                                           environment: environment, input: script.source == .text ? Data(script.content.utf8) : nil,
                                           timeout: 30)
    }
}
