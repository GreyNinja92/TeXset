import SwiftUI
import TeXsurdCore
import CoreSpotlight
import UniformTypeIdentifiers

/// State shared by every window: history, library, palettes and the editor in front.
@MainActor @Observable
final class AppModel {
    static let shared = AppModel()

    var history = HistoryDocument()
    var library = LibraryDocument()
    var libraryURL: URL
    var palettes: [Palette] = []
    @ObservationIgnored var keywords: [LaTeXKeywords.Keyword] = []
    /// The editor whose window is key; palettes and menus act on it.
    @ObservationIgnored weak var activeEditor: EditorModel?
    var activeEditorID: UUID?
    var offerLaTeXiTImport = false
    var isLoaded = false

    @ObservationIgnored private var saveHistoryTask: Task<Void, Never>?
    @ObservationIgnored private var saveLibraryTask: Task<Void, Never>?

    nonisolated static var supportFolder: URL {
        var folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TeXsurd", isDirectory: true)
        #if DEBUG
        // Test runs keep their history and library apart from yours.
        if let override = ProcessInfo.processInfo.environment["TEXSURD_SUPPORT"] { folder = URL(fileURLWithPath: override) }
        #endif
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    nonisolated static var historyURL: URL { supportFolder.appendingPathComponent("History.eqhist") }
    nonisolated static var defaultLibraryURL: URL { supportFolder.appendingPathComponent("Library.eqlib") }
    nonisolated static var userPalettesFolder: URL {
        let folder = supportFolder.appendingPathComponent("Palettes", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private init() {
        LegacyMigration.run()
        libraryURL = UserDefaults.standard.url(forKey: "LibraryURL") ?? Self.defaultLibraryURL
        let preferences = Preferences.shared
        preferences.applyFormatCache()
        // History and library can be large: decode them off the main thread so the first window
        // appears at once. Anything added before they arrive is kept.
        let libraryURL = libraryURL, deleteOld = preferences.historyDeleteOld, days = preferences.historyDays
        Task.detached(priority: .userInitiated) {
            var history = (try? HistoryDocument.load(from: Self.historyURL)) ?? HistoryDocument()
            if deleteOld { history.removeEntries(olderThan: days) }
            let library = (try? LibraryDocument.load(from: libraryURL)) ?? LibraryDocument()
            await MainActor.run {
                let model = AppModel.shared
                let changedEarly = !model.history.entries.isEmpty || !model.library.items.isEmpty
                model.history.entries = model.history.entries + history.entries.filter { old in !model.history.entries.contains { $0.id == old.id } }
                model.library.items = model.library.items + library.items
                model.isLoaded = true
                if changedEarly { model.saveHistorySoon(); model.saveLibrarySoon() }
                if !model.history.entries.isEmpty || !model.library.items.isEmpty { model.offerLaTeXiTImport = false }
            }
        }
        reloadPalettes()
        if let url = Bundle.main.url(forResource: "latex-keywords", withExtension: "plist") {
            keywords = LaTeXKeywords.load(from: url)
        }
        let asked = UserDefaults.standard.bool(forKey: "OfferedLaTeXiTImport")
        offerLaTeXiTImport = !asked
            && !FileManager.default.fileExists(atPath: Self.historyURL.path)
            && (FileManager.default.fileExists(atPath: LaTeXiTImporter.defaultHistoryURL.path)
                || FileManager.default.fileExists(atPath: LaTeXiTImporter.defaultLibraryURL.path)
                || LaTeXiTSettings.installed() != nil)
    }

    func reloadPalettes() {
        var folders = [Self.userPalettesFolder]
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("Palettes") { folders.insert(bundled, at: 0) }
        palettes = Palette.loadAll(from: folders)
    }

    /// Installs a `.latexpalette` bundle (opened from the Finder or chosen in Settings).
    func installPalette(_ url: URL) throws {
        let destination = Self.userPalettesFolder.appendingPathComponent(url.lastPathComponent)
        if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
        try FileManager.default.copyItem(at: url, to: destination)
        reloadPalettes()
    }

    // MARK: History

    func addToHistory(_ equation: Equation) {
        guard !Preferences.shared.historyPaused else { return }
        history.add(equation, smart: Preferences.shared.smartHistory)
        saveHistorySoon()
        Spotlight.index([equation], domain: "history")
    }

    func saveHistorySoon() {
        guard isLoaded else { return }  // saved once loading finishes
        saveHistoryTask?.cancel()
        let snapshot = history
        saveHistoryTask = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            try? snapshot.write(to: AppModel.historyURL)
        }
    }

    func removeHistory(_ ids: Set<UUID>, includingLocked: Bool = false, undo: UndoManager? = nil) {
        changeHistory(undo, "Delete") { $0.entries.removeAll { ids.contains($0.id) && (includingLocked || !$0.locked) } }
    }

    func clearHistory(undo: UndoManager? = nil) {
        changeHistory(undo, "Clear History") { $0.entries.removeAll { !$0.locked } }
    }

    /// Changes the history so that Edit ▸ Undo can put it back.
    func changeHistory(_ undo: UndoManager?, _ name: String, _ change: (inout HistoryDocument) -> Void) {
        let before = history
        change(&history)
        saveHistorySoon()
        registerHistoryUndo(undo, name, before)
    }

    private func registerHistoryUndo(_ undo: UndoManager?, _ name: String, _ snapshot: HistoryDocument) {
        guard let undo else { return }
        undo.registerUndo(withTarget: self) { model in
            let current = model.history
            model.history = snapshot
            model.saveHistorySoon()
            model.registerHistoryUndo(undo, name, current)
        }
        undo.setActionName(name)
    }

    /// Changes the library so that Edit ▸ Undo can put it back.
    func changeLibrary(_ undo: UndoManager?, _ name: String, _ change: (inout LibraryDocument) -> Void) {
        let before = library
        updateLibrary(change)
        registerLibraryUndo(undo, name, before)
    }

    private func registerLibraryUndo(_ undo: UndoManager?, _ name: String, _ snapshot: LibraryDocument) {
        guard let undo else { return }
        undo.registerUndo(withTarget: self) { model in
            let current = model.library
            model.library = snapshot
            model.saveLibrarySoon()
            model.registerLibraryUndo(undo, name, current)
        }
        undo.setActionName(name)
    }

    // MARK: Library

    func saveLibrarySoon() {
        guard isLoaded else { return }
        saveLibraryTask?.cancel()
        let snapshot = library, url = libraryURL
        saveLibraryTask = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            try? snapshot.write(to: url)
        }
    }

    func updateLibrary(_ change: (inout LibraryDocument) -> Void) {
        change(&library)
        saveLibrarySoon()
    }

    func addToLibrary(_ equations: [Equation], into folder: UUID? = nil) -> [UUID] {
        let items = equations.map { LibraryEntry.equation($0) }
        updateLibrary { $0.insert(items, into: folder) }
        Spotlight.index(equations, domain: "library")
        return items.map(\.id)
    }

    func openLibrary(at url: URL) throws {
        library = try LibraryDocument.load(from: url)
        libraryURL = url
        UserDefaults.standard.set(url, forKey: "LibraryURL")
        Spotlight.reindex(library: library)
    }

    func saveLibrary(as url: URL) throws {
        try library.write(to: url)
        libraryURL = url
        UserDefaults.standard.set(url, forKey: "LibraryURL")
    }

    // MARK: LaTeXiT import

    /// Imports LaTeXiT's history, library and settings. Returns a summary.
    @discardableResult
    func importFromLaTeXiT(history historyURL: URL? = LaTeXiTImporter.defaultHistoryURL,
                           library libraryURL: URL? = LaTeXiTImporter.defaultLibraryURL, settings: Bool = true) -> String {
        var parts: [String] = []
        if let historyURL, FileManager.default.fileExists(atPath: historyURL.path), let store = try? LaTeXiTImporter.read(historyURL) {
            let known = Set(history.entries.map { $0.equation.source + $0.equation.preamble })
            let new = store.history.filter { !known.contains($0.source + $0.preamble) }
            history.entries.append(contentsOf: new.map { HistoryEntry(equation: $0) })
            history.entries.sort { $0.equation.date > $1.equation.date }
            saveHistorySoon()
            parts.append("\(new.count) history \(new.count == 1 ? "entry" : "entries")")
            if !store.library.isEmpty {
                updateLibrary { $0.items.append(.folder("Imported from LaTeXiT History", children: store.library)) }
            }
        }
        if let libraryURL, FileManager.default.fileExists(atPath: libraryURL.path), let store = try? LaTeXiTImporter.read(libraryURL) {
            let count = store.library.reduce(0) { $0 + $1.allEquationItems.count }
            updateLibrary { $0.items.append(.folder("Imported from LaTeXiT", children: store.library)) }
            parts.append("\(count) library \(count == 1 ? "equation" : "equations")")
        }
        if settings, let installed = LaTeXiTSettings.installed() {
            Preferences.shared.importLaTeXiT(installed)
            parts.append("settings")
        }
        Spotlight.reindex(library: library)
        return parts.isEmpty ? "Nothing to import was found." : "Imported " + parts.joined(separator: ", ") + "."
    }
}

/// Library and history equations in Spotlight, so a search for their LaTeX finds them.
/// (LaTeXiT shipped a Spotlight importer plug-in; Core Spotlight replaces it.)
enum Spotlight {
    static let domainPrefix = "dev.texsurd."

    @MainActor
    static func index(_ equations: [Equation], domain: String) {
        guard Preferences.shared.indexInSpotlight, !equations.isEmpty else { return }
        Task.detached(priority: .background) { indexNow(equations, domain: domain) }
    }

    nonisolated static func indexNow(_ equations: [Equation], domain: String) {
        let items = equations.map { equation in
            let attributes = CSSearchableItemAttributeSet(contentType: .pdf)
            attributes.title = equation.title.isEmpty ? equation.summary : equation.title
            attributes.contentDescription = equation.source
            attributes.keywords = ["LaTeX", "equation"]
            attributes.thumbnailData = PDFTools.image(from: equation.pdfData, scale: 1, background: .white)
                .flatMap { PDFTools.encode($0, type: .png, dpi: 72) }
            return CSSearchableItem(uniqueIdentifier: equation.id.uuidString, domainIdentifier: domainPrefix + domain, attributeSet: attributes)
        }
        CSSearchableIndex.default().indexSearchableItems(items)
    }

    @MainActor
    static func reindex(library: LibraryDocument) {
        CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [domainPrefix + "library"]) { _ in
            Task { @MainActor in index(library.flattened().compactMap(\.equation), domain: "library") }
        }
    }

    static func removeAll() {
        CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [domainPrefix + "library", domainPrefix + "history"])
    }
}

/// TeXsurd was called TeXset until 0.2, and EquationStudio before that: brings their history,
/// library and settings over, once.
enum LegacyMigration {
    nonisolated(unsafe) private static var done = false

    static func run() {
        guard !done else { return }
        done = true
        // The newer name first: what it already brought over from the older one comes along.
        bringOver("TeXset", domain: "dev.texset.TeXset")
        bringOver("EquationStudio", domain: "dev.equationstudio.EquationStudio")
    }

    private static func bringOver(_ name: String, domain: String) {
        let defaults = UserDefaults.standard, key = "MigratedFrom" + name
        guard !defaults.bool(forKey: key) else { return }

        // Settings.
        if let old = defaults.persistentDomain(forName: domain) {
            for (key, value) in old where defaults.object(forKey: key) == nil && !key.hasPrefix("NSWindow") && !key.hasPrefix("NSSplitView") {
                defaults.set(value, forKey: key)
            }
        }
        defaults.set(true, forKey: key)

        // History and library.
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let oldFolder = support.appendingPathComponent(name, isDirectory: true)
        let newFolder = support.appendingPathComponent("TeXsurd", isDirectory: true)
        let manager = FileManager.default
        if manager.fileExists(atPath: oldFolder.path) {
            try? manager.createDirectory(at: newFolder, withIntermediateDirectories: true)
            for name in (try? manager.contentsOfDirectory(atPath: oldFolder.path)) ?? [] {
                let target = newFolder.appendingPathComponent(name)
                if !manager.fileExists(atPath: target.path) {
                    try? manager.copyItem(at: oldFolder.appendingPathComponent(name), to: target)
                }
            }
        }
        // A library saved in the old folder now lives in the new one.
        if let url = defaults.url(forKey: "LibraryURL"), url.path.hasPrefix(oldFolder.path + "/") {
            defaults.set(URL(fileURLWithPath: newFolder.path + url.path.dropFirst(oldFolder.path.count)), forKey: "LibraryURL")
        }
    }
}
