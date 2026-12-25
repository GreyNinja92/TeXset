import SwiftUI
import TeXsurdCore

/// LaTeX symbol palettes; a click inserts the symbol (around the selection where it takes an argument).
struct PalettesView: View {
    var editor: EditorModel
    @Bindable private var app = AppModel.shared
    @AppStorage("PaletteName") private var paletteName = "greek"
    @State private var hovered: PaletteItem?
    @State private var search = ""

    var palette: Palette? { app.palettes.first { $0.name == paletteName } ?? app.palettes.first }

    var items: [PaletteItem] {
        guard !search.isEmpty else { return palette?.items ?? [] }
        return app.palettes.flatMap(\.items).filter { $0.name.localizedCaseInsensitiveContains(search) || $0.latexCode.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Palette", selection: $paletteName) {
                    ForEach(app.palettes) { Text($0.localizedName).tag($0.name) }
                }
                .labelsHidden()
            }
            .padding(8)
            TextField("Search symbols", text: $search).textFieldStyle(.roundedBorder).padding(.horizontal, 8)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 34), spacing: 4),
                                         count: search.isEmpty ? max(palette?.itemsPerRow ?? 4, 4) : 5), spacing: 4) {
                    ForEach(items) { item in
                        PaletteButton(item: item) { insert(item) }
                            .onHover { inside in hovered = inside ? item : (hovered == item ? nil : hovered) }
                    }
                }
                .padding(8)
            }
            Divider()
            details.padding(8).frame(height: 84, alignment: .topLeading)
        }
    }

    @ViewBuilder
    var details: some View {
        if let item = hovered {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name).font(.headline)
                Text(item.latexCode).font(.caption.monospaced()).textSelection(.enabled).lineLimit(2)
                if let package = item.requires { requires(package) }
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text("Click a symbol to insert it.").font(.callout)
                Text("Select text first to put it inside the symbol’s argument.").font(.caption).foregroundStyle(.secondary)
                if let author = palette?.author, !author.isEmpty, search.isEmpty {
                    Text("Palette by \(author)").font(.caption2).foregroundStyle(.tertiary)
                }
            }
        }
    }

    func requires(_ package: String) -> some View {
        let loaded = editor.preamble.contains("{\(package)}") || editor.preamble.contains(",\(package)}") || editor.preamble.contains("{\(package),")
        return HStack(spacing: 4) {
            Image(systemName: loaded ? "checkmark.circle" : "shippingbox").foregroundStyle(loaded ? .green : .orange)
            Text("Needs the \(package) package").font(.caption)
        }
    }

    func insert(_ item: PaletteItem) {
        let (text, selection) = item.insertion(wrapping: editor.selectedBodyText)
        editor.insert(text, select: selection)
        if let package = item.requires, !editor.preamble.contains(package) {
            // Load the package so the symbol typesets, as a reminder in the preamble.
            if let range = editor.preamble.range(of: "\\begin{document}") {
                editor.preamble.insert(contentsOf: "\\usepackage{\(package)}\n", at: range.lowerBound)
            } else {
                editor.preamble += (editor.preamble.hasSuffix("\n") ? "" : "\n") + "\\usepackage{\(package)}\n"
            }
            editor.message = "Added \\usepackage{\(package)} to the preamble."
        }
    }
}

struct PaletteButton: View {
    var item: PaletteItem
    var action: () -> Void
    @State private var image: NSImage?
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Group {
                if let image {
                    Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit).padding(5)
                } else {
                    Text(item.name).font(.caption2).lineLimit(1).minimumScaleFactor(0.5)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 34, maxHeight: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(PaletteButtonStyle(hovering: hovering))
        .onHover { hovering = $0 }
        .help("\(item.name): \(item.latexCode)")
        .accessibilityLabel(item.name)
        .task(id: item.id) {
            guard let url = item.imageURL, let loaded = NSImage(contentsOf: url) else { return }
            loaded.isTemplate = true
            image = loaded
        }
    }
}

struct PaletteButtonStyle: ButtonStyle {
    var hovering = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.primary)
            .background(configuration.isPressed ? Color.accentColor.opacity(0.35)
                        : hovering ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.05),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}
