import SwiftUI
import CoreTransferable
import TeXsurdCore
import UniformTypeIdentifiers

/// One dragged row of the history or library. A drag of several rows carries one of these per row,
/// so the Finder makes one file for each; a library folder becomes a folder of files.
///
/// As in `Pasteboard.itemProvider`, what the Finder should make is listed first, because it takes
/// the contents and extension from the first type. The internal types come last.
struct EquationDrag: Transferable, Sendable {
    /// The row's ID. SwiftUI wants exactly one payload per dragged row.
    var rowID: UUID
    /// The row's equation, or every equation inside a folder.
    var equations: [Equation]
    var fileName: String
    /// The library folder dragged, if the row is one.
    var folder: LibraryEntry?
    /// The library item to move when dropped in the library.
    var libraryItem: UUID?
    var format: ExportFormat
    var exporter: Exporter
    var text: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .folder) { drag in
            SentTransferredFile(try await drag.writeFolder())
        }
        .suggestedFileName { $0.fileName }
        .exportingCondition { $0.folder != nil }
        files
        otherTypes
    }

    /// One file in the chosen format.
    @TransferRepresentationBuilder<EquationDrag>
    private static var files: some TransferRepresentation<EquationDrag> {
        file(.pdf, [.pdf, .pdfOutlinedFonts])
        file(.png, [.png])
        file(.tiff, [.tiff])
        file(.jpeg, [.jpeg])
        file(.svg, [.svg])
        file(.eps, [.eps])
        file(.html, [.mathML])
        file(.tex, [.text])
        file(.rtfd, [.rtfd])
    }

    @TransferRepresentationBuilder<EquationDrag>
    private static var otherTypes: some TransferRepresentation<EquationDrag> {
        // A PDF for apps that cannot use the chosen format.
        DataRepresentation(exportedContentType: .pdf) { $0.equations.first?.pdfData ?? Data() }
            .exportingCondition { !$0.equations.isEmpty && ($0.folder != nil || ![.pdf, .pdfOutlinedFonts].contains($0.format)) }
        DataRepresentation(exportedContentType: .utf8PlainText) { Data($0.text.utf8) }
            .exportingCondition { !$0.text.isEmpty }
        DataRepresentation(exportedContentType: .equations) { try PropertyListEncoder().encode($0.equations) }
            .exportingCondition { !$0.equations.isEmpty }
            .visibility(.ownProcess)
        DataRepresentation(exportedContentType: .libraryItems) { Data(($0.libraryItem?.uuidString ?? "").utf8) }
            .exportingCondition { $0.libraryItem != nil }
            .visibility(.ownProcess)
    }

    private static func file(_ type: UTType, _ formats: [ExportFormat]) -> some TransferRepresentation<EquationDrag> {
        FileRepresentation(exportedContentType: type) { drag in
            guard let equation = drag.equations.first else { throw ExportError.noPDF }
            return SentTransferredFile(try await drag.write(equation, name: drag.fileName, in: Self.temporaryFolder()))
        }
        .suggestedFileName { $0.fileName }
        .exportingCondition { $0.folder == nil && !$0.equations.isEmpty && formats.contains($0.format) }
    }

    private static func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func write(_ equation: Equation, name: String, in directory: URL) async throws -> URL {
        let data = try await exporter.data(for: equation, format: format)
        let file = directory.appendingPathComponent("\(name).\(format.fileExtension)")
        if format == .rtfd, let wrapper = FileWrapper(serializedRepresentation: data) {
            try wrapper.write(to: file, options: .atomic, originalContentsURL: nil)
        } else {
            try data.write(to: file)
        }
        return file
    }

    private func writeFolder() async throws -> URL {
        let url = try Self.temporaryFolder().appendingPathComponent(fileName, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try await write(folder?.children ?? [], into: url)
        return url
    }

    private func write(_ entries: [LibraryEntry], into directory: URL) async throws {
        for (entry, name) in zip(entries, Equation.distinctFileNames(entries.map(\.exportFileName))) {
            if let equation = entry.equation {
                // One equation that can't be converted shouldn't lose the rest of the folder.
                _ = try? await write(equation, name: name, in: directory)
            } else {
                let subfolder = directory.appendingPathComponent(name, isDirectory: true)
                try FileManager.default.createDirectory(at: subfolder, withIntermediateDirectories: true)
                try await write(entry.children ?? [], into: subfolder)
            }
        }
    }
}

extension EquationDrag {
    /// Payloads for library rows.
    @MainActor
    static func payloads(_ entries: [LibraryEntry]) -> [EquationDrag] {
        make(entries.map { entry in
            let equations = entry.allEquationItems.compactMap(\.equation)
            return (entry.id, equations, entry.exportFileName, entry.isFolder ? entry : nil, entry.id)
        })
    }

    /// Payloads for history rows.
    @MainActor
    static func payloads(_ entries: [HistoryEntry]) -> [EquationDrag] {
        make(entries.map { ($0.id, [$0.equation], $0.equation.exportFileName(), nil, nil) })
    }

    /// Gives repeated names numbers: "equation", "equation 2", …
    @MainActor
    private static func make(_ rows: [(UUID, [Equation], String, LibraryEntry?, UUID?)]) -> [EquationDrag] {
        let exporter = Pasteboard.exporter(), format = Preferences.shared.dragFormat
        return zip(rows, Equation.distinctFileNames(rows.map(\.2))).map { row, name in
            EquationDrag(rowID: row.0, equations: row.1, fileName: name, folder: row.3, libraryItem: row.4, format: format,
                         exporter: exporter, text: Pasteboard.text(for: row.1))
        }
    }
}
