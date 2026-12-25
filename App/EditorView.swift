import SwiftUI
import TeXsurdCore
import UniformTypeIdentifiers

struct FocusedEditorKey: FocusedValueKey { typealias Value = EditorModel }
extension FocusedValues {
    var editor: EditorModel? {
        get { self[FocusedEditorKey.self] }
        set { self[FocusedEditorKey.self] = newValue }
    }
}

/// One equation window. SwiftUI may build this view many times; the editor model is made once,
/// when the window appears (making it in `init` would reopen files or typeset on every rebuild).
struct EquationWindow: View {
    let seed: EditorSeed
    @State private var model: EditorModel?

    var body: some View {
        Group {
            if let model {
                EquationWindowContent(model: model)
            } else {
                Color.clear.frame(minWidth: 600, minHeight: 400)
            }
        }
        .onAppear { if model == nil { model = EditorModel(seed: seed) } }
    }
}

/// The window's content: sidebar (history, library), editor, and palettes.
struct EquationWindowContent: View {
    @State private var model: EditorModel
    @State private var sidebar: NavigationSplitViewVisibility
    @SceneStorage("showPalettes") private var showPalettes = false
    @SceneStorage("sidebarTab") private var sidebarTab = SidebarTab.history
    @State private var showLog = false
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.openWindow) private var openWindow
    @Bindable private var app = AppModel.shared
    @Bindable private var preferences = Preferences.shared

    init(model: EditorModel) {
        _model = State(initialValue: model)
        _sidebar = State(initialValue: UserDefaults.standard.bool(forKey: "CompactLayout") ? .detailOnly : .automatic)
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $sidebar) {
            SidebarView(tab: $sidebarTab, editor: model)
                .navigationSplitViewColumnWidth(min: 220, ideal: 280, max: 420)
        } detail: {
            EditorView(model: model)
                .inspector(isPresented: $showPalettes) {
                    PalettesView(editor: model)
                        .inspectorColumnWidth(min: 220, ideal: 260, max: 380)
                }
        }
        .navigationTitle(model.title.isEmpty ? (model.fileURL?.lastPathComponent ?? "TeXsurd") : model.title)
        .navigationSubtitle(model.syncURL.map { "Synchronized with \($0.lastPathComponent)" } ?? "")
        .toolbar { toolbar }
        .focusedSceneValue(\.editor, model)
        .onChange(of: activeState, initial: true) { _, state in
            if state == .key || app.activeEditor == nil { app.activeEditor = model; app.activeEditorID = model.id }
        }
        .sheet(isPresented: $showLog) { LogView(log: model.log) }
        .onReceive(NotificationCenter.default.publisher(for: .showLog)) { note in
            if (note.object as? EditorModel) === model { showLog = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: .togglePalettes)) { note in
            if (note.object as? EditorModel) === model { showPalettes.toggle() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .showSidebarTab)) { note in
            guard let tab = note.object as? SidebarTab, app.activeEditor === model else { return }
            sidebarTab = tab
            sidebar = .all
        }
        .alert("Import from LaTeXiT?", isPresented: $app.offerLaTeXiTImport) {
            Button("Import") {
                model.message = app.importFromLaTeXiT()
                UserDefaults.standard.set(true, forKey: "OfferedLaTeXiTImport")
            }
            Button("Not Now", role: .cancel) { UserDefaults.standard.set(true, forKey: "OfferedLaTeXiTImport") }
        } message: {
            Text("LaTeXiT’s history, library and settings were found on this Mac. Copy them into TeXsurd? LaTeXiT’s files are left unchanged.")
        }
    }

    @ToolbarContentBuilder
    var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                if let equation = model.equation {
                    _ = app.addToLibrary([equation])
                    model.markUsed()
                    model.message = "Added to the library"
                }
            } label: { Label("Add to Library", systemImage: "books.vertical") }
                .help("Add this equation to the library (⇧⌘L)")
                .disabled(model.equation == nil)
            Menu {
                ForEach(ExportFormat.allCases) { format in
                    Button(format.title) { model.copy(format) }
                }
            } label: {
                Label("Copy", systemImage: "doc.on.doc")
            } primaryAction: {
                model.copy(preferences.dragFormat)
                model.message = "Copied as \(preferences.dragFormat.title)"
            }
            .help("Copy the equation as \(preferences.dragFormat.title); choose another format from the menu")
            .disabled(model.equation == nil)
            Button { ExportPanel.run(for: model) } label: { Label("Export", systemImage: "square.and.arrow.up") }
                .help("Export the equation to a file (⌘S)")
                .disabled(model.equation == nil)
        }
        ToolbarSpacer(.fixed)
        ToolbarItemGroup(placement: .primaryAction) {
            Button { showLog = true } label: { Label("Log", systemImage: "text.page.badge.magnifyingglass") }
                .help("Show the LaTeX log (⌥⌘L)")
            Button { showPalettes.toggle() } label: { Label("Palettes", systemImage: "square.grid.3x3") }
                .help("Show or hide the symbol palettes (⌥⌘P)")
        }
    }
}

/// Copy and export commands for menus.
struct ExportMenuItems: View {
    var model: EditorModel
    var body: some View {
        Button("Export…") { ExportPanel.run(for: model) }
        Menu("Copy As") {
            ForEach(ExportFormat.allCases) { format in
                Button(format.title) { model.copy(format) }
            }
        }
    }
}

struct EditorView: View {
    @Bindable var model: EditorModel
    @Bindable private var preferences = Preferences.shared
    @SceneStorage("showPreamble") private var showPreamble = false

    var body: some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .applyPreambleToOpenWindows)) { note in
                if let value = note.object as? String { model.preamble = value; model.scheduleLiveTypeset() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .togglePreamble)) { note in
                if (note.object as? EditorModel) === model { withAnimation(.snappy(duration: 0.2)) { showPreamble.toggle() } }
            }
    }

    var content: some View {
        VSplitView {
            CanvasView(model: model)
                .frame(minHeight: 120, idealHeight: 260, maxHeight: .infinity)
            VStack(spacing: 0) {
                PreambleSection(model: model, isExpanded: $showPreamble)
                bodyEditor
            }
            .frame(minHeight: 160, idealHeight: 240)
            .safeAreaInset(edge: .bottom, spacing: 0) { ControlBar(model: model) }
        }
        .frame(minWidth: 480)
        .onChange(of: model.mode) { model.scheduleLiveTypeset() }
        .onChange(of: model.pointSize) { model.scheduleLiveTypeset() }
        .onChange(of: model.color) { model.scheduleLiveTypeset() }
    }

    var bodyEditor: some View {
        LaTeXTextView(text: $model.body, errorLines: errorLines(preamble: false), placeholder: "LaTeX",
                      onTextView: { model.bodyTextView = $0 },
                      onDropEquations: { equations in if let first = equations.first { model.load(first) } },
                      onCommandReturn: { model.typeset() },
                      onChange: { model.scheduleLiveTypeset() })
            .frame(minHeight: 70)
            .overlay(alignment: .topLeading) {
                if model.body.isEmpty {
                    Text(preferences.typesetWhileTyping ? "Type LaTeX here, it is typeset as you type" : "Type LaTeX here, then press ⌘T")
                        .foregroundStyle(.tertiary)
                        .padding(.leading, preferences.showLineNumbers ? 46 : 10).padding(.top, 6)
                        .allowsHitTesting(false)
                }
            }
    }

    func errorLines(preamble: Bool) -> Set<Int> {
        model.errorLines(inPreamble: preamble)
    }
}

extension EditorModel {
    func errorLines(inPreamble preamble: Bool) -> Set<Int> {
        Set(errors.compactMap { error in
            switch error.location {
            case .preamble(let line): preamble ? line : nil
            case .body(let line): preamble ? nil : line
            case .unknown: nil
            }
        })
    }
}

/// The preamble, folded into a one-line header until opened.
struct PreambleSection: View {
    @Bindable var model: EditorModel
    @Binding var isExpanded: Bool
    @Bindable private var preferences = Preferences.shared

    var preambleName: String {
        preferences.preambles.first { $0.value == model.preamble }?.name ?? "Edited"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button {
                    withAnimation(.snappy(duration: 0.2)) { isExpanded.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.bold))
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        Text("Preamble").font(.subheadline.weight(.semibold))
                        Text(preambleName).font(.subheadline).foregroundStyle(.secondary)
                        if !model.errorLines(inPreamble: true).isEmpty {
                            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red).font(.caption)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isExpanded ? "Hide preamble" : "Show preamble")
                Spacer()
                Menu {
                    ForEach(preferences.preambles) { preamble in
                        Button(preamble.name) { model.preamble = preamble.value }
                    }
                    Divider()
                    Button("Save as New Preamble") {
                        preferences.preambles.append(Preamble(name: "Preamble \(preferences.preambles.count + 1)", value: model.preamble))
                    }
                    SettingsLink { Text("Edit Preambles…") }
                } label: {
                    Image(systemName: "list.bullet")
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("Choose or save a preamble")
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            if isExpanded {
                LaTeXTextView(text: $model.preamble, errorLines: model.errorLines(inPreamble: true), placeholder: "Preamble",
                              onTextView: { model.preambleTextView = $0 }, onCommandReturn: { model.typeset() },
                              onChange: { model.scheduleLiveTypeset() })
                    .frame(minHeight: 60, idealHeight: 120, maxHeight: 240)
                    .transition(.opacity)
            }
            Divider()
        }
        .background(.background.secondary)
    }
}

/// The typeset equation on a sheet in a canvas, with zoom, status and errors floating above.
struct CanvasView: View {
    var model: EditorModel
    @Bindable private var preferences = Preferences.shared
    @State private var dropTargeted = false
    @State private var zoom: Double? = nil      // nil: fit when needed, never enlarge
    @State private var gestureZoom = 1.0

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                CanvasBackground()
                if let image = model.previewImage, let equation = model.equation {
                    sheet(image, equation, available: geometry.size)
                        .opacity(model.errors.isEmpty ? 1 : 0.35)
                        .animation(.easeOut(duration: 0.15), value: model.errors.isEmpty)
                } else if !model.isTypesetting && model.errors.isEmpty {
                    emptyState
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
        .overlay(alignment: .topTrailing) { activity }
        .overlay(alignment: .top) {
            VStack(spacing: 6) {
                SetupBanner(model: model)
                messageBanner
            }
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 8) {
                if !model.errors.isEmpty { ErrorPanel(model: model) }
                HStack(alignment: .bottom, spacing: 8) {
                    if model.equation != nil { zoomControls; dragFormatChip }
                    Spacer()
                    status
                }
            }
            .padding(10)
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 14).strokeBorder(Color.accentColor, lineWidth: 3).padding(6)
            }
        }
        .onDrop(of: [.equations, .fileURL, .pdf, .rtfd, .png, .tiff, .html, UTType(NSPasteboard.PasteboardType.color.rawValue) ?? .data],
                isTargeted: $dropTargeted) { _ in
            let pasteboard = NSPasteboard(name: .drag)
            // A colour dropped on the preview becomes its background, as in LaTeXiT.
            if let color = NSColor(from: pasteboard) {
                model.backgroundColor = RGBAColor(color)
                return true
            }
            let equations = Pasteboard.equations(from: pasteboard)
            guard let first = equations.first else { return false }
            model.load(first)
            return true
        }
        .contextMenu { contextMenu }
        .gesture(MagnifyGesture()
            .onChanged { gestureZoom = $0.magnification }
            .onEnded { value in
                zoom = min(8, max(0.25, (zoom ?? 1) * value.magnification))
                gestureZoom = 1
            })
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Equation preview")
    }

    // MARK: Pieces

    func sheet(_ image: NSImage, _ equation: Equation, available: CGSize) -> some View {
        let size = image.size
        let padding: CGFloat = 18
        let fit = min(1, (available.width - 80) / max(size.width + 2 * padding, 1), (available.height - 90) / max(size.height + 2 * padding, 1))
        let scale = max(0.05, (zoom ?? (preferences.doNotClipPreview ? fit : 1)) * gestureZoom)
        let width = size.width * scale, height = size.height * scale
        return ScrollView([.horizontal, .vertical]) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: width, height: height)
                .overlay(alignment: .bottom) {
                    if preferences.showBaseline {
                        Rectangle().fill(Color.red.opacity(0.75)).frame(height: 1)
                            .padding(.horizontal, -padding)
                            .offset(y: -equation.baseline * scale)
                    }
                }
                .padding(padding * min(scale, 1.5))
                .background(sheetBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
                .onDrag {
                    model.markUsed()
                    return Pasteboard.itemProvider(for: [equation], format: preferences.dragFormat, includeText: false)
                }
                .help("Drag into another app, or Control-click to copy in another format")
                .accessibilityLabel("Equation: \(equation.source)")
                .padding(40)
                .frame(minWidth: available.width, minHeight: available.height)
        }
        .scrollIndicators(.automatic)
        .defaultScrollAnchor(.center)
    }

    var sheetBackground: Color {
        let background = model.backgroundColor
        if preferences.automaticHighContrast, abs(background.luminance - model.color.luminance) < 0.35 {
            return background.luminance > 0.5 ? .black : .white
        }
        return background.swiftUIColor
    }

    var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "function")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.tertiary)
            Text("Your equation appears here").font(.title3).foregroundStyle(.secondary)
            Text(preferences.typesetWhileTyping ? "Start typing LaTeX below." : "Type LaTeX below and press ⌘T.")
                .font(.callout).foregroundStyle(.tertiary)
        }
    }

    @ViewBuilder
    var activity: some View {
        if model.isTypesetting {
            ProgressView().controlSize(.small)
                .padding(8)
                .glassEffect(.regular, in: .circle)
                .padding(10)
                .transition(.opacity)
                .help("Typesetting…")
        }
    }

    @ViewBuilder
    var messageBanner: some View {
        if let message = model.message {
            Label(message, systemImage: "checkmark.circle")
                .font(.callout)
                .padding(.horizontal, 14).padding(.vertical, 7)
                .glassEffect(.regular, in: .capsule)
                .padding(10)
                .transition(.move(edge: .top).combined(with: .opacity))
                .task(id: message) {
                    try? await Task.sleep(for: .seconds(3))
                    withAnimation { if model.message == message { model.message = nil } }
                }
        }
    }

    var zoomControls: some View {
        GlassEffectContainer(spacing: 4) {
            HStack(spacing: 2) {
                Button { setZoom((zoom ?? 1) / 1.25) } label: { Image(systemName: "minus.magnifyingglass") }
                    .help("Zoom out").accessibilityLabel("Zoom out")
                Button { zoom = zoom == nil ? 1 : nil } label: {
                    Text(zoom.map { "\(Int(($0 * 100).rounded()))%" } ?? "Fit").monospacedDigit().frame(minWidth: 38)
                }
                .help("Actual size, or fit the window")
                Button { setZoom((zoom ?? 1) * 1.25) } label: { Image(systemName: "plus.magnifyingglass") }
                    .help("Zoom in").accessibilityLabel("Zoom in")
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 8).padding(.vertical, 5)
            .glassEffect(.regular, in: .capsule)
        }
        .font(.caption)
    }

    /// The format used for drags and Copy, switchable on the spot (LaTeXiT's drag filter window).
    var dragFormatChip: some View {
        Menu {
            Picker("Drag and Copy As", selection: $preferences.dragFormat) {
                ForEach(ExportFormat.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Label(preferences.dragFormat.title, systemImage: "hand.draw")
                .font(.caption)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .padding(.horizontal, 10).padding(.vertical, 5)
        .glassEffect(.regular, in: .capsule)
        .help("Format used when you drag or copy the equation")
    }

    func setZoom(_ value: Double) { withAnimation(.snappy) { zoom = min(8, max(0.25, value)) } }

    @ViewBuilder
    var status: some View {
        if model.equation != nil {
            ViewThatFits(in: .horizontal) {
                statusChip(full: true)
                statusChip(full: false)
            }
        }
    }

    @ViewBuilder
    func statusChip(full: Bool) -> some View {
        if let equation = model.equation {
            HStack(spacing: 10) {
                if full, let duration = model.lastDuration {
                    Label(String(format: "%.2f s", duration), systemImage: "bolt.fill").labelStyle(.titleAndIcon)
                }
                if full, let box = PDFTools.mediaBox(of: equation.pdfData) {
                    Text("\(Int(box.width.rounded())) × \(Int(box.height.rounded())) pt")
                }
                Button {
                    preferences.showBaseline.toggle()
                } label: {
                    Text(String(format: "baseline %.1f", equation.baseline))
                        .foregroundStyle(preferences.showBaseline ? Color.red : Color.secondary)
                }
                .buttonStyle(.plain)
                .help("Show or hide the baseline")
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 10).padding(.vertical, 5)
            .glassEffect(.regular, in: .capsule)
        }
    }

    @ViewBuilder
    var contextMenu: some View {
        if model.equation != nil {
            Menu("Copy As") {
                ForEach(ExportFormat.allCases) { format in Button(format.title) { model.copy(format) } }
            }
            Button("Export…") { ExportPanel.run(for: model) }
            Button("Add to Library") { if let equation = model.equation { _ = AppModel.shared.addToLibrary([equation]) } }
            Divider()
            Button("Actual Size") { zoom = 1 }
            Button("Fit") { zoom = nil }
            Divider()
        }
        Toggle("Show Baseline", isOn: $preferences.showBaseline)
        Toggle("Shrink Large Equations to Fit", isOn: $preferences.doNotClipPreview)
    }
}

/// A quiet dotted canvas behind the equation.
struct CanvasBackground: View {
    var body: some View {
        Canvas { context, size in
            let spacing: CGFloat = 18
            let dot = Path(ellipseIn: CGRect(x: 0, y: 0, width: 1.6, height: 1.6))
            var y: CGFloat = spacing / 2
            while y < size.height {
                var x: CGFloat = spacing / 2
                while x < size.width {
                    context.fill(dot.offsetBy(dx: x, dy: y), with: .color(.primary.opacity(0.09)))
                    x += spacing
                }
                y += spacing
            }
        }
        .background(Color(nsColor: .underPageBackgroundColor))
        .accessibilityHidden(true)
    }
}

/// LaTeX's errors, floating over the canvas; clicking one selects its line.
struct ErrorPanel: View {
    var model: EditorModel
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            let shown = expanded ? model.errors : Array(model.errors.prefix(2))
            ForEach(shown) { error in
                Button {
                    select(error.location)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                        if !error.location.label.isEmpty {
                            Text(error.location.label).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        }
                        Text(error.message).font(.callout).lineLimit(expanded ? nil : 2)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Select this line")
            }
            if model.errors.count > 2 {
                Button(expanded ? "Show fewer" : "Show all \(model.errors.count) errors") { withAnimation(.snappy) { expanded.toggle() } }
                    .buttonStyle(.link).font(.caption)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(maxWidth: 640, alignment: .leading)
        .glassEffect(.regular.tint(.red.opacity(0.18)), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    func select(_ location: ErrorLocation) {
        let (textView, line): (NSTextView?, Int) = switch location {
        case .preamble(let line): (model.preambleTextView, line)
        case .body(let line): (model.bodyTextView, line)
        case .unknown: (nil, 0)
        }
        guard let textView else { return }
        let string = textView.string as NSString
        var location = 0
        for _ in 1..<max(line, 1) {
            let range = string.lineRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(range)
            if location >= string.length { break }
        }
        let range = string.lineRange(for: NSRange(location: min(location, string.length), length: 0))
        textView.window?.makeFirstResponder(textView)
        textView.setSelectedRange(range)
        textView.scrollRangeToVisible(range)
    }
}

/// Mode, size, colours, template and the typeset button, in a glass bar under the editor.
/// It always stays on screen: as the window narrows it switches to a compact layout (the mode
/// becomes a menu, buttons lose their titles) instead of hiding controls.
struct ControlBar: View {
    @Bindable var model: EditorModel
    @Bindable private var preferences = Preferences.shared

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            if preferences.compactControlBar {
                ControlBarLayout(model: model, compactMode: true, compactButtons: true)
            } else {
                // The wide layout steps down to the compact one when the window is too narrow.
                ViewThatFits(in: .horizontal) {
                    ControlBarLayout(model: model, compactMode: false, compactButtons: false)
                    ControlBarLayout(model: model, compactMode: true, compactButtons: false)
                    ControlBarLayout(model: model, compactMode: true, compactButtons: true)
                }
            }
        }
        .controlSize(.regular)
        .padding(.horizontal, 12).padding(.vertical, 8)
    }
}

/// Margins for this window, with a button to make them the default (LaTeXiT's Margins panel).
struct MarginsButton: View {
    @Bindable var model: EditorModel
    @State private var shown = false

    var body: some View {
        Button { shown.toggle() } label: { Image(systemName: "square.dashed") }
            .buttonStyle(.borderless)
            .help("Margins around the equation")
            .accessibilityLabel("Margins")
            .popover(isPresented: $shown, arrowEdge: .top) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Margins (points)").font(.headline)
                    Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                        GridRow {
                            Color.clear.frame(width: 1, height: 1)
                            MarginField(title: "Top", value: $model.margins.top)
                        }
                        GridRow {
                            MarginField(title: "Left", value: $model.margins.left)
                            MarginField(title: "Bottom", value: $model.margins.bottom)
                            MarginField(title: "Right", value: $model.margins.right)
                        }
                    }
                    HStack {
                        Button("Reset") { model.margins = Preferences.shared.margins }
                        Spacer()
                        Button("Save as Default") { Preferences.shared.margins = model.margins }
                    }
                }
                .padding(14)
                .onChange(of: model.margins) { model.scheduleLiveTypeset() }
            }
    }
}

/// Warnings that keep typesetting from working: no TeX found, or text the same colour as its background.
struct SetupBanner: View {
    var model: EditorModel
    @State private var texMissing = false

    var body: some View {
        Group {
            if texMissing {
                banner("No TeX installation was found. Install MacTeX, or set the program paths in Settings ▸ Typesetting.",
                       action: ("Get MacTeX", { NSWorkspace.shared.open(URL(string: "https://tug.org/mactex/")!) }))
            } else if !Preferences.shared.automaticHighContrast, abs(model.color.luminance - model.backgroundColor.luminance) < 0.05,
                      model.backgroundColor.alpha > 0.5 {
                banner("The text colour is the same as the background, so the equation can't be seen here.",
                       action: ("Use Black Text", { model.color = .black }))
            }
        }
        .task {
            let configuration = Preferences.shared.configuration
            let found = await Task.detached { configuration.resolvedPath(configuration.engine.compiler, in: configuration.environment()) != nil }.value
            texMissing = !found
        }
    }

    func banner(_ text: String, action: (String, () -> Void)) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Button(action.0, action: action.1).buttonStyle(.glass)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .frame(maxWidth: 600)
        .glassEffect(.regular.tint(.orange.opacity(0.15)), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.top, 10)
    }
}

struct ControlBarLayout: View {
    @Bindable var model: EditorModel
    var compactMode: Bool
    var compactButtons: Bool
    @Bindable private var preferences = Preferences.shared

    var body: some View {
        HStack(spacing: compactButtons ? 6 : 10) {
            modePicker
            sizeField
            colours
            Spacer(minLength: 4)
            Toggle(isOn: $preferences.typesetWhileTyping) {
                if compactButtons { Image(systemName: "bolt") } else { Label("Live", systemImage: "bolt") }
            }
            .toggleStyle(.button)
            .buttonStyle(.glass)
            .help("Typeset as you type")
            .accessibilityLabel("Live typesetting")
            if model.isTypesetting && !preferences.typesetWhileTyping {
                Button("Stop") { model.cancelTypesetting() }
                    .buttonStyle(.glass)
                    .keyboardShortcut(".", modifiers: .command)
            }
            Button {
                model.typeset()
            } label: {
                if compactButtons {
                    Image(systemName: "function")
                } else {
                    Label("Typeset", systemImage: "function").frame(minWidth: 76)
                }
            }
            .buttonStyle(.glassProminent)
            .keyboardShortcut("t", modifiers: .command)
            .disabled(model.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .help("Typeset now and add to the history (⌘T, or ⌘↩ in the editor)")
            .accessibilityLabel("Typeset")
        }
    }

    var modeHelp: String {
        model.mode == .auto ? "Automatic: typeset as \(model.effectiveMode.title.lowercased()) (⌃⌘0–4 change the mode)"
            : "How the body is wrapped (⌃⌘0–4 change the mode)"
    }

    @ViewBuilder
    var modePicker: some View {
        if compactMode {
            Picker("Mode", selection: $model.mode) {
                ForEach(LaTeXMode.editorModes) { mode in Text(mode.title).tag(mode) }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
            .help(modeHelp)
        } else {
            Picker("Mode", selection: $model.mode) {
                ForEach(LaTeXMode.editorModes) { mode in Text(mode.title).tag(mode) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help(modeHelp)
        }
    }

    var sizeField: some View {
        HStack(spacing: 6) {
            if !compactButtons {
                Image(systemName: "textformat.size").foregroundStyle(.secondary).accessibilityHidden(true)
            }
            TextField("Size", value: $model.pointSize, format: .number.precision(.fractionLength(0...1)))
                .textFieldStyle(.plain)
                .frame(width: 34)
                .multilineTextAlignment(.trailing)
                .accessibilityLabel("Size in points")
            Text("pt").foregroundStyle(.secondary).fixedSize()
            Stepper("Size", value: $model.pointSize, in: 1...500, step: 2).labelsHidden()
        }
        .padding(.leading, compactButtons ? 8 : 12).padding(.trailing, 6).padding(.vertical, 4)
        .glassEffect(.regular, in: .capsule)
        .help("Size of the result, in points")
    }

    var colours: some View {
        HStack(spacing: 8) {
            ColorPicker("Text colour", selection: $model.color.color, supportsOpacity: false).labelsHidden()
                .help("Text colour")
            ColorPicker("Background", selection: $model.backgroundColor.color, supportsOpacity: true).labelsHidden()
                .help("Background colour (exported only if chosen in Settings ▸ Export)")
            Menu {
                Button("None") { model.applyBodyTemplate(nil) }
                Divider()
                ForEach(preferences.bodyTemplates) { template in
                    Button(template.name) { model.applyBodyTemplate(template) }
                }
            } label: {
                Image(systemName: "curlybraces")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Wrap the body in a template")
            .accessibilityLabel("Body template")
            MarginsButton(model: model)
        }
        .padding(.horizontal, 10).padding(.vertical, 4)
        .glassEffect(.regular, in: .capsule)
    }
}

struct LogView: View {
    var log: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                Text(log.isEmpty ? "Nothing has been typeset yet." : log)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            Divider()
            HStack {
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(log, forType: .string)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(minWidth: 560, idealWidth: 700, minHeight: 360, idealHeight: 500)
    }
}

extension Notification.Name {
    static let showLog = Notification.Name("TeXsurd.showLog")
    static let togglePalettes = Notification.Name("TeXsurd.togglePalettes")
    static let showSidebarTab = Notification.Name("TeXsurd.showSidebarTab")
    static let togglePreamble = Notification.Name("TeXsurd.togglePreamble")
    static let applyPreambleToOpenWindows = Notification.Name("TeXsurd.applyPreamble")
}

/// The save panel for exports, with a format menu and the text-file synchronisation option.
@MainActor
enum ExportPanel {
    static func run(for model: EditorModel) {
        guard model.equation != nil else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = model.suggestedFileName
        panel.canCreateDirectories = true
        let state = ExportPanelState(format: Preferences.shared.dragFormat)
        let accessory = NSHostingView(rootView: ExportAccessory(state: state, panel: panel))
        accessory.frame = NSRect(x: 0, y: 0, width: 560, height: 76)
        panel.accessoryView = accessory
        state.apply(to: panel)
        guard let window = model.bodyTextView?.window ?? NSApp.keyWindow else { return }
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                do {
                    if state.format == nil {
                        let text = "\(model.preamble.hasSuffix("\n") ? model.preamble : model.preamble + "\n")\\begin{document}\n\(model.body)\n\\end{document}\n"
                        try text.write(to: url, atomically: true, encoding: .utf8)
                        if state.synchronize { model.startSync(url, load: false) }
                    } else if let format = state.format {
                        let data = try await model.exportData(format)
                        if format == .rtfd, let wrapper = FileWrapper(serializedRepresentation: data) {
                            try wrapper.write(to: url, options: .atomic, originalContentsURL: nil)
                        } else {
                            try data.write(to: url, options: .atomic)
                        }
                    }
                    model.fileURL = url
                    model.markUsed()
                    model.message = "Saved “\(url.lastPathComponent)”."
                } catch {
                    model.message = error.localizedDescription
                }
            }
        }
    }
}

@MainActor @Observable
final class ExportPanelState {
    /// nil means the LaTeX source as a `.tex` document.
    var format: ExportFormat?
    var synchronize = false
    init(format: ExportFormat?) { self.format = format }

    func apply(to panel: NSSavePanel) {
        if let format {
            panel.allowedContentTypes = [format == .text ? .tex : (UTType(format.utType) ?? .data)]
        } else {
            panel.allowedContentTypes = [.tex]
        }
    }
}

struct ExportAccessory: View {
    @Bindable var state: ExportPanelState
    var panel: NSSavePanel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Format:", selection: $state.format) {
                ForEach(ExportFormat.allCases) { format in Text(format.title).tag(Optional(format)) }
                Divider()
                Text("LaTeX Document (.tex)").tag(ExportFormat?.none)
            }
            .fixedSize()
            .onChange(of: state.format) { _, _ in state.apply(to: panel) }
            if state.format == nil {
                Toggle("Keep the file in sync with this window", isOn: $state.synchronize)
                    .help("The file is rewritten at each typesetting, and changes made by other apps are typeset here")
            } else {
                ExportOptionsView(format: state.format ?? .pdf)
            }
        }
        .padding(10)
    }
}

/// The options that matter for one export format (LaTeXiT's export option panes).
struct ExportOptionsView: View {
    var format: ExportFormat
    @Bindable private var preferences = Preferences.shared

    var body: some View {
        HStack(spacing: 14) {
            if format != .text && format != .mathML {
                HStack(spacing: 4) {
                    Text("Scale")
                    TextField("Scale", value: $preferences.exportOptions.scalePercent, format: .number).frame(width: 44)
                    Text("%")
                }
            }
            switch format {
            case .jpeg:
                HStack(spacing: 4) {
                    Text("Quality")
                    Slider(value: $preferences.exportOptions.jpegQuality, in: 10...100).frame(width: 90)
                    ColorPicker("Background", selection: $preferences.exportOptions.jpegBackground.color, supportsOpacity: false)
                }
                Text("JPEG has no transparency").font(.caption).foregroundStyle(.secondary)
            case .png, .tiff:
                Picker("Resolution", selection: $preferences.exportOptions.bitmapDPI) {
                    Text("72 dpi").tag(72.0); Text("144 dpi").tag(144.0); Text("300 dpi").tag(300.0); Text("600 dpi").tag(600.0)
                }
                .fixedSize()
            case .text:
                Toggle("Preamble", isOn: $preferences.exportOptions.textPreamble)
                Toggle("Environment", isOn: $preferences.exportOptions.textEnvironment)
                Toggle("Body", isOn: $preferences.exportOptions.textBody)
            case .pdfOutlinedFonts:
                Picker("PDF version", selection: $preferences.exportOptions.outlinedFontsCompatibilityLevel) {
                    ForEach(["1.4", "1.5", "1.6", "1.7"], id: \.self) { Text($0).tag($0) }
                }
                .fixedSize()
            case .pdf:
                Toggle("Include background colour", isOn: $preferences.exportOptions.includeBackgroundColor)
            default:
                EmptyView()
            }
        }
        .font(.callout)
    }
}
