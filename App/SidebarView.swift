import SwiftUI
import TeXsurdCore
import UniformTypeIdentifiers

enum SidebarTab: String, CaseIterable, Identifiable {
    case history, library
    var id: String { rawValue }
    var title: String { self == .history ? "History" : "Library" }
}

extension UTType {
    static let libraryItems = UTType(exportedAs: "dev.texsurd.library-items")
}

/// Rendered equations for lists, cached.
@MainActor
enum Thumbnails {
    private static let cache = NSCache<NSString, NSImage>()

    /// A bitmap at Retina resolution: drawing a PDF on every scroll frame is much slower.
    static func image(for equation: Equation) -> NSImage? {
        let key = "\(equation.id)-\(equation.pdfData.count)" as NSString
        if let image = cache.object(forKey: key) { return image }
        guard !equation.pdfData.isEmpty, let box = PDFTools.mediaBox(of: equation.pdfData) else { return nil }
        // Rows show equations at most 180 points wide or 90 high.
        let fit = min(1, 180 / max(box.width, 1), 90 / max(box.height, 1))
        guard let cgImage = PDFTools.image(from: equation.pdfData, scale: fit * 2, background: nil) else { return nil }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: box.width * fit, height: box.height * fit))
        cache.setObject(image, forKey: key)
        return image
    }
}

struct EquationThumbnail: View {
    var equation: Equation
    var maxHeight: CGFloat
    var fill = false

    var body: some View {
        if let image = Thumbnails.image(for: equation) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: fill ? .infinity : min(image.size.width, 160), maxHeight: min(image.size.height, maxHeight),
                       alignment: .leading)
                .padding(5)
                .background(equation.backgroundColor?.swiftUIColor ?? Color.white, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .shadow(color: .black.opacity(0.12), radius: 1.5, y: 0.5)
        } else {
            Image(systemName: "function").frame(width: 30, height: maxHeight)
        }
    }
}

struct SidebarView: View {
    @Binding var tab: SidebarTab
    var editor: EditorModel

    var body: some View {
        VStack(spacing: 0) {
            Picker("Show", selection: $tab) {
                ForEach(SidebarTab.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(8)
            switch tab {
            case .history: HistoryList(editor: editor)
            case .library: LibraryList(editor: editor)
            }
        }
    }
}

/// Re-typesets equations with the current settings (LaTeXiT's "Relatexize").
@MainActor
enum Retypesetter {
    static func request(for equation: Equation) -> TypesetRequest {
        let preferences = Preferences.shared
        return TypesetRequest(preamble: equation.preamble, body: equation.source, mode: equation.mode,
                                     pointSize: equation.pointSize, color: equation.color, backgroundColor: equation.backgroundColor,
                                     title: equation.title, margins: preferences.margins, configuration: preferences.configuration,
                                     additionalFiles: preferences.additionalFileURLs,
                                     invisibleGraphicsMetadata: preferences.exportOptions.pdfInvisibleGraphicsMetadata)
    }

    static func retypeset(_ equation: Equation) async -> Equation? {
        await retypeset([equation]).first ?? nil
    }

    /// Re-typesets several equations in parallel, keeping their ids and dates.
    static func retypeset(_ equations: [Equation]) async -> [Equation?] {
        let requests = equations.map(request(for:))
        let results = await Typesetter.shared.typesetAll(requests)
        return zip(zip(equations, requests), results).map { pair, result in
            let (equation, request) = pair
            guard var updated = result?.equation(for: request) else { return nil }
            updated.id = equation.id
            updated.date = equation.date
            return updated
        }
    }
}

/// Saves equations to a folder, one file each, in the drag format.
@MainActor
enum BatchExport {
    static func run(_ equations: [Equation], message: @escaping (String) -> Void) {
        guard !equations.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        panel.message = "Equations are saved as \(Preferences.shared.dragFormat.title)."
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let format = Preferences.shared.dragFormat
        let exporter = Pasteboard.exporter()
        Task {
            var count = 0
            for (index, equation) in equations.enumerated() {
                let base = equation.title.isEmpty ? "equation-\(index + 1)" : equation.title.replacingOccurrences(of: "/", with: "-")
                var url = folder.appendingPathComponent("\(base).\(format.fileExtension)")
                var suffix = 2
                while FileManager.default.fileExists(atPath: url.path) {
                    url = folder.appendingPathComponent("\(base)-\(suffix).\(format.fileExtension)"); suffix += 1
                }
                guard let data = try? await exporter.data(for: equation, format: format) else { continue }
                if format == .rtfd, let wrapper = FileWrapper(serializedRepresentation: data) {
                    try? wrapper.write(to: url, options: .atomic, originalContentsURL: nil)
                } else {
                    try? data.write(to: url)
                }
                count += 1
            }
            message("Exported \(count) \(count == 1 ? "equation" : "equations").")
        }
    }
}

// MARK: - History

struct HistoryList: View {
    var editor: EditorModel
    @Bindable private var app = AppModel.shared
    @State private var selection = Set<UUID>()
    @State private var search = ""
    @State private var confirmClear = false
    @State private var busy = false
    @AppStorage("HistoryPreview") private var showPreview = false
    @Bindable private var preferences = Preferences.shared
    @Environment(\.openWindow) private var openWindow
    @Environment(\.undoManager) private var undoManager

    var entries: [HistoryEntry] {
        guard !search.isEmpty else { return app.history.entries }
        return app.history.entries.filter {
            $0.equation.source.localizedCaseInsensitiveContains(search) || $0.equation.title.localizedCaseInsensitiveContains(search)
        }
    }

    var selectedEquations: [Equation] {
        app.history.entries.filter { selection.contains($0.id) }.map(\.equation)
    }

    /// Entries grouped by day: Today, Yesterday, This Week, then by month.
    var sections: [(title: String, entries: [HistoryEntry])] {
        let calendar = Calendar.current
        let now = Date()
        var result: [(title: String, entries: [HistoryEntry])] = []
        func title(for date: Date) -> String {
            if calendar.isDateInToday(date) { return "Today" }
            if calendar.isDateInYesterday(date) { return "Yesterday" }
            if let days = calendar.dateComponents([.day], from: date, to: now).day, days < 7 { return "This Week" }
            return date.formatted(.dateTime.month(.wide).year())
        }
        for entry in entries {
            let name = title(for: entry.equation.date)
            if result.last?.title == name { result[result.count - 1].entries.append(entry) } else { result.append((name, [entry])) }
        }
        return result
    }

    var body: some View {
        VStack(spacing: 0) {
            List(selection: $selection) {
                ForEach(sections, id: \.title) { section in
                    Section(section.title) {
                        ForEach(section.entries) { entry in
                            HistoryRow(entry: entry)
                                .tag(entry.id)
                                .draggable(containerItemID: entry.id)
                        }
                    }
                }
            }
            .debugSelectAll($selection) { Set(app.history.entries.map(\.id)) }
            .dragContainer(for: EquationDrag.self, itemID: \.rowID) { (ids: [UUID]) in dragPayload(ids) }
            .dragContainerSelection(Array(selection))
            .contextMenu(forSelectionType: UUID.self) { ids in
                menu(for: ids)
            } primaryAction: { ids in
                if let entry = app.history.entries.first(where: { ids.contains($0.id) }) { editor.load(entry.equation) }
            }
            .onDeleteCommand { app.removeHistory(selection, undo: undoManager) }
            .onCopyCommand { copyProviders() }
            .onCutCommand {
                let providers = copyProviders()
                app.removeHistory(selection, includingLocked: true, undo: undoManager)
                return providers
            }
            .onPasteCommand(of: [.equations, .pdf, .fileURL, .rtfd]) { _ in paste() }
            .overlay {
                if app.history.entries.isEmpty {
                    ContentUnavailableView("No History", systemImage: "clock",
                                           description: Text("Every equation you typeset is kept here."))
                } else if entries.isEmpty {
                    ContentUnavailableView.search(text: search)
                }
            }
            if showPreview { PreviewPanel(equation: selectedEquations.first) }
            Divider()
            HStack(spacing: 6) {
                TextField("Search", text: $search).textFieldStyle(.roundedBorder)
                if busy { ProgressView().controlSize(.small) }
                Menu {
                    Toggle("Pause History", isOn: $preferences.historyPaused)
                    Toggle("Show Preview", isOn: $showPreview)
                    Divider()
                    Button("Export Selection as Files…") { BatchExport.run(selectedEquations) { editor.message = $0 } }
                        .disabled(selection.isEmpty)
                    Button("Save Selection As…") { saveAs(selectionOnly: true) }.disabled(selection.isEmpty)
                    Button("Save History As…") { saveAs(selectionOnly: false) }
                    Button("Add History File…") { open(replace: false) }
                    Button("Replace History with File…") { open(replace: true) }
                    Button("Import LaTeXiT History…") { importLaTeXiT() }
                    Divider()
                    Button("Clear History…", role: .destructive) { confirmClear = true }
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize()
                    .accessibilityLabel("History actions")
            }
            .padding(8)
        }
        .confirmationDialog("Clear the history?", isPresented: $confirmClear) {
            Button("Clear History", role: .destructive) { app.clearHistory(undo: undoManager) }
        } message: {
            Text("Locked entries are kept.")
        }
    }

    @ViewBuilder
    func menu(for ids: Set<UUID>) -> some View {
        let equations = app.history.entries.filter { ids.contains($0.id) }.map(\.equation)
        if let first = equations.first {
            Button("Open in This Window") { editor.load(first) }
            Button("Open in New Window") { for equation in equations { openWindow(value: EditorSeed.equation(equation)) } }
            Menu("Copy As") {
                ForEach(ExportFormat.allCases) { format in
                    Button(format.title) { Task { try? await Pasteboard.write(equations, format: format, to: .general) } }
                }
            }
            Button("Add to Library") { _ = app.addToLibrary(equations) }
            Button("Export…") { BatchExport.run(equations) { editor.message = $0 } }
            Divider()
            let locked = app.history.entries.filter { ids.contains($0.id) }.allSatisfy(\.locked)
            Button(locked ? "Unlock" : "Lock") {
                for index in app.history.entries.indices where ids.contains(app.history.entries[index].id) {
                    app.history.entries[index].locked = !locked
                }
                app.saveHistorySoon()
            }
            Button("Typeset Again") { retypeset(ids) }
            Divider()
            Button("Delete", role: .destructive) { app.removeHistory(ids, includingLocked: true, undo: undoManager) }
        }
    }

    func retypeset(_ ids: Set<UUID>) {
        busy = true
        let entries = app.history.entries.filter { ids.contains($0.id) }
        Task {
            let updated = await Retypesetter.retypeset(entries.map(\.equation))
            for (entry, equation) in zip(entries, updated) {
                if let equation, let index = app.history.entries.firstIndex(where: { $0.id == entry.id }) {
                    app.history.entries[index].equation = equation
                }
            }
            app.saveHistorySoon()
            busy = false
        }
    }

    func copyProviders() -> [NSItemProvider] {
        let equations = selectedEquations
        guard !equations.isEmpty else { return [] }
        editor.markUsed()
        return equations.map { Pasteboard.itemProvider(for: [$0], format: Preferences.shared.dragFormat, includeText: true) }
    }

    /// The dragged rows in list order, one file each.
    func dragPayload(_ ids: [UUID]) -> [EquationDrag] {
        EquationDrag.payloads(app.history.entries.filter { ids.contains($0.id) })
    }

    func paste() {
        let equations = Pasteboard.equations(from: .general)
        guard !equations.isEmpty else { return }
        Task {
            var ready: [Equation] = []
            for equation in equations {
                if equation.pdfData.isEmpty, let typeset = await Retypesetter.retypeset(equation) { ready.append(typeset) } else { ready.append(equation) }
            }
            app.changeHistory(undoManager, "Paste") { history in
                for equation in ready.reversed() { var e = equation; e.id = UUID(); history.entries.insert(HistoryEntry(equation: e), at: 0) }
            }
        }
    }

    /// TeXsurd's own history file, or LaTeXiT's property list (its "XML (Property list)" format).
    func saveAs(selectionOnly: Bool) {
        let panel = NSSavePanel()
        let formats = SaveFormatState(options: [("TeXsurd History", "eqhist"), ("LaTeXiT Property List", "plist")])
        panel.accessoryView = formats.accessory(for: panel)
        formats.apply(to: panel)
        panel.nameFieldStringValue = selectionOnly ? "Selected Equations" : "History"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let entries = selectionOnly ? app.history.entries.filter { selection.contains($0.id) } : app.history.entries
        do {
            if url.pathExtension == "plist" {
                try Interchange.historyPlist(entries.map(\.equation)).write(to: url, options: .atomic)
            } else {
                try HistoryDocument(entries: entries).write(to: url)
            }
            editor.message = "Saved \(entries.count) \(entries.count == 1 ? "equation" : "equations")."
        } catch {
            editor.message = error.localizedDescription
        }
    }

    func open(replace: Bool) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["eqhist", "latexhist", "plist"].compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var incoming: [HistoryEntry] = []
        if url.pathExtension == "latexhist" {
            incoming = ((try? LaTeXiTImporter.read(url))?.history ?? []).map { HistoryEntry(equation: $0) }
        } else if url.pathExtension == "plist", let data = try? Data(contentsOf: url), let equations = Interchange.historyEquations(fromPlist: data) {
            incoming = equations.map { HistoryEntry(equation: $0) }
        } else if let other = try? HistoryDocument.load(from: url) {
            incoming = other.entries
        }
        guard !incoming.isEmpty else { editor.message = "No equations were found in “\(url.lastPathComponent)”."; return }
        app.changeHistory(undoManager, replace ? "Replace History" : "Add History") { history in
            if replace { history.entries = [] }
            history.entries.append(contentsOf: incoming.filter { entry in !history.entries.contains { $0.id == entry.id } })
            history.entries.sort { $0.equation.date > $1.equation.date }
        }
        editor.message = "\(replace ? "Replaced the history with" : "Added") \(incoming.count) \(incoming.count == 1 ? "equation" : "equations")."
    }

    func importLaTeXiT() {
        editor.message = app.importFromLaTeXiT(history: LaTeXiTImporter.defaultHistoryURL, library: nil, settings: false)
    }
}

struct HistoryRow: View {
    var entry: HistoryEntry
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            EquationThumbnail(equation: entry.equation, maxHeight: 44)
            HStack(spacing: 6) {
                Text(entry.equation.summary).lineLimit(1).truncationMode(.tail)
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if entry.locked { Image(systemName: "lock.fill").foregroundStyle(.secondary).accessibilityLabel("Locked") }
                Text(entry.equation.date, format: .dateTime.hour().minute()).foregroundStyle(.tertiary)
            }
            .font(.caption2)
        }
        .padding(.vertical, 4)
        .help(entry.equation.source)
    }
}

// MARK: - Library

struct LibraryList: View {
    var editor: EditorModel
    @Bindable private var app = AppModel.shared
    @Bindable private var preferences = Preferences.shared
    @State private var selection = Set<UUID>()
    @State private var search = ""
    @State private var renaming: LibraryEntry?
    @State private var newName = ""
    @State private var showComments = false
    @State private var busy = false
    @State private var dropTarget: UUID?
    @State private var listHeight: CGFloat = 0
    @State private var texImport: TeXImport?
    @AppStorage("LibraryPreview") private var showPreview = false
    @Environment(\.openWindow) private var openWindow
    @Environment(\.undoManager) private var undoManager

    var items: [LibraryEntry] { app.library.filtered(search) }

    var selectedItems: [LibraryEntry] { app.library.flattened().filter { selection.contains($0.id) } }
    var selectedEquations: [Equation] { selectedItems.flatMap(\.allEquationItems).compactMap(\.equation) }

    var body: some View {
        VStack(spacing: 0) {
            List(selection: $selection) {
                OutlineGroup(items, children: \.children) { item in
                    LibraryRow(item: item, style: preferences.libraryRowStyle, isDropTarget: dropTarget == item.id)
                        .tag(item.id)
                        .draggable(containerItemID: item.id)
                        .onDrop(of: [.libraryItems, .equations, .fileURL], isTargeted: Binding(
                            get: { dropTarget == item.id }, set: { dropTarget = $0 ? item.id : (dropTarget == item.id ? nil : dropTarget) })) { providers in
                            drop(providers, onto: item)
                        }
                }
                // A blank last row takes drops below the items: `onDrop` on the list itself never fires there.
                Color.clear
                    .frame(height: app.library.items.isEmpty ? max(120, listHeight - 30) : 120)
                    .contentShape(Rectangle())
                    .listRowSeparator(.hidden)
                    .selectionDisabled()
                    .accessibilityHidden(true)
                    .onDrop(of: [.libraryItems, .equations, .fileURL], isTargeted: nil) { providers in drop(providers, onto: nil) }
            }
            .debugSelectAll($selection) { Set(app.library.items.map(\.id)) }
            .dragContainer(for: EquationDrag.self, itemID: \.rowID) { (ids: [UUID]) in dragPayload(ids) }
            .dragContainerSelection(Array(selection))
            .contextMenu(forSelectionType: UUID.self) { ids in
                menu(for: ids)
            } primaryAction: { ids in
                if let id = ids.first, let item = app.library.item(id), let equation = item.equation { editor.load(equation) }
            }
            .onDeleteCommand { app.changeLibrary(undoManager, "Delete") { $0.remove(selection) } }
            .onCopyCommand { copyProviders() }
            .onCutCommand {
                let providers = copyProviders()
                app.changeLibrary(undoManager, "Cut") { $0.remove(selection) }
                return providers
            }
            .onPasteCommand(of: [.equations, .pdf, .fileURL, .rtfd]) { _ in paste() }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
            .overlay {
                if app.library.items.isEmpty {
                    ContentUnavailableView("Empty Library", systemImage: "books.vertical",
                                           description: Text("Keep equations here: drag them from the history or the preview, or click Add to Library."))
                        .allowsHitTesting(false)
                } else if items.isEmpty {
                    ContentUnavailableView.search(text: search)
                }
            }
            if showPreview { PreviewPanel(equation: selectedEquations.first) }
            if showComments { comments }
            Divider()
            HStack(spacing: 6) {
                TextField("Search", text: $search).textFieldStyle(.roundedBorder)
                if busy { ProgressView().controlSize(.small) }
                Button { newFolder() } label: { Image(systemName: "folder.badge.plus") }
                    .buttonStyle(.borderless).help("New folder").accessibilityLabel("New folder")
                Menu {
                    Button("Add Current Equation") { if let equation = editor.equation { _ = app.addToLibrary([equation], into: targetFolder) } }
                        .disabled(editor.equation == nil)
                    Button("New Folder") { newFolder() }
                    Toggle("Show Comments", isOn: $showComments)
                    Picker("Rows", selection: $preferences.libraryRowStyle) {
                        ForEach(LibraryRowStyle.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("Show Preview", isOn: $showPreview)
                    Divider()
                    Button("Import Equations from a LaTeX Document…") { chooseTeXDocument() }
                    Button("Import Library File…") { importFile(replace: false) }
                    Button("Replace Library with File…") { importFile(replace: true) }
                    Button("Import LaTeXiT Library…") { importLaTeXiT() }
                    Divider()
                    Button("Export Selection…") { exportLibrary(selectionOnly: true) }.disabled(selection.isEmpty)
                    Button("Export Library…") { exportLibrary(selectionOnly: false) }
                    Divider()
                    Button("Open Library…") { openLibrary() }
                    Button("Save Library As…") { saveLibraryAs() }
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize()
                    .accessibilityLabel("Library actions")
            }
            .padding(8)
        }
        .sheet(item: $texImport) { importing in
            TeXImportSheet(importing: importing) { equations in
                let folder = LibraryEntry.folder(importing.url.deletingPathExtension().lastPathComponent,
                                                 children: equations.map { LibraryEntry.equation($0) })
                app.changeLibrary(undoManager, "Import") { $0.insert([folder], into: nil) }
                editor.message = "Imported \(equations.count) \(equations.count == 1 ? "equation" : "equations")."
            }
        }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") {
                if let item = renaming { app.changeLibrary(undoManager, "Rename") { $0.update(item.id) { $0.name = newName } } }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
    }

    var targetFolder: UUID? {
        guard let id = selection.first, let item = app.library.item(id) else { return nil }
        return item.isFolder ? id : app.library.parent(of: id)
    }

    var comments: some View {
        VStack(alignment: .leading, spacing: 4) {
            Divider()
            if let id = selection.first, selection.count == 1, let item = app.library.item(id) {
                Text("Comment").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                TextEditor(text: Binding(get: { app.library.item(id)?.comment ?? "" },
                                         set: { value in app.updateLibrary { $0.update(id) { $0.comment = value } } }))
                    .font(.callout)
                    .frame(height: 70)
                    .id(item.id)
            } else {
                Text("Select one item to edit its comment.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 8).padding(.top, 4)
    }

    @ViewBuilder
    func menu(for ids: Set<UUID>) -> some View {
        let items = app.library.flattened().filter { ids.contains($0.id) }
        let equations = items.flatMap(\.allEquationItems).compactMap(\.equation)
        if let first = items.first {
            if let equation = first.equation {
                Button("Open in This Window") { editor.load(equation) }
                Button("Open Linked in New Window") { openWindow(value: EditorSeed.libraryItem(first.id)) }
                    .help("Typesetting in that window updates this library item")
            }
            if !equations.isEmpty {
                Menu("Copy As") {
                    ForEach(ExportFormat.allCases) { format in
                        Button(format.title) { Task { try? await Pasteboard.write(equations, format: format, to: .general) } }
                    }
                }
                Button("Export…") { BatchExport.run(equations) { editor.message = $0 } }
                Button("Typeset Again") { retypeset(items) }
            }
            Divider()
            Button("Rename…") { newName = first.name.isEmpty ? first.displayName : first.name; renaming = first }
            Button("New Folder") { selection = ids; newFolder() }
            if let equation = editor.equation, first.equation != nil, items.count == 1 {
                Button("Replace with Current Equation") {
                    app.updateLibrary { $0.update(first.id) { item in var e = equation; e.id = item.equation?.id ?? e.id; item.equation = e } }
                }
            }
            Divider()
            Button("Delete", role: .destructive) { app.changeLibrary(undoManager, "Delete") { $0.remove(ids) } }
        } else {
            Button("New Folder") { newFolder() }
        }
    }

    func copyProviders() -> [NSItemProvider] {
        let equations = selectedEquations
        guard !equations.isEmpty else { return [] }
        return equations.map { Pasteboard.itemProvider(for: [$0], format: Preferences.shared.dragFormat, includeText: true) }
    }

    func paste() {
        let equations = Pasteboard.equations(from: .general)
        guard !equations.isEmpty else { return }
        let folder = targetFolder
        Task {
            var ready: [Equation] = []
            for equation in equations {
                var e = equation
                if e.pdfData.isEmpty, let typeset = await Retypesetter.retypeset(e) { e = typeset }
                e.id = UUID()
                ready.append(e)
            }
            app.changeLibrary(undoManager, "Paste") { $0.insert(ready.map { LibraryEntry.equation($0) }, into: folder) }
        }
    }

    func chooseTeXDocument() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.tex, .plainText]
        panel.message = "Choose a LaTeX document; its equations can be added to the library."
        guard panel.runModal() == .OK, let url = panel.url,
              let text = (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, encoding: .isoLatin1)) else { return }
        let found = Interchange.equations(inDocument: text)
        guard !found.equations.isEmpty else { editor.message = "No equations were found in “\(url.lastPathComponent)”."; return }
        texImport = TeXImport(url: url, preamble: found.preamble, equations: found.equations)
    }

    /// TeXsurd's library, or LaTeXiT's property list or library database.
    func importFile(replace: Bool) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["eqlib", "plist", "library", "latexlib"].compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var items: [LibraryEntry] = []
        switch url.pathExtension {
        case "latexlib": items = (try? LaTeXiTImporter.read(url))?.library ?? []
        case "eqlib": items = (try? LibraryDocument.load(from: url))?.items ?? []
        default: items = (try? Data(contentsOf: url)).flatMap(Interchange.libraryEntries(fromPlist:)) ?? []
        }
        guard !items.isEmpty else { editor.message = "No library items were found in “\(url.lastPathComponent)”."; return }
        app.changeLibrary(undoManager, replace ? "Replace Library" : "Import") { library in
            if replace { library.items = items } else { library.insert(items, into: nil) }
        }
    }

    /// LaTeX source (as LaTeXiT exports it), LaTeXiT's property list, or a TeXsurd library.
    func exportLibrary(selectionOnly: Bool) {
        let items = selectionOnly ? LibraryDocument.cover(selection, in: app.library.items) : app.library.items
        let panel = NSSavePanel()
        let state = LibraryExportState()
        let accessory = NSHostingView(rootView: LibraryExportAccessory(state: state, panel: panel))
        accessory.frame = NSRect(x: 0, y: 0, width: 460, height: 96)
        panel.accessoryView = accessory
        state.apply(to: panel)
        panel.nameFieldStringValue = selectionOnly ? "Selected Equations" : "Library"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            switch state.format {
            case .tex:
                let options = Interchange.TeXExportOptions(commentedPreambles: state.commentedPreambles, userComments: state.userComments,
                                                           ignoreTitleHierarchy: state.ignoreTitleHierarchy)
                try Interchange.librarySource(items, options: options).write(to: url, atomically: true, encoding: .utf8)
            case .plist:
                try Interchange.libraryPlist(items).write(to: url, options: .atomic)
            case .eqlib:
                try LibraryDocument(items: items).write(to: url)
            }
            editor.message = "Exported “\(url.lastPathComponent)”."
        } catch {
            editor.message = error.localizedDescription
        }
    }

    func newFolder() {
        let folder = LibraryEntry.folder("New Folder")
        app.changeLibrary(undoManager, "New Folder") { $0.insert([folder], into: targetFolder) }
        selection = [folder.id]
        newName = "New Folder"
        renaming = folder
    }

    /// The dragged items in library order: a file for each equation, a folder of files for each folder.
    func dragPayload(_ ids: [UUID]) -> [EquationDrag] {
        EquationDrag.payloads(LibraryDocument.cover(Set(ids), in: app.library.items))
    }

    /// Moves library items, or adds dropped equations, into a folder or before an equation.
    func drop(_ providers: [NSItemProvider], onto target: LibraryEntry?) -> Bool {
        dropTarget = nil
        let library = app.library
        let folder: UUID?, index: Int?
        if let target {
            if target.isFolder {
                folder = target.id
                index = nil
            } else {
                let parent = library.parent(of: target.id)
                folder = parent
                let siblings = parent.flatMap { library.item($0)?.children } ?? library.items
                index = siblings.firstIndex { $0.id == target.id }
            }
        } else {
            folder = nil
            index = nil
        }
        // Read the drag pasteboard: for drags of several rows SwiftUI's providers list no types.
        let pasteboard = NSPasteboard(name: .drag)
        let ids = (pasteboard.pasteboardItems ?? []).compactMap { item in
            item.data(forType: NSPasteboard.PasteboardType(UTType.libraryItems.identifier))
                .flatMap { UUID(uuidString: String(decoding: $0, as: UTF8.self)) }
        }
        if !ids.isEmpty {
            app.changeLibrary(undoManager, "Move") { $0.move(ids, into: folder, at: index) }
            return true
        }
        if pasteboard.types?.contains(.equations) == true {
            let fresh = Pasteboard.equations(from: pasteboard).map { var e = $0; e.id = UUID(); return LibraryEntry.equation(e) }
            guard !fresh.isEmpty else { return false }
            app.changeLibrary(undoManager, "Add to Library") { $0.insert(fresh, into: folder, at: index) }
            return true
        }
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        for provider in fileProviders {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url, let data = try? Data(contentsOf: url),
                      let metadata = MetadataCodec.read(data, type: UTType(filenameExtension: url.pathExtension)) else { return }
                let isPDF = url.pathExtension.lowercased() == "pdf"
                Task { @MainActor in
                    var equation = metadata.equation(pdfData: isPDF ? data : Data())
                    if equation.pdfData.isEmpty, let typeset = await Retypesetter.retypeset(equation) { equation = typeset }
                    app.updateLibrary { $0.insert([LibraryEntry.equation(equation, name: url.deletingPathExtension().lastPathComponent)], into: folder, at: index) }
                }
            }
        }
        return !fileProviders.isEmpty
    }

    func retypeset(_ items: [LibraryEntry]) {
        busy = true
        let targets = items.flatMap(\.allEquationItems).filter { $0.equation != nil }
        Task {
            let updated = await Retypesetter.retypeset(targets.compactMap(\.equation))
            app.updateLibrary { library in
                for (item, equation) in zip(targets, updated) {
                    if let equation { library.update(item.id) { $0.equation = equation } }
                }
            }
            busy = false
        }
    }

    func openLibrary() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "eqlib") ?? .data, UTType(filenameExtension: "latexlib") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if url.pathExtension == "latexlib" {
            editor.message = app.importFromLaTeXiT(history: nil, library: url, settings: false)
        } else {
            do { try app.openLibrary(at: url) } catch { editor.message = error.localizedDescription }
        }
    }

    func saveLibraryAs() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "eqlib") ?? .data]
        panel.nameFieldStringValue = "Library.eqlib"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try app.saveLibrary(as: url) } catch { editor.message = error.localizedDescription }
    }

    func importLaTeXiT() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "latexlib") ?? .data, UTType(filenameExtension: "library") ?? .data]
        panel.directoryURL = LaTeXiTImporter.defaultLibraryURL.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        editor.message = app.importFromLaTeXiT(history: nil, library: url, settings: false)
    }
}

struct LibraryRow: View {
    var item: LibraryEntry
    var style: LibraryRowStyle
    var isDropTarget: Bool

    var body: some View {
        Group {
            if let equation = item.equation {
                switch style {
                case .imageAndText:
                    HStack(spacing: 8) {
                        EquationThumbnail(equation: equation, maxHeight: 36)
                        Text(item.displayName).lineLimit(1).font(.callout)
                    }
                case .largeImage:
                    EquationThumbnail(equation: equation, maxHeight: 90)
                case .adjustedImage:
                    EquationThumbnail(equation: equation, maxHeight: 60, fill: true)
                }
            } else {
                Label(item.displayName, systemImage: "folder")
            }
        }
        // The whole row takes drops, not just its label.
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .padding(.vertical, 2)
        .background(isDropTarget ? Color.accentColor.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 4))
        .help(item.comment.isEmpty ? (item.equation?.source ?? item.displayName) : item.comment)
    }
}

// MARK: - Preview panel

/// A larger view of the selected equation under the list (LaTeXiT's preview panel).
struct PreviewPanel: View {
    var equation: Equation?

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            ZStack {
                CanvasBackground()
                if let equation, let image = Thumbnails.image(for: equation) {
                    Image(nsImage: image)
                        .resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                        .frame(maxWidth: image.size.width * 1.6, maxHeight: image.size.height * 1.6)
                        .padding(10)
                        .background(equation.backgroundColor?.swiftUIColor ?? .white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .shadow(color: .black.opacity(0.15), radius: 4, y: 1)
                        .padding(12)
                } else {
                    Text("Select an equation").font(.callout).foregroundStyle(.secondary)
                }
            }
            .frame(height: 140)
        }
    }
}

// MARK: - Save panels with formats

/// A format menu for save panels that sets the file extension.
@MainActor @Observable
final class SaveFormatState {
    let options: [(String, String)]
    var selected: Int = 0
    init(options: [(String, String)]) { self.options = options }

    func apply(to panel: NSSavePanel) {
        panel.allowedContentTypes = [UTType(filenameExtension: options[selected].1) ?? .data]
    }

    func accessory(for panel: NSSavePanel) -> NSView {
        let view = NSHostingView(rootView: SaveFormatAccessory(state: self, panel: panel))
        view.frame = NSRect(x: 0, y: 0, width: 360, height: 44)
        return view
    }
}

struct SaveFormatAccessory: View {
    @Bindable var state: SaveFormatState
    var panel: NSSavePanel
    var body: some View {
        Picker("Format:", selection: $state.selected) {
            ForEach(state.options.indices, id: \.self) { Text(state.options[$0].0).tag($0) }
        }
        .fixedSize()
        .padding(10)
        .onChange(of: state.selected) { state.apply(to: panel) }
    }
}

@MainActor @Observable
final class LibraryExportState {
    enum Format: String, CaseIterable { case tex, plist, eqlib
        var title: String {
            switch self {
            case .tex: "LaTeX Source"
            case .plist: "LaTeXiT Property List"
            case .eqlib: "TeXsurd Library"
            }
        }
    }
    var format: Format = .tex
    var commentedPreambles = false
    var userComments = true
    var ignoreTitleHierarchy = false

    func apply(to panel: NSSavePanel) {
        panel.allowedContentTypes = [UTType(filenameExtension: format.rawValue) ?? .data]
    }
}

struct LibraryExportAccessory: View {
    @Bindable var state: LibraryExportState
    var panel: NSSavePanel
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Format:", selection: $state.format) {
                ForEach(LibraryExportState.Format.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .fixedSize()
            .onChange(of: state.format) { state.apply(to: panel) }
            if state.format == .tex {
                HStack(spacing: 14) {
                    Toggle("Preambles as comments", isOn: $state.commentedPreambles)
                    Toggle("Comments", isOn: $state.userComments)
                    Toggle("Titles without folders", isOn: $state.ignoreTitleHierarchy)
                }
                .font(.callout)
            }
        }
        .padding(10)
    }
}

// MARK: - Importing equations from a LaTeX document

struct TeXImport: Identifiable {
    let id = UUID()
    let url: URL
    let preamble: String?
    let equations: [Interchange.FoundEquation]
}

/// Lists the equations found in a document, filtered by kind, to be typeset into the library
/// (LaTeXiT's import of TeX items).
struct TeXImportSheet: View {
    let importing: TeXImport
    var onImport: ([Equation]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: Set<Int> = []
    @State private var kinds: Set<LaTeXMode> = [.display, .inline, .align, .text]
    @State private var useDocumentPreamble = true
    @State private var progress: Double?

    var shown: [Interchange.FoundEquation] { importing.equations.filter { kinds.contains($0.mode) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Import Equations from “\(importing.url.lastPathComponent)”").font(.headline)
            HStack(spacing: 12) {
                ForEach([LaTeXMode.display, .inline, .align, .text], id: \.self) { mode in
                    let count = importing.equations.filter { $0.mode == mode }.count
                    Toggle("\(mode == .text ? "eqnarray" : mode.title.lowercased()) (\(count))", isOn: Binding(
                        get: { kinds.contains(mode) }, set: { if $0 { kinds.insert(mode) } else { kinds.remove(mode) } }))
                    .disabled(count == 0)
                }
            }
            List {
                ForEach(shown) { equation in
                    Toggle(isOn: Binding(get: { chosen.contains(equation.id) },
                                         set: { if $0 { chosen.insert(equation.id) } else { chosen.remove(equation.id) } })) {
                        HStack {
                            Text(equation.source).font(.callout.monospaced()).lineLimit(2)
                            Spacer()
                            Text(equation.mode == .text ? "eqnarray" : equation.mode.title).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .frame(minHeight: 240)
            if importing.preamble != nil {
                Toggle("Use the document’s preamble", isOn: $useDocumentPreamble)
            }
            HStack {
                Button("Select All") { chosen = Set(shown.map(\.id)) }
                Button("Select None") { chosen = [] }
                Spacer()
                if let progress { ProgressView(value: progress).frame(width: 120) }
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Import \(selected.count)") { run() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selected.isEmpty || progress != nil)
            }
        }
        .padding(20)
        .frame(width: 620, height: 480)
        .onAppear { chosen = Set(importing.equations.map(\.id)) }
    }

    var selected: [Interchange.FoundEquation] { shown.filter { chosen.contains($0.id) } }

    func run() {
        let preferences = Preferences.shared
        let preamble = (useDocumentPreamble ? importing.preamble : nil) ?? preferences.documentPreamble.value
        let equations = selected.map {
            Equation(preamble: preamble, source: $0.source, mode: $0.mode, pointSize: preferences.defaultPointSize, color: preferences.defaultColor)
        }
        progress = 0
        Task {
            let typeset = await Retypesetter.retypeset(equations)
            let done = zip(equations, typeset).map { original, result in result ?? original }
            onImport(done.filter { !$0.pdfData.isEmpty })
            let failed = done.filter(\.pdfData.isEmpty).count
            if failed > 0 { AppModel.shared.activeEditor?.message = "\(failed) equation\(failed == 1 ? "" : "s") could not be typeset." }
            dismiss()
        }
    }
}

extension View {
    /// Test hook: `-DebugSelectAll` selects every row when the data arrives.
    @ViewBuilder
    func debugSelectAll(_ selection: Binding<Set<UUID>>, _ all: @escaping () -> Set<UUID>) -> some View {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-DebugSelectAll") {
            onChange(of: all(), initial: true) { _, ids in selection.wrappedValue = ids }
        } else { self }
        #else
        self
        #endif
    }
}
