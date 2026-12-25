import SwiftUI
import TeXsurdCore

/// What a dragged or copied equation becomes.
enum DragFormatDefaults {
    static let format: ExportFormat = .pdf
}

/// How library rows look (LaTeXiT's `library_row_t`).
enum LibraryRowStyle: Int, CaseIterable, Identifiable {
    case imageAndText = 0, largeImage = 1, adjustedImage = 2
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .imageAndText: "Image and Text"
        case .largeImage: "Large Image"
        case .adjustedImage: "Image Fitted to Row"
        }
    }
}

/// App settings, stored in user defaults. Structured values are kept as JSON.
@MainActor @Observable
final class Preferences {
    static let shared = Preferences()
    @ObservationIgnored private let defaults = UserDefaults.standard

    // Typesetting defaults
    var defaultMode: LaTeXMode { didSet { defaults.set(defaultMode.rawValue, forKey: "DefaultMode") } }
    var defaultPointSize: Double { didSet { defaults.set(defaultPointSize, forKey: "DefaultPointSize") } }
    var defaultColor: RGBAColor { didSet { store(defaultColor, "DefaultColor") } }
    var margins: Margins { didSet { store(margins, "Margins") } }
    var additionalFiles: [String] { didSet { defaults.set(additionalFiles, forKey: "AdditionalFiles") } }

    var preambles: [Preamble] { didSet { store(preambles, "Preambles") } }
    var documentPreambleID: UUID? { didSet { store(documentPreambleID, "DocumentPreamble") } }
    var servicePreambleID: UUID? { didSet { store(servicePreambleID, "ServicePreamble") } }
    var bodyTemplates: [BodyTemplate] { didSet { store(bodyTemplates, "BodyTemplates") } }
    var documentBodyTemplateID: UUID? { didSet { store(documentBodyTemplateID, "DocumentBodyTemplate") } }
    var serviceBodyTemplateID: UUID? { didSet { store(serviceBodyTemplateID, "ServiceBodyTemplate") } }

    var configurations: [CompositionConfiguration] { didSet { store(configurations, "Configurations") } }
    var configurationID: UUID? { didSet { store(configurationID, "Configuration") } }

    // Preview
    var previewBackground: RGBAColor { didSet { store(previewBackground, "PreviewBackground") } }
    var automaticHighContrast: Bool { didSet { defaults.set(automaticHighContrast, forKey: "AutomaticHighContrast") } }
    var doNotClipPreview: Bool { didSet { defaults.set(doNotClipPreview, forKey: "DoNotClipPreview") } }
    var showBaseline: Bool { didSet { defaults.set(showBaseline, forKey: "ShowBaseline") } }
    var typesetWhileTyping: Bool { didSet { defaults.set(typesetWhileTyping, forKey: "TypesetWhileTyping") } }

    // Export
    var dragFormat: ExportFormat { didSet { defaults.set(dragFormat.rawValue, forKey: "DragFormat") } }
    var exportOptions: ExportOptions { didSet { store(exportOptions, "ExportOptions") } }
    var exportUsesTemporaryFile: Bool { didSet { defaults.set(exportUsesTemporaryFile, forKey: "ExportUsesTemporaryFile") } }

    // Editor
    var editorFontName: String { didSet { defaults.set(editorFontName, forKey: "EditorFontName") } }
    var editorFontSize: Double { didSet { defaults.set(editorFontSize, forKey: "EditorFontSize") } }
    var syntaxColoring: Bool { didSet { defaults.set(syntaxColoring, forKey: "SyntaxColoring") } }
    var commandColor: RGBAColor { didSet { store(commandColor, "CommandColor") } }
    var mathColor: RGBAColor { didSet { store(mathColor, "MathColor") } }
    var keywordColor: RGBAColor { didSet { store(keywordColor, "KeywordColor") } }
    var commentColor: RGBAColor { didSet { store(commentColor, "CommentColor") } }
    var spellChecking: Bool { didSet { defaults.set(spellChecking, forKey: "SpellChecking") } }
    var tabInsertsSpaces: Bool { didSet { defaults.set(tabInsertsSpaces, forKey: "TabInsertsSpaces") } }
    var tabSpaces: Int { didSet { defaults.set(tabSpaces, forKey: "TabSpaces") } }
    var autocompleteOnBackslash: Bool { didSet { defaults.set(autocompleteOnBackslash, forKey: "AutocompleteOnBackslash") } }
    var showLineNumbers: Bool { didSet { defaults.set(showLineNumbers, forKey: "ShowLineNumbers") } }
    var textShortcuts: [TextShortcut] { didSet { store(textShortcuts, "TextShortcuts") } }

    // Library and history
    var encapsulationsEnabled: Bool { didSet { defaults.set(encapsulationsEnabled, forKey: "EncapsulationsEnabled") } }
    var encapsulations: [Encapsulation] { didSet { store(encapsulations, "Encapsulations") } }
    var encapsulationID: UUID? { didSet { store(encapsulationID, "Encapsulation") } }
    var libraryRowStyle: LibraryRowStyle { didSet { defaults.set(libraryRowStyle.rawValue, forKey: "LibraryRowStyle") } }
    var historyDeleteOld: Bool { didSet { defaults.set(historyDeleteOld, forKey: "HistoryDeleteOld") } }
    var historyDays: Int { didSet { defaults.set(historyDays, forKey: "HistoryDays") } }
    var smartHistory: Bool { didSet { defaults.set(smartHistory, forKey: "SmartHistory") } }
    var indexInSpotlight: Bool { didSet { defaults.set(indexInSpotlight, forKey: "IndexInSpotlight") } }
    var precompilePreambles: Bool { didSet { defaults.set(precompilePreambles, forKey: "PrecompilePreambles"); applyFormatCache() } }
    var showMenuBarExtra: Bool { didSet { defaults.set(showMenuBarExtra, forKey: "ShowMenuBarExtra") } }
    var checksForUpdates: Bool { didSet { defaults.set(checksForUpdates, forKey: "ChecksForUpdates") } }
    /// The bar under the editor: compact (mode as a menu, icon buttons) or wide (segmented mode, titled buttons).
    var compactControlBar: Bool { didSet { defaults.set(compactControlBar, forKey: "CompactControlBar") } }
    /// LaTeXiT's "smart history": equations join the history only when used (copied, dragged, exported, added to the library).
    var historyOnlyWhenUsed: Bool { didSet { defaults.set(historyOnlyWhenUsed, forKey: "HistoryOnlyWhenUsed") } }
    /// LaTeXiT's history lock: nothing new is added while paused.
    var historyPaused: Bool { didSet { defaults.set(historyPaused, forKey: "HistoryPaused") } }
    var customEditorColors: Bool { didSet { defaults.set(customEditorColors, forKey: "CustomEditorColors") } }
    var editorTextColor: RGBAColor { didSet { store(editorTextColor, "EditorTextColor") } }
    var editorBackgroundColor: RGBAColor { didSet { store(editorBackgroundColor, "EditorBackgroundColor") } }
    /// New windows keep a `.tex` file in a folder (LaTeXiT's "background file" for new documents).
    var syncNewDocuments: Bool { didSet { defaults.set(syncNewDocuments, forKey: "SyncNewDocuments") } }
    var syncFolder: String { didSet { defaults.set(syncFolder, forKey: "SyncFolder") } }
    var syncPreamble: Bool { didSet { defaults.set(syncPreamble, forKey: "SyncPreamble") } }
    var syncEnvironment: Bool { didSet { defaults.set(syncEnvironment, forKey: "SyncEnvironment") } }
    var syncBody: Bool { didSet { defaults.set(syncBody, forKey: "SyncBody") } }

    // Services
    var serviceRespectsColor: Bool { didSet { defaults.set(serviceRespectsColor, forKey: "ServiceRespectsColor") } }
    var serviceRespectsBaseline: Bool { didSet { defaults.set(serviceRespectsBaseline, forKey: "ServiceRespectsBaseline") } }
    var serviceRespectsPointSize: Bool { didSet { defaults.set(serviceRespectsPointSize, forKey: "ServiceRespectsPointSize") } }
    var servicePointSizeFactor: Double { didSet { defaults.set(servicePointSizeFactor, forKey: "ServicePointSizeFactor") } }
    var serviceUsesHistory: Bool { didSet { defaults.set(serviceUsesHistory, forKey: "ServiceUsesHistory") } }
    var serviceFilters: [ServiceFilter] { didSet { store(serviceFilters, "ServiceFilters") } }

    // Synchronisation of text files
    var syncScripts: [String: ProcessingScript] { didSet { store(syncScripts, "SyncScripts") } }

    private init() {
        LegacyMigration.run()
        defaults.register(defaults: [
            "DefaultMode": LaTeXMode.align.rawValue, "DefaultPointSize": 36.0, "AutomaticHighContrast": false,
            "DoNotClipPreview": false, "ShowBaseline": false, "TypesetWhileTyping": true, "DragFormat": ExportFormat.pdf.rawValue,
            "ExportUsesTemporaryFile": false, "EditorFontName": "SF Mono", "EditorFontSize": 13.0, "SyntaxColoring": true,
            "SpellChecking": false, "TabInsertsSpaces": true, "TabSpaces": 2, "AutocompleteOnBackslash": false,
            "ShowLineNumbers": true, "EncapsulationsEnabled": true, "LibraryRowStyle": 0, "HistoryDeleteOld": false,
            "HistoryDays": 30, "SmartHistory": true, "IndexInSpotlight": true, "PrecompilePreambles": true, "ShowMenuBarExtra": true, "CompactControlBar": true, "ChecksForUpdates": true, "HistoryOnlyWhenUsed": false, "HistoryPaused": false,
            "CustomEditorColors": false, "SyncNewDocuments": false, "SyncPreamble": true, "SyncEnvironment": true, "SyncBody": true, "ServiceRespectsColor": true,
            "ServiceRespectsBaseline": true, "ServiceRespectsPointSize": true, "ServicePointSizeFactor": 1.0,
            "ServiceUsesHistory": false,
        ])
        let d = UserDefaults.standard
        func load<T: Decodable>(_ key: String, _ fallback: T) -> T {
            guard let data = d.data(forKey: key), let value = try? JSONDecoder().decode(T.self, from: data) else { return fallback }
            return value
        }
        defaultMode = LaTeXMode(rawValue: d.integer(forKey: "DefaultMode")) ?? .align
        defaultPointSize = d.double(forKey: "DefaultPointSize")
        defaultColor = load("DefaultColor", .black)
        margins = load("Margins", .zero)
        additionalFiles = d.stringArray(forKey: "AdditionalFiles") ?? []
        preambles = load("Preambles", Preamble.defaults)
        documentPreambleID = load("DocumentPreamble", nil)
        servicePreambleID = load("ServicePreamble", nil)
        bodyTemplates = load("BodyTemplates", BodyTemplate.defaults)
        documentBodyTemplateID = load("DocumentBodyTemplate", nil)
        serviceBodyTemplateID = load("ServiceBodyTemplate", nil)
        configurations = load("Configurations", [CompositionConfiguration.standard])
        configurationID = load("Configuration", nil)
        previewBackground = load("PreviewBackground", .white)
        automaticHighContrast = d.bool(forKey: "AutomaticHighContrast")
        doNotClipPreview = d.bool(forKey: "DoNotClipPreview")
        showBaseline = d.bool(forKey: "ShowBaseline")
        typesetWhileTyping = d.bool(forKey: "TypesetWhileTyping")
        dragFormat = ExportFormat(rawValue: d.integer(forKey: "DragFormat")) ?? .pdf
        exportOptions = load("ExportOptions", ExportOptions())
        exportUsesTemporaryFile = d.bool(forKey: "ExportUsesTemporaryFile")
        editorFontName = d.string(forKey: "EditorFontName") ?? "SF Mono"
        editorFontSize = d.double(forKey: "EditorFontSize")
        syntaxColoring = d.bool(forKey: "SyntaxColoring")
        commandColor = load("CommandColor", RGBAColor(red: 0.16, green: 0.38, blue: 0.86))
        mathColor = load("MathColor", RGBAColor(red: 0.75, green: 0.18, blue: 0.62))
        keywordColor = load("KeywordColor", RGBAColor(red: 0.16, green: 0.38, blue: 0.86))
        commentColor = load("CommentColor", RGBAColor(red: 0, green: 0.5, blue: 0.25))
        spellChecking = d.bool(forKey: "SpellChecking")
        tabInsertsSpaces = d.bool(forKey: "TabInsertsSpaces")
        tabSpaces = d.integer(forKey: "TabSpaces")
        autocompleteOnBackslash = d.bool(forKey: "AutocompleteOnBackslash")
        showLineNumbers = d.bool(forKey: "ShowLineNumbers")
        textShortcuts = load("TextShortcuts", TextShortcut.defaults)
        encapsulationsEnabled = d.bool(forKey: "EncapsulationsEnabled")
        encapsulations = load("Encapsulations", Encapsulation.defaults)
        encapsulationID = load("Encapsulation", nil)
        libraryRowStyle = LibraryRowStyle(rawValue: d.integer(forKey: "LibraryRowStyle")) ?? .imageAndText
        historyDeleteOld = d.bool(forKey: "HistoryDeleteOld")
        historyDays = max(1, d.integer(forKey: "HistoryDays"))
        smartHistory = d.bool(forKey: "SmartHistory")
        indexInSpotlight = d.bool(forKey: "IndexInSpotlight")
        precompilePreambles = d.bool(forKey: "PrecompilePreambles")
        showMenuBarExtra = d.bool(forKey: "ShowMenuBarExtra")
        checksForUpdates = d.bool(forKey: "ChecksForUpdates")
        compactControlBar = d.bool(forKey: "CompactControlBar")
        historyOnlyWhenUsed = d.bool(forKey: "HistoryOnlyWhenUsed")
        historyPaused = d.bool(forKey: "HistoryPaused")
        customEditorColors = d.bool(forKey: "CustomEditorColors")
        editorTextColor = load("EditorTextColor", RGBAColor(red: 0.15, green: 0.15, blue: 0.15))
        editorBackgroundColor = load("EditorBackgroundColor", .white)
        syncNewDocuments = d.bool(forKey: "SyncNewDocuments")
        syncFolder = d.string(forKey: "SyncFolder") ?? (NSHomeDirectory() + "/Documents/TeXsurd")
        syncPreamble = d.bool(forKey: "SyncPreamble")
        syncEnvironment = d.bool(forKey: "SyncEnvironment")
        syncBody = d.bool(forKey: "SyncBody")
        serviceRespectsColor = d.bool(forKey: "ServiceRespectsColor")
        serviceRespectsBaseline = d.bool(forKey: "ServiceRespectsBaseline")
        serviceRespectsPointSize = d.bool(forKey: "ServiceRespectsPointSize")
        servicePointSizeFactor = d.double(forKey: "ServicePointSizeFactor")
        serviceUsesHistory = d.bool(forKey: "ServiceUsesHistory")
        serviceFilters = load("ServiceFilters", ServiceFilter.defaults)
        syncScripts = load("SyncScripts", [:])
    }

    func applyFormatCache() {
        let enabled = precompilePreambles
        Task { await FormatCache.shared.setEnabled(enabled) }
    }

    private func store<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }

    // MARK: Derived values

    var configuration: CompositionConfiguration {
        configurations.first { $0.id == configurationID } ?? configurations.first ?? .standard
    }

    var documentPreamble: Preamble {
        preambles.first { $0.id == documentPreambleID } ?? preambles.first ?? Preamble.defaults[0]
    }

    var servicePreamble: Preamble {
        preambles.first { $0.id == servicePreambleID } ?? documentPreamble
    }

    var documentBodyTemplate: BodyTemplate? { bodyTemplates.first { $0.id == documentBodyTemplateID } }
    var serviceBodyTemplate: BodyTemplate? { bodyTemplates.first { $0.id == serviceBodyTemplateID } }

    var encapsulation: Encapsulation? {
        guard encapsulationsEnabled else { return nil }
        return encapsulations.first { $0.id == encapsulationID } ?? encapsulations.first
    }

    var additionalFileURLs: [URL] { additionalFiles.map { URL(fileURLWithPath: $0) } }

    func editorFont(size: Double? = nil) -> NSFont {
        let size = CGFloat(size ?? editorFontSize)
        if editorFontName == "SF Mono" || editorFontName.isEmpty { return .monospacedSystemFont(ofSize: size, weight: .regular) }
        return NSFont(name: editorFontName, size: size) ?? .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    // MARK: LaTeXiT import

    /// Copies LaTeXiT's preambles, templates, configurations and lists, keeping current ones.
    func importLaTeXiT(_ settings: LaTeXiTSettings) {
        func merge<T>(_ current: inout [T], _ new: [T], same: (T, T) -> Bool) {
            for item in new where !current.contains(where: { same($0, item) }) { current.append(item) }
        }
        merge(&preambles, settings.preambles.map { var p = $0; if p.name == "default" { p.name = "LaTeXiT default" }; return p }) { $0.value == $1.value }
        merge(&bodyTemplates, settings.bodyTemplates) { $0.head == $1.head && $0.tail == $1.tail }
        merge(&configurations, settings.configurations.map { var c = $0; c.name = "LaTeXiT: \(c.name)"; return c }) {
            $0.engine == $1.engine && $0.paths == $1.paths && $0.scripts == $1.scripts && $0.useLoginShell == $1.useLoginShell
        }
        merge(&encapsulations, settings.encapsulations) { $0.template == $1.template }
        merge(&textShortcuts, settings.textShortcuts) { $0.input == $1.input }
        merge(&serviceFilters, settings.serviceFilters) { $0.input == $1.input && $0.output == $1.output }
        if let margins = settings.margins { self.margins = margins }
        for path in settings.additionalFiles where !additionalFiles.contains(path) { additionalFiles.append(path) }
    }
}

extension RGBAColor {
    var swiftUIColor: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha) }
    var nsColor: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }

    init(_ color: Color) {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? .black
        self.init(red: ns.redComponent, green: ns.greenComponent, blue: ns.blueComponent, alpha: ns.alphaComponent)
    }

    init(_ color: NSColor) {
        let ns = color.usingColorSpace(.sRGB) ?? .black
        self.init(red: ns.redComponent, green: ns.greenComponent, blue: ns.blueComponent, alpha: ns.alphaComponent)
    }
}

/// A two-way binding from an `RGBAColor` to a SwiftUI `Color`.
extension Binding where Value == RGBAColor {
    var color: Binding<Color> {
        Binding<Color>(get: { wrappedValue.swiftUIColor }, set: { wrappedValue = RGBAColor($0) })
    }
}
