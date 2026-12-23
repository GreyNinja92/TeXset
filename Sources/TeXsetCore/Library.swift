import Foundation
import AppKit
import SQLite3

/// A library entry: a folder of items, or an equation with a comment.
public struct LibraryEntry: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var comment: String
    public var equation: Equation?
    public var children: [LibraryEntry]?

    public var isFolder: Bool { equation == nil }

    public static func folder(_ name: String, children: [LibraryEntry] = []) -> LibraryEntry {
        LibraryEntry(id: UUID(), name: name, comment: "", equation: nil, children: children)
    }

    public static func equation(_ equation: Equation, name: String? = nil, comment: String = "") -> LibraryEntry {
        LibraryEntry(id: UUID(), name: name ?? equation.title, comment: comment, equation: equation, children: nil)
    }

    /// The name shown in lists: the item's name, else the equation's title, else its source.
    public var displayName: String {
        if !name.isEmpty { return name }
        if let equation { return equation.summary }
        return "Untitled Folder"
    }

    /// A file or folder name: the item's own name, else the equation's title, else a plain one.
    public var exportFileName: String {
        if let equation { return equation.exportFileName(preferring: name) }
        return Equation(preamble: "", source: "", mode: .text, pointSize: 1, title: name.isEmpty ? "Equations" : name).exportFileName()
    }

    /// Every equation item in this subtree, depth first.
    public var allEquationItems: [LibraryEntry] {
        isFolder ? (children ?? []).flatMap(\.allEquationItems) : [self]
    }

    public func matches(_ search: String) -> Bool {
        guard !search.isEmpty else { return true }
        let fields = [name, comment, equation?.source ?? "", equation?.title ?? ""]
        return fields.contains { $0.localizedCaseInsensitiveContains(search) }
    }
}

/// The library: a tree of folders and equations, saved as a binary property list.
public struct LibraryDocument: Codable, Sendable, Equatable {
    public var version = 1
    public var items: [LibraryEntry]

    public init(items: [LibraryEntry] = []) { self.items = items }

    public static func load(from url: URL) throws -> LibraryDocument {
        try PropertyListDecoder().decode(LibraryDocument.self, from: Data(contentsOf: url))
    }

    public func write(to url: URL) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    // MARK: Tree editing

    public func item(_ id: UUID) -> LibraryEntry? { Self.find(id, in: items) }

    static func find(_ id: UUID, in items: [LibraryEntry]) -> LibraryEntry? {
        for item in items {
            if item.id == id { return item }
            if let found = find(id, in: item.children ?? []) { return found }
        }
        return nil
    }

    /// The chosen items in library order, leaving out items inside a chosen folder.
    public static func cover(_ ids: Set<UUID>, in items: [LibraryEntry]) -> [LibraryEntry] {
        items.flatMap { ids.contains($0.id) ? [$0] : cover(ids, in: $0.children ?? []) }
    }

    /// The folder that holds `id` (nil for the top level).
    public func parent(of id: UUID) -> UUID? {
        func search(_ items: [LibraryEntry], parent: UUID?) -> UUID?? {
            for item in items {
                if item.id == id { return .some(parent) }
                if let found = search(item.children ?? [], parent: item.id) { return found }
            }
            return nil
        }
        return search(items, parent: nil) ?? nil
    }

    public mutating func update(_ id: UUID, _ change: (inout LibraryEntry) -> Void) {
        func apply(_ items: inout [LibraryEntry]) -> Bool {
            for index in items.indices {
                if items[index].id == id { change(&items[index]); return true }
                if items[index].children != nil, apply(&items[index].children!) { return true }
            }
            return false
        }
        _ = apply(&items)
    }

    @discardableResult
    public mutating func remove(_ ids: Set<UUID>) -> [LibraryEntry] {
        var removed: [LibraryEntry] = []
        func strip(_ items: inout [LibraryEntry]) {
            removed += items.filter { ids.contains($0.id) }
            items.removeAll { ids.contains($0.id) }
            for index in items.indices where items[index].children != nil { strip(&items[index].children!) }
        }
        strip(&items)
        return removed
    }

    /// Inserts items into a folder (or the top level) at an index (or the end).
    public mutating func insert(_ newItems: [LibraryEntry], into folder: UUID?, at index: Int? = nil) {
        guard let folder else {
            let position = min(index ?? items.count, items.count)
            items.insert(contentsOf: newItems, at: position)
            return
        }
        update(folder) { item in
            var children = item.children ?? []
            children.insert(contentsOf: newItems, at: min(index ?? children.count, children.count))
            item.children = children
        }
    }

    /// Moves items into a folder, refusing to move a folder into itself.
    public mutating func move(_ ids: [UUID], into folder: UUID?, at index: Int? = nil) {
        if let folder {
            for id in ids {
                guard let item = item(id), item.isFolder else { continue }
                if item.id == folder || Self.find(folder, in: item.children ?? []) != nil { return }
            }
        }
        // Keep the order the items had.
        let ordered = flattened().filter { ids.contains($0.id) }.map(\.id)
        var adjusted = index
        if let index, let siblings = folder.map({ item($0)?.children ?? [] }) ?? Optional(items) {
            adjusted = index - siblings.prefix(index).filter { ids.contains($0.id) }.count
        }
        let moving = ordered.compactMap { item($0) }
        remove(Set(ordered))
        insert(moving, into: folder, at: adjusted)
    }

    public func flattened() -> [LibraryEntry] {
        func walk(_ items: [LibraryEntry]) -> [LibraryEntry] { items.flatMap { [$0] + walk($0.children ?? []) } }
        return walk(items)
    }

    public var equationCount: Int { flattened().filter { !$0.isFolder }.count }

    /// The items that match a search, keeping folders that contain matches.
    public func filtered(_ search: String) -> [LibraryEntry] {
        guard !search.isEmpty else { return items }
        func filter(_ items: [LibraryEntry]) -> [LibraryEntry] {
            items.compactMap { item in
                if item.isFolder {
                    let children = filter(item.children ?? [])
                    if children.isEmpty && !item.matches(search) { return nil }
                    var copy = item
                    copy.children = children.isEmpty ? item.children : children
                    return copy
                }
                return item.matches(search) ? item : nil
            }
        }
        return filter(items)
    }
}

/// An entry in the typesetting history.
public struct HistoryEntry: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var equation: Equation
    public var locked: Bool

    public init(id: UUID = UUID(), equation: Equation, locked: Bool = false) {
        self.id = id
        self.equation = equation
        self.locked = locked
    }
}

public struct HistoryDocument: Codable, Sendable, Equatable {
    public var version = 1
    public var entries: [HistoryEntry]

    public init(entries: [HistoryEntry] = []) { self.entries = entries }

    public static func load(from url: URL) throws -> HistoryDocument {
        try PropertyListDecoder().decode(HistoryDocument.self, from: Data(contentsOf: url))
    }

    public func write(to url: URL) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    /// Adds an equation at the top. With `smart`, an entry with the same LaTeX and settings is
    /// moved up instead of being duplicated (LaTeXiT's "smart history").
    public mutating func add(_ equation: Equation, smart: Bool) {
        if smart, let index = entries.firstIndex(where: { $0.equation.hasSameContent(as: equation) }) {
            var entry = entries.remove(at: index)
            entry.equation = equation
            entries.insert(entry, at: 0)
        } else {
            entries.insert(HistoryEntry(equation: equation), at: 0)
        }
    }

    /// Removes unlocked entries older than the given number of days.
    public mutating func removeEntries(olderThan days: Int, now: Date = Date()) {
        let limit = now.addingTimeInterval(-Double(days) * 86_400)
        entries.removeAll { !$0.locked && $0.equation.date < limit }
    }
}

// MARK: - Importing LaTeXiT data

/// Reads LaTeXiT's Core Data stores (`.latexhist`, `.latexlib`) directly with SQLite.
public enum LaTeXiTImporter {
    public struct Store {
        public var history: [Equation]
        public var library: [LibraryEntry]
    }

    public enum ImportError: Error, LocalizedError {
        case unreadable(String)
        public var errorDescription: String? {
            switch self { case .unreadable(let reason): "The LaTeXiT file could not be read: \(reason)" }
        }
    }

    public static var defaultHistoryURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/LaTeXiT/history.latexhist")
    }

    public static var defaultLibraryURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/LaTeXiT/library.latexlib")
    }

    public static func read(_ url: URL) throws -> Store {
        var database: OpaquePointer?
        guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let database else {
            throw ImportError.unreadable("not an SQLite store")
        }
        defer { sqlite3_close(database) }

        func rows(_ sql: String) -> [[String: Any]] {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return [] }
            defer { sqlite3_finalize(statement) }
            var result: [[String: Any]] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                var row: [String: Any] = [:]
                for column in 0..<sqlite3_column_count(statement) {
                    let name = String(cString: sqlite3_column_name(statement, column))
                    switch sqlite3_column_type(statement, column) {
                    case SQLITE_INTEGER: row[name] = Int(sqlite3_column_int64(statement, column))
                    case SQLITE_FLOAT: row[name] = sqlite3_column_double(statement, column)
                    case SQLITE_TEXT: row[name] = String(cString: sqlite3_column_text(statement, column))
                    case SQLITE_BLOB:
                        if let bytes = sqlite3_column_blob(statement, column) {
                            row[name] = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column)))
                        }
                    default: break
                    }
                }
                result.append(row)
            }
            return result
        }

        let tables = Set(rows("SELECT name FROM sqlite_master WHERE type='table'").compactMap { $0["name"] as? String })
        guard tables.contains("ZLATEXITEQUATION") else { throw ImportError.unreadable("no equations table") }

        var pdfs: [Int: Data] = [:]
        if tables.contains("ZLATEXITEQUATIONDATA") {
            for row in rows("SELECT ZEQUATION, ZPDFDATA FROM ZLATEXITEQUATIONDATA") {
                if let id = row["ZEQUATION"] as? Int, let data = row["ZPDFDATA"] as? Data { pdfs[id] = data }
            }
        }
        var equations: [Int: Equation] = [:]
        for row in rows("SELECT * FROM ZLATEXITEQUATION") {
            guard let id = row["Z_PK"] as? Int else { continue }
            let pdf = pdfs[id] ?? (row["ZPDFDATA"] as? Data) ?? Data()
            let fromPDF = pdf.isEmpty ? nil : MetadataCodec.readPDF(pdf)
            func text(_ column: String) -> String? {
                guard let data = row[column] as? Data else { return nil }
                if let attributed = try? NSKeyedUnarchiver.unarchivedObject(ofClasses: MetadataCodec.archiveClasses, from: data) as? NSAttributedString {
                    return attributed.string
                }
                return (try? NSAttributedString(data: data, options: [:], documentAttributes: nil))?.string
            }
            func color(_ column: String) -> RGBAColor? {
                (row[column] as? Data).flatMap(MetadataCodec.color(fromArchive:))
            }
            let mode = LaTeXMode(rawValue: row["ZMODEASINTEGER"] as? Int ?? -1) ?? fromPDF?.mode ?? .display
            let background = color("ZBACKGROUNDCOLORASDATA") ?? fromPDF?.backgroundColor
            var equation = Equation(
                preamble: text("ZPREAMBLEASDATA") ?? fromPDF?.preamble ?? SourceBuilder.defaultPreamble,
                source: text("ZSOURCETEXTASDATA") ?? fromPDF?.source ?? "",
                mode: mode,
                pointSize: row["ZPOINTSIZE"] as? Double ?? fromPDF?.pointSize ?? 36,
                color: color("ZCOLORASDATA") ?? fromPDF?.color ?? .black,
                backgroundColor: background.flatMap { $0.isWhite ? nil : $0 },
                title: row["ZTITLE"] as? String ?? fromPDF?.title ?? "",
                baseline: row["ZBASELINE"] as? Double ?? fromPDF?.baseline ?? 0,
                date: (row["ZDATE"] as? Double).map { Date(timeIntervalSinceReferenceDate: $0) } ?? Date(),
                pdfData: pdf)
            if equation.mode == .eqnarray {
                equation.mode = .text
                equation.source = "\\begin{eqnarray*}\n\(equation.source)\n\\end{eqnarray*}"
            }
            equations[id] = equation
        }

        var wrapperEquation: [Int: Int] = [:]
        if tables.contains("ZLATEXITEQUATIONWRAPPER") {
            for row in rows("SELECT Z_PK, ZEQUATION FROM ZLATEXITEQUATIONWRAPPER") {
                if let id = row["Z_PK"] as? Int, let equation = row["ZEQUATION"] as? Int { wrapperEquation[id] = equation }
            }
        }

        var history: [Equation] = []
        if tables.contains("ZHISTORYITEM") {
            for row in rows("SELECT ZEQUATIONWRAPPER, ZDATE FROM ZHISTORYITEM ORDER BY ZDATE DESC") {
                guard let wrapper = row["ZEQUATIONWRAPPER"] as? Int, let equationID = wrapperEquation[wrapper],
                      var equation = equations[equationID] else { continue }
                if let date = row["ZDATE"] as? Double { equation.date = Date(timeIntervalSinceReferenceDate: date) }
                history.append(equation)
            }
        }

        var library: [LibraryEntry] = []
        if tables.contains("ZLIBRARYITEM") {
            let entityNames = Dictionary(uniqueKeysWithValues: rows("SELECT Z_ENT, Z_NAME FROM Z_PRIMARYKEY").compactMap { row -> (Int, String)? in
                guard let id = row["Z_ENT"] as? Int, let name = row["Z_NAME"] as? String else { return nil }
                return (id, name)
            })
            let items = rows("SELECT * FROM ZLIBRARYITEM")
            var children: [Int?: [[String: Any]]] = [:]
            for item in items { children[item["ZPARENT"] as? Int, default: []].append(item) }
            func build(_ parent: Int?) -> [LibraryEntry] {
                (children[parent] ?? []).sorted { ($0["ZSORTINDEX"] as? Int ?? 0) < ($1["ZSORTINDEX"] as? Int ?? 0) }.compactMap { row in
                    guard let id = row["Z_PK"] as? Int else { return nil }
                    let name = row["ZTITLE"] as? String ?? ""
                    let comment = row["ZCOMMENT"] as? String ?? ""
                    let entity = entityNames[row["Z_ENT"] as? Int ?? -1] ?? ""
                    if entity == "LibraryGroupItem" || (row["ZEQUATIONWRAPPER"] == nil && children[id] != nil) {
                        var folder = LibraryEntry.folder(name, children: build(id))
                        folder.comment = comment
                        return folder
                    }
                    guard let wrapper = row["ZEQUATIONWRAPPER"] as? Int, let equationID = wrapperEquation[wrapper],
                          let equation = equations[equationID] else { return nil }
                    return .equation(equation, name: name, comment: comment)
                }
            }
            library = build(nil)
        }
        return Store(history: history, library: library)
    }
}
